import Foundation

private extension Array where Element == UInt8 {
    func word(_ i: Int) -> UInt16? {
        guard i + 1 < count else { return nil }
        return UInt16(self[i]) | UInt16(self[i + 1]) << 8
    }
}

struct TrainerReading: Equatable {
    var watts: Int?
    var rpm: Int?

    static func ftms(_ bytes: [UInt8]) -> Self? {
        guard let flags = bytes.word(0) else { return nil }
        var index = flags & 1 == 0 ? 4 : 2
        var reading = Self()
        for bit in 1...6 where flags & (1 << bit) != 0 {
            guard let field = bytes.word(index) else { return nil }
            if bit == 2 { reading.rpm = Int(field / 2) }
            if bit == 6 { reading.watts = max(0, Int(Int16(bitPattern: field))) }
            index += bit == 4 ? 3 : 2
        }
        return index <= bytes.count ? reading : nil
    }

    static func heartRate(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 2 else { return nil }
        let bpm = bytes[0] & 1 == 0 ? Int(bytes[1]) : Int(bytes.word(1) ?? 0)
        return (1...255).contains(bpm) ? bpm : nil
    }
}

struct CyclingPower {
    private var crank: (count: UInt16, time: UInt16)?
    mutating func read(_ bytes: [UInt8]) -> TrainerReading? {
        guard let flags = bytes.word(0), let power = bytes.word(2) else { return nil }
        var reading = TrainerReading(watts: max(0, Int(Int16(bitPattern: power))))
        guard flags & 0x20 != 0 else { return reading }
        var index = 4
        if flags & 1 != 0 { index += 1 }
        if flags & 4 != 0 { index += 2 }
        if flags & 16 != 0 { index += 6 }
        guard let count = bytes.word(index), let time = bytes.word(index + 2) else { return nil }
        defer { crank = (count, time) }
        guard let crank else { return reading }
        let ticks = Int(time &- crank.time)
        if ticks > 0 {
            let rpm = Int(count &- crank.count) * 60 * 1024 / ticks
            if rpm <= 250 { reading.rpm = rpm }
        }
        return reading
    }
}

struct Pedaling {
    private var lastPower: Date?
    private var lastCadence: Date?
    private var positiveCadence = true

    // A resumed stream may already look active again. Report any interruption before
    // replacing old timestamps, even if the periodic expiry check has not fired yet.
    @discardableResult
    mutating func update(_ reading: TrainerReading, at now: Date) -> Bool {
        let fresh = active(at: now)
        if let watts = reading.watts { lastPower = watts > 0 ? now : nil }
        if let rpm = reading.rpm {
            lastCadence = now
            positiveCadence = rpm > 0
        }
        return fresh && active(at: now)
    }

    func active(at now: Date) -> Bool {
        guard let lastPower, (0...4).contains(now.timeIntervalSince(lastPower)) else { return false }
        guard let lastCadence else { return true }
        return positiveCadence && (0...4).contains(now.timeIntervalSince(lastCadence))
    }
}

struct TrainerWrite {
    let opcode: UInt8
    let sent: Date
    let value: Int?
    var queued: Int?

    mutating func discardQueued() -> Int? {
        guard queued != nil else { return nil }
        queued = nil
        return value
    }
}

enum TrainerControl: Equatable {
    case kickr
    case ftms(minimum: Int, maximum: Int, step: Int)

    static func range(_ bytes: [UInt8]) -> Self? {
        guard let start = bytes.word(0), let end = bytes.word(2), let step = bytes.word(4) else { return nil }
        let low = Int(Int16(bitPattern: start))
        let high = Int(Int16(bitPattern: end))
        guard low < high, step > 0, Int(step) <= high - low else { return nil }
        return .ftms(minimum: low, maximum: high, step: Int(step))
    }

    var request: [UInt8] {
        self == .kickr ? [0x20, 0xee, 0xfc] : [0x00]
    }

    func command(for resistance: Int) -> [UInt8] {
        let percent = min(100, max(0, resistance))
        let raw: Int
        let opcode: UInt8
        switch self {
        case .kickr:
            // Bound QZ's quadratic by the adjoining lines so "+" cannot lighten the brake.
            let p = Double(percent)
            let curve = 0.04 * p * p - 1.32 * p + 11.8
            let load = percent < 26 ? p / 5 : min(p, max(p / 5, curve))
            raw = Int((1 - load / 100) * 16383)
            opcode = 0x40
        case let .ftms(minimum, maximum, step):
            let slots = (maximum - minimum) / step
            raw = minimum + ((slots * percent + 50) / 100) * step
            opcode = 0x04
        }
        let word = UInt16(bitPattern: Int16(raw))
        return [opcode, UInt8(word & 255), UInt8(word >> 8)]
    }

    func result(_ bytes: [UInt8], for opcode: UInt8) -> Bool? {
        guard bytes.count >= 2, bytes[1] == opcode else { return nil }
        if self == .kickr { return bytes[0] == 1 }
        guard bytes.count >= 3, bytes[0] == 0x80 else { return nil }
        return bytes[2] == 1
    }
}

struct RideShifter {
    // Both Ride models advertise the Zwift company ID, little-endian, followed by device type.
    // Some firmware advertises only the local name. Trainers also advertise FC82.
    static func receiver(name: String?, manufacturer: [UInt8]?) -> UInt8? {
        let label = name?.uppercased() ?? ""
        if let manufacturer {
            guard manufacturer.count >= 3, manufacturer.word(0) == 0x094a,
                  [7, 8].contains(manufacturer[2]) else { return nil }
            return manufacturer[2]
        }
        return label.hasPrefix("ZWIFT RIDE") || label.hasPrefix("ZWIFT SF2") ? 0 : nil
    }

    private var previous: UInt32 = 0
    // Zwift Ride message 0x23 has an active-low protobuf buttons field.
    mutating func step(_ bytes: [UInt8]) -> Int {
        guard bytes.starts(with: [0x23, 0x08]) else { return 0 }
        var buttons: UInt32 = 0
        for (index, byte) in bytes.dropFirst(2).prefix(5).enumerated() {
            if index == 4 && byte > 15 { return 0 }
            buttons |= UInt32(byte & 0x7f) << (7 * index)
            if byte & 0x80 == 0 {
                let pressed = ~buttons & 0x3300
                let new = pressed & ~previous
                previous = pressed
                if new & 0x1100 != 0 { return 1 }
                if new & 0x2200 != 0 { return -1 }
                return 0
            }
        }
        return 0
    }
}
