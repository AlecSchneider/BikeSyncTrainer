import SwiftUI

struct Dashboard: View {
    let session: Session
    let ride: Ride
    @State private var ending = false
    @State private var syncing = false
    @State private var selected: Sensor?

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 700
            let short = proxy.size.height < 500
            ScrollView {
                VStack(spacing: short ? 10 : 20) {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(ride.practice ? "SIMULATED" : ride.bridged ? "PELOTON VIA QZ" :
                                    session.liveClass ? "PELOTON" : "INDOOR CYCLING")
                                .font(.caption.bold()).tracking(1.7).foregroundStyle(Color.lime)
                            Text(ride.title).font(.title2.bold()).lineLimit(2)
                        }
                        Spacer()
                        if !ride.practice {
                            Menu {
                                ForEach(Sensor.allCases) { sensor in
                                    Button { selected = sensor } label: {
                                        Label { Text(sensor.title) } icon: { Image(systemName: sensor.symbol) }
                                    }
                                }
                            } label: {
                                Image(systemName: "antenna.radiowaves.left.and.right")
                                    .frame(width: 44, height: 44)
                            }.accessibilityLabel("Pair devices")
                        }
                        Button("End ride", role: .destructive) { ending = true }
                            .buttonStyle(.bordered).tint(.pink)
                            .confirmationDialog("End this ride?", isPresented: $ending, titleVisibility: .visible) {
                                Button("End session", role: .destructive) { session.finish() }
                            } message: { Text("Peloton playback is controlled separately.") }
                    }
                    RideClock(elapsed: session.elapsed, duration: ride.duration)
                    MetricStrip(session: session, ride: ride, wide: wide)
                    HeartCard(bpm: session.heart, best: session.heartStats.best, age: session.rider.age)
                    if let next = session.nextCue {
                        NextTarget(cue: next, seconds: next.start - session.elapsed)
                    }
                    if session.liveClass {
                        if let note = session.classNote { Text(note).foregroundStyle(.orange) }
                        if ride.bridged {
                            Text("QZ sets the class time. Adjust the Peloton offset in QZ if targets are early or late.")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Button("Sync class time", systemImage: "clock.arrow.2.circlepath") { syncing = true }
                                .sheet(isPresented: $syncing) {
                                    TimeCorrection(session: session, ride: ride)
                                        .presentationDetents([.medium, .large])
                                }
                        }
                    }
                    if !ride.practice, let status = session.bluetooth.status {
                        Text(status).foregroundStyle(.orange).font(.footnote)
                    }
                }
                .frame(maxWidth: 1050, minHeight: max(0, proxy.size.height - 185))
                .padding(wide ? 24 : 14).frame(maxWidth: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom) {
            ResistanceControls(session: session)
        }
        .sheet(item: $selected) { sensor in
            DevicePicker(session: session, sensor: sensor).presentationDetents([.medium, .large])
        }
    }
}

private struct NextTarget: View {
    let cue: Cue
    let seconds: Int

    var body: some View {
        HStack {
            Image(systemName: "forward.end.fill")
            Text("Next in \(seconds)s")
            Spacer()
            if let cadence = cue.cadence {
                Text("\(cadence.low)–\(cadence.high) rpm").foregroundStyle(Color.ice)
            }
            if let resistance = cue.resistance {
                Text("\(resistance.low)–\(resistance.high)%").foregroundStyle(Color.yellow)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .font(.subheadline.bold().monospacedDigit())
        .padding(.horizontal, 12)
    }
}

private struct RideClock: View {
    let elapsed: Int
    let duration: Int

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(Duration.seconds(elapsed), format: .time(pattern: .minuteSecond))
                    .accessibilityLabel("Elapsed time")
                Spacer()
                if duration > 0 {
                    Text(Duration.seconds(max(0, duration - elapsed)), format: .time(pattern: .minuteSecond))
                        .foregroundStyle(.secondary).accessibilityLabel("Remaining time")
                }
            }
            .font(.headline.monospacedDigit())
            if duration > 0 {
                ProgressView(value: Double(elapsed), total: Double(duration)).tint(Color.lime)
            }
        }
    }
}

private struct MetricStrip: View {
    let session: Session
    let ride: Ride
    let wide: Bool

    var body: some View {
        let cue = session.currentCue
        let cadence = MetricCard(title: "Cadence", unit: "rpm", value: session.cadence,
                                 stats: session.cadenceStats, band: cue?.cadence, accent: .ice)
        let output = MetricCard(title: "Output", unit: "W", value: session.watts,
                                stats: session.outputStats, band: nil, accent: .lime)
        let resistance = MetricCard(title: "Resistance", unit: "%", value: session.hasSetResistance ? session.resistance.value : nil,
                                    stats: session.resistanceStats, band: cue?.resistance, accent: .yellow)
        if wide {
            HStack(spacing: 12) { cadence; output; resistance }
        } else {
            VStack(spacing: 10) {
                HStack(spacing: 10) { cadence; resistance }
                HStack(spacing: 14) {
                    Label("Output", systemImage: "bolt.fill").foregroundStyle(Color.lime).font(.headline)
                    Spacer()
                    Text("\(session.watts?.formatted() ?? "–") W")
                        .font(.title.bold().monospacedDigit()).minimumScaleFactor(0.7)
                    Extremes(stats: session.outputStats)
                }
                .padding(14).background(Color.panel, in: RoundedRectangle(cornerRadius: 19))
            }
        }
    }
}

private struct MetricCard: View {
    let title: LocalizedStringResource
    let unit: String
    let value: Int?
    let stats: Stats
    let band: Band?
    let accent: Color

    var body: some View {
        VStack(spacing: 12) {
            Text(title).font(.headline).foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.7)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value?.formatted() ?? "–").font(.system(size: 66, weight: .medium, design: .rounded))
                Text(unit).font(.subheadline).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.5).monospacedDigit()
            if let band {
                HStack(spacing: 5) {
                    Text(band.low, format: .number)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(accent.opacity(0.5)).frame(height: 3)
                            if let value {
                                Circle().fill(accent).frame(width: 9, height: 9)
                                    .offset(x: max(0, proxy.size.width - 9) * min(1, max(0, band.relative(value))))
                            }
                        }.frame(height: proxy.size.height)
                    }
                    Text(band.high, format: .number)
                }
                .frame(height: 24).font(.subheadline.bold().monospacedDigit()).foregroundStyle(accent)
                .accessibilityElement(children: .ignore).accessibilityLabel("Target \(band.low) to \(band.high)")
            } else {
                Image(systemName: "waveform.path").foregroundStyle(accent.opacity(0.7)).frame(height: 24)
            }
            Divider()
            Extremes(stats: stats)
        }
        .padding(14).frame(maxWidth: .infinity).background(Color.panel, in: RoundedRectangle(cornerRadius: 20))
    }
}

private struct Extremes: View {
    let stats: Stats

    var body: some View {
        HStack(spacing: 12) {
            VStack {
                Text("AVG").foregroundStyle(.secondary)
                Text(stats.average?.formatted() ?? "–")
            }
            VStack {
                Text("BEST").foregroundStyle(.secondary)
                Text(stats.best?.formatted() ?? "–")
            }
        }.font(.caption.bold().monospacedDigit())
    }
}

private struct HeartCard: View {
    let bpm: Int?
    let best: Int?
    let age: Int?

    var body: some View {
        let maxRate = age.map { 220 - $0 } ?? 185
        let ratio = Double(bpm ?? 0) / Double(maxRate)
        let zone = bpm == nil ? 0 : 1 + [0.6, 0.7, 0.8, 0.9].filter { ratio >= $0 }.count
        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Est. zone").foregroundStyle(.secondary)
                    Text(zone > 0 ? zone.formatted() : "–")
                }
                Spacer()
                HStack(spacing: 7) {
                    Image(systemName: "heart.fill").foregroundStyle(.pink)
                    Text(bpm?.formatted() ?? "–").font(.largeTitle.bold().monospacedDigit())
                    Text("bpm").foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("Max").foregroundStyle(.secondary)
                    Text(best?.formatted() ?? "–")
                }
            }
            .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.65)
            HStack {
                ForEach(0..<5) { index in
                    Capsule().fill([Color.mint, .green, .yellow, .orange, .red][index])
                        .opacity(zone > index ? 1 : 0.18)
                }
            }.frame(height: 7).accessibilityHidden(true)
        }
        .padding(18).background(Color.panel, in: RoundedRectangle(cornerRadius: 19))
    }
}

private struct ResistanceControls: View {
    let session: Session
    @State private var settingInitial = false

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button { session.adjust(-1) } label: {
                    Image(systemName: "minus").frame(width: 60, height: 56).background(Color.panel, in: Circle())
                }
                .accessibilityLabel("Decrease resistance")
                .buttonRepeatBehavior(.enabled)
                .disabled(!session.canAdjust || !session.hasSetResistance || session.resistance.value == 0)
                Spacer(minLength: 0)
                if session.hasSetResistance {
                    VStack(spacing: 4) {
                        Text("Resistance").font(.caption.bold()).foregroundStyle(.secondary)
                        Text(session.resistance.value.formatted())
                            .font(.title.bold().monospacedDigit()).accessibilityIdentifier("resistanceValue")
                    }
                } else {
                    Button("Set level") { settingInitial = true }
                        .font(.headline).buttonStyle(.bordered)
                        .disabled(!session.bluetooth.canControl)
                        .sheet(isPresented: $settingInitial) {
                            InitialSetting(session: session).presentationDetents([.medium, .large])
                        }
                }
                Spacer(minLength: 0)
                Button { session.adjust(1) } label: {
                    Image(systemName: "plus").frame(width: 60, height: 56).background(Color.panel, in: Circle())
                }
                .accessibilityLabel("Increase resistance")
                .buttonRepeatBehavior(.enabled)
                .disabled(!session.canAdjust || !session.hasSetResistance || session.resistance.value >= 100)
                if session.ride?.id != "free" {
                    Button { session.toggleLock() } label: {
                        Image(systemName: session.resistance.locked ? "lock.fill" : "lock.open")
                            .frame(width: 60, height: 56)
                            .foregroundStyle(session.resistance.locked ? Color.ink : .lime)
                            .background(session.resistance.locked ? Color.lime : .panel, in: Circle())
                    }
                    .accessibilityLabel(session.resistance.locked ? "Unlock resistance" : "Lock resistance")
                    .disabled(!session.canLock && !session.resistance.locked)
                }
            }
            .font(.title2.bold())
            if !session.canAdjust {
                Text(session.bluetooth.canControl ? "Pedal to adjust resistance." : "Resistance control unavailable.")
                    .foregroundStyle(.orange)
            } else if !session.hasSetResistance {
                Text("Choose a starting resistance to enable adjustments.")
            } else if session.resistance.locked {
                Text("Locked • Adjust to set your place in each range.").foregroundStyle(Color.lime)
            } else if session.ride?.id != "free" {
                Text(session.canLock ? "Lock to follow class targets." : "Waiting for a resistance target.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote).multilineTextAlignment(.center)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: 570).frame(maxWidth: .infinity).background(.ultraThinMaterial)
    }
}

private struct InitialSetting: View {
    let session: Session
    @State private var level = 20
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Text("Your trainer’s current brake setting is unknown. Choose the starting level you want on the Peloton scale.")
                Stepper("Resistance \(level)%", value: $level, in: 0...100)
                Slider(value: $level.doubleValue, in: 0...100, step: 1)
                    .accessibilityLabel("Starting resistance")
                Button("Set resistance to \(level)%") {
                    session.setInitial(level)
                    dismiss()
                }.disabled(!session.canAdjust)
                if !session.canAdjust { Text("Pedal to apply the selected resistance.").foregroundStyle(.orange) }
            }
            .navigationTitle("Starting level")
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }
}

private struct TimeCorrection: View {
    let session: Session
    let ride: Ride
    @State private var seconds = 0

    var body: some View {
        NavigationStack {
            Form {
                Text("Match the elapsed time in Peloton. Syncing turns off resistance lock.")
                Stepper(value: $seconds, in: 0...(ride.duration - 1)) {
                    Text(Duration.seconds(seconds), format: .time(pattern: .minuteSecond))
                        .monospacedDigit()
                }
                Slider(value: $seconds.doubleValue, in: 0...Double(max(1, ride.duration - 1)), step: 1)
                Button("Sync") { session.sync(to: seconds); dismiss() }
            }
            .navigationTitle("Sync class time")
            .onAppear { seconds = session.elapsed }
        }
    }

    @Environment(\.dismiss) private var dismiss
}

private extension Int {
    var doubleValue: Double {
        get { Double(self) }
        set { self = Int(newValue) }
    }
}
