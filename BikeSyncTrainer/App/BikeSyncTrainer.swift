import SwiftUI

@main
struct BikeSyncTrainer: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(Color.lime)
                .preferredColorScheme(.dark)
        }
    }
}

extension Color {
    static let lime = Color(red: 0.78, green: 0.98, blue: 0.29)
    static let ink = Color(red: 0.045, green: 0.062, blue: 0.1)
    static let panel = Color(red: 0.105, green: 0.138, blue: 0.195)
    static let ice = Color(red: 0.37, green: 0.82, blue: 1)
}

struct Stage: View {
    var body: some View {
        ZStack {
            Color.ink
            RadialGradient(colors: [.ice.opacity(0.18), .clear], center: .topTrailing,
                           startRadius: 0, endRadius: 670)
            RadialGradient(colors: [.indigo.opacity(0.22), .clear], center: .bottomLeading,
                           startRadius: 0, endRadius: 520)
            Canvas { context, size in
                for index in 0..<18 {
                    let inset = CGFloat(index) * 13
                    var curve = Path()
                    curve.move(to: CGPoint(x: -10, y: size.height * 0.9 + inset))
                    curve.addCurve(to: CGPoint(x: size.width + 10, y: size.height * 0.15 + inset),
                                   control1: CGPoint(x: size.width * 0.51, y: size.height * 1.1 + inset),
                                   control2: CGPoint(x: size.width * 0.56, y: size.height * 0.21 + inset))
                    context.stroke(curve, with: .color(Color.ice.opacity(0.045)), lineWidth: 1)
                }
            }
        }
        .ignoresSafeArea().accessibilityHidden(true)
    }
}

struct Brand: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "bicycle").font(.title2.bold())
                .foregroundStyle(Color.ink).frame(width: 46, height: 40)
                .background(Color.lime, in: RoundedRectangle(cornerRadius: 13))
            Text(verbatim: "BikeSyncTrainer").font(.title3.bold().italic()).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

struct ActionStyle: ButtonStyle {
    var primary = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(primary ? Color.ink : Color.white)
            .padding(.horizontal, 15).frame(maxWidth: .infinity, minHeight: 54)
            .background(primary ? Color.lime : Color.panel, in: RoundedRectangle(cornerRadius: 17))
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

struct RootView: View {
    @State private var session: Session?
    @State private var riders: [Rider] = []
    @State private var edit: Rider?
    @State private var loadFailed = false
    @State private var canArchive = false
    @State private var archive = false
    @State private var unclaimed: [UUID] = []
    @State private var cleanUp = false
    @State private var cleanupFailed = false
    @State private var previousIdleTimer: Bool?
    @Environment(\.scenePhase) private var phase

    private let profiles = Profiles(file: URL.applicationSupportDirectory
        .appending(path: "BikeSyncTrainer/riders.json"))

    var body: some View {
        ZStack {
            Stage()
            if let session {
                ZStack {
                    if let ride = session.ride {
                        Dashboard(session: session, ride: ride)
                    } else {
                        Setup(session: session) {
                            session.stop()
                            self.session = nil
                        }
                    }
                }
                .task {
                    session.start()
                    while !Task.isCancelled {
                        session.tick()
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                }
                .onChange(of: phase) { _, value in session.setForeground(value == .active) }
            } else if loadFailed {
                VStack(spacing: 18) {
                    Text("Couldn’t open the rider list. Unlock your device and try again.")
                    Button("Retry") { load() }.buttonStyle(.bordered)
                    if canArchive {
                        Button("Archive and start fresh") { archive = true }
                            .confirmationDialog("Archive unreadable profiles on this device?", isPresented: $archive,
                                                titleVisibility: .visible) {
                                Button("Archive profiles", role: .destructive) {
                                    do { try profiles.archiveUnreadable() }
                                    catch { canArchive = false; return }
                                    load()
                                }
                            } message: {
                                Text("The original file will be kept for recovery. Only new riders will appear in the picker.")
                            }
                    }
                }.multilineTextAlignment(.center).padding()
            } else {
                RiderPicker(riders: riders, choose: { session = Session(rider: $0, save: store) }, edit: { edit = $0 })
                    .safeAreaInset(edge: .bottom) {
                        if !unclaimed.isEmpty {
                            Button("Remove old Peloton logins") { cleanUp = true }
                                .padding()
                                .confirmationDialog("Remove logins without a matching rider?", isPresented: $cleanUp,
                                                    titleVisibility: .visible) {
                                    Button("Remove old logins", role: .destructive) {
                                        do {
                                            for id in unclaimed { try Login.remove(for: id) }
                                            unclaimed = []
                                        } catch { cleanupFailed = true }
                                    }
                                }
                                .alert("Couldn’t remove old logins. Try again.", isPresented: $cleanupFailed) {}
                        }
                    }
            }
        }
        .task { load() }
        .onChange(of: session?.ride != nil && phase == .active) { _, awake in
            if awake {
                previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            } else if let previousIdleTimer {
                UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
                self.previousIdleTimer = nil
            }
        }
        .sheet(item: $edit) { rider in
            RiderEditor(initial: rider, exists: riders.contains { $0.id == rider.id }) { updated in
                var list = riders
                if let updated {
                    if let index = list.firstIndex(where: { $0.id == updated.id }) { list[index] = updated }
                    else { list.append(updated) }
                } else {
                    try Login.remove(for: rider.id)
                    list.removeAll { $0.id == rider.id }
                }
                try profiles.save(list)
                riders = list
                edit = nil
            }
        }
    }

    /// Saves one rider's own settings without touching other profiles.
    private func store(_ rider: Rider) throws {
        var list = riders
        guard let index = list.firstIndex(where: { $0.id == rider.id }) else { throw CocoaError(.fileNoSuchFile) }
        list[index] = rider
        try profiles.save(list)
        riders = list
    }

    private func load() {
        do {
            riders = try profiles.read()
            unclaimed = Login.unclaimed(excluding: riders)
            loadFailed = false
        } catch {
            loadFailed = true
            canArchive = error is DecodingError
        }
    }
}

struct Avatar: View {
    let name: String
    var body: some View {
        Text(String(name.prefix(1)).localizedUppercase)
            .font(.title.bold()).foregroundStyle(Color.ink).frame(width: 52, height: 52)
            .background(LinearGradient(colors: [.ice, .mint], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: Circle()).accessibilityHidden(true)
    }
}

private struct RiderPicker: View {
    let riders: [Rider]
    let choose: (Rider) -> Void
    let edit: (Rider) -> Void

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 28) {
                    Brand()
                    VStack(spacing: 10) {
                        Image(systemName: "figure.outdoor.cycle")
                            .font(.system(size: 76, weight: .medium)).foregroundStyle(Color.lime)
                            .padding(22).background(Color.lime.opacity(0.08), in: Circle()).accessibilityHidden(true)
                        Text("Who’s riding?").font(.largeTitle.bold())
                        Text(riders.isEmpty ? "Create your first rider to get started." : "Choose a rider for this session.")
                            .foregroundStyle(.secondary)
                    }
                    VStack(spacing: 12) {
                        ForEach(riders) { rider in
                            HStack {
                                Button { choose(rider) } label: {
                                    HStack(spacing: 16) {
                                        Avatar(name: rider.name)
                                        Text(rider.name).font(.title2.bold()).lineLimit(2)
                                        Spacer()
                                        Image(systemName: "arrow.right").foregroundStyle(Color.lime)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .accessibilityIdentifier("choose-\(rider.name)")
                                Button { edit(rider) } label: {
                                    Image(systemName: "pencil").frame(width: 44, height: 44)
                                }
                                .accessibilityLabel("Edit \(rider.name)").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .padding(14).background(Color.panel, in: RoundedRectangle(cornerRadius: 22))
                        }
                        Button { edit(Rider()) } label: { Label("Add rider", systemImage: "plus") }
                            .buttonStyle(ActionStyle(primary: riders.isEmpty))
                    }
                    Label("Profiles are shared on this device. Anyone who can unlock it can select a rider.",
                          systemImage: "person.2")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 450, minHeight: max(0, proxy.size.height - 44))
                .padding(22).frame(maxWidth: .infinity)
            }
        }
    }
}

private struct RiderEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var rider: Rider
    @State private var confirm = false
    @State private var failed = false
    let exists: Bool
    let save: (Rider?) throws -> Void

    init(initial: Rider, exists: Bool, save: @escaping (Rider?) throws -> Void) {
        _rider = State(initialValue: initial)
        self.exists = exists
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Rider") {
                    TextField("Name", text: $rider.name).textContentType(.givenName)
                }
                Section("Optional details") {
                    LabeledContent("Age") { TextField("Years", value: $rider.age, format: .number).keyboardType(.numberPad) }
                    LabeledContent("Height") { TextField("cm", value: $rider.height, format: .number).keyboardType(.decimalPad) }
                    LabeledContent("Weight") { TextField("kg", value: $rider.weight, format: .number).keyboardType(.decimalPad) }
                    Picker("Sex", selection: $rider.sex) {
                        Text("Prefer not to say").tag(Rider.Sex.unspecified)
                        Text("Female").tag(Rider.Sex.female)
                        Text("Male").tag(Rider.Sex.male)
                        Text("Other").tag(Rider.Sex.other)
                    }
                }
                .multilineTextAlignment(.trailing)
                Text("Age helps estimate heart rate zones. Your profile stays on this device. Deleting it also removes the saved Peloton login.")
                    .font(.footnote).foregroundStyle(.secondary)
                if failed { Text("Couldn’t update the rider. Please try again.").foregroundStyle(.red) }
                if exists {
                    Button("Delete rider", role: .destructive) { confirm = true }
                        .confirmationDialog("Delete this rider and their Peloton login?", isPresented: $confirm, titleVisibility: .visible) {
                            Button("Delete profile", role: .destructive) { persist(nil) }
                        }
                }
            }
            .navigationTitle(exists ? "Edit rider" : "New rider")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        rider.name = rider.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        persist(rider)
                    }.disabled(!rider.valid)
                }
            }
        }
    }

    private func persist(_ value: Rider?) {
        do { try save(value) }
        catch { failed = true }
    }
}
