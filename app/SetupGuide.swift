import Cocoa
import SwiftUI

// ── Routing ─────────────────────────────────────────────────────────────────
// The setup window and the menu talk to the helper through here, so the
// journey simulator can stand in for Roon without touching the real helper.

@MainActor
enum RoonLink {
    static var simulator: JourneySimulator?
    static var isSimulating: Bool { simulator != nil }

    static func status() async -> [String: Any]? {
        if let simulator { return simulator.statusPayload() }
        return await daemonRequest("/status")
    }

    static func post(_ path: String, body: [String: Any]? = nil) async -> [String: Any]? {
        if let simulator { return simulator.handle(path, body: body ?? [:]) }
        return await daemonRequest(path, method: "POST", body: body)
    }

    static func openRoon() {
        if let simulator {
            simulator.userOpenedRoon()
            return
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.roon.Roon") else {
            NSSound.beep()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
    }

    static func openLocalNetworkSettings() {
        if let simulator {
            simulator.record("Opened Privacy & Security → Local Network")
            return
        }
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!
        NSWorkspace.shared.open(url)
    }

    static func openHelp() {
        if let simulator {
            simulator.record("Opened the help page")
            return
        }
        NSWorkspace.shared.open(URL(string: "https://github.com/lawrencebrown/volume-for-roon#readme")!)
    }

    static func chooseZone(_ zone: RoonZoneSnapshot) async -> Bool {
        await post("/settings", body: zoneSelectionChanges(zone)) != nil
    }
}

func zoneSelectionChanges(_ zone: RoonZoneSnapshot) -> [String: Any] {
    [
        "selectedZoneId": zone.zoneID.map { $0 as Any } ?? NSNull(),
        "selectedOutputId": zone.outputID.map { $0 as Any } ?? NSNull(),
        "selectedZoneName": zone.name,
        "zoneMatchMode": "exact",
    ]
}

// Whether someone has finished the setup window. The simulator keeps its own
// copy so a simulated journey never changes the real app's state.
@MainActor
enum SetupGuide {
    private static let completedKey = "SetupGuideCompleted"
    private static var simulatedCompletion = false

    static var isCompleted: Bool {
        get { RoonLink.isSimulating ? simulatedCompletion : UserDefaults.standard.bool(forKey: completedKey) }
        set {
            if RoonLink.isSimulating { simulatedCompletion = newValue }
            else { UserDefaults.standard.set(newValue, forKey: completedKey) }
        }
    }
}

// The zone to suggest: the one in use, then one that is playing, then Roon's default.
func suggestedZoneID(in zones: [RoonZoneSnapshot], snapshot: RoonStatusSnapshot?) -> String? {
    if let snapshot, snapshot.ok, let current = snapshot.selectedZone.identifier,
       zones.contains(where: { $0.identifier == current }) {
        return current
    }
    return (zones.first(where: \.isPlaying) ?? zones.first(where: \.isDefault) ?? zones.first)?.identifier
}

// ── Setup window model ──────────────────────────────────────────────────────

@MainActor
final class SetupGuideModel: ObservableObject {
    enum Step: Int, CaseIterable { case welcome, find, enable, zone, done }
    enum Confirmation: Equatable { case found, connected }

    @Published var step: Step = .welcome
    @Published private(set) var snapshot: RoonStatusSnapshot?
    @Published var hasAskedToSearch = false
    @Published var confirmation: Confirmation?
    @Published var zoneID: String?
    @Published var openAtLogin = true
    @Published private(set) var isSaving = false
    @Published private(set) var problem: String?
    @Published var menuBarImage: NSImage?
    // A full menu bar, or an app such as Ice or Bartender, can hide the icon.
    @Published var isMenuBarIconHidden = false

    // The simulator's picture export sets states directly, without timers.
    var advancesAutomatically = true
    var onFinish: (() -> Void)?
    var onStatusChange: (() -> Void)?
    private var advanceTask: Task<Void, Never>?

    var phase: RoonSetupPhase { snapshot?.setupPhase ?? .waitingToSearch }
    var zones: [RoonZoneSnapshot] { snapshot?.availableZones.filter { $0.identifier != nil } ?? [] }
    var coreName: String? { snapshot?.visibleCoreName }

    var progressStep: Int? {
        switch step {
        case .find: return 1
        case .enable: return 2
        case .zone: return 3
        case .welcome, .done: return nil
        }
    }

    func reset() {
        advanceTask?.cancel()
        snapshot = nil
        step = .welcome
        hasAskedToSearch = false
        confirmation = nil
        zoneID = nil
        openAtLogin = true
        isSaving = false
        problem = nil
    }

    // Opened again from the menu or Settings: skip what is already done.
    func resume() {
        guard step == .welcome || step == .done, confirmation == nil else { return }
        switch phase {
        case .waitingToSearch:
            step = .welcome
        case .searching, .notFound:
            hasAskedToSearch = true
            step = .find
        case .waitingForEnable:
            step = .enable
        case .chooseZone, .ready:
            go(to: .zone)
        }
    }

    func update(_ snapshot: RoonStatusSnapshot?) {
        self.snapshot = snapshot
        guard let snapshot, advancesAutomatically, confirmation == nil else { return }
        let phase = snapshot.setupPhase
        switch step {
        case .find:
            // The helper restarted and forgot the search: ask it again.
            if hasAskedToSearch, phase == .waitingToSearch {
                startSearching()
                return
            }
            guard hasAskedToSearch, phase == .waitingForEnable || snapshot.paired else { return }
            confirm(.found, then: snapshot.paired ? .zone : .enable)
        case .enable:
            if snapshot.paired {
                confirm(.connected, then: .zone)
            } else if phase == .searching || phase == .notFound {
                // Roon went away before it was enabled: search again.
                hasAskedToSearch = true
                step = .find
            }
        case .zone:
            if !snapshot.paired {
                hasAskedToSearch = true
                step = .find
            } else if zoneID == nil || !zones.contains(where: { $0.identifier == zoneID }) {
                zoneID = suggestedZoneID(in: zones, snapshot: snapshot)
            }
        case .welcome, .done:
            break
        }
    }

    // Shows a short success state so people see the step worked, then moves on.
    private func confirm(_ confirmation: Confirmation, then next: Step) {
        self.confirmation = confirmation
        advanceTask?.cancel()
        advanceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.confirmation = nil
            self.go(to: next)
        }
    }

    func go(to next: Step) {
        step = next
        problem = nil
        if next == .zone, zoneID == nil { zoneID = suggestedZoneID(in: zones, snapshot: snapshot) }
        update(snapshot)
    }

    func startSearching() {
        hasAskedToSearch = true
        problem = nil
        Task {
            _ = await RoonLink.post("/discovery/start")
            onStatusChange?()
        }
    }

    func saveZone() {
        guard let zone = zones.first(where: { $0.identifier == zoneID }), !isSaving else { return }
        isSaving = true
        problem = nil
        Task {
            let saved = await RoonLink.chooseZone(zone)
            isSaving = false
            if saved {
                onStatusChange?()
                go(to: .done)
            } else {
                problem = "Could not save the zone. Try again."
            }
        }
    }

    func finish() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            _ = await RoonLink.post("/settings", body: ["openAtLogin": openAtLogin])
            if !RoonLink.isSimulating { setOpenAtLogin(openAtLogin) }
            isSaving = false
            SetupGuide.isCompleted = true
            onStatusChange?()
            onFinish?()
        }
    }
}

// ── Setup window ────────────────────────────────────────────────────────────

@MainActor
final class SetupGuideWindowController: NSWindowController, NSWindowDelegate {
    static let contentSize = NSSize(width: 540, height: 500)
    let model: SetupGuideModel
    var onClose: (() -> Void)?
    // Runs after Done, once the window has closed.
    var onDone: (() -> Void)?
    var menuBarIconIsHidden: (() -> Bool)?
    private var timer: Timer?

    // The setup window's frame and title bar. The picture export uses the same
    // window, so its pictures match the real one.
    static func makeWindow(model: SetupGuideModel) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Set Up Volume for Roon"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SetupGuideView(model: model))
        return window
    }

    convenience init() {
        let model = SetupGuideModel()
        let window = Self.makeWindow(model: model)
        self.init(window: window, model: model)
        window.delegate = self
        window.center()
        model.onFinish = { [weak self] in
            self?.window?.close()
            self?.onDone?()
        }
        model.onStatusChange = { [weak self] in self?.refresh() }
    }

    private init(window: NSWindow, model: SetupGuideModel) {
        self.model = model
        super.init(window: window)
    }

    required init?(coder: NSCoder) { nil }

    var isVisible: Bool { window?.isVisible == true }

    func show() {
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refresh()
        if timer == nil {
            // Poll often while the window is open so the steps move on promptly.
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
    }

    func refresh() {
        model.isMenuBarIconHidden = menuBarIconIsHidden?() ?? false
        Task {
            let status = await RoonLink.status()
            model.update(status.map(RoonStatusSnapshot.init))
        }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        onClose?()
    }
}

struct SetupGuideView: View {
    @ObservedObject var model: SetupGuideModel

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 48)
                .padding(.top, 36)
            footer
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
                .padding(.top, 10)
        }
        .frame(width: SetupGuideWindowController.contentSize.width,
               height: SetupGuideWindowController.contentSize.height)
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .welcome: welcome
        case .find: find
        case .enable: enable
        case .zone: zone
        case .done: done
        }
    }

    // MARK: Steps

    private var welcome: some View {
        StepLayout(
            icon: AnyView(Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)),
            title: "Welcome to Volume for Roon",
            message: "Control Roon’s volume from your menu bar. Setup takes about a minute."
        ) {
            GroupedRows {
                StepPreviewRow(symbol: "dot.radiowaves.left.and.right", text: "Find Roon on your network")
                Divider().padding(.leading, 44)
                StepPreviewRow(symbol: "puzzlepiece.extension", text: "Turn on the extension in Roon")
                Divider().padding(.leading, 44)
                StepPreviewRow(symbol: "hifispeaker", text: "Choose the zone to control")
            }
            .frame(width: 320)
        }
    }

    @ViewBuilder private var find: some View {
        if model.hasAskedToSearch, model.confirmation == nil, model.phase == .notFound {
            StepLayout(symbol: "exclamationmark.triangle.fill", tint: .orange, title: "Can’t find Roon", message: nil) {
                GroupedRows {
                    ChecklistRow(number: 1, title: "Open Roon on the computer that runs your Core",
                                 detail: "It must be on the same network as this Mac.")
                    Divider().padding(.leading, 44)
                    ChecklistRow(number: 2, title: "Allow local network access",
                                 detail: "System Settings → Privacy & Security → Local Network → Volume for Roon.") {
                        Button("Open Privacy Settings") { RoonLink.openLocalNetworkSettings() }
                            .buttonStyle(.link)
                            .font(.callout)
                    }
                    Divider().padding(.leading, 44)
                    ChecklistRow(number: 3, title: "Turn off VPNs or guest Wi‑Fi",
                                 detail: "They can hide Roon from other devices.")
                }
                .frame(width: 400)
            }
        } else {
            StepLayout(
                symbol: "dot.radiowaves.left.and.right",
                title: "Find Roon on your network",
                message: model.hasAskedToSearch
                    ? "Looking for a Roon Core on this network. Keep Roon open on your Mac or server."
                    : "Volume for Roon talks to your Roon Core over your local network. macOS will ask for permission next — choose Allow."
            ) {
                if model.confirmation == .found {
                    StatusPill(kind: .success, text: model.coreName.map { "Found Roon on “\($0)”" } ?? "Found Roon")
                } else if model.hasAskedToSearch {
                    StatusPill(kind: .waiting, text: "Looking for Roon…")
                }
            }
        }
    }

    private var enable: some View {
        StepLayout(
            symbol: "puzzlepiece.extension",
            title: "Turn it on in Roon",
            message: "In Roon, open Settings → Extensions and click Enable next to Volume for Roon. It looks like this:"
        ) {
            RoonExtensionsIllustration()
            if model.confirmation == .connected {
                StatusPill(kind: .success, text: "Connected to Roon")
            } else {
                StatusPill(kind: .waiting, text: "Waiting for Roon…")
            }
        }
    }

    private var zone: some View {
        StepLayout(
            symbol: "hifispeaker",
            title: "Choose a zone",
            message: "The menu controls whatever is playing. When nothing is, it uses this zone."
        ) {
            if model.zones.isEmpty {
                StatusPill(kind: .waiting, text: "Loading zones…")
            } else {
                ZonePicker(zones: model.zones, selection: $model.zoneID)
                    .frame(width: 360)
            }
            if let problem = model.problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }
        }
    }

    private var done: some View {
        StepLayout(symbol: "checkmark.circle.fill", tint: .green, title: "You’re all set",
                   message: model.isMenuBarIconHidden
                       ? "Volume for Roon lives in your menu bar, but the menu bar is hiding it. It may be full, or an app such as Ice or Bartender may have tucked it away. Move the R into view to use it."
                       : "Click the R in your menu bar to change volume, start a playlist or search your library. It opens when you click Done.") {
            MenuBarIllustration(image: model.menuBarImage)
            GroupedRows {
                Toggle(isOn: $model.openAtLogin) {
                    Text("Open Volume for Roon at login")
                }
                .toggleStyle(.switch)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }
            .frame(width: 320)
            Label("Right-click a zone in the menu to hide it, or to keep it shown when nothing is playing. Settings → Zones to Show has the same choices.",
                  systemImage: "cursorarrow.click.2")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 320, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if let progress = model.progressStep {
                ProgressDots(step: progress)
                Text("Step \(progress) of 3").font(.callout).foregroundStyle(.secondary)
            }
            if model.step == .find, model.phase == .notFound, model.hasAskedToSearch, model.confirmation == nil {
                Button("Get Help") { RoonLink.openHelp() }
                    .buttonStyle(.link)
                    .padding(.leading, 8)
            }
            Spacer(minLength: 0)
            footerButtons
        }
        .controlSize(.large)
    }

    @ViewBuilder private var footerButtons: some View {
        switch model.step {
        case .welcome:
            Button("Get Started") { model.go(to: .find) }
                .keyboardShortcut(.defaultAction)
        case .find:
            if model.hasAskedToSearch, model.phase == .notFound, model.confirmation == nil {
                Button("Try Again") { model.startSearching() }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Continue") { model.startSearching() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.hasAskedToSearch)
            }
        case .enable:
            Button("Open Roon") { RoonLink.openRoon() }
        case .zone:
            Button(model.isSaving ? "Saving…" : "Continue") { model.saveZone() }
                .keyboardShortcut(.defaultAction)
                .disabled(model.zoneID == nil || model.isSaving)
        case .done:
            Button("Done") { model.finish() }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isSaving)
        }
    }
}

// ── Setup window parts ──────────────────────────────────────────────────────

private struct StepLayout<Extra: View>: View {
    let icon: AnyView
    let title: String
    let message: String?
    @ViewBuilder let extra: () -> Extra

    init(icon: AnyView, title: String, message: String?, @ViewBuilder extra: @escaping () -> Extra) {
        self.icon = icon
        self.title = title
        self.message = message
        self.extra = extra
    }

    init(symbol: String, tint: Color = .accentColor, title: String, message: String?,
         @ViewBuilder extra: @escaping () -> Extra) {
        self.init(
            icon: AnyView(Image(systemName: symbol)
                .font(.system(size: 46, weight: .regular))
                .foregroundStyle(tint)
                .frame(height: 64)),
            title: title,
            message: message,
            extra: extra
        )
    }

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            icon
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                    .fixedSize(horizontal: false, vertical: true)
            }
            extra()
                .padding(.top, 6)
            Spacer(minLength: 0)
        }
    }
}

private struct GroupedRows<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor))
            )
    }
}

private struct StepPreviewRow: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(Color.accentColor)
                .frame(width: 20)
            Text(text).fontWeight(.medium)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

private struct ChecklistRow<Action: View>: View {
    let number: Int
    let title: String
    let detail: String
    @ViewBuilder let action: () -> Action

    init(number: Int, title: String, detail: String, @ViewBuilder action: @escaping () -> Action) {
        self.number = number
        self.title = title
        self.detail = detail
        self.action = action
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.primary.opacity(0.07)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                action()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

extension ChecklistRow where Action == EmptyView {
    init(number: Int, title: String, detail: String) {
        self.init(number: number, title: title, detail: detail) { EmptyView() }
    }
}

private struct StatusPill: View {
    enum Kind { case waiting, success }
    let kind: Kind
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            switch kind {
            case .waiting:
                ProgressView().controlSize(.small)
            case .success:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            Text(text)
                .fontWeight(.medium)
                .foregroundStyle(kind == .success ? Color.green : Color.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }
}

private struct ProgressDots: View {
    let step: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...3, id: \.self) { index in
                Capsule()
                    .fill(index <= step ? Color.accentColor : Color.primary.opacity(0.15))
                    .frame(width: index == step ? 18 : 6, height: 6)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(step) of 3")
    }
}

private struct ZonePicker: View {
    let zones: [RoonZoneSnapshot]
    @Binding var selection: String?

    var body: some View {
        GroupedRows {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(zones.enumerated()), id: \.offset) { index, zone in
                        if index > 0 { Divider().padding(.leading, 42) }
                        row(zone)
                    }
                }
            }
            .frame(maxHeight: 200)
            .fixedSize(horizontal: false, vertical: zones.count <= 4)
        }
    }

    private func row(_ zone: RoonZoneSnapshot) -> some View {
        let isSelected = zone.identifier == selection
        return Button {
            selection = zone.identifier
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .font(.system(size: 15))
                VStack(alignment: .leading, spacing: 1) {
                    Text(zone.name).fontWeight(.medium)
                    if zone.isPlaying, !zone.track.isEmpty {
                        Text([zone.track, zone.artist].filter { !$0.isEmpty }.joined(separator: " — "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if zone.isPlaying {
                    Text("Playing")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.green.opacity(0.15)))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(isSelected ? Color.accentColor.opacity(0.08) : Color.clear)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// A small picture of Roon's Extensions screen with the Enable button marked.
private struct RoonExtensionsIllustration: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Roon  ›  Settings  ›  Extensions")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.55))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Volume for Roon").fontWeight(.semibold).foregroundStyle(.white)
                    Text("Version \(appVersion)").font(.caption).foregroundStyle(.white.opacity(0.55))
                }
                Spacer(minLength: 0)
                // Drawn flat, with a pointer on it, so it reads as a picture of Roon
                // rather than a button in this window.
                Text("Enable")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(red: 0.29, green: 0.36, blue: 0.95).opacity(0.75)))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "cursorarrow")
                            .font(.system(size: 17))
                            .foregroundStyle(.black)
                            .background(Image(systemName: "cursorarrow").font(.system(size: 19)).foregroundStyle(.white))
                            .offset(x: 6, y: 12)
                    }
            }
            .padding(.horizontal, 14)
            .padding(.top, 2)
            .padding(.bottom, 14)
        }
        .frame(width: 380)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(white: 0.13)))
        .accessibilityElement()
        .accessibilityLabel("In Roon, the Extensions list shows Volume for Roon with an Enable button.")
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

// Points at the app's icon in a small picture of the menu bar.
private struct MenuBarIllustration: View {
    let image: NSImage?

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "wifi")
            Image(systemName: "battery.75")
            Group {
                if let image {
                    Image(nsImage: image).renderingMode(.template)
                } else {
                    Text("R").font(.headline)
                }
            }
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.18)))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor, lineWidth: 1.5))
            .foregroundStyle(.primary)
            Text(Date.now, format: .dateTime.weekday().day().month().hour().minute())
                .font(.callout.weight(.medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .accessibilityElement()
        .accessibilityLabel("The Volume for Roon icon in the menu bar")
    }
}

// ── Menu notices ────────────────────────────────────────────────────────────
// Shown at the top of the menu: the setup checklist until setup is finished,
// then one banner with one action when something breaks.

struct ZoneChoice: Equatable, Identifiable {
    let id: String
    let name: String
    let isPlaying: Bool
}

enum MenuNotice: Equatable {
    case setup(phase: RoonSetupPhase, coreName: String?, zones: [ZoneChoice])
    case unreachable(minutes: Int?)
    case disabledInRoon
    case zoneMissing(name: String?, zones: [ZoneChoice])
    // The app's own helper is not answering, so nothing can reach Roon.
    case helperUnavailable
    // A newer version is ready. Shown only when nothing else needs attention.
    case updateAvailable(version: String)

    // Problems after setup wait a moment, so a brief reconnect does not flash a banner.
    static let unreachableDelay = 15
    static let disabledDelay = 5

    @MainActor
    static func make(for snapshot: RoonStatusSnapshot, guideCompleted: Bool) -> MenuNotice? {
        let phase = snapshot.setupPhase
        let zones = snapshot.availableZones.compactMap { zone in
            zone.identifier.map { ZoneChoice(id: $0, name: zone.name, isPlaying: zone.isPlaying) }
        }
        let unpaired = snapshot.unpairedSeconds ?? 0
        if !guideCompleted {
            return phase == .ready ? nil : .setup(phase: phase, coreName: snapshot.visibleCoreName, zones: zones)
        }
        switch phase {
        case .ready:
            return nil
        case .waitingToSearch:
            return .setup(phase: phase, coreName: nil, zones: [])
        case .searching:
            return unpaired >= unreachableDelay ? .unreachable(minutes: unpaired / 60) : nil
        case .notFound:
            return .unreachable(minutes: unpaired / 60)
        case .waitingForEnable:
            return unpaired >= disabledDelay ? .disabledInRoon : nil
        case .chooseZone:
            guard !zones.isEmpty else { return nil }
            let missing = snapshot.setupNeeded["zoneMissing"] == true ? snapshot.selectedZone.name : nil
            return .zoneMissing(name: missing, zones: zones)
        }
    }
}

struct MenuNoticeActions {
    var findRoon: @MainActor () -> Void = {}
    var openRoon: @MainActor () -> Void = {}
    var chooseZone: @MainActor (String) -> Void = { _ in }
    var showGuide: @MainActor () -> Void = {}
    var showUpdate: @MainActor () -> Void = {}
    var restartHelper: @MainActor () -> Void = {}
}

struct MenuNoticeView: View {
    static let width: CGFloat = 300
    let notice: MenuNotice
    let actions: MenuNoticeActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch notice {
            case let .setup(phase, coreName, zones):
                setupChecklist(phase: phase, coreName: coreName, zones: zones)
            case let .unreachable(minutes):
                NoticeBanner(symbol: "exclamationmark.triangle.fill", tint: .orange, title: "Can’t reach Roon",
                             message: unreachableMessage(minutes)) {
                    HStack(spacing: 10) {
                        Button("Try Again", action: actions.findRoon)
                        Button("Local Network Settings") { RoonLink.openLocalNetworkSettings() }
                            .buttonStyle(.link)
                    }
                }
            case .helperUnavailable:
                NoticeBanner(symbol: "exclamationmark.triangle.fill", tint: .orange, title: "Volume for Roon isn’t responding",
                             message: "Its background service stopped. Restart it to reconnect to Roon.") {
                    Button("Restart", action: actions.restartHelper)
                }
            case let .updateAvailable(version):
                NoticeBanner(symbol: "arrow.down.circle.fill", tint: .accentColor, title: "Update available",
                             message: "Volume for Roon \(version) is ready to install.") {
                    Button("View Update…", action: actions.showUpdate)
                }
            case .disabledInRoon:
                NoticeBanner(symbol: "puzzlepiece.extension", tint: .accentColor, title: "Turned off in Roon",
                             message: "Volume for Roon was disabled in Roon’s Extensions settings. Enable it there to reconnect.") {
                    Button("Open Roon", action: actions.openRoon)
                }
            case let .zoneMissing(name, zones):
                NoticeBanner(symbol: "hifispeaker", tint: .accentColor,
                             title: name.map { "\($0) isn’t available" } ?? "Choose a zone",
                             message: name == nil ? "Pick the zone to use when nothing is playing." : "Pick another zone, or turn the device back on.") {
                    EmptyView()
                }
                zoneChoices(zones)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(width: Self.width, alignment: .leading)
        .controlSize(.small)
    }

    private func unreachableMessage(_ minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "Check that Roon is running on your network." }
        let time = minutes == 1 ? "1 minute" : minutes < 60 ? "\(minutes) minutes" : "over an hour"
        return "Last connected \(time) ago. Check that Roon is running on your network."
    }

    @ViewBuilder
    private func setupChecklist(phase: RoonSetupPhase, coreName: String?, zones: [ZoneChoice]) -> some View {
        let findDone = phase == .waitingForEnable || phase == .chooseZone || phase == .ready
        let enableDone = phase == .chooseZone || phase == .ready
        let done = (findDone ? 1 : 0) + (enableDone ? 1 : 0)
        VStack(alignment: .leading, spacing: 1) {
            Text("Finish setting up").font(.system(size: 13, weight: .semibold))
            Text("\(done) of 3 done").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)

        if findDone {
            SetupStepRow(state: .done, title: "Roon found", detail: coreName)
        } else {
            switch phase {
            case .notFound:
                SetupStepRow(state: .current, title: "Can’t find Roon",
                             detail: "Check that Roon is open on this network and that Local Network access is on.") {
                    HStack(spacing: 10) {
                        Button("Try Again", action: actions.findRoon)
                        Button("Local Network Settings") { RoonLink.openLocalNetworkSettings() }
                            .buttonStyle(.link)
                    }
                }
            case .searching:
                SetupStepRow(state: .current, title: "Find Roon on your network", detail: nil) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Looking for Roon…").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            default:
                SetupStepRow(state: .current, title: "Find Roon on your network",
                             detail: "macOS will ask to allow local network access. Choose Allow.") {
                    Button("Find Roon", action: actions.findRoon)
                }
            }
        }

        if enableDone {
            SetupStepRow(state: .done, title: "Turned on in Roon", detail: nil)
        } else if findDone {
            SetupStepRow(state: .current, title: "Turn it on in Roon", detail: "Roon → Settings → Extensions → Enable") {
                Button("Open Roon", action: actions.openRoon)
            }
        } else {
            SetupStepRow(state: .todo, title: "Turn it on in Roon", detail: nil)
        }

        if enableDone {
            SetupStepRow(state: .current, title: "Choose a zone", detail: "Used when nothing is playing.")
            zoneChoices(zones)
        } else {
            SetupStepRow(state: .todo, title: "Choose a zone", detail: nil)
        }

        Button("Show Setup Guide", action: actions.showGuide)
            .buttonStyle(.link)
            .font(.system(size: 11))
            .padding(.horizontal, 14)
            .padding(.top, 4)
    }

    private func zoneChoices(_ zones: [ZoneChoice]) -> some View {
        VStack(spacing: 0) {
            ForEach(zones) { zone in
                ZoneChoiceRow(zone: zone) { actions.chooseZone(zone.id) }
            }
        }
        .padding(.horizontal, 5)
        .padding(.top, 2)
    }
}

private struct NoticeBanner<Action: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let message: String
    @ViewBuilder let action: () -> Action

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            action()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.13)))
        .padding(.horizontal, 8)
    }
}

private struct SetupStepRow<Action: View>: View {
    enum State { case done, current, todo }
    let state: State
    let title: String
    let detail: String?
    @ViewBuilder let action: () -> Action

    init(state: State, title: String, detail: String?, @ViewBuilder action: @escaping () -> Action) {
        self.state = state
        self.title = title
        self.detail = detail
        self.action = action
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            mark.alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: state == .current ? .semibold : .regular))
                    .foregroundStyle(state == .todo ? .tertiary : .primary)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                action()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }

    @ViewBuilder private var mark: some View {
        switch state {
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.system(size: 15))
        case .current:
            Circle().strokeBorder(Color.accentColor, lineWidth: 2).frame(width: 15, height: 15)
        case .todo:
            Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1).frame(width: 15, height: 15)
        }
    }
}

extension SetupStepRow where Action == EmptyView {
    init(state: State, title: String, detail: String?) {
        self.init(state: state, title: title, detail: detail) { EmptyView() }
    }
}

// A zone row that highlights like a menu item.
private struct ZoneChoiceRow: View {
    let zone: ZoneChoice
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(zone.name).font(.system(size: 13))
                Spacer(minLength: 6)
                if zone.isPlaying {
                    Text("Playing").font(.system(size: 11)).opacity(0.75)
                }
            }
            .foregroundStyle(isHovered ? Color.white : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 5).fill(isHovered ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(zone.isPlaying ? "Use \(zone.name), playing" : "Use \(zone.name)")
    }
}

// In the menu when every zone is hidden or set to Never.
struct NoZonesShownView: View {
    let openSettings: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("No zones shown").font(.system(size: 13, weight: .semibold))
            HStack(spacing: 4) {
                Text("Choose which zones show in").foregroundStyle(.secondary)
                Button("Settings", action: openSettings).buttonStyle(.link)
            }
            .font(.system(size: 11))
        }
        .padding(.horizontal, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// Measures a notice at the menu's width, so the AppKit menu can make room for it.
@MainActor
func menuNoticeHeight(_ notice: MenuNotice) -> CGFloat {
    let host = NSHostingView(rootView: MenuNoticeView(notice: notice, actions: MenuNoticeActions()))
    return ceil(host.fittingSize.height)
}
