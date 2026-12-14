import Foundation
import Network

/// Where a rider's own QZ installation listens on the local network.
/// QZ publishes its WebSocket server as `_qzws._tcp` (src/webserverinfosender.cpp).
enum QZEndpoint: Codable, Equatable, Sendable {
    case address(host: String, port: Int)
    case service(name: String)

    static let serviceType = "_qzws._tcp"

    var endpoint: NWEndpoint? {
        switch self {
        case let .address(host, port):
            // NWProtocolWebSocket clients connect to a ws:// URL endpoint.
            guard Self.isPrivate(host), (1...65_535).contains(port),
                  let url = URL(string: "ws://\(host):\(port)/") else { return nil }
            return .url(url)
        case let .service(name):
            // QZLink resolves this to a private IPv4 address, then connects by ws:// URL.
            return name.isEmpty ? nil : .service(name: name, type: Self.serviceType, domain: "local.", interface: nil)
        }
    }

    var label: String {
        switch self {
        case let .address(host, port): "\(host):\(port)"
        case let .service(name): name
        }
    }

    /// Loopback, link-local and private IPv4 addresses, or a Bonjour `.local` host name.
    static func isPrivate(_ host: String) -> Bool {
        let name = host.lowercased()
        if name.hasSuffix(".local") {
            // Host name characters only, so the name can't change the URL's host, port or path.
            let label = name.dropLast(6)
            return !label.isEmpty && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
        }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { UInt8($0) }
        guard parts.count == 4, numbers.count == 4 else { return false }
        switch (numbers[0], numbers[1]) {
        case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31): return true
        default: return false
        }
    }
}

/// The fields BikeSyncTrainer reads from QZ's `workout` push (TemplateInfoSenderBuilder::buildContext).
/// Everything else in the message, including names and location, is discarded.
struct QZWorkout: Decodable, Equatable {
    var BIKE_TYPE: Int?
    var deviceType: Int?
    var deviceConnected: Bool?
    var devicePaused: Bool?
    /// The running device's Bluetooth address, or its Core Bluetooth UUID on iOS.
    var deviceId: String?
    var deviceName: String?
    var workoutName: String?
    var workoutStartDate: String?
    var training_row_index: Int?
    var training_row_elapsed: Int?
    var training_row_open_ended: Bool?
    var training_row_wait_for_lap: Bool?
    /// True while QZ asks whether to start a detected Peloton class.
    var peloton_ask_start: Bool?
}

/// Rows of `R_gettrainingprogram` (TRAINPROGRAM_FIELD_TO_STRING in src/templateinfosenderbuilder.cpp).
struct QZProgram: Decodable, Equatable {
    struct Row: Decodable, Equatable {
        var duration_s: Int?
        var lower_requested_peloton_resistance: Int?
        var upper_requested_peloton_resistance: Int?
        var lower_cadence: Int?
        var upper_cadence: Int?
        var powerrampunit: String?
        /// QZ waits on these rows for a lap or heart rate transition instead of a duration.
        var openEnded: Bool?
        var waitForLap: Bool?
    }

    var list: [Row]
    /// Empty for the active workout. A path when another client asked QZ for a saved FIT file.
    var name: String?
}

/// QZ's loaded rows placed on a class clock that starts with the first row.
struct QZTimeline: Equatable {
    private(set) var starts: [Int] = []
    private(set) var lengths: [Int] = []
    private(set) var cues: [Cue] = []
    /// Rows without a fixed length. They share their start with the next row, so a clock
    /// position can't name them. No target applies while QZ is on one.
    private(set) var blocking: [Bool] = []
    var count: Int { starts.count }
    var total: Int { (starts.last ?? 0) + (lengths.last ?? 0) }

    /// Nil when the program has no Peloton resistance or cadence targets.
    /// Compacted power ramps would no longer line up with QZ's row index, so they are rejected.
    init?(_ program: QZProgram) {
        var offset = 0
        for row in program.list {
            guard row.powerrampunit == nil else { return nil }
            let length = min(86_400, max(0, row.duration_s ?? 0))
            let resistance = PelotonTargets.Range(lower: row.lower_requested_peloton_resistance,
                                                  upper: row.upper_requested_peloton_resistance, name: nil).band(maximum: 100)
            let cadence = PelotonTargets.Range(lower: row.lower_cadence, upper: row.upper_cadence, name: nil).band(maximum: 250)
            if length > 0 && (resistance != nil || cadence != nil) {
                cues.append(Cue(start: offset, end: offset + length - 1, cadence: cadence, resistance: resistance))
            }
            starts.append(offset)
            lengths.append(length)
            blocking.append(length == 0 || row.openEnded == true || row.waitForLap == true)
            offset += length
            guard offset <= 86_400 else { return nil }
        }
        guard !cues.isEmpty else { return nil }
    }

    /// QZ's row time is wall-clock based and keeps growing during a pause. Stay inside the row
    /// until QZ itself moves to the next one so a later target is never applied early.
    func position(row: Int, elapsed: Int) -> Int {
        starts[row] + min(elapsed, max(0, lengths[row] - 1))
    }
}

/// The single setting in an `R_getsettings` answer. Absent when the answer was for other keys.
/// QZ returns a JSON bool, or the string "true"/"false" where QSettings stores text.
private struct FakeDeviceSetting: Decodable {
    let on: Bool?
    private enum CodingKeys: String, CodingKey { case on = "applewatch_fakedevice" }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.on) else {
            on = nil
            return
        }
        if let value = try? container.decode(Bool.self, forKey: .on) { on = value }
        else { on = (try? container.decode(String.self, forKey: .on)) == "true" }
    }
}

/// Read-only interpretation of QZ messages. Only fresh progress for a matching, recently confirmed
/// program is reported as active. Every other state must release automatic control.
struct QZFeed {
    enum Status: Equatable {
        case waiting, stale, noBike, hardware(String), paused, awaitingStart, standby, loading, noTargets
        /// QZ is on a row that waits for a lap or transition instead of a fixed time.
        case holding
        case active(Int)
    }

    /// QZ pushes `workout` every second.
    static let maxAge: TimeInterval = 3
    /// Answers that arrive later than this after the request are ignored.
    static let answerWindow: TimeInterval = 5
    /// A known program is read again this often.
    static let refresh: TimeInterval = 10
    /// Rows and the Fake Device answer are trusted this long after QZ last confirmed them.
    static let lifetime: TimeInterval = 20
    /// QZ answers with its loaded rows and changes nothing.
    static let programRequest = Data(#"{"msg":"gettrainingprogram"}"#.utf8)
    /// Reads only QZ's Fake Device (Bike) setting (TemplateInfoSenderBuilder::onGetSettings).
    static let fakeDeviceRequest = Data(#"{"msg":"getsettings","content":{"keys":["applewatch_fakedevice"]}}"#.utf8)
    /// The only messages BikeSyncTrainer sends to QZ.
    static let reads = [programRequest, fakeDeviceRequest]

    private(set) var workout: QZWorkout?
    private(set) var received = Date.distantPast
    private var program: (key: String, timeline: QZTimeline?, at: Date)?
    private var fakeDevice: (key: String, at: Date)?
    private var askedRows: (key: String, at: Date)?
    private var askedFlag: (key: String, at: Date)?
    private var lastRequest = Date.distantPast
    private var lastIndex: Int?

    static func fresh(_ time: Date, at now: Date) -> Bool { now.timeIntervalSince(time) < maxAge }

    var key: String { "qz:\(workout?.workoutName ?? "")|\(workout?.workoutStartDate ?? "")" }

    private var progress: (index: Int, elapsed: Int)? {
        guard workout?.peloton_ask_start != true, let index = workout?.training_row_index, index >= 0 else { return nil }
        let elapsed = max(0, workout?.training_row_elapsed ?? 0)
        // QZ reports row 0 with no time both when idle and before a class starts.
        return index == 0 && elapsed == 0 ? nil : (index, elapsed)
    }

    private struct Kind: Decodable { let msg: String }
    private struct Message<Content: Decodable>: Decodable { let content: Content }

    /// Applies one message. Returns true when `reads` should be sent.
    mutating func receive(_ data: Data, at now: Date) -> Bool {
        let decoder = JSONDecoder()
        guard let kind = try? decoder.decode(Kind.self, from: data) else { return false }
        switch kind.msg {
        case "workout":
            guard let message = try? decoder.decode(Message<QZWorkout>.self, from: data) else { return false }
            workout = message.content
            received = now
            // QZ may switch to another device. Its Fake Device answer must be read again.
            if workout?.deviceConnected != true { fakeDevice = nil }
            if let progress {
                if let lastIndex, progress.index < lastIndex {
                    // QZ restarted or replaced the class. Answers to earlier reads no longer apply,
                    // and the next read waits so a late answer can't be mistaken for it.
                    forget()
                    lastRequest = now
                }
                lastIndex = progress.index
            } else {
                // Standby or an unconfirmed class. The next class must be read again, even with the same title.
                forget()
            }
            return wantsReads(at: now)
        case "R_gettrainingprogram":
            // QZ sends this answer to every connected client. Accept only a prompt answer to this
            // client's open request for the current class, never a saved file another client asked for.
            // An empty list can be another client's rejected file request, so it confirms nothing.
            guard let asked = askedRows, asked.key == key, now.timeIntervalSince(asked.at) < Self.answerWindow,
                  let message = try? decoder.decode(Message<QZProgram>.self, from: data),
                  message.content.name?.isEmpty ?? true, !message.content.list.isEmpty else { return false }
            program = (asked.key, QZTimeline(message.content), now)
            askedRows = nil
            return false
        case "R_getsettings":
            // Also broadcast. Answers without the Fake Device key belong to other clients.
            guard let asked = askedFlag, asked.key == key, now.timeIntervalSince(asked.at) < Self.answerWindow,
                  let message = try? decoder.decode(Message<FakeDeviceSetting>.self, from: data),
                  let on = message.content.on else { return false }
            fakeDevice = on ? (asked.key, now) : nil
            askedFlag = nil
            return false
        default:
            return false
        }
    }

    private mutating func forget() {
        program = nil
        fakeDevice = nil
        askedRows = nil
        askedFlag = nil
        lastIndex = nil
    }

    private mutating func wantsReads(at now: Date) -> Bool {
        guard let progress else { return false }
        let known = program?.key == key && progress.index < (program?.timeline?.count ?? .max)
        // Recheck a known program periodically so a replaced or unloaded class is noticed.
        guard now.timeIntervalSince(lastRequest) >= (known ? Self.refresh : 2) else { return false }
        lastRequest = now
        askedRows = (key, now)
        askedFlag = (key, now)
        return true
    }

    /// The empty identifiers QZ reports for its fake bike, which has no Bluetooth device behind it:
    /// a null QBluetoothAddress, or a null QBluetoothUuid on iOS (templateinfosenderbuilder.cpp).
    static let fakeDeviceIDs: Set<String> = ["00:00:00:00:00:00", "{00000000-0000-0000-0000-000000000000}"]

    /// QZ confirmed recently that Fake Device (Bike) is on, and the running bike has no name and
    /// no Bluetooth identifier, so QZ isn't driving a trainer. The setting alone isn't enough: it can
    /// be turned on while a physical bike is still connected. Required for automatic resistance only.
    /// Targets can be shown without it.
    func confirmsFakeDevice(at now: Date) -> Bool {
        guard case .active = status(at: now), let fakeDevice, fakeDevice.key == key,
              let id = workout?.deviceId, Self.fakeDeviceIDs.contains(id) else { return false }
        return now.timeIntervalSince(fakeDevice.at) < Self.lifetime
    }

    func status(at now: Date) -> Status {
        guard let workout else { return .waiting }
        guard Self.fresh(received, at: now) else { return .stale }
        guard workout.deviceConnected == true, let type = workout.deviceType, type == (workout.BIKE_TYPE ?? 2)
            else { return .noBike }
        // A named device means QZ is driving hardware. "N/A" only means the name is empty, which is
        // also true of some real devices, so automatic control also needs `confirmsFakeDevice`.
        if let name = workout.deviceName, !name.isEmpty, name != "N/A" { return .hardware(name) }
        guard workout.devicePaused == false else { return .paused }
        if workout.peloton_ask_start == true { return .awaitingStart }
        guard let progress else { return .standby }
        guard let program, program.key == key, now.timeIntervalSince(program.at) < Self.lifetime
            else { return .loading }
        guard let timeline = program.timeline else { return .noTargets }
        guard progress.index < timeline.count else { return .standby }
        // A row without a fixed length has no place on the clock. Its position would be the next row's start.
        if timeline.blocking[progress.index] || workout.training_row_open_ended == true
            || workout.training_row_wait_for_lap == true { return .holding }
        return .active(timeline.position(row: progress.index, elapsed: progress.elapsed))
    }

    func ride(title: String) -> Ride? {
        guard let program, program.key == key, let timeline = program.timeline else { return nil }
        let name = workout?.workoutName ?? ""
        return Ride(id: key, title: name.isEmpty ? title : name, start: .distantPast,
                    duration: timeline.total, cues: timeline.cues, bridged: true)
    }
}
