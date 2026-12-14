import Network
import SwiftUI

struct Setup: View {
    let session: Session
    let switchRider: () -> Void
    @State private var selected: Sensor?
    @State private var login = false
    @State private var bridgeSetup = false

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 740
            ScrollView {
                VStack(alignment: .leading, spacing: wide ? 28 : 18) {
                    HStack {
                        Brand()
                        Spacer()
                        Button(action: switchRider) {
                            Image(systemName: "person.2.fill").frame(width: 46, height: 46)
                                .background(Color.panel, in: Circle())
                        }
                        .accessibilityLabel("Switch rider")
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Ride setup").font(.largeTitle.bold())
                        Text("Riding as \(session.rider.name)").foregroundStyle(.secondary)
                    }
                    AccountCard(session: session) { login = true }
                    BridgeCard(session: session) { bridgeSetup = true }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Devices").font(.title2.bold())
                        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                                          : AnyLayout(VStackLayout(spacing: 10))
                        layout {
                            ForEach(Sensor.allCases) { sensor in
                                DeviceCard(sensor: sensor, session: session, wide: wide) { selected = sensor }
                            }
                        }
                        if let status = session.bluetooth.status { Text(status).foregroundStyle(.orange).font(.footnote) }
                    }
                    VStack(spacing: 10) {
                        if session.bluetooth.connected[.bike] != nil {
                            Button { session.freeRide() } label: { Label("Free ride", systemImage: "play.fill") }
                                .buttonStyle(ActionStyle())
                        }
                        Button { session.practice() } label: { Label("Practice ride", systemImage: "play.circle.fill") }
                            .buttonStyle(ActionStyle(primary: false))
                        Text("Practice uses simulated data and leaves your trainer unchanged.")
                            .foregroundStyle(.secondary).font(.footnote).multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: 980, minHeight: max(0, proxy.size.height - 48))
                .padding(wide ? 24 : 18).frame(maxWidth: .infinity)
            }
        }
        .sheet(item: $selected) { sensor in
            DevicePicker(session: session, sensor: sensor).presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $login) { SignIn(session: session) }
        .sheet(isPresented: $bridgeSetup) { BridgeSetup(session: session) }
    }
}

private struct AccountCard: View {
    let session: Session
    let login: () -> Void
    @State private var disconnect = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.path.ecg").font(.title2.bold()).foregroundStyle(.pink)
                    .frame(width: 46, height: 46).background(.pink.opacity(0.16), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Peloton").font(.title3.bold())
                    Text(session.signedIn ? "Connected" : "Class sync")
                        .font(.subheadline).foregroundStyle(session.signedIn ? Color.lime : Color.secondary)
                }
                Spacer()
                if session.signedIn {
                    Button("Disconnect", role: .destructive) { disconnect = true }
                        .confirmationDialog("Remove this rider’s Peloton login?", isPresented: $disconnect, titleVisibility: .visible) {
                            Button("Disconnect", role: .destructive) { session.disconnect() }
                        }
                } else if session.signingIn {
                    ProgressView()
                } else {
                    Button("Connect", action: login).buttonStyle(.borderedProminent).foregroundStyle(Color.ink)
                }
            }
            if session.signedIn {
                Divider()
                if session.rider.bridge != nil {
                    Label("Direct sync is paused while the QZ bridge is on.", systemImage: "pause.circle")
                        .font(.headline)
                } else if session.ignoredID != nil {
                    Button("Resume class", systemImage: "play.fill") { session.resumeClass() }
                } else {
                    Label("Waiting for you to start a Peloton workout", systemImage: "dot.radiowaves.left.and.right")
                        .font(.headline)
                }
                Text("Keep BikeSyncTrainer visible beside Peloton. Switching away pauses automatic resistance.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let warning = session.warning { Text(warning).font(.subheadline).foregroundStyle(.orange) }
        }
        .padding(18).background(Color.panel, in: RoundedRectangle(cornerRadius: 22))
    }
}

private struct BridgeCard: View {
    let session: Session
    let setup: () -> Void

    var body: some View {
        let endpoint = session.rider.bridge
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                Image(systemName: "wifi").font(.title2.bold()).foregroundStyle(Color.ice)
                    .frame(width: 46, height: 46).background(Color.ice.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("QZ bridge").font(.title3.bold())
                    Group {
                        if let endpoint { Text(verbatim: endpoint.label) } else { Text("Optional • Classes from your QZ app") }
                    }
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button(endpoint == nil ? "Set up" : "Change", action: setup).buttonStyle(.bordered)
            }
            if endpoint != nil {
                Divider()
                if session.ignoredID != nil {
                    Button("Resume class", systemImage: "play.fill") { session.resumeClass() }
                } else {
                    Label { Text(session.bridgeNote) } icon: { Image(systemName: "dot.radiowaves.left.and.right") }
                        .font(.headline)
                }
                if session.linkState == .failed {
                    Button("Retry now", systemImage: "arrow.clockwise") { session.retryBridge() }
                }
                Text("QZ keeps your Peloton login. BikeSyncTrainer only reads class progress and alone controls your trainer. Switching away disconnects.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(18).background(Color.panel, in: RoundedRectangle(cornerRadius: 22))
    }
}

private struct BridgeSetup: View {
    @Environment(\.dismiss) private var dismiss
    @State private var browser = QZBrowser()
    @State private var host = ""
    @State private var port = ""
    let session: Session

    private var manual: QZEndpoint? {
        let endpoint = QZEndpoint.address(host: host.trimmingCharacters(in: .whitespaces), port: Int(port) ?? 0)
        return endpoint.endpoint == nil ? nil : endpoint
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Read Peloton class targets from QZ on your own phone, tablet or computer. QZ keeps the Peloton login. BikeSyncTrainer only reads class progress, never sends QZ commands and alone controls your trainer.")
                    Text("In QZ, turn on Fake Device (Bike) and Continuous Moving. Don’t connect QZ to this trainer.")
                }
                Section {
                    ForEach(browser.names, id: \.self) { name in
                        Button { choose(.service(name: name)) } label: {
                            Label(name, systemImage: session.rider.bridge == QZEndpoint.service(name: name) ? "checkmark.circle.fill" : "wifi")
                        }
                    }
                    if browser.names.isEmpty {
                        Text(browser.failed ? "Discovery is unavailable. Allow Local Network access in Settings or enter the address below."
                                            : "Looking for QZ on this network…")
                            .foregroundStyle(.secondary)
                    }
                } header: { Text("Nearby") } footer: { Text("QZ appears while it’s open on the same network.") }
                Section {
                    TextField("IP address, such as 192.168.1.20", text: $host)
                        .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Port, such as 6666", text: $port).keyboardType(.numberPad)
                    Button("Use this address") { if let manual { choose(manual) } }.disabled(manual == nil)
                } header: { Text("Address") } footer: {
                    Text("Use a private address on your home network. QZ picks a new port at each launch unless you enable its user_QZWS web server under Template Settings.")
                }
                if session.rider.bridge != nil {
                    Section {
                        Button("Turn off QZ bridge", role: .destructive) {
                            session.setBridge(nil)
                            dismiss()
                        }
                    }
                }
                Section {
                    Text("Use only on a trusted network. QZ’s local connection has no password or encryption, and other devices on the network can read class progress.")
                        .font(.footnote)
                }
            }
            .navigationTitle("QZ bridge")
            .toolbar { Button("Cancel") { dismiss() } }
        }
        .onAppear {
            browser.start()
            if case let .address(savedHost, savedPort) = session.rider.bridge {
                host = savedHost
                port = String(savedPort)
            }
        }
        .onDisappear { browser.stop() }
    }

    private func choose(_ endpoint: QZEndpoint) {
        session.setBridge(endpoint)
        dismiss()
    }
}

/// Lists QZ WebSocket servers advertised with Bonjour while the setup sheet is open.
@MainActor @Observable
private final class QZBrowser {
    private(set) var names: [String] = []
    private(set) var failed = false
    @ObservationIgnored private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: QZEndpoint.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            var found = Set<String>()
            for result in results {
                if case let .service(name, _, _, _) = result.endpoint { found.insert(name) }
            }
            let names = found.sorted()
            MainActor.assumeIsolated { self?.names = names }
        }
        browser.stateUpdateHandler = { [weak self] state in
            let failed = switch state {
            case .failed, .waiting: true
            default: false
            }
            MainActor.assumeIsolated { self?.failed = failed }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}

private struct DeviceCard: View {
    let sensor: Sensor
    let session: Session
    let wide: Bool
    let tap: () -> Void

    var body: some View {
        let bluetooth = session.bluetooth
        let watch = sensor == .heart && session.watch.listening
        let connected = bluetooth.connected[sensor]
        let active = connected != nil || (watch && session.watch.bpm != nil)
        let layout = wide ? AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
                          : AnyLayout(HStackLayout(spacing: 13))
        Button(action: tap) {
            layout {
                Image(systemName: sensor.symbol)
                    .font(.title2.bold()).frame(width: 46, height: 46)
                    .foregroundStyle(active ? Color.ink : Color.ice)
                    .background(active ? Color.lime : Color.ice.opacity(0.12), in: RoundedRectangle(cornerRadius: 15))
                VStack(alignment: .leading, spacing: 4) {
                    Text(sensor.title).font(.headline).foregroundStyle(Color.white)
                    if watch {
                        Text(session.watch.bpm == nil ? "Waiting for Watch" : "Apple Watch")
                    } else if let connected {
                        Text(connected).lineLimit(1)
                    } else if bluetooth.connecting.contains(sensor) {
                        Text("Connecting…")
                    } else {
                        Text(sensor == .bike ? "KICKR • FTMS" : sensor == .heart ?
                             (WatchPulse.supported ? "Strap • Apple Watch" : "Bluetooth strap") : "Zwift Ride")
                    }
                    if connected != nil || watch {
                        switch sensor {
                        case .bike:
                            Text(bluetooth.canControl ? "Resistance ready" : "Metrics only").foregroundStyle(Color.ice)
                        case .controls: Text("Use shift buttons")
                        case .heart: Text("\((watch ? session.watch.bpm : bluetooth.bpm)?.formatted() ?? "–") bpm")
                        }
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    if wide { Text(active ? "Connected" : "Pair device").font(.subheadline.bold()) }
                    Image(systemName: active ? "checkmark.circle.fill" : "plus.circle.fill").font(.title2)
                }
                .foregroundStyle(active ? Color.lime : .ice)
            }
            .padding(wide ? 22 : 14)
            .frame(maxWidth: .infinity, minHeight: wide ? 196 : 78, alignment: .leading)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
    }
}

struct DevicePicker: View {
    @Environment(\.dismiss) private var dismiss
    let session: Session
    let sensor: Sensor

    var body: some View {
        let radio = session.bluetooth
        NavigationStack {
            List {
                if radio.connected[sensor] != nil || radio.connecting.contains(sensor) || (sensor == .heart && session.watch.listening) {
                    Button("Disconnect", role: .destructive) {
                        radio.disconnect(sensor)
                        if sensor == .heart { session.watch.stop() }
                        dismiss()
                    }
                } else {
                    if sensor == .heart && WatchPulse.supported {
                        Section {
                            Button("Use Apple Watch") {
                                session.watch.start()
                                dismiss()
                            }
                        } footer: {
                            Text("Open BikeSync on the Watch paired with this iPhone, then press Start.")
                        }
                    }
                    Section {
                        Button { radio.scan(sensor) } label: {
                            Label("Scan via Bluetooth", systemImage: "antenna.radiowaves.left.and.right")
                        }
                        if let status = radio.status { Text(status).foregroundStyle(.orange) }
                        ForEach(radio.nearby) { device in
                            Button(device.name) {
                                radio.connect(device, as: sensor)
                                dismiss()
                            }
                        }
                    } footer: { Text(sensor.help) }
                }
            }
            .navigationTitle(Text(sensor.title))
            .toolbar { Button("Done") { dismiss() } }
        }
        .onDisappear { radio.stopScanning() }
    }
}

private struct SignIn: View {
    @Environment(\.dismiss) private var dismiss
    @State private var clientID = Bundle.main.object(forInfoDictionaryKey: "PelotonClientID") as? String ?? ""
    @State private var auth: PelotonAuth?
    let session: Session

    var body: some View {
        NavigationStack {
            if let auth {
                LoginWebView(auth: auth) { code in
                    session.connect(auth, code: code)
                    dismiss()
                }
                .navigationTitle("Peloton").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Cancel") { dismiss() } }
            } else {
                Form {
                    Section {
                        Text("Connect to detect active cycling classes and read instructor targets. Peloton handles sign-in. Your login tokens are saved in Keychain for this rider.")
                    }
                    if let callback = Bundle.main.object(forInfoDictionaryKey: "PelotonRedirectURI") as? String,
                       let url = URL(string: callback), url.scheme == "https", url.host != nil {
                        Section {
                            TextField("Peloton client ID", text: $clientID)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        } header: {
                            Text("OAuth client")
                        } footer: {
                            Text("Use an authorized public client ID registered with Peloton for \(callback). Never enter a client secret or password here.")
                        }
                        Button("Continue to Peloton") {
                            auth = PelotonAuth(clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines), callback: url)
                        }.disabled(clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                        Text("This build needs a Peloton callback URL.")
                    }
                }
                .navigationTitle("Connect Peloton")
                .toolbar { Button("Cancel") { dismiss() } }
            }
        }
    }
}
