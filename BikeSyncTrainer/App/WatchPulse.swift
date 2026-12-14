import Foundation
import Observation
import WatchConnectivity

@Observable @MainActor
final class WatchPulse: NSObject, WCSessionDelegate {
    private(set) var listening = false
    private(set) var bpm: Int?
    private var last = Date.distantPast
    static var supported: Bool { WCSession.isSupported() }

    func start() {
        guard Self.supported else { return }
        listening = true
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func stop() {
        if listening { WCSession.default.delegate = nil }
        listening = false
        bpm = nil
    }

    func expire(now: Date) {
        if now.timeIntervalSince(last) > 15 { bpm = nil }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let value = message["bpm"] as? Int, let timestamp = message["time"] as? Double else { return }
        Task { @MainActor in
            let sample = Date(timeIntervalSince1970: timestamp)
            guard listening, abs(sample.timeIntervalSinceNow) < 15, sample > last else { return }
            last = sample
            bpm = (1...255).contains(value) ? value : nil
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
