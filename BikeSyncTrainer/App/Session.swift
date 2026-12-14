import Foundation
import Observation

@MainActor @Observable
final class Session {
    private(set) var rider: Rider
    let bluetooth = Bluetooth()
    let watch = WatchPulse()
    private let peloton: Peloton
    private let save: (Rider) throws -> Void
    private var accountTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private(set) var ignoredID: String?
    private var lastSync = Date.distantPast
    private var foreground = true
    private var started = false
    private(set) var signedIn = false
    private(set) var signingIn = false
    private(set) var warning: LocalizedStringResource?
    private(set) var ride: Ride?
    private(set) var elapsed = 0
    private(set) var resistance = Resistance()
    private(set) var cadence: Int?
    private(set) var watts: Int?
    private(set) var heart: Int?
    private(set) var cadenceStats = Stats()
    private(set) var outputStats = Stats()
    private(set) var heartStats = Stats()
    private(set) var resistanceStats = Stats()
    private(set) var hasSetResistance = false
    private var lastTick = -1
    private var correction = 0
    // QZ bridge. Connected only while the app is active and the rider has opted in.
    @ObservationIgnored private var qz: QZLink?
    @ObservationIgnored private var feed = QZFeed()
    @ObservationIgnored private var linkSince = Date.distantPast
    @ObservationIgnored private var bridgePosition = 0
    private(set) var linkState = QZLink.State.idle
    private(set) var bridgeStatus: QZFeed.Status?
    /// QZ confirmed its Fake Device (Bike), so the lock may follow the class. Shown in the UI.
    private(set) var fakeConfirmed = false

    init(rider: Rider, save: @escaping (Rider) throws -> Void) {
        self.rider = rider
        self.save = save
        peloton = Peloton(riderID: rider.id)
        bluetooth.onControlLost = { [weak self] in
            guard let self, ride?.practice != true else { return }
            releaseLock()
            restoreResistance()
        }
        bluetooth.onShift = { [weak self] step in
            guard let self, ride != nil, ride?.practice == false else { return }
            adjust(step)
        }
        bluetooth.allowsQueued = { [weak self] in
            guard let self else { return false }
            if mayApply { return true }
            // Too late for this level. The trainer keeps the one it just acknowledged. A lapsed source
            // ends the lock now, so a source that recovers before the next tick can't resume it.
            // With a current source only the target moved, and the next tick applies the new one.
            if ride?.practice != true {
                if !sourceCurrent { resistance.unlock() }
                resistance.reconcile(inFlight: bluetooth.acknowledged)
            }
            return false
        }
    }

    func start() {
        guard !started else { return }
        started = true
        connectBridge()
        do {
            signedIn = try peloton.restore()
            poll()
        } catch { warning = "Couldn’t open this rider’s Keychain." }
    }

    func stop() {
        foreground = false
        accountTask?.cancel()
        pollTask?.cancel()
        disconnectBridge()
        watch.stop()
        bluetooth.stop()
    }

    func setForeground(_ active: Bool) {
        foreground = active
        if !active {
            pollTask?.cancel()
            disconnectBridge()
            releaseLock()
            lastSync = .distantPast
        } else {
            tick()
            poll()
            connectBridge()
        }
    }

    func connect(_ auth: PelotonAuth, code: String?) {
        guard let code else {
            warning = "Peloton sign-in didn’t finish. Try again."
            return
        }
        signingIn = true
        warning = nil
        accountTask = Task {
            defer { signingIn = false }
            do {
                try await peloton.connect(auth, code: code)
                signedIn = true
                poll()
            } catch {
                if !Task.isCancelled { warning = "Couldn’t sign in. Check your connection and Peloton client ID." }
            }
        }
    }

    func disconnect() {
        accountTask?.cancel()
        pollTask?.cancel()
        do {
            try peloton.disconnect()
            signedIn = false
            ignoredID = nil
            warning = nil
        } catch { warning = "Couldn’t remove the saved login. Try again." }
    }

    func resumeClass() {
        ignoredID = nil
        poll()
        applyBridge()
    }

    private func poll() {
        pollTask?.cancel()
        guard signedIn, rider.bridge == nil, foreground, ride == nil || liveClass else { return }
        pollTask = Task {
            while !Task.isCancelled {
                do {
                    let active = try await peloton.currentRide()
                    try Task.checkCancellation()
                    lastSync = Date()
                    warning = nil
                    if let active, active.id != ignoredID {
                        ignoredID = nil
                        if ride?.id != active.id { begin(active) }
                        else { ride = active }
                    } else if liveClass {
                        finish()
                        return
                    }
                    if active == nil { ignoredID = nil }
                } catch {
                    if Task.isCancelled { return }
                    releaseAutomatic()
                    if case ConnectionError.signIn = error {
                        signedIn = false
                        warning = "Peloton access expired. Sign in again."
                        return
                    }
                    warning = "Lost contact with Peloton. Lock is off while we retry."
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    // MARK: QZ bridge

    /// Saves this rider's bridge choice. Only one class source runs at a time:
    /// turning the bridge on pauses direct Peloton polling, and either change ends a live class.
    func setBridge(_ endpoint: QZEndpoint?) {
        var updated = rider
        updated.bridge = endpoint
        do { try save(updated) } catch {
            warning = "Couldn’t save the QZ setting. Try again."
            return
        }
        rider = updated
        if liveClass { finish() }
        ignoredID = nil
        warning = nil
        connectBridge()
        poll()
    }

    func retryBridge() { connectBridge() }

    private func connectBridge() {
        disconnectBridge()
        guard foreground, let endpoint = rider.bridge?.endpoint else { return }
        linkSince = Date()
        let link = QZLink(endpoint: endpoint) { [weak self] event in self?.receive(event) }
        qz = link
        link.start()
    }

    private func disconnectBridge() {
        qz?.stop()
        qz = nil
        feed = QZFeed()
        linkState = .idle
        applyBridge()
    }

    private func receive(_ event: QZLink.Event) {
        switch event {
        case .state(let state):
            linkState = state
            if state == .failed {
                qz?.stop()
                qz = nil
                feed = QZFeed()
                linkSince = Date()
            }
        case .message(let data):
            let now = Date()
            // After a gap the rider re-checks the target before locking again.
            if liveClass && !QZFeed.fresh(feed.received, at: now) { releaseAutomatic() }
            if feed.receive(data, at: now) { qz?.requestReads() }
        }
        applyBridge()
    }

    private func maintainBridge(now: Date) {
        guard foreground, rider.bridge != nil else { return }
        let quiet = now.timeIntervalSince(max(linkSince, feed.received))
        switch linkState {
        case .idle, .failed:
            if quiet >= 5 { connectBridge() }
        case .connecting:
            if quiet >= 10 { receive(.state(.failed)) }
        case .ready:
            // Data stopped after it had started, for example when the iPad changed networks.
            if feed.workout != nil && quiet >= 10 { connectBridge() }
        }
        applyBridge(now: now)
    }

    private func applyBridge(now: Date = Date()) {
        guard rider.bridge != nil, foreground else {
            bridgeStatus = nil
            fakeConfirmed = false
            return
        }
        let status = feed.status(at: now)
        bridgeStatus = status
        fakeConfirmed = feed.confirmsFakeDevice(at: now)
        guard ride == nil || liveClass else { return }
        switch status {
        case .active(let position):
            guard let next = feed.ride(title: String(localized: "QZ class")), next.id != ignoredID else { return }
            bridgePosition = position
            lastSync = feed.received
            if ride?.id != next.id || ride?.cues != next.cues { begin(next) }
        case .waiting, .stale, .paused, .loading, .holding:
            if liveClass { releaseAutomatic() }
        case .noBike, .hardware, .awaitingStart, .standby, .noTargets:
            if liveClass { finish() } else { ignoredID = nil }
        }
    }

    private var bridgeCurrent: Bool {
        guard linkState == .ready, case .active? = bridgeStatus else { return false }
        return QZFeed.fresh(lastSync, at: Date())
    }

    var bridgeNote: LocalizedStringResource {
        switch linkState {
        case .idle: return "Paused while BikeSyncTrainer isn’t active."
        case .connecting: return "Connecting to QZ…"
        case .failed:
            return "Can’t reach QZ. Open QZ on the same trusted Wi-Fi, check the address and allow Local Network access in Settings. Retrying…"
        case .ready: break
        }
        switch bridgeStatus {
        case nil, .waiting?: return "Connected. Waiting for data. In QZ, turn on Fake Device (Bike)."
        case .stale?: return "QZ stopped sending updates. Lock is off while we reconnect."
        case .noBike?: return "QZ isn’t using a bike. Turn on Fake Device (Bike) in QZ."
        case .hardware(let name)?:
            return "QZ is connected to \(name). Use Fake Device (Bike) in QZ so only BikeSyncTrainer controls your trainer."
        case .paused?: return "QZ is paused. Lock is off."
        case .awaitingStart?: return "Confirm the class start in QZ."
        case .standby?: return "Waiting for a class to start in QZ."
        case .loading?: return "Reading the class from QZ…"
        case .noTargets?: return "This QZ class has no cycling targets. Lock is unavailable."
        case .holding?: return "This part of the QZ class has no set length. Lock is off until QZ moves on."
        case .active?:
            return fakeConfirmed ? "Following the class in QZ."
                : "Following the class in QZ. To use the lock, turn on Fake Device (Bike) in QZ."
        }
    }

    /// The class-source problem to show on the dashboard, if any.
    var classNote: LocalizedStringResource? {
        ride?.bridged == true ? (bridgeCurrent && fakeConfirmed ? nil : bridgeNote) : warning
    }

    // MARK: Ride

    var liveClass: Bool { ride != nil && ride?.practice == false && ride?.id != "free" }
    var canAdjust: Bool {
        guard foreground, let ride else { return false }
        return ride.practice || (bluetooth.canControl && bluetooth.moving)
    }

    var canLock: Bool {
        guard canAdjust, hasSetResistance, resistance.band != nil else { return false }
        return sourceCurrent
    }

    /// The class source is current enough to set resistance automatically. A QZ class also needs
    /// QZ's confirmation that it uses the Fake Device, so QZ isn't controlling a trainer as well.
    private var sourceCurrent: Bool {
        guard let ride else { return false }
        if !liveClass { return true }
        if ride.bridged { return bridgeCurrent && feed.confirmsFakeDevice(at: Date()) }
        return warning == nil && Date().timeIntervalSince(lastSync) < 15
    }

    /// Whether a level waiting for the trainer may still be sent: a manual level during a ride, or a
    /// locked level whose source is current and whose target is still the one at this moment.
    /// The target can change between ticks, when a QZ push arrives or a direct class reaches a new cue.
    private var mayApply: Bool {
        guard foreground, let ride, !ride.practice else { return false }
        guard resistance.locked else { return true }
        return sourceCurrent && resistance.band == ride.cue(at: position(of: ride, at: Date()))?.resistance
    }

    /// The class second. QZ classes use QZ's last reported position.
    private func position(of ride: Ride, at now: Date) -> Int {
        ride.bridged ? bridgePosition : max(0, Int(now.timeIntervalSince(ride.start)) + correction)
    }

    /// The target now. A QZ class has none unless QZ reports a current position, so a held, loading,
    /// paused or stale class never shows the previous row's target.
    var currentCue: Cue? {
        guard let ride, !ride.bridged || bridgeCurrent else { return nil }
        return ride.cue(at: elapsed)
    }

    var nextCue: Cue? {
        guard let ride, !ride.bridged || bridgeCurrent else { return nil }
        return ride.cues.first { $0.start > elapsed }
    }

    func practice() {
        pollTask?.cancel()
        begin(.practiceRide(at: Date()))
    }

    func freeRide() {
        pollTask?.cancel()
        begin(Ride(id: "free", title: String(localized: "Free ride"), start: Date(), duration: 0, cues: []))
    }

    private func begin(_ next: Ride) {
        bluetooth.stopScanning()
        bluetooth.cancelQueued()
        ride = next
        resistance = Resistance()
        hasSetResistance = false
        correction = 0
        lastTick = -1
        cadenceStats = Stats()
        outputStats = Stats()
        resistanceStats = Stats()
        heartStats = Stats()
        if next.practice {
            resistance.adjust(50)
            hasSetResistance = true
        } else {
            restoreResistance()
        }
        tick()
    }

    func finish() {
        guard let ride else { return }
        if liveClass { ignoredID = ride.id }
        releaseLock()
        self.ride = nil
        poll()
    }

    func sync(to seconds: Int) {
        guard let ride, !ride.bridged else { return }
        releaseLock()
        correction = seconds - Int(Date().timeIntervalSince(ride.start))
        tick()
    }

    func tick() {
        let now = Date()
        bluetooth.expire(now: now)
        watch.expire(now: now)
        maintainBridge(now: now)
        guard foreground, let ride else { return }
        if !ride.practice && !hasSetResistance && bluetooth.knownResistance != nil { restoreResistance() }
        elapsed = position(of: ride, at: now)
        if ride.duration > 0 && elapsed >= ride.duration {
            finish()
            return
        }
        if !sourceCurrent { releaseAutomatic() }
        let target = currentCue?.resistance
        if resistance.band != target {
            resistance.follow(target)
            if resistance.locked && canLock { applyResistance() }
            else if resistance.locked { discardAdjustment() }
        }
        // Live readings refresh even while the class clock is held, so expired sensors show as missing.
        if !ride.practice {
            cadence = bluetooth.rpm
            watts = bluetooth.watts
            heart = watch.listening ? watch.bpm : bluetooth.bpm
        }
        // Stats take one sample per second. QZ's class clock can hold still while the rider pedals,
        // so bridged rides count wall-clock seconds instead.
        let second = ride.bridged ? Int(now.timeIntervalSinceReferenceDate) : elapsed
        guard second != lastTick else { return }
        lastTick = second
        if ride.practice {
            cadence = 77 + Int(6 * sin(Double(elapsed) / 4))
            watts = resistance.value * 3 + (cadence ?? 77) - 70
            heart = 142 + Int(5 * sin(Double(elapsed) / 9))
        }
        cadenceStats.add(cadence)
        outputStats.add(watts)
        heartStats.add(heart)
        if hasSetResistance { resistanceStats.add(resistance.value) }
    }

    private func releaseLock() {
        if ride?.practice != true { resistance.unlock() }
        discardAdjustment()
    }

    /// Ends automatic control once. Levels the rider sets by hand afterwards are kept.
    private func releaseAutomatic() {
        if resistance.locked { releaseLock() }
    }

    private func discardAdjustment() {
        // The last command already sent can still complete. Only the unsent intent is cancelled.
        let inFlight = bluetooth.cancelQueued()
        if ride?.practice == false { resistance.reconcile(inFlight: inFlight) }
    }

    func toggleLock() {
        guard resistance.locked || canLock else { return }
        resistance.toggle()
        if resistance.locked { applyResistance() }
        else { discardAdjustment() }
    }

    func adjust(_ step: Int) {
        guard canAdjust, hasSetResistance else { return }
        resistance.adjust(step)
        applyResistance()
    }

    func setInitial(_ value: Int) {
        guard canAdjust, !hasSetResistance else { return }
        resistance.adjust(value - resistance.value)
        applyResistance()
    }

    private func restoreResistance() {
        let known = bluetooth.knownResistance
        hasSetResistance = known != nil
        resistance.adjust((known ?? 0) - resistance.value)
    }

    private func applyResistance() {
        hasSetResistance = true
        if ride?.practice == false { bluetooth.setResistance(resistance.value) }
    }
}
