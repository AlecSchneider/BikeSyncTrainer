import HealthKit
import SwiftUI
import WatchConnectivity

@main
struct BikeSyncWatchApp: App {
    @State private var pulse = Pulse()

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 8) {
                HStack {
                    Image(systemName: "heart.fill").foregroundStyle(.red)
                    Text("BikeSync").foregroundStyle(.pink)
                    Spacer()
                }
                .font(.headline)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(pulse.bpm?.formatted() ?? "–")
                        .font(.system(size: 54, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text("BPM").font(.headline)
                }
                .lineLimit(1).minimumScaleFactor(0.6)
                HStack(spacing: 4) {
                    ForEach(0..<5) { index in
                        Capsule().fill([Color.mint, .green, .yellow, .orange, .red][index])
                            .opacity(index < pulse.zone ? 1 : 0.22)
                    }
                }
                .frame(height: 7)
                .accessibilityLabel("Zone \(pulse.zone)")
                Text(pulse.status).font(.caption2).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).minimumScaleFactor(0.75)
                Button {
                    if pulse.running { pulse.stop() }
                    else { Task { await pulse.start() } }
                } label: {
                    Label(pulse.running ? "Stop" : "Start", systemImage: pulse.running ? "stop.fill" : "wave.3.right")
                        .font(.headline)
                }
                .buttonStyle(.borderedProminent).tint(pulse.running ? .red : .mint)
                .disabled(pulse.busy)
            }
            .padding(.horizontal, 4)
        }
    }
}

@Observable @MainActor
final class Pulse: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate, WCSessionDelegate {
    private let health = HKHealthStore()
    private let heart = HKQuantityType(.heartRate)
    private var workout: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    var running = false
    var busy = false
    var bpm: Int?
    var status: LocalizedStringResource = "Share with paired iPhone"

    var zone: Int {
        guard let bpm else { return 0 }
        return 1 + [110, 130, 150, 170].filter { bpm >= $0 }.count
    }

    func start() async {
        guard !busy, !running else { return }
        busy = true
        defer { busy = false }
        do {
            try await health.requestAuthorization(toShare: [HKObjectType.workoutType()], read: [heart])
            WCSession.default.delegate = self
            WCSession.default.activate()
            let configuration = HKWorkoutConfiguration()
            configuration.activityType = .cycling
            configuration.locationType = .indoor
            let session = try HKWorkoutSession(healthStore: health, configuration: configuration)
            let live = session.associatedWorkoutBuilder()
            live.dataSource = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: configuration)
            workout = session
            builder = live
            session.delegate = self
            live.delegate = self
            let start = Date()
            session.startActivity(with: start)
            try await live.beginCollection(at: start)
            guard session === workout else { return }
            status = "Waiting for pulse"
            running = true
        } catch {
            stop()
            status = "Check Health access"
        }
    }

    func stop() {
        workout?.end()
        builder?.discardWorkout()
        workout = nil
        builder = nil
        running = false
        bpm = nil
        send(0)
        status = "Share with paired iPhone"
    }

    private func send(_ value: Int) {
        guard WCSession.default.isReachable else {
            status = "Open BikeSync on iPhone"
            return
        }
        WCSession.default.sendMessage(["bpm": value, "time": Date().timeIntervalSince1970],
                                      replyHandler: nil, errorHandler: nil)
        status = "Sending to iPhone"
    }

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        Task { @MainActor in
            guard workoutBuilder === builder, types.contains(heart),
                  let value = workoutBuilder.statistics(for: heart)?.mostRecentQuantity() else { return }
            let pulse = Int(value.doubleValue(for: HKUnit.count().unitDivided(by: .minute())).rounded())
            guard (1...255).contains(pulse) else { return }
            bpm = pulse
            send(pulse)
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            guard workoutSession === workout else { return }
            stop()
            status = "Session interrupted"
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        if toState == .ended {
            Task { @MainActor in
                if workoutSession === workout { stop() }
            }
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {}
}
