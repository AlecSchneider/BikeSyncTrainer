import Foundation
import Observation

@MainActor @Observable
final class Session {
    let rider: Rider
    let bluetooth = Bluetooth()
    let watch = WatchPulse()
    private let peloton: Peloton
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

    init(rider: Rider) {
        self.rider = rider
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
    }

    func start() {
        guard !started else { return }
        started = true
        do {
            signedIn = try peloton.restore()
            poll()
        } catch { warning = "Couldn’t open this rider’s Keychain." }
    }

    func stop() {
        foreground = false
        accountTask?.cancel()
        pollTask?.cancel()
        watch.stop()
        bluetooth.stop()
    }

    func setForeground(_ active: Bool) {
        foreground = active
        if !active {
            pollTask?.cancel()
            releaseLock()
            lastSync = .distantPast
        } else {
            tick()
            poll()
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
    }

    private func poll() {
        pollTask?.cancel()
        guard signedIn, foreground, ride == nil || liveClass else { return }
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
                    releaseLock()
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

    var liveClass: Bool { ride != nil && ride?.practice == false && ride?.id != "free" }
    var canAdjust: Bool {
        guard foreground, let ride else { return false }
        return ride.practice || (bluetooth.canControl && bluetooth.moving)
    }

    var canLock: Bool {
        canAdjust && hasSetResistance && resistance.band != nil &&
            (ride?.practice == true || (warning == nil && Date().timeIntervalSince(lastSync) < 15))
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
        guard let ride else { return }
        releaseLock()
        correction = seconds - Int(Date().timeIntervalSince(ride.start))
        tick()
    }

    func tick() {
        let now = Date()
        bluetooth.expire(now: now)
        watch.expire(now: now)
        guard foreground, let ride else { return }
        if !ride.practice && !hasSetResistance && bluetooth.knownResistance != nil { restoreResistance() }
        elapsed = max(0, Int(now.timeIntervalSince(ride.start)) + correction)
        if ride.duration > 0 && elapsed >= ride.duration {
            finish()
            return
        }
        if liveClass && now.timeIntervalSince(lastSync) >= 15 { releaseLock() }
        let cue = ride.cue(at: elapsed)
        if resistance.band != cue?.resistance {
            resistance.follow(cue?.resistance)
            if resistance.locked && canLock { applyResistance() }
            else { discardAdjustment() }
        }
        guard elapsed != lastTick else { return }
        lastTick = elapsed
        if ride.practice {
            cadence = 77 + Int(6 * sin(Double(elapsed) / 4))
            watts = resistance.value * 3 + (cadence ?? 77) - 70
            heart = 142 + Int(5 * sin(Double(elapsed) / 9))
        } else {
            cadence = bluetooth.rpm
            watts = bluetooth.watts
            heart = watch.listening ? watch.bpm : bluetooth.bpm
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
