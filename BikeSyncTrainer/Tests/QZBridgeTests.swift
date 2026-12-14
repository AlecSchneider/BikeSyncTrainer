import Foundation
import Network
import Testing
@testable import BikeSyncCore

// Fixtures follow QZ's output: `workout` is JSON.stringify of the context built in
// TemplateInfoSenderBuilder::buildContext, and R_gettrainingprogram is an indented QJsonDocument
// with sorted keys built by TRAINPROGRAM_FIELD_TO_STRING from Peloton instructor cues.

/// QZ's fake bike on iOS reports a null Core Bluetooth UUID. `id` is raw JSON.
private let fakeBikeID = #""{00000000-0000-0000-0000-000000000000}""#

private func workout(index: Int, elapsed: Int, paused: Bool = false, name: String = "N/A", type: Int = 2,
                     connected: Bool = true, ask: Bool = false, openEnded: Bool = false, id: String = fakeBikeID,
                     started: String = "Mon Dec 14 18:00:00 2026") -> Data {
    Data(#"""
    {"msg":"workout","content":{"BIKE_TYPE":2,"ELLIPTICAL_TYPE":4,"ROWING_TYPE":3,"TREADMILL_TYPE":1,"UNKNOWN_TYPE":0,\#
    "deviceId":\#(id),"deviceName":"\#(name)","deviceRSSI":0,"deviceType":\#(type),\#
    "deviceConnected":\#(connected),"devicePaused":\#(paused),"elapsed_s":31,"elapsed_m":1,"elapsed_h":0,"speed":0,\#
    "calories":2.5,"distance":0,"heart":0,"watts":0,"nickName":"N/A","latitude":null,"longitude":null,\#
    "workoutName":"30 min Pop Ride","workoutStartDate":"\#(started)","instructorName":"","peloton_offset":0,\#
    "peloton_ask_start":\#(ask),"autoresistance":true,"nextrow":"","training_row_index":\#(index),\#
    "training_row_elapsed":\#(elapsed),"training_row_open_ended":\#(openEnded),"training_row_wait_for_lap":false,\#
    "row_remaining_time_s":30,"row_remaining_time_m":1,"row_remaining_time_h":0,"target_peloton_resistance":45,\#
    "cadence":0,"resistance":0}}
    """#.utf8)
}

/// What QZ pushes before any device is connected.
private let idle = Data(#"{"msg":"workout","content":{"BIKE_TYPE":2,"ELLIPTICAL_TYPE":4,"ROWING_TYPE":3,"TREADMILL_TYPE":1,"UNKNOWN_TYPE":0,"deviceId":null}}"#.utf8)

private func row(_ seconds: Int, resistance: (Int, Int), cadence: (Int, Int), openEnded: Bool = false) -> String {
    #"""
            {
                "HRabove": 0,
                "cadence": \#(cadence.0),
                "duration": "00:00:00",
                "duration_s": \#(seconds),
                "forcespeed": false,
                "lower_cadence": \#(cadence.0),
                "lower_requested_peloton_resistance": \#(resistance.0),
                "lower_resistance": -1,
                "openEnded": \#(openEnded),
                "pidHRMode": "",
                "power": -1,
                "rampPowerFromOriginal": -1,
                "requested_peloton_resistance": \#(resistance.0),
                "resistance": -1,
                "segmentLabel": "",
                "upper_cadence": \#(cadence.1),
                "upper_requested_peloton_resistance": \#(resistance.1),
                "upper_resistance": -1,
                "visual_duration_s": \#(seconds),
                "waitForLap": false
            }
    """#
}

/// `name` is empty for the active workout and a training-folder path for a saved FIT another client asked for.
private func programMessage(_ rows: [String], name: String = "") -> Data {
    Data(#"""
    {
        "content": {
            "device": "bike",
            "list": [
    \#(rows.joined(separator: ",\n"))
            ],
            "name": "\#(name)"
        },
        "msg": "R_gettrainingprogram"
    }
    """#.utf8)
}

/// 60 s at 30–40, 120 s at 40–50, then a cadence-only 60 s row (no resistance range in the cue).
private let program = programMessage([row(60, resistance: (30, 40), cadence: (80, 90)),
                                      row(120, resistance: (40, 50), cadence: (90, 100)),
                                      row(60, resistance: (0, 0), cadence: (70, 80))])

/// QZ's answer to `getsettings` for one key, an indented QJsonDocument. `value` is raw JSON.
private func settingsAnswer(_ value: String, key: String = "applewatch_fakedevice") -> Data {
    Data(#"""
    {
        "content": {
            "\#(key)": \#(value)
        },
        "msg": "R_getsettings"
    }
    """#.utf8)
}

/// Reference wrapper so `#expect` never captures a mutating call on a value.
private final class Feed {
    private var feed = QZFeed()
    var workout: QZWorkout? { feed.workout }
    func receive(_ data: Data, at now: Date) -> Bool { feed.receive(data, at: now) }
    func status(at now: Date) -> QZFeed.Status { feed.status(at: now) }
    func lockable(at now: Date) -> Bool { feed.confirmsFakeDevice(at: now) }
    func ride() -> Ride? { feed.ride(title: "QZ class") }
}

/// A feed that is active at 90 s, at `now`. Like the simulated test server, it shows targets
/// without confirming the Fake Device unless asked to.
private func activeFeed(at now: Date, fakeDevice: Bool = false) -> Feed {
    let feed = Feed()
    _ = feed.receive(workout(index: 1, elapsed: 30), at: now)
    _ = feed.receive(program, at: now)
    if fakeDevice { _ = feed.receive(settingsAnswer("true"), at: now) }
    return feed
}

@Test func qzClassBecomesCurrentOnlyWithProgressAndItsOwnRows() throws {
    let feed = Feed()
    let now = Date()
    #expect(feed.status(at: now) == .waiting)
    #expect(!feed.receive(idle, at: now))
    #expect(feed.status(at: now) == .noBike)
    #expect(!feed.receive(workout(index: -1, elapsed: 0), at: now))
    #expect(feed.status(at: now) == .standby)
    // Row 0 without time is both "idle" and "loaded but not started" in QZ.
    #expect(!feed.receive(workout(index: 0, elapsed: 0), at: now))
    #expect(feed.status(at: now) == .standby)
    // Rows that weren't requested are ignored.
    #expect(!feed.receive(program, at: now))
    #expect(feed.receive(workout(index: 1, elapsed: 30), at: now))
    #expect(feed.status(at: now) == .loading)
    #expect(feed.ride() == nil)
    #expect(!feed.receive(program, at: now))
    #expect(feed.status(at: now) == .active(90))
    let ride = try #require(feed.ride())
    #expect(ride.bridged && !ride.practice)
    #expect(ride.title == "30 min Pop Ride" && ride.duration == 240)
    #expect(ride.cue(at: 59)?.resistance == Band(low: 30, high: 40))
    #expect(ride.cue(at: 90) == Cue(start: 60, end: 179, cadence: Band(low: 90, high: 100), resistance: Band(low: 40, high: 50)))
    #expect(ride.cue(at: 200)?.resistance == nil)
    #expect(ride.cue(at: 200)?.cadence == Band(low: 70, high: 80))
    // QZ's row time is wall-clock based and overruns after a pause. Hold the row until QZ moves on.
    _ = feed.receive(workout(index: 1, elapsed: 500), at: now)
    #expect(feed.status(at: now) == .active(179))
    _ = feed.receive(workout(index: 2, elapsed: 1), at: now)
    #expect(feed.status(at: now) == .active(181))
}

@Test func qzStaleChangedOrUnsafeStatesNeverReportTargets() {
    let now = Date()
    let feed = activeFeed(at: now)
    #expect(feed.status(at: now.addingTimeInterval(2.9)) == .active(90))
    #expect(feed.status(at: now.addingTimeInterval(QZFeed.maxAge)) == .stale)
    // Malformed and unrelated messages don't count as fresh data.
    let later = now.addingTimeInterval(5)
    #expect(!feed.receive(Data(#"{"msg":"workout","content":"#.utf8), at: later))
    #expect(!feed.receive(Data(#"{"msg":"workout","content":{"deviceType":"bike"}}"#.utf8), at: later))
    #expect(!feed.receive(Data(#"{"msg":"R_ping"}"#.utf8), at: later))
    #expect(feed.status(at: later) == .stale)
    _ = feed.receive(workout(index: 1, elapsed: 31, paused: true), at: now)
    #expect(feed.status(at: now) == .paused)
    _ = feed.receive(workout(index: 1, elapsed: 31, name: "KICKR CORE 5A1B"), at: now)
    #expect(feed.status(at: now) == .hardware("KICKR CORE 5A1B"))
    _ = feed.receive(workout(index: 1, elapsed: 31, type: 1), at: now)
    #expect(feed.status(at: now) == .noBike)
    _ = feed.receive(workout(index: 1, elapsed: 31, connected: false), at: now)
    #expect(feed.status(at: now) == .noBike)
    _ = feed.receive(workout(index: 3, elapsed: 0), at: now)
    #expect(feed.status(at: now) == .standby)
    // Another class makes the old rows unusable until QZ sends the new ones.
    _ = feed.receive(workout(index: 1, elapsed: 31, started: "Mon Dec 14 19:00:00 2026"), at: now)
    #expect(feed.status(at: now) == .loading)
    #expect(feed.ride() == nil)
}

@Test func qzPlansExpireOnStandbyPromptOrRestartEvenWithTheSameTitle() {
    let now = Date()
    // QZ's start prompt is not a running class, and it drops the previous plan.
    var feed = activeFeed(at: now)
    _ = feed.receive(workout(index: 1, elapsed: 31, ask: true), at: now)
    #expect(feed.status(at: now) == .awaitingStart)
    #expect(feed.ride() == nil)
    _ = feed.receive(workout(index: 1, elapsed: 32), at: now)
    #expect(feed.status(at: now) == .loading)
    // Standby between two classes with the same title and start date.
    feed = activeFeed(at: now)
    _ = feed.receive(workout(index: -1, elapsed: 0), at: now)
    _ = feed.receive(workout(index: 1, elapsed: 2), at: now)
    #expect(feed.status(at: now) == .loading)
    // A row index that goes back is a restart.
    feed = activeFeed(at: now)
    _ = feed.receive(workout(index: 0, elapsed: 4), at: now)
    #expect(feed.status(at: now) == .loading)
}

@Test func qzIgnoresRowsMeantForOtherClientsOrOldRequests() {
    let now = Date()
    let feed = Feed()
    #expect(feed.receive(workout(index: 1, elapsed: 30), at: now))
    // QZ broadcasts every answer. A saved FIT another client opened is never this class.
    #expect(!feed.receive(programMessage([row(60, resistance: (70, 80), cadence: (60, 70))], name: "Peloton/old.fit"), at: now))
    #expect(feed.status(at: now) == .loading)
    // An empty answer, such as for another client's invalid file request, is not a loaded class.
    #expect(!feed.receive(programMessage([]), at: now))
    #expect(feed.status(at: now) == .loading)
    // Too late for the open request.
    #expect(!feed.receive(program, at: now.addingTimeInterval(QZFeed.answerWindow)))
    #expect(feed.status(at: now) == .loading)
    // A request made for one class doesn't accept rows after QZ changes class.
    #expect(feed.receive(workout(index: 1, elapsed: 31), at: now.addingTimeInterval(2)))
    _ = feed.receive(workout(index: 1, elapsed: 1, started: "Mon Dec 14 19:00:00 2026"), at: now.addingTimeInterval(3))
    #expect(!feed.receive(program, at: now.addingTimeInterval(3)))
    #expect(feed.status(at: now.addingTimeInterval(3)) == .loading)
    // The request is used once. A second broadcast can't replace accepted rows.
    #expect(feed.receive(workout(index: 1, elapsed: 2, started: "Mon Dec 14 19:00:00 2026"), at: now.addingTimeInterval(4)))
    _ = feed.receive(program, at: now.addingTimeInterval(4))
    #expect(feed.status(at: now.addingTimeInterval(4)) == .active(62))
    _ = feed.receive(programMessage([row(300, resistance: (90, 100), cadence: (50, 60))]), at: now.addingTimeInterval(4))
    #expect(feed.ride()?.cue(at: 62)?.resistance == Band(low: 40, high: 50))
}

@Test func qzClassesWithoutPelotonTargetsStayManual() {
    let power = Data(#"""
    {"content":{"list":[{"duration_s":300,"lower_requested_peloton_resistance":-1,"upper_requested_peloton_resistance":-1,"lower_cadence":-1,"upper_cadence":-1,"power":150}],"name":""},"msg":"R_gettrainingprogram"}
    """#.utf8)
    let ramp = Data(#"""
    {"content":{"list":[{"duration_s":300,"lower_requested_peloton_resistance":30,"upper_requested_peloton_resistance":40,"powerrampunit":"W"}],"name":""},"msg":"R_gettrainingprogram"}
    """#.utf8)
    let huge = Data(#"""
    {"content":{"list":[{"duration_s":9223372036854775807,"lower_requested_peloton_resistance":30,"upper_requested_peloton_resistance":40},{"duration_s":9223372036854775807,"lower_requested_peloton_resistance":30,"upper_requested_peloton_resistance":40}],"name":""},"msg":"R_gettrainingprogram"}
    """#.utf8)
    for rows in [power, ramp, huge] {
        let feed = Feed()
        let now = Date()
        #expect(feed.receive(workout(index: 0, elapsed: 12), at: now))
        _ = feed.receive(rows, at: now)
        #expect(feed.status(at: now) == .noTargets)
        #expect(feed.ride() == nil)
    }
}

@Test func qzReadsAreRateLimitedAndOnlyEverReadRowsAndTheFakeDeviceSetting() throws {
    #expect(QZFeed.reads.map { String(decoding: $0, as: UTF8.self) } == [
        #"{"msg":"gettrainingprogram"}"#,
        #"{"msg":"getsettings","content":{"keys":["applewatch_fakedevice"]}}"#,
    ])
    let feed = Feed()
    let now = Date()
    #expect(feed.receive(workout(index: 1, elapsed: 30), at: now))
    #expect(!feed.receive(workout(index: 1, elapsed: 31), at: now.addingTimeInterval(1)))
    #expect(feed.receive(workout(index: 1, elapsed: 32), at: now.addingTimeInterval(2)))
    _ = feed.receive(program, at: now.addingTimeInterval(2))
    let first = try #require(feed.ride())
    #expect(!feed.receive(workout(index: 1, elapsed: 40), at: now.addingTimeInterval(10)))
    #expect(feed.receive(workout(index: 1, elapsed: 42), at: now.addingTimeInterval(12)))
    // QZ replaced the class. The new rows become a different ride, so the session starts fresh with the lock off.
    let next = "Mon Dec 14 19:00:00 2026"
    #expect(!feed.receive(workout(index: 1, elapsed: 5, started: next), at: now.addingTimeInterval(13)))
    #expect(feed.receive(workout(index: 1, elapsed: 6, started: next), at: now.addingTimeInterval(14)))
    _ = feed.receive(programMessage([row(30, resistance: (20, 30), cadence: (70, 80)),
                                     row(30, resistance: (50, 60), cadence: (60, 70))]), at: now.addingTimeInterval(14))
    let second = try #require(feed.ride())
    #expect(second.id != first.id && second.cues != first.cues)
    #expect(feed.status(at: now.addingTimeInterval(14)) == .active(36))
}

@Test func qzRowsWithoutAFixedLengthNeverShowTheNextTarget() throws {
    // QZ waits on an open-ended row for a transition. It has no length, so it starts where the next row starts.
    let rows = programMessage([row(60, resistance: (30, 40), cadence: (80, 90)),
                               row(0, resistance: (0, 0), cadence: (0, 0), openEnded: true),
                               row(60, resistance: (70, 80), cadence: (90, 100))])
    let feed = Feed()
    let now = Date()
    _ = feed.receive(workout(index: 0, elapsed: 30), at: now)
    _ = feed.receive(rows, at: now)
    _ = feed.receive(settingsAnswer("true"), at: now)
    #expect(feed.status(at: now) == .active(30))
    #expect(feed.lockable(at: now))
    for elapsed in [0, 1, 45, 600] {
        _ = feed.receive(workout(index: 1, elapsed: elapsed, openEnded: true), at: now)
        #expect(feed.status(at: now) == .holding)
        #expect(!feed.lockable(at: now))
    }
    // The row itself decides, even if the push doesn't flag it.
    _ = feed.receive(workout(index: 1, elapsed: 5), at: now)
    #expect(feed.status(at: now) == .holding)
    // QZ's flag on a timed row also holds.
    _ = feed.receive(workout(index: 2, elapsed: 5, openEnded: true), at: now)
    #expect(feed.status(at: now) == .holding)
    // Only QZ moving on applies the next target.
    _ = feed.receive(workout(index: 2, elapsed: 1), at: now)
    #expect(feed.status(at: now) == .active(61))
    #expect(try #require(feed.ride()).cue(at: 61)?.resistance == Band(low: 70, high: 80))
}

@Test func qzLockNeedsQZToConfirmItsFakeDevice() {
    let now = Date()
    // The simulated server answers only rows: targets show, but nothing may drive the trainer.
    let simulated = activeFeed(at: now)
    #expect(simulated.status(at: now) == .active(90))
    #expect(simulated.ride() != nil)
    #expect(!simulated.lockable(at: now))

    // Another client's settings answer without the key leaves this request open.
    let feed = activeFeed(at: now)
    #expect(!feed.receive(settingsAnswer("6666", key: "template_user_QZWS_port"), at: now))
    #expect(!feed.lockable(at: now))
    _ = feed.receive(settingsAnswer("true"), at: now)
    #expect(feed.lockable(at: now))
    // Losing the device means QZ may connect to something else.
    _ = feed.receive(workout(index: 1, elapsed: 31, connected: false), at: now)
    _ = feed.receive(workout(index: 1, elapsed: 32), at: now)
    #expect(feed.status(at: now) == .active(92))
    #expect(!feed.lockable(at: now))

    // QSettings stores text on some platforms. Off, missing or null never confirms.
    for (value, confirmed) in [(#""true""#, true), ("false", false), (#""false""#, false), ("null", false)] {
        let feed = activeFeed(at: now)
        _ = feed.receive(settingsAnswer(value), at: now)
        #expect(feed.lockable(at: now) == confirmed, "\(value)")
    }

    // Answers outside this client's open request are ignored.
    let late = Feed()
    _ = late.receive(settingsAnswer("true"), at: now)
    _ = late.receive(workout(index: 1, elapsed: 30), at: now)
    _ = late.receive(program, at: now)
    #expect(!late.lockable(at: now))
    _ = late.receive(settingsAnswer("true"), at: now.addingTimeInterval(QZFeed.answerWindow))
    #expect(!late.lockable(at: now))

    // The setting can be on while an unnamed physical bike is still running. Only the fake bike's empty
    // Bluetooth identifier counts. The test server's "simulated" ID shows targets but never locks.
    for (id, confirmed) in [(fakeBikeID, true), (#""00:00:00:00:00:00""#, true),
                            (#""{6c1d3a4e-0000-4000-8000-000000000001}""#, false), (#""F4:12:FA:3B:9C:01""#, false),
                            (#""simulated""#, false), (#""""#, false), ("null", false)] {
        let feed = Feed()
        _ = feed.receive(workout(index: 1, elapsed: 30, id: id), at: now)
        _ = feed.receive(program, at: now)
        _ = feed.receive(settingsAnswer("true"), at: now)
        #expect(feed.status(at: now) == .active(90), "\(id)")
        #expect(feed.lockable(at: now) == confirmed, "\(id)")
    }

    // A confirmation belongs to one class.
    let next = activeFeed(at: now, fakeDevice: true)
    let later = now.addingTimeInterval(2)
    #expect(next.receive(workout(index: 1, elapsed: 30, started: "Mon Dec 14 19:00:00 2026"), at: later))
    _ = next.receive(program, at: later)
    #expect(next.status(at: later) == .active(90))
    #expect(!next.lockable(at: later))
}

@Test func qzTargetsExpireUnlessQZConfirmsThemAgain() {
    let now = Date()
    let feed = activeFeed(at: now, fakeDevice: true)
    var requests: [Int] = []
    // QZ keeps pushing progress but never answers the refresh.
    for second in 1..<Int(QZFeed.lifetime) {
        let time = now.addingTimeInterval(Double(second))
        if feed.receive(workout(index: 1, elapsed: 30 + second), at: time) { requests.append(second) }
        // An empty list can be another client's rejected file. It doesn't renew the rows.
        _ = feed.receive(programMessage([]), at: time)
    }
    #expect(requests == [Int(QZFeed.refresh)])
    let end = now.addingTimeInterval(QZFeed.lifetime)
    #expect(feed.status(at: end.addingTimeInterval(-1)) == .active(109))
    #expect(feed.lockable(at: end.addingTimeInterval(-1)))
    #expect(feed.status(at: end) == .loading)
    #expect(!feed.lockable(at: end))
    // A prompt answer to the next request renews both.
    #expect(feed.receive(workout(index: 1, elapsed: 50), at: end))
    _ = feed.receive(program, at: end)
    _ = feed.receive(settingsAnswer("true"), at: end)
    #expect(feed.status(at: end) == .active(110))
    #expect(feed.lockable(at: end))
}

@Test func qzRestartDropsOpenReadsSoLateAnswersCantRestoreOldRows() {
    let now = Date()
    let feed = activeFeed(at: now, fakeDevice: true)
    #expect(feed.receive(workout(index: 1, elapsed: 40), at: now.addingTimeInterval(10)))
    // QZ restarts the class before answering the refresh.
    #expect(!feed.receive(workout(index: 0, elapsed: 1), at: now.addingTimeInterval(11)))
    _ = feed.receive(program, at: now.addingTimeInterval(12))
    _ = feed.receive(settingsAnswer("true"), at: now.addingTimeInterval(12))
    #expect(feed.status(at: now.addingTimeInterval(12)) == .loading)
    #expect(!feed.lockable(at: now.addingTimeInterval(12)))
    // The next read waits a moment, then the restarted class is read fresh.
    #expect(!feed.receive(workout(index: 0, elapsed: 2), at: now.addingTimeInterval(12)))
    #expect(feed.receive(workout(index: 0, elapsed: 3), at: now.addingTimeInterval(13)))
    _ = feed.receive(program, at: now.addingTimeInterval(13))
    #expect(feed.status(at: now.addingTimeInterval(13)) == .active(3))
}

@Test func lockKeepsProportionalPlaceAcrossQZRows() throws {
    let ride = try #require(activeFeed(at: Date()).ride())
    var lock = Resistance()
    lock.follow(ride.cue(at: 59)?.resistance)
    lock.toggle()
    #expect(lock.value == 35)
    lock.adjust(3)
    lock.follow(ride.cue(at: 60)?.resistance)
    #expect(lock.value == 48)
    lock.follow(ride.cue(at: 180)?.resistance)
    #expect(lock.value == 48)
}

@Test func qzEndpointsStayLocalAndBelongToOneRider() throws {
    for host in ["192.168.1.20", "10.0.0.5", "172.16.4.2", "172.31.255.1", "169.254.3.3", "127.0.0.1", "My-iPad.local"] {
        #expect(QZEndpoint.address(host: host, port: 6666).endpoint != nil, "\(host)")
    }
    for host in ["8.8.8.8", "172.32.0.1", "192.169.1.1", "example.com", ".local", "qz.local.example.com",
                 "example.com/x.local", "user@example.com:80/a.local", "a b.local",
                 "192.168.1", "192.168.1.256", "192.168.1.1.5", "192.168..1", ""] {
        #expect(QZEndpoint.address(host: host, port: 6666).endpoint == nil, "\(host)")
    }
    #expect(QZEndpoint.address(host: "192.168.1.20", port: 0).endpoint == nil)
    #expect(QZEndpoint.address(host: "192.168.1.20", port: 65_536).endpoint == nil)
    #expect(QZEndpoint.service(name: "QZ Fitness WebSocket").endpoint != nil)
    #expect(QZEndpoint.service(name: "").endpoint == nil)

    let saved = Data(#"[{"id":"0F6A9B8E-7C35-4C2A-9F51-2B9D2E0C1A11","name":"Lee","sex":"unspecified"}]"#.utf8)
    #expect(try JSONDecoder().decode([Rider].self, from: saved).first?.bridge == nil)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = Profiles(file: directory.appending(path: "profiles.json"))
    var first = Rider(name: "Lee")
    first.bridge = .address(host: "192.168.1.20", port: 6666)
    let second = Rider(name: "Sam")
    try store.save([first, second])
    let riders = try store.read()
    #expect(riders.map(\.bridge) == [.address(host: "192.168.1.20", port: 6666), nil])
}

// MARK: Loopback transport

private struct Timeout: Error {}

/// Waits up to 5 s. A timeout names the step and reports the transport state at the caller's line.
@MainActor
private func eventually(_ step: String, _ context: @autoclosure () -> String,
                        sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool) async throws {
    for _ in 0..<200 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(25))
    }
    Issue.record("Timed out after 5 s at step “\(step)”: \(context())", sourceLocation: sourceLocation)
    throw Timeout()
}

/// A WebSocket server on 127.0.0.1 that behaves like QZ for this client: it pushes what the test
/// sends, records every client message, answers `gettrainingprogram` with the given rows and the
/// exact Fake Device `getsettings` read with the given setting.
@MainActor
private final class LoopbackQZ {
    private let listener: NWListener
    private var peers: [NWConnection] = []
    private let rows: Data
    private let fakeDevice = settingsAnswer("true")
    private var listening = false
    private(set) var listenerState = "setup"
    private(set) var ready = 0
    private(set) var requests: [String] = []

    init(rows: Data) throws {
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        // Loopback only, on a port the system assigns and reports once the listener is ready.
        parameters.requiredInterfaceType = .loopback
        parameters.acceptLocalOnly = true
        listener = try NWListener(using: parameters, on: .any)
        self.rows = rows
        listener.stateUpdateHandler = { [weak self] state in
            let description = "\(state)"
            let up = if case .ready = state { true } else { false }
            MainActor.assumeIsolated {
                self?.listenerState = description
                self?.listening = up
            }
        }
        listener.newConnectionHandler = { [weak self] peer in
            MainActor.assumeIsolated { self?.accept(peer) }
        }
        listener.start(queue: .main)
    }

    var port: NWEndpoint.Port? {
        guard listening, let port = listener.port, port.rawValue > 0 else { return nil }
        return port
    }

    var summary: String {
        "listener \(listenerState), port \(listener.port.map { String($0.rawValue) } ?? "none"), "
            + "server peers ready \(ready), client messages \(requests.count)"
    }

    /// The production endpoint for this server, a ws:// URL on 127.0.0.1.
    func endpoint() throws -> NWEndpoint {
        let number = try #require(port, "Listener has no port: \(summary)")
        return try #require(QZEndpoint.address(host: "127.0.0.1", port: Int(number.rawValue)).endpoint)
    }

    private func accept(_ peer: NWConnection) {
        peers.append(peer)
        peer.stateUpdateHandler = { [weak self] state in
            let up = if case .ready = state { true } else { false }
            MainActor.assumeIsolated { if up { self?.ready += 1 } }
        }
        peer.start(queue: .main)
        receive(from: peer)
    }

    private func receive(from peer: NWConnection) {
        peer.receiveMessage { [weak self] data, _, _, error in
            guard error == nil, let data else { return }
            let text = String(decoding: data, as: UTF8.self)
            MainActor.assumeIsolated {
                guard let self else { return }
                self.requests.append(text)
                if text == #"{"msg":"gettrainingprogram"}"# { self.push(self.rows) }
                if text == #"{"msg":"getsettings","content":{"keys":["applewatch_fakedevice"]}}"# {
                    self.push(self.fakeDevice)
                }
                self.receive(from: peer)
            }
        }
    }

    func push(_ data: Data) {
        let context = NWConnection.ContentContext(identifier: "qz", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        for peer in peers {
            peer.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
        }
    }

    func dropClients() {
        peers.forEach { $0.cancel() }
        peers = []
    }

    func stop() {
        dropClients()
        listener.cancel()
    }
}

@MainActor
private final class Probe {
    var feed = QZFeed()
    var states: [QZLink.State] = []
    var link: QZLink?

    var summary: String { "client states \(states), feed \(feed.status(at: Date()))" }
}

@MainActor @Test func websocketTransportReadsALoopbackQZAndSendsOnlyTheReads() async throws {
    let server = try LoopbackQZ(rows: program)
    defer { server.stop() }
    try await eventually("server listening", server.summary) { server.port != nil }
    let endpoint = try server.endpoint()
    let probe = Probe()
    let link = QZLink(endpoint: endpoint) { event in
        switch event {
        case .state(let state): probe.states.append(state)
        case .message(let data): if probe.feed.receive(data, at: Date()) { probe.link?.requestReads() }
        }
    }
    probe.link = link
    link.start()
    try await eventually("WebSocket handshake to \(endpoint)", "\(probe.summary); \(server.summary)") {
        probe.states.contains(.ready) && server.ready == 1
    }
    #expect(probe.states == [.connecting, .ready])

    server.push(workout(index: -1, elapsed: 0))
    try await eventually("first workout push", "\(probe.summary); \(server.summary)") { probe.feed.workout != nil }
    #expect(probe.feed.status(at: Date()) == .standby)
    #expect(server.requests.isEmpty)

    server.push(workout(index: 1, elapsed: 30))
    try await eventually("row and Fake Device reads and answers", "\(probe.summary); \(server.summary)") {
        probe.feed.status(at: Date()) == .active(90) && probe.feed.confirmsFakeDevice(at: Date())
    }
    #expect(server.requests == QZFeed.reads.map { String(decoding: $0, as: UTF8.self) })

    // Losing QZ is reported once, and old data turns stale.
    server.dropClients()
    try await eventually("client noticing the closed server", "\(probe.summary); \(server.summary)") {
        probe.states.last == .failed
    }
    #expect(probe.states == [.connecting, .ready, .failed])
    #expect(probe.feed.status(at: Date().addingTimeInterval(QZFeed.maxAge)) == .stale)
    link.stop()
}

/// Tests don't use Bonjour. Any endpoint that isn't a ws:// URL takes the `.service` path: a plain TCP
/// connection resolves the address, then the WebSocket connects to it by URL.
@MainActor @Test func resolvedEndpointsConnectByURLAndSendOnlyTheReads() async throws {
    let server = try LoopbackQZ(rows: program)
    defer { server.stop() }
    try await eventually("server listening", server.summary) { server.port != nil }
    let port = try #require(server.port)
    let probe = Probe()
    let link = QZLink(endpoint: .hostPort(host: "127.0.0.1", port: port)) { event in
        switch event {
        case .state(let state): probe.states.append(state)
        case .message(let data): if probe.feed.receive(data, at: Date()) { probe.link?.requestReads() }
        }
    }
    probe.link = link
    link.start()
    try await eventually("resolve, then WebSocket handshake by URL", "\(probe.summary); \(server.summary)") {
        probe.states.contains(.ready) && server.ready >= 1
    }
    #expect(probe.states == [.connecting, .ready])
    server.push(workout(index: 1, elapsed: 30))
    try await eventually("reads and answers", "\(probe.summary); \(server.summary)") {
        probe.feed.status(at: Date()) == .active(90)
    }
    #expect(server.requests == QZFeed.reads.map { String(decoding: $0, as: UTF8.self) })
    link.stop()
}

@MainActor @Test func unreachableResolvedEndpointFailsOnce() async throws {
    let server = try LoopbackQZ(rows: program)
    try await eventually("server listening", server.summary) { server.port != nil }
    let port = try #require(server.port)
    server.stop()
    let probe = Probe()
    let link = QZLink(endpoint: .hostPort(host: "127.0.0.1", port: port)) { event in
        if case .state(let state) = event { probe.states.append(state) }
    }
    link.start()
    try await eventually("refused connection reported", probe.summary) { probe.states.last == .failed }
    try await Task.sleep(for: .milliseconds(300))
    #expect(probe.states == [.connecting, .failed])
    link.stop()
}

@MainActor @Test func stoppedLinkDeliversNothing() async throws {
    let server = try LoopbackQZ(rows: program)
    defer { server.stop() }
    try await eventually("server listening", server.summary) { server.port != nil }
    let endpoint = try server.endpoint()
    let probe = Probe()
    let link = QZLink(endpoint: endpoint) { event in
        switch event {
        case .state(let state): probe.states.append(state)
        case .message(let data): _ = probe.feed.receive(data, at: Date())
        }
    }
    link.start()
    try await eventually("WebSocket handshake to \(endpoint)", "\(probe.summary); \(server.summary)") {
        probe.states.contains(.ready) && server.ready == 1
    }
    link.stop()
    server.push(workout(index: 1, elapsed: 30))
    try await Task.sleep(for: .milliseconds(300))
    #expect(probe.feed.workout == nil)
    #expect(server.requests.isEmpty)
}
