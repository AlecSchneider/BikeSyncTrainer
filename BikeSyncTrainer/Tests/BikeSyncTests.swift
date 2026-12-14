import Foundation
import Testing
@testable import BikeSyncCore

@Test func remembersPositionAcrossUnequalAndClampedBands() {
    var control = Resistance()
    control.follow(Band(low: 40, high: 60))
    control.toggle()
    control.adjust(5)
    #expect(control.value == 55)
    control.follow(Band(low: 20, high: 40))
    #expect(control.value == 35)
    control.follow(Band(low: 20, high: 60))
    #expect(control.value == 50)
    control.adjust(20)
    control.follow(Band(low: 80, high: 100))
    #expect(control.value == 100)
    control.follow(Band(low: 20, high: 40))
    #expect(control.value == 45)
    control.adjust(-30)
    control.follow(Band(low: 0, high: 20))
    #expect(control.value == 0)
    control.follow(Band(low: 30, high: 50))
    #expect(control.value == 25)
    control.unlock()
    control.follow(Band(low: 40, high: 80))
    #expect(control.value == 25)
}

@Test func flatBandsAndGapsDoNotDestroyRelativePosition() {
    var control = Resistance()
    control.follow(Band(low: 40, high: 60))
    control.toggle()
    control.adjust(5)
    control.follow(nil)
    #expect(control.value == 55)
    control.follow(Band(low: 28, high: 28))
    #expect(control.value == 28)
    control.adjust(2)
    control.follow(Band(low: 30, high: 30))
    #expect(control.value == 32)
    control.follow(Band(low: 20, high: 40))
    #expect(control.value == 35)
}

@Test func gapAdjustmentsFollowTheLastUsefulRange() {
    var lock = Resistance()
    lock.follow(Band(low: 40, high: 60))
    lock.toggle()
    lock.adjust(5)
    lock.follow(nil)
    lock.adjust(1)
    lock.follow(Band(low: 20, high: 40))
    #expect(lock.value == 36)
}

@Test func commandEncodingRespectsDirectionAndSignedRanges() throws {
    var previous = 16384
    for level in 0...100 {
        let bytes = TrainerControl.kickr.command(for: level)
        let invertedLoad = Int(bytes[1]) + (Int(bytes[2]) << 8)
        #expect(invertedLoad < previous)
        previous = invertedLoad
    }
    let signed = try #require(TrainerControl.range([0xf6, 0xff, 90, 0, 5, 0]))
    #expect(signed.command(for: 0) == [4, 0xf6, 0xff])
    #expect(signed.command(for: 10) == [4, 0, 0])
    #expect(signed.command(for: 100) == [4, 90, 0])
}

@Test func zeroOrStaleMotionCannotDriveTheBrake() {
    var motion = Pedaling()
    let now = Date()
    #expect(!motion.active(at: now))
    motion.update(TrainerReading(watts: 115), at: now)
    #expect(motion.active(at: now))
    #expect(!motion.active(at: now.addingTimeInterval(5)))
    motion.update(TrainerReading(watts: 0, rpm: 72), at: now)
    #expect(!motion.active(at: now))
    motion.update(TrainerReading(watts: 100, rpm: 0), at: now)
    #expect(!motion.active(at: now))
    motion.update(TrainerReading(watts: 100, rpm: 72), at: now)
    #expect(motion.active(at: now))
    motion.update(TrainerReading(watts: 110), at: now.addingTimeInterval(5))
    #expect(!motion.active(at: now.addingTimeInterval(5)))
}

@Test func freshSampleAfterGapMustReleasePreviousLock() {
    var motion = Pedaling()
    let now = Date()
    let sample = TrainerReading(watts: 100, rpm: 72)
    motion.update(sample, at: now)
    let continuous = motion.update(sample, at: now.addingTimeInterval(1))
    #expect(continuous)
    let resume = now.addingTimeInterval(5.1)
    let afterGap = motion.update(sample, at: resume)
    #expect(!afterGap)
    #expect(motion.active(at: resume))
}

@Test func unlockingCancelsOnlyTheUnsentAdjustment() {
    var write = TrainerWrite(opcode: 0x40, sent: Date(), value: 30, queued: 80)
    var resistance = Resistance()
    resistance.follow(Band(low: 75, high: 85))
    resistance.toggle()
    #expect(resistance.value == 80)
    resistance.unlock()
    resistance.reconcile(inFlight: write.discardQueued())
    #expect(write.queued == nil)
    #expect(resistance.value == 30)
    resistance.adjust(-1)
    #expect(resistance.value == 29)
}

@Test func discardedManualAdjustmentAtCueBoundaryKeepsInFlightLevel() {
    var resistance = Resistance()
    resistance.follow(Band(low: 40, high: 60))
    resistance.adjust(41)
    var write = TrainerWrite(opcode: 0x40, sent: Date(), value: resistance.value)
    resistance.adjust(3)
    write.queued = resistance.value
    resistance.follow(Band(low: 20, high: 40))
    resistance.reconcile(inFlight: write.discardQueued())
    #expect(resistance.value == 41)
    #expect(write.queued == nil)
    // A repeated stale-sync cancellation with nothing queued leaves the level intact.
    resistance.reconcile(inFlight: write.discardQueued())
    resistance.adjust(-1)
    #expect(resistance.value == 40)
}

@Test func riderStoragePreservesIndependentIdentities() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = Profiles(file: directory.appending(path: "profiles.json"))
    let first = Rider(name: "Lee", age: 38, height: 172, weight: 67, sex: .other)
    let second = Rider(name: "Lee")
    #expect(first.id != second.id)
    #expect(first.valid && second.valid)
    #expect(!Rider(name: "   ").valid)
    #expect(!Rider(name: "Lee", age: -1).valid)
    try store.save([first, second])
    #expect(try store.read() == [first, second])
    try store.save([second])
    #expect(try store.read() == [second])
}

@Test func archivingOnlyMovesMalformedData() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = Profiles(file: directory.appending(path: "profiles.json"))
    #expect(try store.read().isEmpty)
    let rider = Rider(name: "Lee")
    try store.save([rider])
    try store.archiveUnreadable()
    #expect(try store.read() == [rider])
    let original = Data("invalid".utf8)
    try original.write(to: store.file)
    try store.archiveUnreadable()
    #expect(try store.read().isEmpty)
    let backup = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
    #expect(try Data(contentsOf: backup) == original)
}

@Test func oauthRejectsWrongOriginAndState() throws {
    let url = try #require(URL(string: "https://example.com/callback"))
    let flow = PelotonAuth(clientID: "test-client", callback: url)
    let response = url.appending(queryItems: [URLQueryItem(name: "code", value: "test/code"),
                                              URLQueryItem(name: "state", value: flow.id.uuidString)])
    #expect(flow.code(from: response) == "test/code")
    #expect(PelotonAuth(clientID: "other", callback: url).code(from: response) == nil)
    #expect(flow.code(from: URL(string: "https://example.com/callback-evil?state=\(flow.id)&code=x")!) == nil)
    #expect(flow.code(from: URL(string: "https://example.com.evil/callback?state=\(flow.id)&code=x")!) == nil)
    #expect(flow.url.absoluteString.contains("code_challenge_method=S256"))
    #expect(!flow.url.absoluteString.contains(flow.verifier))
    #expect(PelotonAuth.encode(["code": "a+b =c"]) == "code=a%2Bb%20%3Dc")
}

@Test func activeWorkoutToTrainer() throws {
    let list = Data(#"{"data":[{"id":"ab","status":"IN_PROGRESS","start_time":1720000000}]}"#.utf8)
    let current = try #require(JSONDecoder().decode(WorkoutList.self, from: list).current)
    let cues = Data(#"""
    {"instructor_cues":[
      {"offsets":{"start":80,"end":99},"resistance_range":{"lower":20,"upper":40}},
      {"offsets":{"start":60,"end":79},"cadence_range":{"lower":70,"upper":85},"resistance_range":{"lower":40,"upper":60}}
    ]}
    """#.utf8)
    let targets = try JSONDecoder().decode(PelotonTargets.self, from: cues)
    let start = try #require(current.start_time)
    let ride = Ride(id: current.id, title: "Test", start: Date(timeIntervalSince1970: start), duration: 100, cues: targets.cues)
    #expect(ride.cue(at: 59) == nil)
    #expect(ride.cue(at: 60)?.cadence == Band(low: 70, high: 85))
    var lock = Resistance()
    lock.follow(ride.cue(at: 79)?.resistance)
    lock.toggle()
    lock.adjust(5)
    lock.follow(ride.cue(at: 80)?.resistance)
    #expect(lock.value == 35)
    let trainer = try #require(TrainerControl.range([0, 0, 0xe8, 3, 10, 0]))
    #expect(trainer.command(for: lock.value) == [4, 0x5e, 1])
    #expect(TrainerControl.kickr.command(for: 55) == [64, 0xcc, 0x1c])
    #expect(TrainerControl.kickr.command(for: 100) == [64, 0, 0])
    #expect(TrainerControl.kickr.command(for: -1) == [64, 0xff, 0x3f])
    #expect(TrainerControl.kickr.request == [0x20, 0xee, 0xfc])
    #expect(TrainerControl.kickr.result([0x01, 0x20, 0x02], for: 0x20) == true)
    #expect(TrainerControl.kickr.result([0x00, 0x40, 0x01, 0], for: 0x40) == false)
    #expect(TrainerControl.kickr.result([0x01, 0x40], for: 0x20) == nil)
    #expect(trainer.result([0x80, 4, 1], for: 4) == true)
    #expect(trainer.result([0x80, 4, 3], for: 4) == false)
    #expect(trainer.result([0x80, 0, 1], for: 4) == nil)
}

@Test func noTargetsForBadDataOrFloorSegments() throws {
    let json = Data(#"""
    {"target_metrics_performance_data":{"target_metrics":[
      {"offsets":{"start":1,"end":15},"metrics":[{"name":"resistance","lower":50,"upper":110}]},
      {"offsets":{"start":16,"end":30},"segment_type":"floor","metrics":[{"name":"resistance","lower":30,"upper":40}]},
      {"offsets":{"start":31,"end":40},"metrics":[{"name":"resistance","lower":30,"upper":45}]}
    ]}}
    """#.utf8)
    let result = try JSONDecoder().decode(PelotonTargets.self, from: json)
    #expect(result.cues == [Cue(start: 31, end: 40, cadence: nil, resistance: Band(low: 30, high: 45))])
    for status in ["COMPLETE", "PAUSED", "CANCELED"] {
        let data = Data("{\"data\":[{\"status\":\"\(status)\",\"id\":\"x\",\"start_time\":1700000000}]}".utf8)
        #expect(try JSONDecoder().decode(WorkoutList.self, from: data).current == nil)
    }
}

@Test func bluetoothParsingAndDebounce() {
    #expect(RideShifter.receiver(name: "Zwift SF2", manufacturer: [0x4a, 0x09, 8]) == 8)
    #expect(RideShifter.receiver(name: "Zwift Ride", manufacturer: [0x4a, 0x09, 7]) == 7)
    #expect(RideShifter.receiver(name: "Zwift Ride", manufacturer: nil) == 0)
    #expect(RideShifter.receiver(name: "KICKR CORE", manufacturer: nil) == nil)
    #expect(RideShifter.receiver(name: "Zwift Hub", manufacturer: [0x4a, 0x09, 0x20]) == nil)
    let ftms: [UInt8] = [0x74, 0, 0, 0, 160, 0, 0, 0, 0, 11, 0, 150, 0]
    #expect(TrainerReading.ftms(ftms) == TrainerReading(watts: 150, rpm: 80))
    #expect(TrainerReading.ftms(Array(ftms.dropLast())) == nil)
    #expect(TrainerReading.heartRate([1, 150, 0]) == 150)
    #expect(TrainerReading.heartRate([1, 150]) == nil)
    #expect(TrainerReading.heartRate([0, 77]) == 77)
    var power = CyclingPower()
    _ = power.read([0x20, 0, 125, 0, 255, 255, 0, 255])
    #expect(power.read([0x20, 0, 165, 0, 0, 0, 0, 3]) == TrainerReading(watts: 165, rpm: 60))
    var shift = RideShifter()
    let up: [UInt8] = [0x23, 8, 0xff, 0xfd, 0xff, 0xff, 0x0f]
    #expect(shift.step(up) == 1)
    #expect(shift.step(up) == 0)
    #expect(shift.step([0x23, 8, 0xff, 0xff, 0xff, 0xff, 0x0f]) == 0)
    #expect(shift.step([0x23, 8, 0xff, 0xfb, 0xff, 0xff, 0x0f]) == -1)
    #expect(shift.step([0x23, 8, 0xff]) == 0)
}
