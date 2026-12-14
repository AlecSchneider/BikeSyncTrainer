import Foundation

struct Rider: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var age: Int?
    var height: Double?
    var weight: Double?
    var sex: Sex = .unspecified
    /// This rider's opt-in QZ bridge. Nil keeps the bridge off.
    var bridge: QZEndpoint?

    enum Sex: String, Codable, CaseIterable {
        case unspecified, female, male, other
    }

    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            age.map { (1...120).contains($0) } ?? true &&
            height.map { (30...300).contains($0) } ?? true &&
            weight.map { (1...600).contains($0) } ?? true
    }
}

struct Band: Equatable, Sendable {
    let low: Int
    let high: Int

    var width: Int { high - low }

    func relative(_ value: Int) -> Double {
        width > 0 ? Double(value - low) / Double(width) : 0.5
    }
}

struct Resistance: Equatable {
    private(set) var value = 0
    private(set) var locked = false
    private(set) var band: Band?
    private var lastBand: Band?
    private var fraction = 0.5
    private var offset = 0

    mutating func follow(_ band: Band?) {
        self.band = band
        if let band { lastBand = band }
        guard locked, let band else { return }
        let adjustment = band.width == 0 ? offset : Int((fraction * Double(band.width)).rounded())
        value = min(100, max(0, band.low + adjustment))
    }

    mutating func toggle() {
        locked.toggle()
        if locked { follow(band) }
    }

    mutating func adjust(_ step: Int) {
        value = min(100, max(0, value + step))
        guard locked, let band = band ?? lastBand else { return }
        if band.width == 0 {
            offset = value - band.low
        } else {
            fraction = band.relative(value)
            offset = 0
        }
    }

    mutating func unlock() { locked = false }

    mutating func reconcile(inFlight: Int?) {
        if let inFlight { value = inFlight }
    }
}

struct Cue: Equatable, Sendable {
    let start: Int
    let end: Int
    let cadence: Band?
    let resistance: Band?
}

struct Ride: Equatable, Sendable {
    let id: String
    let title: String
    let start: Date
    let duration: Int
    let cues: [Cue]
    var practice = false
    /// Progress comes from QZ instead of the start time.
    var bridged = false

    func cue(at seconds: Int) -> Cue? {
        cues.last { $0.start <= seconds && seconds <= $0.end }
    }

    static func practiceRide(at start: Date) -> Ride {
        Ride(id: "practice", title: String(localized: "Practice ride"), start: start, duration: 180,
             cues: (0..<12).map { index in
                 Cue(start: index * 15, end: index * 15 + 14,
                     cadence: index.isMultiple(of: 2) ? Band(low: 70, high: 85) : Band(low: 80, high: 95),
                     resistance: index.isMultiple(of: 2) ? Band(low: 40, high: 60) : Band(low: 20, high: 40))
             }, practice: true)
    }
}

struct Stats {
    private(set) var best: Int?
    private var sum = 0
    private var count = 0
    var average: Int? { count > 0 ? Int((Double(sum) / Double(count)).rounded()) : nil }

    mutating func add(_ value: Int?) {
        guard let value else { return }
        sum += value
        count += 1
        best = max(best ?? value, value)
    }
}
