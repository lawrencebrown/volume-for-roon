import Cocoa
import SwiftUI

// ── Journey simulator ───────────────────────────────────────────────────────
// Open with:  open -n "/Applications/Volume for Roon.app" --args --simulate
// It stands in for Roon and the helper, so every setup journey and problem
// state can be walked through in the real windows and menu. Nothing it does
// reaches the real helper, Roon, the login item or saved settings.

@MainActor
final class JourneySimulator: ObservableObject {
    enum Journey: String, CaseIterable, Identifiable {
        case happyPath, notFound, closesEarly, roonGoesAway, disabledInRoon, zoneRemoved

        var id: String { rawValue }

        var title: String {
            switch self {
            case .happyPath: return "First run: everything works"
            case .notFound: return "First run: Roon not found, then fixed"
            case .closesEarly: return "First run: setup window closed early"
            case .roonGoesAway: return "After setup: Roon goes away"
            case .disabledInRoon: return "After setup: turned off in Roon"
            case .zoneRemoved: return "After setup: zone removed"
            }
        }

        var detail: String {
            switch self {
            case .happyPath:
                return "Click through the setup window. Roon is found 2 s after Continue and enables itself 5 s later (or sooner if you click Open Roon)."
            case .notFound:
                return "The first search fails after 5 s, as with Don’t Allow or Roon closed. Try Again finds Roon."
            case .closesEarly:
                return "Close the setup window at any step. The menu shows the checklist; Roon only enables after Open Roon."
            case .roonGoesAway:
                return "Starts set up. After 3 s the Core disappears. Try Again in the menu brings it back."
            case .disabledInRoon:
                return "Starts set up. After 3 s the extension is disabled in Roon. Open Roon re-enables it after 3 s."
            case .zoneRemoved:
                return "Starts set up. After 3 s Living Room disappears. Pick another zone in the menu."
            }
        }

        var isFirstRun: Bool { self == .happyPath || self == .notFound || self == .closesEarly }
    }

    struct Zone {
        let id: String
        let name: String
        let isPlaying: Bool
        let track: String
        let artist: String
    }

    static let allZones = [
        Zone(id: "sim-living-room", name: "Living Room", isPlaying: true, track: "Pink Moon", artist: "Nick Drake"),
        Zone(id: "sim-office", name: "Office", isPlaying: false, track: "", artist: ""),
        Zone(id: "sim-kitchen", name: "Kitchen", isPlaying: false, track: "", artist: ""),
    ]

    @Published private(set) var journey: Journey = .happyPath
    @Published private(set) var events: [String] = []

    // Called after anything changes, so the menu and windows update at once.
    var onChange: (() -> Void)?
    var onStartJourney: ((Journey) -> Void)?

    // Roon's side of things.
    var discoveryStarted = false
    var coresFound = 0
    var paired = false
    var everPaired = false
    var searchTimedOut = false
    var unpairedSince: Date?
    var zones = allZones
    var selectedZoneID: String?
    var selectedZoneName: String?
    var openAtLogin = false
    let coreName = "Studio Mac"

    private var failedSearchesLeft = 0
    private var enablesWithoutOpeningRoon = true
    private var timers: [Task<Void, Never>] = []

    // MARK: Journeys

    func start(_ journey: Journey) {
        self.journey = journey
        events.removeAll()
        resetRoon()
        switch journey {
        case .happyPath:
            break
        case .notFound:
            failedSearchesLeft = 1
        case .closesEarly:
            enablesWithoutOpeningRoon = false
        case .roonGoesAway, .disabledInRoon, .zoneRemoved:
            setUpAlready()
            after(3) { [weak self] in
                guard let self else { return }
                switch journey {
                case .roonGoesAway: self.roonGoesAway()
                case .disabledInRoon: self.turnOffInRoon()
                default: self.removeSelectedZone()
                }
            }
        }
        record("Started: \(journey.title)")
        onStartJourney?(journey)
        changed()
    }

    func resetRoon() {
        timers.forEach { $0.cancel() }
        timers.removeAll()
        discoveryStarted = false
        coresFound = 0
        paired = false
        everPaired = false
        searchTimedOut = false
        unpairedSince = nil
        zones = Self.allZones
        selectedZoneID = nil
        selectedZoneName = nil
        openAtLogin = false
        failedSearchesLeft = 0
        enablesWithoutOpeningRoon = true
    }

    func setUpAlready() {
        discoveryStarted = true
        coresFound = 1
        paired = true
        everPaired = true
        selectedZoneID = Self.allZones[0].id
        selectedZoneName = Self.allZones[0].name
    }

    // MARK: Roon events

    func roonFound() {
        guard !paired else { return }
        coresFound = 1
        searchTimedOut = false
        record("Roon found “\(coreName)”")
        if everPaired {
            // Roon remembers the extension, so it reconnects without asking.
            after(1) { [weak self] in self?.enableInRoon() }
        } else if enablesWithoutOpeningRoon {
            after(5) { [weak self] in self?.enableInRoon() }
        }
        changed()
    }

    func enableInRoon() {
        guard !paired else { return }
        discoveryStarted = true
        coresFound = 1
        paired = true
        everPaired = true
        searchTimedOut = false
        unpairedSince = nil
        record("Enabled in Roon")
        changed()
    }

    func roonGoesAway() {
        paired = false
        coresFound = 0
        // Back-dated so the menu shows the problem now instead of after 15 s.
        unpairedSince = Date().addingTimeInterval(-TimeInterval(MenuNotice.unreachableDelay + 60))
        record("Roon went away")
        changed()
    }

    func turnOffInRoon() {
        paired = false
        coresFound = 1
        unpairedSince = Date().addingTimeInterval(-TimeInterval(MenuNotice.disabledDelay + 1))
        record("Turned off in Roon")
        changed()
    }

    func removeSelectedZone() {
        guard let selectedZoneID else { return }
        zones.removeAll { $0.id == selectedZoneID }
        record("Removed \(selectedZoneName ?? "the zone")")
        changed()
    }

    func restoreZones() {
        zones = Self.allZones
        record("Restored all zones")
        changed()
    }

    func userOpenedRoon() {
        record("Opened Roon")
        guard !paired, coresFound > 0 else { return }
        after(3) { [weak self] in self?.enableInRoon() }
    }

    func record(_ event: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        events.insert("\(time)  \(event)", at: 0)
        if events.count > 12 { events.removeLast() }
    }

    private func after(_ seconds: Double, _ action: @escaping @MainActor () -> Void) {
        timers.append(Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            action()
        })
    }

    private func changed() {
        objectWillChange.send()
        onChange?()
    }

    // MARK: The helper's side

    func handle(_ path: String, body: [String: Any]) -> [String: Any]? {
        switch path {
        case "/discovery/start":
            discoveryStarted = true
            searchTimedOut = false
            if !paired {
                unpairedSince = Date()
                record("Searching for Roon")
                if failedSearchesLeft > 0 {
                    failedSearchesLeft -= 1
                    after(5) { [weak self] in
                        guard let self, !self.paired, self.coresFound == 0 else { return }
                        self.searchTimedOut = true
                        self.record("Search timed out")
                        self.changed()
                    }
                } else {
                    after(2) { [weak self] in self?.roonFound() }
                }
            }
            changed()
            return ["ok": true, "discovery_started": true]
        case "/settings":
            if body.keys.contains("selectedZoneId") {
                selectedZoneID = body["selectedZoneId"] as? String
                selectedZoneName = body["selectedZoneName"] as? String
                record("Chose \(selectedZoneName ?? "a zone")")
            }
            if let value = body["openAtLogin"] as? Bool {
                openAtLogin = value
                record("Open at login \(value ? "on" : "off")")
            }
            changed()
            return ["ok": true]
        default:
            return ["ok": true]
        }
    }

    func statusPayload() -> [String: Any] {
        let selected = paired ? zones.first { $0.id == selectedZoneID } : nil
        let hasChoice = selectedZoneID != nil || selectedZoneName != nil
        let playing = paired ? zones.filter(\.isPlaying) : []
        var selectedZone: [String: Any] = ["display_name": selectedZoneName ?? "", "found": selected != nil]
        if let selected { selectedZone = zoneDictionary(selected) }
        return [
            "ok": paired && selected != nil,
            "paired": paired,
            "discovery_started": discoveryStarted,
            "cores_found": coresFound,
            "core_name": paired ? coreName : NSNull(),
            "discovered_core_name": coresFound > 0 ? coreName : NSNull(),
            "unpaired_seconds": !paired && unpairedSince != nil ? Int(Date().timeIntervalSince(unpairedSince!)) : NSNull(),
            "ever_paired": everPaired,
            "selected_zone": selectedZone,
            "playing_zone_count": playing.count,
            "playing_zones": playing.map(zoneDictionary),
            "available_zones": paired ? zones.map(zoneDictionary) : [],
            "settings": [
                "selectedZoneId": selectedZoneID ?? NSNull(),
                "selectedZoneName": selectedZoneName ?? NSNull(),
                "openAtLogin": openAtLogin,
                "volumeStep": 5,
                "searchStreaming": false,
            ] as [String: Any],
            "setup_needed": [
                "roonAuthorization": !paired,
                "roonNotFound": !paired && coresFound == 0 && searchTimedOut,
                "zoneSelection": !hasChoice,
                "zoneMissing": paired && hasChoice && selected == nil,
            ],
        ]
    }

    private func zoneDictionary(_ zone: Zone) -> [String: Any] {
        [
            "zone_id": zone.id,
            "display_name": zone.name,
            "state": zone.isPlaying ? "playing" : "stopped",
            "has_volume": true,
            "volume": 42,
            "volume_type": "number",
            "volume_min": 0,
            "volume_max": 100,
            "is_muted": false,
            "track": zone.track,
            "artist": zone.artist,
            "is_default": false,
        ]
    }
}

// ── Simulator windows ───────────────────────────────────────────────────────

@MainActor
final class JourneySimulatorWindows {
    let simulator: JourneySimulator
    private let controlWindow: NSWindow
    private let previewWindow: NSPanel
    private let previewMaterial = NSVisualEffectView()
    private let makePreview: () -> NSView

    init(simulator: JourneySimulator, makePreview: @escaping () -> NSView) {
        self.simulator = simulator
        self.makePreview = makePreview

        controlWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        controlWindow.title = "Journey Simulator"
        controlWindow.isReleasedWhenClosed = false
        controlWindow.contentView = NSHostingView(rootView: JourneySimulatorView(simulator: simulator))

        previewWindow = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 300),
            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        previewWindow.title = "Menu (live)"
        previewWindow.isReleasedWhenClosed = false
        previewWindow.hidesOnDeactivate = false
        previewMaterial.material = .menu
        previewMaterial.blendingMode = .behindWindow
        previewMaterial.state = .active
        previewWindow.contentView = previewMaterial
    }

    func show() {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        controlWindow.setFrameTopLeftPoint(NSPoint(x: screen.minX + 40, y: screen.maxY - 40))
        controlWindow.makeKeyAndOrderFront(nil)
        updatePreview()
        previewWindow.setFrameTopLeftPoint(NSPoint(x: screen.maxX - 360, y: screen.maxY - 40))
        previewWindow.orderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // Rebuilds the menu picture from the same code as the real menu.
    func updatePreview() {
        let content = makePreview()
        previewMaterial.subviews.forEach { $0.removeFromSuperview() }
        previewMaterial.frame = NSRect(origin: .zero, size: content.frame.size)
        content.frame.origin = .zero
        previewMaterial.addSubview(content)
        let top = previewWindow.frame.maxY
        var frame = previewWindow.frameRect(forContentRect: NSRect(origin: .zero, size: content.frame.size))
        frame.origin = NSPoint(x: previewWindow.frame.minX, y: top - frame.height)
        previewWindow.setFrame(frame, display: true)
    }
}

private struct JourneySimulatorView: View {
    @ObservedObject var simulator: JourneySimulator

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pick a journey. The setup window, the menu bar icon and the live menu on the right all run on simulated Roon events. The real Roon and settings are not touched.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 6) {
                ForEach(JourneySimulator.Journey.allCases) { journey in
                    Button {
                        simulator.start(journey)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(journey.title).fontWeight(.semibold)
                                Spacer()
                                if simulator.journey == journey {
                                    Image(systemName: "play.circle.fill").foregroundStyle(Color.accentColor)
                                }
                            }
                            Text(journey.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(simulator.journey == journey ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("Roon events").font(.headline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                Button("Roon found") { simulator.roonFound() }
                Button("Enable in Roon") { simulator.enableInRoon() }
                Button("Roon goes away") { simulator.roonGoesAway() }
                Button("Turn off in Roon") { simulator.turnOffInRoon() }
                Button("Remove chosen zone") { simulator.removeSelectedZone() }
                Button("Restore zones") { simulator.restoreZones() }
            }
            .controlSize(.small)

            Text("What happened").font(.headline)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(simulator.events, id: \.self) { event in
                    Text(event).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(18)
        .frame(width: 420, height: 640, alignment: .top)
    }
}

// ── Picture export ──────────────────────────────────────────────────────────
// open -n "/Applications/Volume for Roon.app" --args --simulate-export <folder>
// Saves a PNG of every setup step and menu state, then quits.

@MainActor
enum JourneyExport {
    static func run(to folder: URL, simulator: JourneySimulator,
                    ingest: @escaping ([String: Any]) -> Void,
                    menu: @escaping () -> NSView,
                    menuBarImage: NSImage?) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = SetupGuideModel()
        model.advancesAutomatically = false
        model.menuBarImage = menuBarImage
        // The real setup window, kept invisible. Saving its frame view includes the
        // title bar, so each picture is the window at its true size.
        let guideWindow = SetupGuideWindowController.makeWindow(model: model)
        guideWindow.alphaValue = 0
        // Active, as people see it: blue default button, coloured window buttons.
        NSApp.activate(ignoringOtherApps: true)
        guideWindow.makeKeyAndOrderFront(nil)

        typealias Shot = (name: String, roon: (JourneySimulator) -> Void, guide: ((SetupGuideModel) -> Void)?, completed: Bool)
        let living = JourneySimulator.allZones[0].id
        let shots: [Shot] = [
            ("A1-welcome", { _ in }, { $0.step = .welcome }, false),
            ("A2-find", { _ in }, { $0.step = .find }, false),
            ("A2b-searching", { $0.discoveryStarted = true }, { $0.step = .find; $0.hasAskedToSearch = true }, false),
            ("A2c-found", { $0.discoveryStarted = true; $0.coresFound = 1 },
             { $0.step = .find; $0.hasAskedToSearch = true; $0.confirmation = .found }, false),
            ("A2d-not-found", { $0.discoveryStarted = true; $0.searchTimedOut = true },
             { $0.step = .find; $0.hasAskedToSearch = true }, false),
            ("A3-enable", { $0.discoveryStarted = true; $0.coresFound = 1 }, { $0.step = .enable }, false),
            ("A3b-connected", { $0.discoveryStarted = true; $0.enableInRoon() },
             { $0.step = .enable; $0.confirmation = .connected }, false),
            ("A4-zone", { $0.enableInRoon() }, { $0.step = .zone; $0.zoneID = living }, false),
            ("A5-done", { $0.setUpAlready() }, { $0.step = .done }, false),
            ("A5b-done-icon-hidden", { $0.setUpAlready() }, { $0.step = .done; $0.isMenuBarIconHidden = true }, false),
            ("B1-menu-find", { _ in }, nil, false),
            ("B1b-menu-searching", { $0.discoveryStarted = true; $0.unpairedSince = Date() }, nil, false),
            ("B1c-menu-not-found", { $0.discoveryStarted = true; $0.searchTimedOut = true }, nil, false),
            ("B1d-menu-enable", { $0.discoveryStarted = true; $0.coresFound = 1 }, nil, false),
            ("B2-menu-zone", { $0.enableInRoon() }, nil, false),
            ("B3-menu-ready", { $0.setUpAlready() }, nil, true),
            ("P1-menu-unreachable", { $0.setUpAlready(); $0.roonGoesAway() }, nil, true),
            ("P2-menu-disabled", { $0.setUpAlready(); $0.turnOffInRoon() }, nil, true),
            ("P3-menu-zone-missing", { $0.setUpAlready(); $0.removeSelectedZone() }, nil, true),
        ]

        for shot in shots {
            simulator.resetRoon()
            shot.roon(simulator)
            SetupGuide.isCompleted = shot.completed
            let status = simulator.statusPayload()
            if let configure = shot.guide {
                model.reset()
                model.update(RoonStatusSnapshot(status))
                configure(model)
                try? await Task.sleep(nanoseconds: 250_000_000)
                save(guideWindow.contentView!.superview ?? guideWindow.contentView!,
                     to: folder.appendingPathComponent("\(shot.name).png"))
            } else {
                ingest(status)
                let content = menu()
                let window = offscreenWindow(size: content.frame.size)
                content.frame.origin = .zero
                window.contentView?.addSubview(content)
                try? await Task.sleep(nanoseconds: 250_000_000)
                save(window.contentView!, to: folder.appendingPathComponent("\(shot.name).png"))
                window.close()
            }
        }
        guideWindow.close()
    }

    private static func offscreenWindow(size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let background = NSView(frame: NSRect(origin: .zero, size: size))
        background.wantsLayer = true
        background.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        window.contentView = background
        window.alphaValue = 0
        window.orderFrontRegardless()
        return window
    }

    private static func save(_ view: NSView, to url: URL) {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
