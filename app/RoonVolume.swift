import Cocoa
import ServiceManagement
import SwiftUI

private let daemonBaseURL = "http://127.0.0.1:7878"
private let launchAgentLabel = "com.roon-volume.daemon"
private let feedbackAddress = "email@lawrencebrown.eu" // shown in Settings for bugs and ideas
private let daemonTokenPath = "\(NSHomeDirectory())/Library/Application Support/RoonVolume/api-token"
private let showVolumeNumberKey = "ShowVolumeNumberInMenuBar"
private let showMuteControlKey = "ShowMuteControlInMenuBar"
// Previous and next, in the menu and the mini player.
private let showSkipControlsKey = "ShowSkipControls"
private let showRandomAlbumKey = "ShowRandomAlbum"
private let miniPlayerShowsAllZonesKey = "MiniPlayerShowsAllZones"
private let miniPlayerOnAllDesktopsKey = "MiniPlayerOnAllDesktops"
private let hiddenCompactZoneIDsKey = "HiddenCompactZoneIDs"
// Each zone's ZoneShowRule, by identifier. Zones left out show while playing.
private let zoneShowRulesKey = "ZoneShowRules"
// Seconds, from ZoneTiming's choices; -1 for Never.
private let hoverHideDelayKey = "HoverHideDelay"
private let autoHideQuietZonesKey = "AutoHideQuietZones"
private let miniPlayerVisibleKey = "MiniPlayerVisible"
private let miniPlayerZoneIDKey = "MiniPlayerZoneID"
private let appearanceChangedNotification = Notification.Name("RoonVolumeAppearanceChanged")
// Posted when a zone's show rule or Hide changes, by the menu or by Settings.
private let zoneVisibilityChangedNotification = Notification.Name("RoonVolumeZoneVisibilityChanged")

private func storedInt(_ key: String) -> Int? {
    (UserDefaults.standard.object(forKey: key) as? NSNumber)?.intValue
}

func storedZoneVisibility() -> ZoneVisibility {
    ZoneVisibility(
        storedRules: UserDefaults.standard.dictionary(forKey: zoneShowRulesKey) as? [String: String] ?? [:],
        hiddenUntilPlayed: Set(UserDefaults.standard.stringArray(forKey: hiddenCompactZoneIDsKey) ?? []),
        autoHideAfter: ZoneTiming.autoHideAfter(stored: storedInt(autoHideQuietZonesKey))
    )
}

func storedHoverHideDelay() -> Int? {
    ZoneTiming.hoverHideDelay(stored: storedInt(hoverHideDelayKey))
}

func saveZoneVisibility(_ visibility: ZoneVisibility, sender: AnyObject?) {
    UserDefaults.standard.set(visibility.storedRules, forKey: zoneShowRulesKey)
    UserDefaults.standard.set(Array(visibility.hiddenUntilPlayed).sorted(), forKey: hiddenCompactZoneIDsKey)
    NotificationCenter.default.post(name: zoneVisibilityChangedNotification, object: sender)
}
private let compactPlaylistRowHeight: CGFloat = 28
private let compactPlaylistViewportHeight: CGFloat = compactPlaylistRowHeight * 6
private let compactPlaylistHeaderHeight: CGFloat = 22
private let compactPlaylistSearchHeight: CGFloat = 38
private let compactPlaylistAreaHeight: CGFloat = compactPlaylistSearchHeight + compactPlaylistViewportHeight
// The Back row and the "Play In" heading above a Library item's zones.
private let libraryZoneHeaderHeight: CGFloat = 46
private let compactFooterRowHeight: CGFloat = 32
// Open Roon, Mini Player, Library, Random Album (unless turned off) and Settings.
// How long the menu takes to ease to a new size after a change in Settings.
private let menuChangeDuration: TimeInterval = 0.26

private func compactFooterHeight(showsRandomAlbum: Bool) -> CGFloat {
    compactFooterRowHeight * (showsRandomAlbum ? 5 : 4)
}
private let compactFooterBottomInset: CGFloat = 1

private let daemonSession: URLSession = {
    let cfg = URLSessionConfiguration.default
    cfg.timeoutIntervalForRequest = 2
    cfg.timeoutIntervalForResource = 15
    return URLSession(configuration: cfg)
}()

// Percent-encodes one path segment or query value, including / ? # & = and +.
func encodedURLComponent(_ value: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "/?#&=+")
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
}

// The journey simulator stands in for Roon. Launched that way, the app leaves
// the real helper, login item and saved settings alone.
let isSimulatorLaunch = CommandLine.arguments.contains("--simulate")
    || CommandLine.arguments.contains("--simulate-export")

// A request to the helper carrying the private token, which every request but
// /health needs. Nil while simulating.
func daemonURLRequest(_ url: URL, timeout: TimeInterval) -> URLRequest? {
    guard !isSimulatorLaunch else { return nil }
    var request = URLRequest(url: url)
    request.timeoutInterval = timeout
    if let token = try? String(contentsOfFile: daemonTokenPath, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
       !token.isEmpty {
        request.setValue(token, forHTTPHeaderField: "X-Roon-Volume-Token")
    }
    return request
}

func daemonRequest(_ path: String, method: String = "GET", body: [String: Any]? = nil,
                   timeout: TimeInterval = 2) async -> [String: Any]? {
    guard let url = URL(string: "\(daemonBaseURL)\(path)"),
          var request = daemonURLRequest(url, timeout: timeout) else { return nil }
    request.httpMethod = method

    if let body {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    }

    guard let (data, response) = try? await daemonSession.data(for: request),
          let httpResponse = response as? HTTPURLResponse,
          (200..<300).contains(httpResponse.statusCode) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

// Source installations use launchd. The downloadable app owns its helper.
@MainActor
private final class PlaybackService {
    static let shared = PlaybackService()
    private let runtime = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/node")
    private var child: Process?
    private var lifetime: Pipe?

    var usesLaunchAgent: Bool {
        let legacy = NSHomeDirectory() + "/Library/LaunchAgents/" + launchAgentLabel + ".plist"
        return !FileManager.default.isExecutableFile(atPath: runtime.path)
            || FileManager.default.fileExists(atPath: legacy)
    }

    func start() {
        guard !usesLaunchAgent, child?.isRunning != true else { return }
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("daemon/daemon.js") else { return }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = runtime
        // On a fresh install the helper waits for the setup window before it
        // searches, so macOS asks for Local Network access after we explain why.
        process.arguments = ["--jitless", script.path, "--app-managed"]
            + (SetupGuide.isCompleted ? [] : ["--defer-discovery"])
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        // Do not pass NODE_OPTIONS or other inherited variables to the helper.
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        process.standardInput = pipe
        // The helper's messages go to the log the diagnostics report points to.
        let log = Self.logHandle() ?? FileHandle.nullDevice
        process.standardOutput = log
        process.standardError = log
        do {
            try process.run()
            lifetime = pipe
            child = process
        } catch {
            NSLog("Could not start the playback service: %@", error.localizedDescription)
        }
    }

    nonisolated static let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/roon-volume.log")

    private static func logHandle() -> FileHandle? {
        trimLogIfNeeded()
        // Append mode: every write goes to the current end, so the log can be
        // trimmed while the helper is running.
        let descriptor = open(logURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard descriptor >= 0 else { return nil }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    // Once the log passes 1 MB, keep only its last 200 KB, from a line start,
    // so it never grows without limit. Runs at start and then every hour.
    nonisolated static func trimLogIfNeeded() {
        let path = logURL.path
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int,
              size > 1_000_000,
              let handle = FileHandle(forUpdatingAtPath: path) else { return }
        defer { try? handle.close() }
        let keep = 200_000
        try? handle.seek(toOffset: UInt64(size - keep))
        var tail = (try? handle.readToEnd()) ?? Data()
        if let newline = tail.firstIndex(of: UInt8(ascii: "\n")) {
            tail = tail.suffix(from: tail.index(after: newline))
        }
        try? handle.truncate(atOffset: 0)
        try? handle.write(contentsOf: tail)
    }

    func stop() {
        try? lifetime?.fileHandleForWriting.close()
        lifetime = nil
        child = nil
    }
}

func runProcess(_ launchPath: String, _ arguments: [String]) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: launchPath)
    process.arguments = arguments
    do {
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    } catch {
        return false
    }
}

@discardableResult
func setOpenAtLogin(_ enabled: Bool) -> Bool {
    guard !isSimulatorLaunch else { return true }
    let service = SMAppService.mainApp
    do {
        if enabled, service.status != .enabled, service.status != .requiresApproval {
            try service.register()
        } else if !enabled, service.status == .enabled || service.status == .requiresApproval {
            try service.unregister()
        }
        return true
    } catch {
        return false
    }
}

func loginItemStatusDescription() -> String {
    switch SMAppService.mainApp.status {
    case .notRegistered: return "not registered"
    case .enabled: return "enabled"
    case .requiresApproval: return "requires approval"
    case .notFound: return "not found"
    @unknown default: return "unknown"
    }
}

func userDefaultBool(_ key: String, default defaultValue: Bool) -> Bool {
    if UserDefaults.standard.object(forKey: key) == nil { return defaultValue }
    return UserDefaults.standard.bool(forKey: key)
}

func tintedSymbol(_ name: String, configuration: NSImage.SymbolConfiguration, color: NSColor) -> NSImage? {
    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(configuration) else { return nil }
    let image = NSImage(size: symbol.size)
    image.lockFocus()
    symbol.draw(in: NSRect(origin: .zero, size: symbol.size), from: .zero, operation: .sourceOver, fraction: 1)
    color.set()
    NSRect(origin: .zero, size: symbol.size).fill(using: .sourceAtop)
    image.unlockFocus()
    image.isTemplate = false
    return image
}


func drawCutoutText(_ text: String, at point: NSPoint, attributes: [NSAttributedString.Key: Any]) {
    let size = (text as NSString).size(withAttributes: attributes)
    let mask = NSImage(size: size)
    mask.lockFocus()
    NSColor.clear.setFill()
    NSRect(origin: .zero, size: size).fill()
    var maskAttributes = attributes
    maskAttributes[.foregroundColor] = NSColor.white
    (text as NSString).draw(at: .zero, withAttributes: maskAttributes)
    mask.unlockFocus()
    mask.draw(at: point, from: NSRect(origin: .zero, size: size), operation: .destinationOut, fraction: 1.0)
}

enum ControlAction: Int {
    case playPause = 0
    case volumeDown = 1
    case mute = 2
    case volumeUp = 3
    case previous = 4
    case next = 5
}

struct MenuControl {
    let title: String
    let symbol: String
    let action: ControlAction
    var enabled = true
}

private enum PlaybackGrid {
    static let start: CGFloat = 98
    static let diameter: CGFloat = 18
    static let gap: CGFloat = 9
    static let pitch = diameter + gap
    static let volumeFont = NSFont.systemFont(ofSize: 11)

    static func center(_ index: Int) -> CGFloat {
        start + diameter / 2 + CGFloat(index) * pitch
    }
}

struct CompactZoneDisplay {
    let identifier: String
    let name: String
    let track: String
    let artist: String
    let volume: String
    let artwork: NSImage?
    let controlCount: Int
    // dB readings are wider than "100"; reserving room for them keeps plus
    // and the controls after it still while the volume changes.
    var volumeIsDecibels = false

    var volumeWidth: CGFloat {
        ceil((volume as NSString).size(withAttributes: [.font: PlaybackGrid.volumeFont]).width)
    }

    // The volume sits between minus and plus. Its slot is at least as wide
    // as "100", so plus stays put while the volume changes.
    private static let volumePadding: CGFloat = 6
    private static let minimumVolumeSlot = ceil(("100" as NSString).size(withAttributes: [.font: PlaybackGrid.volumeFont]).width)
    private static let minimumDecibelSlot = ceil(("-88.5 dB" as NSString).size(withAttributes: [.font: PlaybackGrid.volumeFont]).width)

    private var volumeSlot: CGFloat {
        max(volumeWidth, volumeIsDecibels ? Self.minimumDecibelSlot : Self.minimumVolumeSlot)
    }

    // The right edge of the transfer arrows, the row's last control.
    var controlsTrailingEdge: CGFloat {
        transferCenter + PlaybackGrid.diameter / 2
    }

    // How far plus and the controls after it move right to make room.
    private var volumeShift: CGFloat {
        volume.isEmpty ? 0 : volumeSlot + Self.volumePadding * 2 - PlaybackGrid.gap
    }

    func controlCenter(_ slot: Int) -> CGFloat {
        PlaybackGrid.center(slot) + (slot >= 1 ? volumeShift : 0)
    }

    var volumeCenter: CGFloat {
        PlaybackGrid.start + PlaybackGrid.diameter + Self.volumePadding + volumeSlot / 2
    }

    // Extra room before the transfer arrows, split by a thin bar, so a click
    // meant for next does not open the transfer list.
    static let transferSpacing: CGFloat = 10

    var transferCenter: CGFloat {
        controlCenter(controlCount) + Self.transferSpacing
    }

    // Halfway between the last playback control and the transfer arrows.
    var transferDividerX: CGFloat {
        let lastEdge = controlCenter(controlCount - 1) + PlaybackGrid.diameter / 2
        return (lastEdge + transferCenter - PlaybackGrid.diameter / 2) / 2
    }

    let pendingText: String?
    let pendingAlpha: CGFloat
    let canHide: Bool
    var canHideUntilPlayed = false
    var showRule = ZoneShowRule.whilePlaying
}

struct CompactPendingStatus {
    var dotCount = 3
    var alpha: CGFloat = 1
    let startedAt = Date()
    var isConfirmed = false
    var isDismissing = false
    var isFailed = false
    var failedAt: Date?
}

func bundledImage(_ name: String) -> NSImage? {
    guard let url = Bundle.main.url(forResource: name, withExtension: "svg"),
          let image = NSImage(contentsOf: url) else { return nil }
    image.isTemplate = false
    return image
}

func bundledTemplateImage(_ name: String) -> NSImage? {
    guard let image = bundledImage(name) else { return nil }
    image.isTemplate = true
    return image
}

func compactFont(_ postScriptName: String, size: CGFloat, fallbackWeight: NSFont.Weight) -> NSFont {
    NSFont(name: postScriptName, size: size) ?? .systemFont(ofSize: size, weight: fallbackWeight)
}

class ZoneControlButton: NSButton {
    var zoneIdentifier = ""
    var controlAction: ControlAction = .playPause
}

class FooterMenuButton: NSButton {
    private static weak var activePointerButton: FooterMenuButton?
    private var isPointerInside = false
    private var pointerTrackingArea: NSTrackingArea?
    var textOriginY: CGFloat = 7
    var hoverInsetX: CGFloat = 5
    var hoverInsetY: CGFloat = 5
    var hoverRadius: CGFloat = 5
    var hoverColor = NSColor.unemphasizedSelectedContentBackgroundColor
    var textColor: NSColor = .labelColor
    var textSize: CGFloat = 13
    var centersTitle = false
    var showsRestingBackground = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        focusRingType = .none
        // The default pressed state dims the whole row to a pale fill. Draw a
        // darker fill instead, as native menu rows do.
        (cell as? NSButtonCell)?.highlightsBy = []
    }

    override var isHighlighted: Bool {
        didSet { if oldValue != isHighlighted { needsDisplay = true } }
    }

    private var busyIndicator: NSProgressIndicator?

    // Keeps the row pressed while its action runs. A spinner appears only if
    // the action is slow, so quick actions do not flash anything.
    var isBusy = false {
        didSet {
            guard oldValue != isBusy else { return }
            needsDisplay = true
            busyIndicator?.removeFromSuperview()
            busyIndicator = nil
            guard isBusy, !centersTitle else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.isBusy, self.busyIndicator == nil else { return }
                let size: CGFloat = 14
                let spinner = NSProgressIndicator(frame: NSRect(
                    x: self.bounds.width - size - 16,
                    y: round((self.bounds.height - size) / 2),
                    width: size,
                    height: size
                ))
                spinner.style = .spinning
                spinner.controlSize = .small
                spinner.startAnimation(nil)
                self.addSubview(spinner)
                self.busyIndicator = spinner
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTrackingArea {
            removeTrackingArea(pointerTrackingArea)
        }
        let trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        pointerTrackingArea = trackingArea
        // No pointer check here: AppKit calls this while the menu is being
        // rebuilt or resized, when the pointer can map onto the wrong row.
        // A rebuilt menu carries its hover over instead; see adoptPointer.
    }

    override func mouseEntered(with event: NSEvent) {
        setPointerInside(true)
    }

    override func mouseExited(with event: NSEvent) {
        setPointerInside(false)
    }

    var isPointerHighlighted: Bool { isPointerInside }

    func setPointerInside(_ isInside: Bool) {
        if isInside {
            if let activeButton = Self.activePointerButton, activeButton !== self {
                activeButton.applyPointerState(false)
            }
            Self.activePointerButton = self
        } else if Self.activePointerButton === self {
            Self.activePointerButton = nil
        }
        applyPointerState(isInside)
    }

    private func applyPointerState(_ isInside: Bool) {
        guard isPointerInside != isInside else { return }
        isPointerInside = isInside
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let hoverRect = NSRect(
            x: hoverInsetX,
            y: hoverInsetY,
            width: max(0, bounds.width - hoverInsetX * 2),
            height: max(0, bounds.height - hoverInsetY * 2)
        )
        if showsRestingBackground {
            NSColor.unemphasizedSelectedContentBackgroundColor.withAlphaComponent(0.45).setFill()
            NSBezierPath(
                roundedRect: hoverRect,
                xRadius: hoverRadius,
                yRadius: hoverRadius
            ).fill()
        }
        if (isPointerInside || isHighlighted || isBusy) && isEnabled {
            let hoverPath = NSBezierPath(roundedRect: hoverRect, xRadius: hoverRadius, yRadius: hoverRadius)
            hoverColor.setFill()
            hoverPath.fill()
            if isHighlighted || isBusy {
                NSColor.labelColor.withAlphaComponent(0.08).setFill()
                hoverPath.fill()
            }
        }
        drawRowContent()
        fadeAtScrolledEdges()
    }

    // Inside the playlist list, erase this row's pixels with a gradient near a
    // scrolled edge. Each row fades itself, so the menu's vibrancy still applies.
    private func fadeAtScrolledEdges() {
        guard let scrollView = enclosingScrollView as? PlaylistScrollView,
              scrollView.showsTopFade || scrollView.showsBottomFade else { return }
        let clipView = scrollView.contentView
        let viewport = convert(clipView.bounds, from: clipView)
        let fadeHeight = PlaylistScrollView.fadeHeight
        // In local coordinates, the visual top edge is minY when flipped.
        let topEdge = isFlipped ? viewport.minY : viewport.maxY
        let bottomEdge = isFlipped ? viewport.maxY : viewport.minY
        let inward: CGFloat = isFlipped ? 1 : -1
        guard let gradient = NSGradient(starting: .black, ending: .clear) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.compositingOperation = .destinationOut
        if scrollView.showsTopFade {
            gradient.draw(
                from: NSPoint(x: 0, y: topEdge),
                to: NSPoint(x: 0, y: topEdge + inward * fadeHeight),
                options: [.drawsBeforeStartingLocation]
            )
        }
        if scrollView.showsBottomFade {
            gradient.draw(
                from: NSPoint(x: 0, y: bottomEdge),
                to: NSPoint(x: 0, y: bottomEdge - inward * fadeHeight),
                options: [.drawsBeforeStartingLocation]
            )
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    func drawRowContent() {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: textSize, weight: .regular),
            .foregroundColor: isEnabled ? textColor : NSColor.tertiaryLabelColor,
        ]
        let text = title as NSString
        let textX = centersTitle ? round((bounds.width - text.size(withAttributes: attributes).width) / 2) : 15
        text.draw(at: NSPoint(x: textX, y: textOriginY), withAttributes: attributes)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class OutputMenuButton: FooterMenuButton {
    override var allowsVibrancy: Bool { false }
    var isCurrent = false
    var symbolName = "hifispeaker.fill"

    override func drawRowContent() {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (title as NSString).draw(in: NSRect(x: 49, y: 8, width: bounds.width - 65, height: 17),
                                 withAttributes: [.font: NSFont.systemFont(ofSize: 13),
                                                  .foregroundColor: NSColor.labelColor,
                                                  .paragraphStyle: style])
    }

    private let badge = CALayer()

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { installIcon() }
        needsDisplay = true
    }

    func installIcon() {
        badge.sublayers = nil
        badge.frame = CGRect(x: 15, y: 3, width: 26, height: 26)
        badge.cornerRadius = 13
        badge.backgroundColor = (isCurrent ? NSColor.systemBlue : NSColor.labelColor.withAlphaComponent(0.18)).cgColor
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        if let icon = tintedSymbol(symbolName, configuration: configuration, color: isCurrent ? .white : .labelColor) {
            let glyph = CALayer()
            glyph.frame = CGRect(x: (26 - icon.size.width) / 2, y: (26 - icon.size.height) / 2,
                                 width: icon.size.width, height: icon.size.height)
            glyph.contents = icon
            glyph.contentsScale = window?.backingScaleFactor ?? 2
            badge.addSublayer(glyph)
        }
        wantsLayer = true
        if badge.superlayer == nil { layer?.addSublayer(badge) }
    }

    static func symbol(for name: String) -> String {
        let name = name.lowercased()
        if name.contains("+") { return "hifispeaker.2.fill" }
        if name.contains("macbook") { return "laptopcomputer" }
        if name.contains("mac mini") { return "macmini.fill" }
        if name.contains("imac") { return "desktopcomputer" }
        if name.contains("headphones") { return "headphones" }
        return "hifispeaker.fill"
    }
}

struct LibrarySearchResult {
    let source: String
    let section: String
    let index: Int
    let title: String
    let subtitle: String
    let imageKey: String?

}

// The top of a Library item's zone list: a blue chevron and the item's name.
// A click goes back to the Library list.
final class LibraryBackButton: FooterMenuButton {
    override func drawRowContent() {
        let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        if let chevron = tintedSymbol("chevron.left", configuration: configuration, color: .controlAccentColor) {
            chevron.draw(in: NSRect(x: 15, y: round((bounds.height - chevron.size.height) / 2),
                                    width: chevron.size.width, height: chevron.size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (title as NSString).draw(
            with: NSRect(x: 31, y: round((bounds.height - 17) / 2), width: max(0, bounds.width - 46), height: 17),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                         .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
        )
    }
}

// A Library row: a playlist or a search result. A click plays it in the
// zone the menu controls. While the row is highlighted, a speaker arrow at its end
// slides in the list of zones to play it in instead.
class PlaylistMenuButton: FooterMenuButton {
    var playlistTitle = ""
    var searchResult: LibrarySearchResult?
    var onChooseZone: ((PlaylistMenuButton) -> Void)?

    static let moreWidth: CGFloat = 28

    var moreRect: NSRect {
        NSRect(x: bounds.width - 12 - Self.moreWidth, y: round((bounds.height - 18) / 2),
               width: Self.moreWidth, height: 18)
    }

    // Room kept at the end of the text, hovered or not, so titles do not
    // shift when the speaker arrow appears.
    var textTrailingInset: CGFloat {
        onChooseZone == nil ? 15 : bounds.width - moreRect.minX + 4
    }

    private var showsMore: Bool {
        onChooseZone != nil && isEnabled && !isBusy && (isPointerHighlighted || isHighlighted)
    }

    func drawMoreButton() {
        guard showsMore else { return }
        // A speaker and an arrow: this opens the zones to play in, to the right.
        let speaker = tintedSymbol("hifispeaker.fill", configuration: .init(pointSize: 11, weight: .regular),
                                   color: .secondaryLabelColor)
        let arrow = tintedSymbol("chevron.right", configuration: .init(pointSize: 9, weight: .bold),
                                 color: .secondaryLabelColor)
        guard let speaker, let arrow else { return }
        let rect = moreRect
        let gap: CGFloat = 4
        // Centre on the title's capital letters, not the row, which sits lower.
        let font = NSFont.systemFont(ofSize: textSize)
        let centerY = textOriginY + font.ascender - font.capHeight / 2
        let scale = window?.backingScaleFactor ?? 2
        var x = round(rect.maxX - arrow.size.width - gap - speaker.size.width)
        for icon in [speaker, arrow] {
            icon.draw(in: NSRect(x: x, y: (round((centerY - icon.size.height / 2) * scale) / scale),
                                 width: icon.size.width, height: icon.size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += icon.size.width + gap
        }
    }

    override func drawRowContent() {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (title as NSString).draw(
            with: NSRect(x: 15, y: textOriginY, width: max(0, bounds.width - 15 - textTrailingInset), height: 18),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: NSFont.systemFont(ofSize: textSize),
                         .foregroundColor: isEnabled ? textColor : NSColor.tertiaryLabelColor,
                         .paragraphStyle: style]
        )
        drawMoreButton()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let onChooseZone, isEnabled, moreRect.insetBy(dx: -6, dy: -5).contains(point) {
            onChooseZone(self)
            return
        }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let onChooseZone, isEnabled else { return super.rightMouseDown(with: event) }
        onChooseZone(self)
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let onChooseZone, isEnabled else { return false }
        onChooseZone(self)
        return true
    }
}

// The first letters of an artist's first and last words: "Donato Wharton"
// gives "DW", "Björk" gives "B".
func artistInitials(_ name: String) -> String {
    let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" })
    let letters = [words.first, words.count > 1 ? words.last : nil].compactMap { $0?.first }
    return String(letters).uppercased()
}

// A library search result: a thumbnail, then the title and a dimmer subtitle.
final class SearchResultButton: PlaylistMenuButton {
    var thumbnail: NSImage? {
        didSet { needsDisplay = true }
    }

    override func drawRowContent() {
        let side: CGFloat = 22
        let imageRect = NSRect(x: 15, y: round((bounds.height - side) / 2), width: side, height: side)
        let radius = searchResult?.section == "Artists" ? side / 2 : 4
        let clip = NSBezierPath(roundedRect: imageRect, xRadius: radius, yRadius: radius)
        if let thumbnail {
            NSGraphicsContext.saveGraphicsState()
            clip.addClip()
            thumbnail.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1,
                           respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            clip.fill()
            // An artist without a photo gets their initials, as in Roon.
            if searchResult?.section == "Artists", !(isPointerHighlighted || isHighlighted) {
                let initials = artistInitials(title) as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
                let size = initials.size(withAttributes: attributes)
                initials.draw(at: NSPoint(x: round(imageRect.midX - size.width / 2),
                                          y: round(imageRect.midY - size.height / 2)),
                              withAttributes: attributes)
            }
        }
        // While the row is highlighted, by the pointer or the arrow keys, show
        // what a click does: play, or shuffle for an artist.
        if isPointerHighlighted || isHighlighted {
            NSColor.black.withAlphaComponent(0.45).setFill()
            clip.fill()
            let isArtist = searchResult?.section == "Artists"
            let configuration = NSImage.SymbolConfiguration(pointSize: isArtist ? 9 : 8, weight: .bold)
            if let icon = tintedSymbol(isArtist ? "shuffle" : "play.fill", configuration: configuration, color: .white) {
                icon.draw(in: NSRect(x: round(imageRect.midX - icon.size.width / 2),
                                     y: round(imageRect.midY - icon.size.height / 2),
                                     width: icon.size.width, height: icon.size.height),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }

        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: textSize),
            .foregroundColor: NSColor.labelColor,
        ])
        if let subtitle = searchResult?.subtitle, !subtitle.isEmpty {
            text.append(NSAttributedString(string: "  " + subtitle, attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        let textX = imageRect.maxX + 8
        text.draw(with: NSRect(x: textX, y: textOriginY, width: max(0, bounds.width - textX - textTrailingInset),
                               height: 18),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        drawMoreButton()
    }
}

// A small heading above each group of results. It is a disabled row, so the
// arrow keys skip it and it fades at the scrolled edges like the rows.
final class SearchSectionHeader: FooterMenuButton {
    override func drawRowContent() {
        (title as NSString).draw(at: NSPoint(x: 15, y: 5), withAttributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
    }
}

// Search thumbnails, kept in memory here and on disk by the shared URL cache;
// the daemon marks each image as never changing.
// Used from the main thread only.
final class SearchArtwork {
    static let shared = SearchArtwork()
    private let images = NSCache<NSString, NSImage>()
    private var waiting: [String: [(NSImage) -> Void]] = [:]
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 5
        configuration.urlCache = .shared
        return URLSession(configuration: configuration)
    }()
    static let pixelSize = 44

    func cachedImage(_ key: String) -> NSImage? {
        images.object(forKey: key as NSString)
    }

    // Thumbnails the daemon sent with the results, so rows draw with them.
    func store(base64 encoded: String, for key: String) {
        guard cachedImage(key) == nil,
              let data = Data(base64Encoded: encoded),
              let image = NSImage(data: data) else { return }
        images.setObject(image, forKey: key as NSString)
    }

    func load(_ key: String, completion: @escaping (NSImage) -> Void) {
        if let image = cachedImage(key) { return completion(image) }
        if waiting[key] != nil {
            waiting[key]?.append(completion)
            return
        }
        waiting[key] = [completion]
        Task { @MainActor in
            var image: NSImage?
            // One retry covers a request that raced the daemon's own prefetch.
            for attempt in 0..<2 where image == nil {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 400_000_000) }
                guard let url = URL(string: "\(daemonBaseURL)/image/\(key)?size=\(Self.pixelSize)"),
                      let request = daemonURLRequest(url, timeout: 5),
                      let (data, response) = try? await session.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                image = NSImage(data: data)
            }
            let completions = waiting.removeValue(forKey: key) ?? []
            guard let image else { return }
            images.setObject(image, forKey: key as NSString)
            completions.forEach { $0(image) }
        }
    }
}

// Holds the search field above the playlist rows. It clips its children so
// they stay inside the list while it opens and closes.
final class PlaylistAreaView: NSView {
    weak var searchField: NSSearchField?
    weak var scrollView: PlaylistScrollView?
    // Off while a Library item's zones are shown: the list takes the field's
    // room, and the field moves out of sight but keeps the keyboard.
    var showsSearch = true {
        didSet { resizeSubviews(withOldSize: bounds.size) }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let listHeight = max(0, bounds.height - (showsSearch ? compactPlaylistSearchHeight : 0))
        scrollView?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: listHeight)
        if let searchField {
            // Held at the top, so the area reveals it top first as it opens.
            let fieldHeight = searchField.frame.height
            searchField.frame.origin = NSPoint(x: 10,
                y: showsSearch ? bounds.height - (compactPlaylistSearchHeight + fieldHeight) / 2 : bounds.height + 10)
            searchField.frame.size.width = bounds.width - 20
        }
    }
}

// Takes focus as soon as it is on screen, so typing after opening the list
// goes straight into the search.
final class PlaylistSearchField: NSSearchField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.makeFirstResponder(self)
        currentEditor()?.selectedRange = NSRange(location: stringValue.utf16.count, length: 0)
    }
}

final class FlippedPlaylistView: NSView {
    override var isFlipped: Bool { true }
}

// Tracks which edges are scrolled. The rows draw the fade themselves; a layer
// mask here would cut the rows off from the menu's vibrancy.
final class PlaylistScrollView: NSScrollView {
    static let fadeHeight: CGFloat = 14
    var onScrollOffsetChanged: ((CGFloat) -> Void)?
    private(set) var showsTopFade = false
    private(set) var showsBottomFade = false

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        updateFadeVisibility()
    }

    func updateFadeVisibility() {
        let offset = contentView.bounds.origin.y
        let maxOffset = max(0, (documentView?.bounds.height ?? 0) - contentView.bounds.height)
        showsTopFade = offset > 0.5
        showsBottomFade = offset < maxOffset - 0.5
        // Rows move without redrawing, so redraw them for their new edge fade.
        if let documentView { Self.setNeedsDisplayRecursively(documentView) }
        onScrollOffsetChanged?(offset)
    }

    private static func setNeedsDisplayRecursively(_ view: NSView) {
        view.needsDisplay = true
        view.subviews.forEach(setNeedsDisplayRecursively)
    }
}

private final class SeparatorOverlayView: NSView {
    var drawDividers: (() -> Void)?

    override var allowsVibrancy: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        drawDividers?()
    }
}

final class MenuPopoverContainerView: NSView {
    var zones: [CompactZoneDisplay] = [] {
        didSet {
            needsDisplay = true
            updateMarquee(at: hoverPoint)
            positionTransferButtons()
        }
    }
    var transferButtons: [String: NSButton] = [:]

    // Volume levels just turned on fade in, as the buttons beside them do.
    private var volumeFadeZones: Set<String> = []
    private var volumeFadeStart: TimeInterval = 0
    private var volumeFadeTimer: Timer?

    func fadeInVolumes(of zoneIdentifiers: Set<String>) {
        guard !zoneIdentifiers.isEmpty else { return }
        volumeFadeZones = zoneIdentifiers
        volumeFadeStart = ProcessInfo.processInfo.systemUptime
        volumeFadeTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            if self.volumeFadeProgress >= 1 {
                timer.invalidate()
                self.volumeFadeZones = []
            }
            self.setNeedsDisplay(self.bounds)
        }
        RunLoop.main.add(timer, forMode: .common)
        volumeFadeTimer = timer
    }

    private var volumeFadeProgress: CGFloat {
        min(1, CGFloat((ProcessInfo.processInfo.systemUptime - volumeFadeStart) / menuChangeDuration))
    }

    private func volumeAlpha(for zone: CompactZoneDisplay) -> CGFloat {
        guard volumeFadeZones.contains(zone.identifier) else { return 1 }
        let remaining = 1 - volumeFadeProgress
        return 1 - remaining * remaining * remaining
    }

    override func removeFromSuperview() {
        volumeFadeTimer?.invalidate()
        super.removeFromSuperview()
    }

    func positionTransferButtons() {
        for zone in zones {
            guard let button = transferButtons[zone.identifier] else { continue }
            let x = zone.transferCenter - button.frame.width / 2
            button.frame.origin.x = min(x, bounds.width - button.frame.width - 6)
        }
    }

    var showsPlaylistList = false {
        didSet { needsDisplay = true }
    }
    var showsRandomAlbum = true {
        didSet { needsDisplay = true }
    }
    // Height of Random Album's zone list, between it and Settings.
    var randomAlbumListExtra: CGFloat = 0
    var onHideZone: ((String) -> Void)?
    // A right-click or Control-click on a zone's row: its options menu.
    var onZoneMenu: ((String, NSEvent, NSView) -> Void)?
    var onSetZoneRule: ((String, ZoneShowRule) -> Void)?
    private var hoveredHideZoneIdentifier: String?
    private var panelTrackingArea: NSTrackingArea?

    override var isOpaque: Bool { false }

    // Dividers are drawn in their own vibrant layer with the system separator
    // colour, so they blend with the menu material like the system's own menus.
    private let separators = SeparatorOverlayView()

    override var needsDisplay: Bool {
        didSet { if needsDisplay { separators.needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        separators.frame = bounds
        separators.autoresizingMask = [.width, .height]
        separators.drawDividers = { [weak self] in self?.drawDividers() }
        addSubview(separators)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let panelTrackingArea {
            removeTrackingArea(panelTrackingArea)
        }
        let trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        panelTrackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updatePointer(at: convert(event.locationInWindow, from: nil))
    }

    // A rebuilt menu keeps the hover of the menu it replaces, before it is
    // first drawn: AppKit only tells new rows about the pointer when it next
    // moves, so without this the row under it loses its highlight for a
    // frame after every click that changes the menu. The hover passes to the
    // same row in the same place, by what the row does rather than by where
    // the pointer is, because mid-rebuild the pointer can map onto the wrong
    // row, such as Settings, and light it for a frame.
    func adoptPointer(from previous: MenuPopoverContainerView?) {
        guard let previous else { return }
        if previous.hoveredHideZoneIdentifier != nil {
            hoveredHideZoneIdentifier = previous.hoveredHideZoneIdentifier
            needsDisplay = true
        }
        guard let hovered = previous.footerButtons().first(where: \.isPointerHighlighted) else { return }
        let place = previous.convert(hovered.frame, from: hovered.superview)
        let candidates = footerButtons().filter {
            $0.action == hovered.action && convert($0.frame, from: $0.superview) == place
        }
        // A toggle changes its title, so match on the title only among equals.
        let match = candidates.first(where: { $0.title == hovered.title }) ?? (candidates.count == 1 ? candidates[0] : nil)
        match?.setPointerInside(true)
    }

    private func footerButtons() -> [FooterMenuButton] {
        var buttons: [FooterMenuButton] = []
        func visit(_ view: NSView) {
            for child in view.subviews {
                if let button = child as? FooterMenuButton, !button.isHidden { buttons.append(button) }
                visit(child)
            }
        }
        visit(self)
        return buttons
    }

    private func updatePointer(at point: NSPoint) {
        updateMarquee(at: point)
        let identifier = hideableZone(at: point)?.identifier
        guard hoveredHideZoneIdentifier != identifier else { return }
        hoveredHideZoneIdentifier = identifier
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        updateMarquee(at: nil)
        guard hoveredHideZoneIdentifier != nil else { return }
        hoveredHideZoneIdentifier = nil
        needsDisplay = true
    }

    // The whole row, artwork to controls, above any open output list.
    func zone(at point: NSPoint) -> CompactZoneDisplay? {
        for (index, zone) in zones.enumerated()
        where NSRect(x: 0, y: zoneY(index) - 4, width: bounds.width, height: 86).contains(point) {
            return zone
        }
        return nil
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let zone = zone(at: point), let onZoneMenu else {
            super.rightMouseDown(with: event)
            return
        }
        onZoneMenu(zone.identifier, event, self)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.control), let zone = zone(at: point), let onZoneMenu {
            onZoneMenu(zone.identifier, event, self)
            return
        }
        guard let zone = hideableZone(at: point) else {
            super.mouseDown(with: event)
            return
        }
        onHideZone?(zone.identifier)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // MenuBarExtra supplies the system material behind this transparent view.

        for (index, zone) in zones.enumerated() {
            let rowY = zoneY(index)
            drawZone(zone, at: rowY, showsHideOverlay: hoveredHideZoneIdentifier == zone.identifier)
        }
    }

    fileprivate func drawDividers() {
        let color = NSColor.separatorColor
        for index in zones.indices {
            let rowY = zoneY(index)
            if expandedIndex == index, extraHeight > 0 {
                // Drawn with the other dividers, outside the drawer's animated opacity mask.
                color.withAlphaComponent(color.alphaComponent * min(1, extraHeight / 32)).setFill()
                NSRect(x: 14, y: rowY - 16, width: max(0, bounds.width - 28), height: 1).fill()
            }
            if index < zones.count - 1 {
                color.setFill()
                NSRect(x: 16, y: rowY - 11 - (expandedIndex == index ? extraHeight : 0), width: max(0, bounds.width - 33), height: 1).fill()
            }
        }
        drawFooterDividers()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    weak var drawer: NSView?
    private var fullDrawerHeight: CGFloat?
    private let edgeFade = CAGradientLayer()

    // AppKit measures from the bottom. Keep the footer fixed in these coordinates
    // and move the controls above the drawer with the top edge of the panel.
    func revealDrawer(height: CGFloat) {
        guard let drawer else { return }
        if fullDrawerHeight == nil { fullDrawerHeight = extraHeight }
        let delta = height - extraHeight
        let top = drawer.frame.maxY
        for control in subviews where control !== separators && control !== drawer && control.frame.midY >= top {
            control.frame.origin.y += delta
        }
        extraHeight = height
        frame.size.height += delta
        drawer.frame.size.height = height
        for child in drawer.subviews {
            child.frame.origin.y += delta
        }
        drawer.alphaValue = min(1, height / 60)
        if let fullDrawerHeight, height > 0, height < fullDrawerHeight {
            // Taper the mask near the end so the last row returns to full opacity smoothly.
            let depth = min(14, height, fullDrawerHeight - height)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            edgeFade.frame = drawer.bounds
            edgeFade.startPoint = CGPoint(x: 0.5, y: 0)
            edgeFade.endPoint = CGPoint(x: 0.5, y: depth / height)
            edgeFade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
            drawer.layer?.mask = edgeFade
            CATransaction.commit()
        } else {
            drawer.layer?.mask = nil
        }
        needsDisplay = true
    }

    var expandedIndex: Int?
    var extraHeight: CGFloat = 0

    // The playlist list sits between "Library..." and "Random Album...".
    // Like the drawer, it grows from the footer: rows above it move with the
    // panel's top edge and the rows below it stay put.
    weak var playlistArea: NSView?
    var playlistExtra: CGFloat = 0

    func revealPlaylist(height: CGFloat) {
        guard let playlistArea else { return }
        let delta = height - playlistExtra
        guard delta != 0 else { return }
        let top = playlistArea.frame.maxY
        for control in subviews where control !== separators && control !== playlistArea && control.frame.midY >= top {
            control.frame.origin.y += delta
        }
        playlistExtra = height
        frame.size.height += delta
        // Revealed by its height alone. Fading it would draw it as one flat
        // image, without the menu's see-through background, so the search
        // field would turn plain grey until the fade finished.
        playlistArea.frame.size.height = height
        needsDisplay = true
    }

    // Height of the setup checklist or problem banner above the zones.
    var topInset: CGFloat = 0

    func zoneY(_ index: Int) -> CGFloat {
        let shift = expandedIndex.map { index > $0 ? extraHeight : 0 } ?? 0
        return bounds.height - topInset - 88 - CGFloat(index) * 93 - shift
    }

    private func artworkRect(at index: Int) -> NSRect {
        NSRect(x: 15, y: zoneY(index), width: 72, height: 72)
    }

    private func hideableZone(at point: NSPoint) -> CompactZoneDisplay? {
        for (index, zone) in zones.enumerated()
        where zone.canHide && artworkRect(at: index).contains(point) {
            return zone
        }
        return nil
    }

    private struct NameLine {
        let text: String
        let rect: NSRect
        let font: NSFont
    }

    private func nameLines(_ zone: CompactZoneDisplay, rowY: CGFloat) -> [NameLine] {
        let width = max(0, bounds.width - 98 - 15)
        return [
            NameLine(text: zone.track, rect: NSRect(x: 98, y: rowY + 42, width: width, height: 16),
                     font: .systemFont(ofSize: 12, weight: .semibold)),
            NameLine(text: zone.artist, rect: NSRect(x: 98, y: rowY + 26, width: width, height: 14),
                     font: .systemFont(ofSize: 11))
        ]
    }

    private var hoverPoint: NSPoint?
    private var scrollingLine: NameLine?
    private var scrollStart: TimeInterval = 0
    private var scrollTimer: Timer?

    private func overflowingLine(at point: NSPoint) -> NameLine? {
        for (index, zone) in zones.enumerated() {
            let rowY = zoneY(index)
            for line in nameLines(zone, rowY: rowY) where line.rect.contains(point) {
                let width = (line.text as NSString).size(withAttributes: [.font: line.font]).width
                return width > line.rect.width ? line : nil
            }
        }
        return nil
    }

    private func updateMarquee(at point: NSPoint?) {
        hoverPoint = point
        let next = point.flatMap { overflowingLine(at: $0) }
        guard next?.rect != scrollingLine?.rect || next?.text != scrollingLine?.text else { return }
        scrollTimer?.invalidate()
        scrollTimer = nil
        scrollingLine = next
        needsDisplay = true
        guard let next else { return }

        scrollStart = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            guard self.window?.isVisible == true else {
                self.updateMarquee(at: nil)
                return
            }
            self.setNeedsDisplay(next.rect)
        }
        scrollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func drawName(_ line: NameLine) {
        let text = line.text as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: line.font, .foregroundColor: NSColor.labelColor.withAlphaComponent(1)
        ]
        guard scrollingLine?.rect == line.rect else {
            text.draw(with: line.rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                      attributes: attributes)
            return
        }

        let width = ceil(text.size(withAttributes: attributes).width) + 1
        let distance = max(0, width - line.rect.width)
        let speed: CGFloat = 32
        let elapsed = ProcessInfo.processInfo.systemUptime - scrollStart
        // Pause at both ends so the first and last words are easy to read.
        let phase = elapsed.truncatingRemainder(dividingBy: distance / speed + 2)
        let offset = min(distance, max(0, phase - 0.7) * speed)
        var frame = line.rect
        frame.origin.x -= offset
        frame.size.width = width
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: line.rect).addClip()
        text.draw(with: frame, options: [.usesLineFragmentOrigin], attributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawZone(_ zone: CompactZoneDisplay, at rowY: CGFloat, showsHideOverlay: Bool) {
        let artworkRect = NSRect(x: 15, y: rowY, width: 72, height: 72)
        if let artwork = zone.artwork {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: artworkRect, xRadius: 3, yRadius: 3).addClip()
            artwork.draw(in: artworkRect, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            // A plain tile a shade off the menu, like a picture still loading.
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: artworkRect, xRadius: 3, yRadius: 3).fill()
        }

        if showsHideOverlay {
            drawHideOverlay(in: artworkRect)
        }

        let textX: CGFloat = 98
        let zoneAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(1),
        ]
        let volumeAttributes: [NSAttributedString.Key: Any] = [
            .font: PlaybackGrid.volumeFont,
            .foregroundColor: NSColor.labelColor.withAlphaComponent(volumeAlpha(for: zone)),
        ]

        let zoneName = zone.name.hasSuffix(":") ? zone.name : "\(zone.name):"
        (zoneName as NSString).draw(at: NSPoint(x: textX, y: rowY + 61), withAttributes: zoneAttributes)
        if let pendingText = zone.pendingText {
            let zoneWidth = (zoneName as NSString).size(withAttributes: zoneAttributes).width
            let pendingAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.labelColor.withAlphaComponent(zone.pendingAlpha),
            ]
            (pendingText as NSString).draw(
                at: NSPoint(x: textX + zoneWidth + 6, y: rowY + 62),
                withAttributes: pendingAttributes
            )
        }
        for line in nameLines(zone, rowY: rowY) {
            drawName(line)
        }

        let volumeOrigin = NSPoint(x: zone.volumeCenter - zone.volumeWidth / 2, y: rowY + 2)
        (zone.volume as NSString).draw(at: volumeOrigin, withAttributes: volumeAttributes)

        if zone.controlCount > 0 {
            NSColor.labelColor.withAlphaComponent(0.18).setFill()
            NSRect(x: round(zone.transferDividerX - 0.5), y: rowY + 3, width: 1, height: 12).fill()
        }
    }

    private func drawHideOverlay(in artworkRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: artworkRect, xRadius: 3, yRadius: 3).addClip()
        NSColor.windowBackgroundColor.withAlphaComponent(0.56).setFill()
        artworkRect.fill()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: compactFont("SFProDisplay-Bold", size: 10, fallbackWeight: .bold),
            .foregroundColor: NSColor.labelColor,
            .kern: 0.4,
        ]
        let label = "Hide" as NSString
        let labelSize = label.size(withAttributes: attributes)
        let buttonRect = NSRect(
            x: round(artworkRect.midX - (labelSize.width + 20) / 2),
            y: round(artworkRect.midY - (labelSize.height + 8) / 2),
            width: labelSize.width + 20,
            height: labelSize.height + 8
        )
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(roundedRect: buttonRect, xRadius: 10, yRadius: 10).fill()
        label.draw(at: NSPoint(x: buttonRect.minX + 10, y: buttonRect.minY + 4), withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawFooterDividers() {
        let playlistHeight = showsPlaylistList ? playlistExtra : 0
        let list = randomAlbumListExtra
        let footerHeight = compactFooterHeight(showsRandomAlbum: showsRandomAlbum) + compactFooterBottomInset
            + playlistHeight + list
        NSColor.separatorColor.setFill()
        if !zones.isEmpty || topInset > 0 {
            NSRect(x: 14, y: footerHeight, width: max(0, bounds.width - 28), height: 1).fill()
        }

        let random: CGFloat = showsRandomAlbum ? 1 : 0
        let rowBoundaries: [CGFloat] = [
            compactFooterBottomInset + compactFooterRowHeight,
            compactFooterBottomInset + compactFooterRowHeight * (1 + random) + list,
            compactFooterBottomInset + compactFooterRowHeight * (1 + random) + list + playlistHeight,
            compactFooterBottomInset + compactFooterRowHeight * (2 + random) + list + playlistHeight,
            compactFooterBottomInset + compactFooterRowHeight * (3 + random) + list + playlistHeight,
        ]
        for y in Set(rowBoundaries).sorted() {
            NSRect(x: 14, y: y, width: max(0, bounds.width - 28), height: 1).fill()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// What VoiceOver reads for a zone row, whose text is drawn rather than made of
// views: "Kitchen: Pink Moon by Nick Drake, volume 42". It reads the
// container's current zones, so it stays right as the menu updates in place.
final class ZoneSummaryAccessibilityView: NSView {
    weak var container: MenuPopoverContainerView?
    var zoneIdentifier = ""

    private var zone: CompactZoneDisplay? {
        container?.zones.first { $0.identifier == zoneIdentifier }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override func accessibilityLabel() -> String? {
        guard let zone else { return nil }
        let name = zone.name.hasSuffix(":") ? String(zone.name.dropLast()) : zone.name
        var parts = ["\(name): \(zone.track)" + (zone.artist.isEmpty ? "" : " by \(zone.artist)")]
        if !zone.volume.isEmpty { parts.append("volume \(zone.volume)") }
        if let pending = zone.pendingText { parts.append(pending) }
        return parts.joined(separator: ", ")
    }

    // Hiding a zone is a click on its artwork; offer it to VoiceOver too.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let zone else { return nil }
        var actions: [NSAccessibilityCustomAction] = []
        if zone.canHideUntilPlayed {
            actions.append(NSAccessibilityCustomAction(name: "Hide Until It Plays") { [weak self] in
                guard let self else { return false }
                self.container?.onHideZone?(self.zoneIdentifier)
                return true
            })
        }
        let choices: [(String, ZoneShowRule)] = [
            ("Show When Playing", .whilePlaying), ("Always Show", .always), ("Never Show", .never),
        ]
        for (name, rule) in choices where rule != zone.showRule {
            actions.append(NSAccessibilityCustomAction(name: name) { [weak self] in
                guard let self else { return false }
                self.container?.onSetZoneRule?(self.zoneIdentifier, rule)
                return true
            })
        }
        return actions
    }

    // Clicks pass through to the drawn row underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class MenuSymbolButton: ZoneControlButton {
    override func draw(_ dirtyRect: NSRect) {
        guard controlAction == .volumeDown || controlAction == .volumeUp else {
            super.draw(dirtyRect)
            return
        }
        // A solid disc with the sign cut out, to match the solid speaker and
        // pause symbols. The button has its own layer, so the cut shows the menu.
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        NSColor.labelColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()

        let sign = NSBezierPath()
        sign.lineWidth = 1.8
        sign.lineCapStyle = .round
        sign.move(to: NSPoint(x: center.x - 4, y: center.y))
        sign.line(to: NSPoint(x: center.x + 4, y: center.y))
        if controlAction == .volumeUp {
            sign.move(to: NSPoint(x: center.x, y: center.y - 4))
            sign.line(to: NSPoint(x: center.x, y: center.y + 4))
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.compositingOperation = .destinationOut
        NSColor.black.setStroke()
        sign.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        setButtonType(.momentaryChange)
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        contentTintColor = NSColor.labelColor
        focusRingType = .none
        (cell as? NSButtonCell)?.highlightsBy = []
        wantsLayer = true
    }

    // Dimmed rather than hidden when Roon does not allow the action, such as
    // next on the last track, so the row keeps its shape.
    func setControlEnabled(_ enabled: Bool) {
        isEnabled = enabled
        alphaValue = enabled ? 1 : 0.35
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        setPressedAppearance(true)
        super.mouseDown(with: event)
        setPressedAppearance(false)
    }

    private func setPressedAppearance(_ isPressed: Bool) {
        let scale: CGFloat = isPressed ? 0.96 : 1
        let opacity: CGFloat = isPressed ? 0.72 : 1
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : (isPressed ? 0.05 : 0.1)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = opacity
        }

        guard let layer else { return }
        let animation = CABasicAnimation(keyPath: "transform.scale")
        animation.fromValue = layer.presentation()?.value(forKeyPath: "transform.scale")
            ?? layer.value(forKeyPath: "transform.scale")
        animation.toValue = scale
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "controlPressScale")

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setValue(scale, forKeyPath: "transform.scale")
        CATransaction.commit()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// ── Settings ────────────────────────────────────────────────────────────────

private struct RoonSettingsView: View {
    @ObservedObject var controller: SetupWindowController

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Playback") {
                    Picker(selection: $controller.zoneID) {
                        if !controller.hasSelectedZone {
                            Text(controller.zones.isEmpty ? "No zones available" : "Choose a zone")
                                .tag(controller.zoneID)
                        }
                        ForEach(controller.zones, id: \.identifier) { zone in
                            Text(zone.name).tag(zone.identifier)
                        }
                    } label: {
                        SettingLabel("Default zone", detail: "Used when nothing is playing.")
                    }
                    .pickerStyle(.menu)
                    .disabled(controller.zones.isEmpty)

                    LabeledContent {
                        HStack(spacing: 10) {
                            Slider(value: $controller.volumeStep, in: 1...25, step: 1) {
                                Text("Volume step")
                            }
                            .labelsHidden()
                            .accessibilityValue(stepLabel)
                            .frame(width: 156)
                            Text(stepLabel)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 54, alignment: .trailing)
                                .accessibilityHidden(true)
                        }
                    } label: {
                        SettingLabel("Volume step", detail: "Per press of − or +.")
                    }
                }
                .disabled(!controller.canEdit)

                Section("Menu") {
                    Toggle("Show volume level", isOn: $controller.showVolumeNumber)
                    Toggle("Show mute button", isOn: $controller.showMuteControl)
                    Toggle(isOn: $controller.showSkipControls) {
                        SettingLabel("Show previous and next", detail: "Also in the mini player.")
                    }
                    Toggle("Show Random Album", isOn: $controller.showRandomAlbum)
                }

                Section {
                    ForEach(ShortcutAction.allCases) { action in
                        LabeledContent(action.title) {
                            ShortcutRecorder(action: action, settings: controller.shortcuts)
                        }
                    }
                } header: {
                    Text("Keyboard Shortcuts")
                } footer: {
                    SettingFooter("Work in any app, on the zone the menu bar controls: where music last started, or else your default zone. Use ⌘, ⌥ or ⌃ with a key, or a function key.")
                }
                .onDisappear { controller.shortcuts.stopRecording() }

                Section("Mini Player") {
                    Toggle(isOn: $controller.miniPlayerOnAllDesktops) {
                        SettingLabel("Show on all desktops", detail: "Off keeps it on the desktop where you opened it.")
                    }
                }

                Section {
                    if controller.zones.isEmpty {
                        Text("Your zones appear here once Volume for Roon connects to Roon.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(controller.zonesByName, id: \.identifier) { zone in
                        ZoneShowRow(controller: controller, zone: zone)
                    }
                    Picker(selection: $controller.miniPlayerShowsAllZones) {
                        Text("Same as the menu").tag(false)
                        Text("All zones").tag(true)
                    } label: {
                        SettingLabel("Mini player", detail: "All zones still leaves out those set to Never.")
                    }
                    .pickerStyle(.menu)
                } header: {
                    Text("Zones to Show")
                } footer: {
                    SettingFooter("For the menu and the mini player. You can also right-click a zone in the menu.")
                }

                Section {
                    Picker(selection: $controller.autoHideAfter) {
                        ForEach(ZoneTiming.autoHideChoices, id: \.seconds) { choice in
                            Text(choice.title).tag(choice.seconds)
                        }
                    } label: {
                        SettingLabel("Hide automatically", detail: "For zones shown when playing.")
                    }
                    .pickerStyle(.menu)
                    Picker(selection: $controller.hoverHideDelay) {
                        ForEach(ZoneTiming.hoverHideChoices, id: \.seconds) { choice in
                            Text(choice.title).tag(choice.seconds)
                        }
                    } label: {
                        SettingLabel("Show Hide on hover", detail: "A button over the zone’s artwork.")
                    }
                    .pickerStyle(.menu)
                } header: {
                    Text("Hiding Quiet Zones")
                } footer: {
                    SettingFooter("A hidden zone comes back when music plays there again.")
                }

                Section("Library Search") {
                    Toggle(isOn: $controller.searchStreaming) {
                        SettingLabel("Include streaming services", detail: "Such as Qobuz or TIDAL, if linked to Roon.")
                    }
                    .disabled(!controller.canEdit)
                }

                Section("General") {
                    Toggle("Open at login", isOn: $controller.openAtLogin)
                        .disabled(!controller.canEdit)
                }

                Section {
                    Toggle(isOn: $controller.checksForUpdates) {
                        SettingLabel("Check for updates automatically", detail: "Once a day, from GitHub. Sends no personal data.")
                    }
                    LabeledContent("Version \(controller.appVersion)") {
                        Button("Check Now", action: controller.checkForUpdates)
                            .accessibilityLabel("Check for Updates Now")
                    }
                } header: {
                    Text("Updates")
                }
                .disabled(!controller.canCheckForUpdates)

                Section("Connection") {
                    LabeledContent("Roon", value: controller.connection)
                    if let detail = controller.connectionDetail {
                        Text(detail)
                            .foregroundStyle(.secondary)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        Button("Setup Guide…") { controller.onShowGuide?() }
                        Spacer(minLength: 0)
                        Button("Check Connection") { controller.refresh(manual: true) }
                            .disabled(controller.isRefreshing)
                        Button("Copy Diagnostics", action: controller.copyDiagnostics)
                    }
                    .buttonStyle(.bordered)
                    .disabled(controller.isSaving || controller.isRestarting)
                }

                // An address to copy rather than a mailto link, which would open
                // Mail even for people who use webmail.
                Section {
                    LabeledContent("Email") {
                        HStack(spacing: 8) {
                            Text(feedbackAddress)
                                .textSelection(.enabled)
                            Button("Copy", action: controller.copyFeedbackAddress)
                                .buttonStyle(.bordered)
                                .accessibilityLabel("Copy Email Address")
                        }
                    }
                } header: {
                    Text("Feedback")
                } footer: {
                    SettingFooter("Report a bug, ask for a feature or say what you think. For a problem, say which version you have and paste in Copy Diagnostics.")
                }
            }
            .formStyle(.grouped)

            Divider()

            VStack(alignment: .trailing, spacing: 8) {
                if let feedback = controller.feedback {
                    Text(feedback)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Button("Quit Volume for Roon") { NSApp.terminate(nil) }
                        Button("Restart Volume for Roon", action: controller.restart)
                    }
                    .fixedSize()
                    .disabled(controller.isSaving || controller.isRestarting)

                    Spacer(minLength: 8)
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    private var stepLabel: String {
        let count = Int(controller.volumeStep)
        return count == 1 ? "1 step" : "\(count) steps"
    }
}

// A setting's name with a short description under it, as System Settings does.
private struct SettingLabel: View {
    let title: String
    let detail: String

    init(_ title: String, detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SettingFooter: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// One zone in Settings → Zones to Show: its name, a note while it is hidden
// until it plays, and when it shows.
private struct ZoneShowRow: View {
    @ObservedObject var controller: SetupWindowController
    let zone: RoonZoneSnapshot

    var body: some View {
        let identifier = zone.identifier ?? ""
        Picker(selection: Binding(
            get: { controller.zoneVisibility.rule(for: identifier) },
            set: { controller.setZoneShowRule($0, for: identifier) }
        )) {
            ForEach(ZoneShowRule.allCases, id: \.self) { rule in
                Text(rule.title).tag(rule)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(zone.name)
                if controller.zoneVisibility.hiddenUntilPlayed.contains(identifier) {
                    HStack(spacing: 6) {
                        Text("Hidden until it plays")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Show") { controller.showHiddenZone(identifier) }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }
        }
        .pickerStyle(.menu)
        .accessibilityLabel("Show \(zone.name)")
    }
}

@MainActor
// Settings. While the menu is open beside it, it never takes the keyboard:
// the menu closes when another window does, and Settings has no text to
// type, so its switches can change the menu while it stays open.
final class SettingsWindow: NSWindow {
    var allowsKey = true
    override var canBecomeKey: Bool { allowsKey }
}

final class SetupWindowController: NSWindowController, NSWindowDelegate, ObservableObject {
    // Allow room for the grouped rows, connection instructions, and footer feedback.
    private static let preferredContentSize = NSSize(width: 500, height: 660)
    private static let minimumContentSize = NSSize(width: 460, height: 240)

    @Published private(set) var zones: [RoonZoneSnapshot] = []
    @Published var zoneID: String? { didSet { clearFeedbackIfChanged(oldValue != zoneID) } }
    @Published var volumeStep = 5.0 { didSet { clearFeedbackIfChanged(oldValue != volumeStep) } }
    @Published var openAtLogin = false { didSet { clearFeedbackIfChanged(oldValue != openAtLogin) } }
    @Published var searchStreaming = false { didSet { clearFeedbackIfChanged(oldValue != searchStreaming) } }
    @Published var showVolumeNumber = userDefaultBool(showVolumeNumberKey, default: true) {
        didSet { saveAppearance(showVolumeNumber, key: showVolumeNumberKey, previous: oldValue) }
    }
    @Published var showMuteControl = userDefaultBool(showMuteControlKey, default: true) {
        didSet { saveAppearance(showMuteControl, key: showMuteControlKey, previous: oldValue) }
    }
    @Published var showSkipControls = userDefaultBool(showSkipControlsKey, default: true) {
        didSet { saveAppearance(showSkipControls, key: showSkipControlsKey, previous: oldValue) }
    }
    @Published var showRandomAlbum = userDefaultBool(showRandomAlbumKey, default: true) {
        didSet { saveAppearance(showRandomAlbum, key: showRandomAlbumKey, previous: oldValue) }
    }
    let shortcuts = ShortcutSettings()
    @Published var miniPlayerOnAllDesktops = userDefaultBool(miniPlayerOnAllDesktopsKey, default: true) {
        didSet { saveAppearance(miniPlayerOnAllDesktops, key: miniPlayerOnAllDesktopsKey, previous: oldValue) }
    }
    @Published var miniPlayerShowsAllZones = userDefaultBool(miniPlayerShowsAllZonesKey, default: false) {
        didSet { saveAppearance(miniPlayerShowsAllZones, key: miniPlayerShowsAllZonesKey, previous: oldValue) }
    }
    // Sparkle keeps this setting itself.
    @Published var checksForUpdates = AppUpdater.shared.checksAutomatically {
        didSet { AppUpdater.shared.checksAutomatically = checksForUpdates }
    }
    var canCheckForUpdates: Bool { AppUpdater.shared.isRunning }
    var appVersion: String { AppUpdater.shared.currentVersion }

    func checkForUpdates() {
        AppUpdater.shared.checkForUpdates()
    }

    // Applied as soon as it changes, like the Menu Bar switches.
    @Published private(set) var zoneVisibility = storedZoneVisibility()
    private var zoneVisibilityObserver: NSObjectProtocol?
    @Published var hoverHideDelay = storedHoverHideDelay() ?? ZoneTiming.off {
        didSet { saveZoneTiming(hoverHideDelay, key: hoverHideDelayKey, previous: oldValue) }
    }
    @Published var autoHideAfter = storedZoneVisibility().autoHideAfter ?? ZoneTiming.off {
        didSet { saveZoneTiming(autoHideAfter, key: autoHideQuietZonesKey, previous: oldValue) }
    }

    private func saveZoneTiming(_ value: Int, key: String, previous: Int) {
        guard value != previous else { return }
        UserDefaults.standard.set(value, forKey: key)
        zoneVisibility.autoHideAfter = ZoneTiming.autoHideAfter(stored: autoHideAfter)
        NotificationCenter.default.post(name: zoneVisibilityChangedNotification, object: self)
    }

    var zonesByName: [RoonZoneSnapshot] {
        zones.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func setZoneShowRule(_ rule: ZoneShowRule, for identifier: String) {
        guard !identifier.isEmpty else { return }
        zoneVisibility.rules[identifier] = rule == .whilePlaying ? nil : rule
        zoneVisibility.hiddenUntilPlayed.remove(identifier)
        saveZoneVisibility(zoneVisibility, sender: self)
    }

    func showHiddenZone(_ identifier: String) {
        zoneVisibility.hiddenUntilPlayed.remove(identifier)
        saveZoneVisibility(zoneVisibility, sender: self)
    }
    @Published private(set) var connection = "Checking…"
    @Published private(set) var connectionDetail: String?
    @Published private(set) var feedback: String?
    @Published private(set) var canEdit = false
    @Published private(set) var isSaving = false
    @Published private(set) var isRestarting = false
    @Published private(set) var isRefreshing = false

    private var savedZoneID: String?
    private var savedVolumeStep = 5.0
    private var savedOpenAtLogin = false
    private var savedSearchStreaming = false
    private var loginItemNeedsUpdate = false
    private var onSaved: (() -> Void)?
    var onShowGuide: (() -> Void)?
    private var refreshTimer: Timer?

    var hasSelectedZone: Bool {
        zones.contains { $0.identifier == zoneID }
    }

    var canSave: Bool {
        canEdit && !isSaving && !isRestarting && hasChanges
            && (zoneID == savedZoneID || hasSelectedZone)
    }

    private var hasChanges: Bool {
        zoneID != savedZoneID || volumeStep != savedVolumeStep
            || openAtLogin != savedOpenAtLogin || searchStreaming != savedSearchStreaming
            || loginItemNeedsUpdate
    }

    convenience init(onSaved: (() -> Void)? = nil) {
        let window = SettingsWindow(
            contentRect: NSRect(origin: .zero, size: Self.preferredContentSize),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        self.init(window: window)
        self.onSaved = onSaved
        window.title = "Settings"
        window.delegate = self
        window.contentView = NSHostingView(rootView: RoonSettingsView(controller: self))
        // Hide or a right-click choice in the menu while Settings is open.
        zoneVisibilityObserver = NotificationCenter.default.addObserver(
            forName: zoneVisibilityChangedNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let sender = (notification.object as AnyObject?).map(ObjectIdentifier.init)
            Task { @MainActor in
                guard let self, sender != ObjectIdentifier(self) else { return }
                self.zoneVisibility = storedZoneVisibility()
            }
        }
    }

    // True while the menu is open: Settings then leaves the keyboard to it.
    var keepsMenuOpen = false {
        didSet { (window as? SettingsWindow)?.allowsKey = !keepsMenuOpen }
    }

    // Opened from the open menu, Settings goes beside it and leaves it open,
    // so changes to the menu show as they are made.
    func show(on screen: NSScreen?, besideMenu menuFrame: NSRect? = nil) {
        guard let window else { return }
        let wasVisible = window.isVisible
        if let screen = screen ?? NSScreen.main, !wasVisible || menuFrame == nil {
            fitWindow(window, on: screen)
            if let menuFrame { place(window, besideMenu: menuFrame, on: screen) }
        }
        if menuFrame != nil {
            keepsMenuOpen = true
            window.orderFrontRegardless()
        } else {
            keepsMenuOpen = false
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        refresh()
        if refreshTimer == nil {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
    }

    private func fitWindow(_ window: NSWindow, on screen: NSScreen) {
        let visibleFrame = screen.visibleFrame
        let availableFrame = visibleFrame.insetBy(dx: 12, dy: 12)
        let availableContentSize = window.contentRect(forFrameRect: availableFrame).size
        window.contentMinSize = NSSize(
            width: min(Self.minimumContentSize.width, availableContentSize.width),
            height: min(Self.minimumContentSize.height, availableContentSize.height)
        )

        let width = max(window.contentLayoutRect.width, Self.preferredContentSize.width)
        let contentSize = NSSize(
            width: min(width, availableContentSize.width),
            height: min(Self.preferredContentSize.height, availableContentSize.height)
        )
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize))
        frame.origin = NSPoint(
            x: visibleFrame.midX - frame.width / 2,
            y: visibleFrame.midY - frame.height / 2
        )
        window.setFrame(frame, display: false)
    }

    // To the left of the menu, tops level, or to its right if there is no room.
    private func place(_ window: NSWindow, besideMenu menuFrame: NSRect, on screen: NSScreen) {
        let visible = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        var frame = window.frame
        let gap: CGFloat = 12
        if menuFrame.minX - gap - frame.width >= visible.minX {
            frame.origin.x = menuFrame.minX - gap - frame.width
        } else {
            frame.origin.x = min(menuFrame.maxX + gap, visible.maxX - frame.width)
        }
        frame.origin.y = max(visible.minY, min(menuFrame.maxY, visible.maxY) - frame.height)
        window.setFrame(frame, display: false)
    }

    func windowWillClose(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    func refresh(manual: Bool = false) {
        guard !isRefreshing, !isSaving, !isRestarting else { return }
        isRefreshing = true
        if manual { feedback = "Checking connection…" }
        Task {
            defer {
                isRefreshing = false
                if manual, feedback == "Checking connection…" { feedback = nil }
            }
            guard let status = await RoonLink.status() else {
                canEdit = false
                connection = "Unavailable"
                connectionDetail = "Select Restart Volume for Roon to reconnect."
                return
            }
            guard !isSaving, !isRestarting else { return }

            let snapshot = RoonStatusSnapshot(status)
            let settings = status["settings"] as? [String: Any] ?? [:]
            let preserveEdits = hasChanges
            zones = snapshot.availableZones.filter { $0.identifier != nil }
            if !preserveEdits {
                let zone = zones.first { zone in
                    if let saved = settings["selectedZoneId"] as? String, zone.zoneID == saved { return true }
                    if let saved = settings["selectedOutputId"] as? String, zone.outputID == saved { return true }
                    return zone.isDefault
                }
                savedZoneID = zone?.identifier
                savedVolumeStep = (settings["volumeStep"] as? NSNumber)?.doubleValue ?? 5
                savedOpenAtLogin = snapshot.openAtLogin
                savedSearchStreaming = settings["searchStreaming"] as? Bool ?? false
                searchStreaming = savedSearchStreaming
                zoneID = savedZoneID
                volumeStep = savedVolumeStep
                openAtLogin = savedOpenAtLogin
            }
            canEdit = true

            if !snapshot.paired, snapshot.setupNeeded["roonNotFound"] == true {
                connection = "Can't find Roon"
                connectionDetail = "Check that Roon Server is running on this network. Then turn on Volume for Roon in System Settings → Privacy & Security → Local Network, and quit and reopen the app."
            } else if !snapshot.paired {
                connection = "Waiting for Roon"
                connectionDetail = "Check that Roon Server is running. In Roon, go to Settings → Extensions and enable Volume for Roon."
            } else if zones.isEmpty {
                connection = "Waiting for zones"
                connectionDetail = nil
            } else if snapshot.setupNeeded["zoneSelection"] == true || snapshot.setupNeeded["zoneMissing"] == true {
                connection = "Choose a fallback zone"
                connectionDetail = "The fallback zone is used when no zone is playing."
            } else {
                connection = "Controlling \(snapshot.selectedZone.name)"
                connectionDetail = nil
            }
            if manual, feedback == "Checking connection…" { feedback = "Connection checked" }
        }
    }

    func save() {
        if isSaving, hasChanges {
            savesAgain = true
            return
        }
        guard canSave else { return }
        var changes: [String: Any] = [:]
        let selectedZone = zones.first { $0.identifier == zoneID }
        if zoneID != savedZoneID, let selectedZone {
            changes.merge(zoneSelectionChanges(selectedZone)) { _, new in new }
            }
        if volumeStep != savedVolumeStep { changes["volumeStep"] = Int(volumeStep) }
        let updateLoginItem = openAtLogin != savedOpenAtLogin || loginItemNeedsUpdate
        if updateLoginItem { changes["openAtLogin"] = openAtLogin }
        if searchStreaming != savedSearchStreaming { changes["searchStreaming"] = searchStreaming }
        // What this save sends. A change made while it is on its way is
        // still unsaved afterwards, so the next save picks it up.
        let sent = (zoneID: zoneID, volumeStep: volumeStep, openAtLogin: openAtLogin, searchStreaming: searchStreaming)

        isSaving = true
        feedback = nil
        Task {
            defer {
                isSaving = false
                // Something changed while this save was on its way.
                if savesAgain {
                    savesAgain = false
                    save()
                }
            }
            guard await RoonLink.post("/settings", body: changes) != nil else {
                feedback = "Couldn’t save the change. Check the connection and try again."
                return
            }
            savedZoneID = sent.zoneID
            savedVolumeStep = sent.volumeStep
            savedOpenAtLogin = sent.openAtLogin
            savedSearchStreaming = sent.searchStreaming
            loginItemNeedsUpdate = updateLoginItem && !setOpenAtLogin(sent.openAtLogin)
            feedback = loginItemNeedsUpdate
                ? "Allow Volume for Roon in System Settings → General → Login Items."
                : nil
            onSaved?()
        }
    }

    // Settings apply as they change, as in System Settings. A short wait lets
    // a slider drag or a quick run of changes go out as one save.
    private var pendingSave: DispatchWorkItem?
    private var savesAgain = false

    private func clearFeedbackIfChanged(_ changed: Bool) {
        guard changed, hasChanges else { return }
        feedback = nil
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.save() }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func saveAppearance(_ value: Bool, key: String, previous: Bool) {
        guard value != previous else { return }
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: appearanceChangedNotification, object: nil)
    }

    func copyFeedbackAddress() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(feedbackAddress, forType: .string)
        feedback = "Email address copied"
    }

    func copyDiagnostics() {
        Task {
            let status = await daemonRequest("/status") ?? [:]
            let health = await daemonRequest("/health") ?? [:]
            let payload: [String: Any] = ["status": status, "health": health]
            let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .withoutEscapingSlashes])
            let text = data.flatMap { String(data: $0, encoding: .utf8) }?
                .replacingOccurrences(of: NSHomeDirectory(), with: "~") ?? "No diagnostics available"
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            feedback = "Diagnostics copied"
        }
    }

    func restart() {
        guard !isSaving, !isRestarting, !isSimulatorLaunch else { return }
        isRestarting = true
        feedback = "Restarting…"
        Task {
            defer { isRestarting = false }
            let daemonRestarted: Bool
            if PlaybackService.shared.usesLaunchAgent {
                daemonRestarted = await Task.detached {
                    runProcess("/bin/launchctl", ["kickstart", "-k", "gui/\(getuid())/\(launchAgentLabel)"])
                }.value
            } else {
                PlaybackService.shared.stop()
                daemonRestarted = true
            }

            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.activates = false
            var problems: [String] = []
            if !daemonRestarted {
                problems.append("Could not restart the background daemon.")
            }
            do {
                _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
            } catch {
                problems.append("Could not reopen Volume for Roon.")
                feedback = nil
                showRestartError(problems)
                return
            }
            if !problems.isEmpty {
                showRestartError(problems)
            }
            NSApp.terminate(nil)
        }
    }

    private func showRestartError(_ problems: [String]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Restart incomplete"
        alert.informativeText = problems.joined(separator: "\n")
        alert.runModal()
    }
}

// ── App Delegate ─────────────────────────────────────────────────────────────

final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject, NSSearchFieldDelegate {
    @Published var menuBarImage = NSImage(systemSymbolName: "r.circle.fill", accessibilityDescription: "Volume for Roon")!
    @Published var panelRevision = 0
    @Published var statusMessage = "Starting..."
    var isSystemPanelVisible = false
    var setupWindow: SetupWindowController?
    weak var compactPanelContentView: MenuPopoverContainerView?
    var compactDisplayedZoneIDs = Set<String>()
    var compactZonePlayButtons: [String: NSButton] = [:]
    var compactZoneMuteButtons: [String: NSButton] = [:]
    var compactZoneSkipButtons: [String: [ControlAction: MenuSymbolButton]] = [:]
    // Where each zone's controls were placed, so a change that moves them
    // rebuilds the menu instead of drawing the volume over the wrong buttons.
    var compactZoneLayouts: [String: [CGFloat]] = [:]
    var zoneArtworkImages: [String: NSImage] = [:]
    var zoneArtworkKeys: [String: String] = [:]
    var artworkImagesByKey: [String: NSImage] = [:]
    var artworkKeyOrder: [String] = []
    var pendingArtworkKeys: [String: String] = [:]
    // Artwork that could not be loaded, by zone, so it is retried after a while.
    var failedArtworkKeys: [String: (key: String, at: Date)] = [:]
    var controlledZone: RoonZoneSnapshot?
    var playingZones: [RoonZoneSnapshot] = []
    var availableZones: [RoonZoneSnapshot] = []
    var compactZoneOrder: [String] = []
    var compactPendingStatuses: [String: CompactPendingStatus] = [:]
    var songLinkNotices: [String: SongLinkNotice] = [:]
    var compactPlaylists: [String] = []
    var isLoadingCompactPlaylists = false
    var compactPlaylistLoadFailed = false
    var isCompactPlaylistListExpanded = false
    // Random Album's zone list, open below it like the transfer list.
    var isRandomAlbumListExpanded = false
    private var isStartingPlayback = false
    var compactPlaylistScrollOffset: CGFloat = 0
    var compactPlaylistQuery = ""
    private var librarySearchQuery = ""
    private var librarySearchSections: [(title: String, items: [LibrarySearchResult])] = []
    private var isSearchingLibrary = false
    private var librarySearchFailed = false
    private var librarySearchTask: Task<Void, Never>?
    private weak var compactPlaylistScrollView: PlaylistScrollView?
    // The Library item whose zones are shown in place of the list, and where
    // the list was scrolled to, for going back.
    private var libraryZoneItem: (title: String, result: LibrarySearchResult?)?
    private var libraryZoneReturnOffset: CGFloat = 0
    var zoneVisibility = storedZoneVisibility()
    var hoverHideDelay = storedHoverHideDelay()
    var hiddenCompactZoneIDs: Set<String> {
        get { zoneVisibility.hiddenUntilPlayed }
        set { zoneVisibility.hiddenUntilPlayed = newValue }
    }

    private func saveHiddenCompactZoneIDs() {
        guard !isSimulatorLaunch else { return }
        saveZoneVisibility(zoneVisibility, sender: self)
    }
    var compactStatusAnimationTimer: Timer?
    var compactStatusAnimationTick = 0
    var isPendingStatusPollScheduled = false
    var showVolumeNumber = userDefaultBool(showVolumeNumberKey, default: true)
    var showMuteControl = userDefaultBool(showMuteControlKey, default: true)
    var showSkipControls = userDefaultBool(showSkipControlsKey, default: true)
    var showRandomAlbum = userDefaultBool(showRandomAlbumKey, default: true)
    var miniPlayerShowsAllZones = userDefaultBool(miniPlayerShowsAllZonesKey, default: false)
    var miniPlayerOnAllDesktops = userDefaultBool(miniPlayerOnAllDesktopsKey, default: true)
    var pollTimer: Timer?
    var logTrimTimer: Timer?
    var isPolling = false
    var isPollRequestedAgain = false
    var consecutiveStatusFailures = 0
    // Whether the helper is connected to a Roon Server, as last reported.
    var isRoonPaired = false
    var hasRequestedDaemonStart = false
    var hasSyncedOpenAtLogin = false
    var setupGuideController: SetupGuideWindowController?
    var menuNotice: MenuNotice?
    // The notice about Roon itself; an update notice shows only without one.
    var roonMenuNotice: MenuNotice?
    var noticeHeight: CGFloat = 0
    var hasHandledFirstStatus = false
    var isRoonReady = false {
        didSet { if oldValue, !isRoonReady { roonLostAt = Date() } }
    }
    // When Roon was last lost, or when the app opened.
    private var roonLostAt = Date()
    var isMenuBarBadged = false
    var simulatorWindows: JourneySimulatorWindows?
    var miniPlayer: MiniPlayerWindowController?
    // The mini player loads its own, larger copy of the artwork for big windows.
    var miniPlayerArtworkKey: String?
    var miniPlayerArtwork: NSImage?
    var isLoadingMiniPlayerArtwork = false
    var miniPlayerArtworkFailedAt: Date?
    var isMiniPlayerQueueVisible = false
    // Up Next for each zone by zone identifier, kept so a swipe shows the
    // next zone's list at once; with the track each was read for and when.
    var miniPlayerQueues: [String: [MiniPlayerQueueItem]] = [:]
    var miniPlayerQueueTracks: [String: String] = [:]
    var miniPlayerQueueFetchedAt: [String: Date] = [:]
    var fetchingMiniPlayerQueues: Set<String> = []
    var miniPlayerQueueIsCut: [String: Bool] = [:]
    var miniPlayerQueueSeconds: [String: Int] = [:]
    var miniPlayerZoneID = UserDefaults.standard.string(forKey: miniPlayerZoneIDKey)

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--print-login-item-status") {
            print(loginItemStatusDescription())
            NSApp.terminate(nil)
            return
        }
        if CommandLine.arguments.contains("--unregister-login-item") {
            _ = setOpenAtLogin(false)
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--simulate-export"), index + 1 < arguments.count {
            makeMenuBarImage()
            startSimulation(exportTo: URL(fileURLWithPath: arguments[index + 1]))
            return
        }
        if arguments.contains("--simulate") {
            startSimulation(exportTo: nil)
        } else {
            PlaybackService.shared.start()
            AppUpdater.shared.onAvailableVersionChange = { [weak self] _ in
                guard let self else { return }
                self.applyMenuNotice(self.roonMenuNotice)
            }
            AppUpdater.shared.start()
            HotKeyCenter.shared.onAction = { [weak self] action in self?.performShortcut(action) }
            HotKeyCenter.shared.reload()
        }

        makeMenuBarImage()
        if UserDefaults.standard.bool(forKey: miniPlayerVisibleKey), !RoonLink.isSimulating {
            showMiniPlayer()
        }
        pollStatus()
        updatePollInterval()
        // Keep the log in check on Macs that stay on for weeks.
        logTrimTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Task.detached(priority: .background) { PlaybackService.trimLogIfNeeded() }
        }
        logTrimTimer?.tolerance = 600

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appearanceChanged),
            name: appearanceChangedNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(zoneVisibilityChanged(_:)),
            name: zoneVisibilityChangedNotification,
            object: nil
        )
    }

    // A change made in Settings. The menu's own changes are already applied.
    @objc private func zoneVisibilityChanged(_ notification: Notification) {
        guard (notification.object as AnyObject?) !== self, !isSimulatorLaunch else { return }
        zoneVisibility = storedZoneVisibility()
        hoverHideDelay = storedHoverHideDelay()
        rebuildCompactPopoverContentAnimated()
        updateMiniPlayer()
    }

    // Opening the app again from Finder, Spotlight or Launchpad. A menu bar app
    // shows no window of its own, so show what the person is most likely after.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor in
            if !SetupGuide.isCompleted {
                showSetupGuide(resume: true)
            } else if isMenuBarIconHidden {
                showHiddenIconAlert()
            } else {
                openMenuFromMenuBar()
            }
        }
        return false
    }

    @MainActor private func showHiddenIconAlert() {
        let alert = NSAlert()
        alert.messageText = "Volume for Roon is in your menu bar"
        alert.informativeText = "The menu bar is hiding its icon. It may be full, or an app such as Ice or Bartender may have tucked it away. Move the R into view to use it."
        alert.icon = NSApp.applicationIconImage
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func pollStatus() {
        Task { @MainActor in
            guard !self.isPolling else {
                self.isPollRequestedAgain = true
                return
            }
            self.isPolling = true
            defer { self.isPolling = false }

            guard let status = await RoonLink.status() else {
                if let pending = self.awaitingPlayback, Date() >= pending.move.deadline {
                    self.awaitingPlayback = nil
                    self.transferring = false
                    self.pendingTransferTarget = nil
                    self.transferFailed = true
                    self.rebuildCompactPopoverContent()
                }
                self.setStatusMessage("Daemon unavailable")
                self.requestDaemonStartIfNeeded()
                // After a few missed checks, say so instead of showing old state.
                self.consecutiveStatusFailures += 1
                if self.consecutiveStatusFailures >= 3 {
                    self.isRoonReady = false
                    self.applyMenuNotice(.helperUnavailable)
                }
                self.pollAgainIfRequested()
                return
            }
            self.consecutiveStatusFailures = 0
            self.hasRequestedDaemonStart = false
            self.ingestStatus(status)
            self.pollAgainIfRequested()
        }
    }

    // A refresh asked for during a check runs once that check is done, so the
    // result of a click is not lost behind an answer from before it.
    @MainActor private func pollAgainIfRequested() {
        updatePollInterval()
        guard isPollRequestedAgain else { return }
        isPollRequestedAgain = false
        DispatchQueue.main.async { [weak self] in self?.pollStatus() }
    }

    // Check every 3 seconds while someone is looking: the menu, setup or
    // Settings is open, or something is in progress. Otherwise every 15
    // seconds, which is enough for the menu bar badge and saves power.
    // Roon usually connects a few seconds after the app opens, so look every
    // second for it, but only for a minute: it may simply be turned off.
    @MainActor private var desiredPollInterval: TimeInterval {
        if !isRoonReady, SetupGuide.isCompleted, Date().timeIntervalSince(roonLostAt) < 60 { return 1 }
        let isBusy = isSystemPanelVisible
            // The mini player when it can be seen and its zone is playing;
            // paused or covered, nothing on it changes on its own.
            || (miniPlayer?.isOnScreen == true && miniPlayerZone()?.isPlayingOrLoading == true)
            || setupGuideController?.isVisible == true
            || setupWindow?.window?.isVisible == true
            || !SetupGuide.isCompleted
            || transferring
            || awaitingPlayback != nil
            || consecutiveStatusFailures > 0
            || RoonLink.isSimulating
        return isBusy ? 3 : 15
    }

    @MainActor private func updatePollInterval() {
        let interval = desiredPollInterval
        guard pollTimer?.timeInterval != interval else { return }
        pollTimer?.invalidate()
        pollTimer = makePollTimer(interval)
        // Let macOS group the checks with other work, which saves power.
        pollTimer?.tolerance = interval / 3
    }

    // A target and selector, so the timer's block does not capture the delegate.
    private func makePollTimer(_ interval: TimeInterval) -> Timer {
        Timer.scheduledTimer(timeInterval: interval, target: self, selector: #selector(pollTimerFired),
                             userInfo: nil, repeats: true)
    }

    @objc private func pollTimerFired() {
        pollStatus()
    }

    private func setStatusMessage(_ message: String) {
        if statusMessage != message { statusMessage = message }
    }

    @MainActor func ingestStatus(_ status: [String: Any]) {
            let snapshot = RoonStatusSnapshot(status)
            isRoonPaired = snapshot.paired
            if !self.hasSyncedOpenAtLogin {
                if !RoonLink.isSimulating { _ = setOpenAtLogin(snapshot.openAtLogin) }
                self.hasSyncedOpenAtLogin = true
            }
            // A successful command can precede both zone notifications. Keep the
            // current artwork and metadata together until Roon reports the move.
            let finishingMove = self.awaitingPlayback != nil
            if self.transferring {
                guard let pending = self.awaitingPlayback else { return }
                let move = pending.move
                let confirmed = move.isConfirmed(origin: pending.origin, snapshot: snapshot)
                if !confirmed && Date() < move.deadline {
                    self.refreshSoon()
                    return
                }
                if confirmed {
                    let keepsListOpen = self.isSystemPanelVisible && self.transferSource == move.source
                    self.compactZoneOrder = move.replacingSource(in: pending.order)
                    self.hiddenCompactZoneIDs.remove(move.destination)
                    saveHiddenCompactZoneIDs()
                    // Like the system output pickers, keep the list open and move the
                    // current mark. The header and the list update in the same pass.
                    self.transferSource = keepsListOpen ? move.destination : nil
                } else {
                    self.transferFailed = true
                }
                self.awaitingPlayback = nil
                self.transferring = false
                self.pendingTransferTarget = nil
            }
            self.controlledZone = snapshot.selectedZone
            self.playingZones = snapshot.playingZones
            let previousTargets = self.transferTargets.map { [$0.identifier, $0.name, $0.state] }
            self.availableZones = snapshot.availableZones
            self.pruneArtworkCache()
            self.restoreVisibleActiveAndDefaultZones()
            self.updateCompactZoneOrder(transferredFromZoneIDs: snapshot.transferredFromZoneIDs)
            if finishingMove { self.rebuildCompactPopoverContent() }
            if let source = self.transferSource {
                if !self.displayedCompactZones().contains(where: { $0.identifier == source }) {
                    self.transferSource = nil
                    self.rebuildCompactPopoverContent()
                } else if previousTargets != self.transferTargets.map({ [$0.identifier, $0.name, $0.state] }) {
                    self.rebuildCompactPopoverContent()
                }
            }
            self.reconcileCompactPendingStatuses()
            self.setStatusMessage(self.describeStatus(snapshot))
            self.refreshNowPlayingIfNeeded()
            self.updateCompactPopoverVolume()
            self.schedulePendingStatusPollIfNeeded()
            self.updateSetupState(snapshot)
    }

    // ── Setup guide and menu notices ────────────────────────────────────────

    @MainActor private func updateSetupState(_ snapshot: RoonStatusSnapshot) {
        isRoonReady = snapshot.ok
        if !hasHandledFirstStatus {
            hasHandledFirstStatus = true
            if !SetupGuide.isCompleted {
                // People who used an earlier version are already set up.
                if snapshot.everPaired { SetupGuide.isCompleted = true } else { showSetupGuide() }
            }
        }
        // Setup finished from the menu checklist instead of the window.
        if !SetupGuide.isCompleted, snapshot.setupPhase == .ready, setupGuideController?.isVisible != true {
            SetupGuide.isCompleted = true
        }
        applyMenuNotice(MenuNotice.make(for: snapshot, guideCompleted: SetupGuide.isCompleted))
        simulatorWindows?.updatePreview()
    }

    @MainActor private func applyMenuNotice(_ roonNotice: MenuNotice?) {
        roonMenuNotice = roonNotice
        let notice = roonNotice ?? AppUpdater.shared.availableVersion.map { .updateAvailable(version: $0) }
        if notice != menuNotice {
            menuNotice = notice
            noticeHeight = notice.map(menuNoticeHeight) ?? 0
            rebuildCompactPopoverContent()
        }
        if isMenuBarBadged != (notice != nil) {
            isMenuBarBadged = notice != nil
            makeMenuBarImage()
        }
    }

    @MainActor func showSetupGuide(resume: Bool = false) {
        if setupGuideController == nil {
            let controller = SetupGuideWindowController()
            controller.onClose = { [weak self, weak controller] in
                if controller?.model.phase == .ready { SetupGuide.isCompleted = true }
                self?.pollStatus()
            }
            setupGuideController = controller
        }
        guard let controller = setupGuideController else { return }
        controller.menuBarIconIsHidden = { [weak self] in self?.isMenuBarIconHidden ?? false }
        controller.onDone = { [weak self] in
            // Let the setup window finish closing before the menu opens.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.openMenuFromMenuBar() }
        }
        controller.model.menuBarImage = makeMenuBarIcon(badged: false)
        if resume { controller.model.resume() }
        controller.show()
        updatePollInterval()
    }

    // The MenuBarExtra's button, found in the status bar window AppKit made for it.
    @MainActor private var statusItemButton: NSStatusBarButton? {
        for window in NSApp.windows where window.className.contains("NSStatusBarWindow") {
            if let button = Self.findStatusButton(in: window.contentView) { return button }
        }
        return nil
    }

    private static func findStatusButton(in view: NSView?) -> NSStatusBarButton? {
        guard let view else { return nil }
        if let button = view as? NSStatusBarButton { return button }
        for subview in view.subviews {
            if let button = findStatusButton(in: subview) { return button }
        }
        return nil
    }

    // Menu bar managers such as Ice and Bartender hide items by moving them off every screen.
    @MainActor var isMenuBarIconHidden: Bool {
        guard let window = statusItemButton?.window else { return false }
        return !NSScreen.screens.contains { $0.frame.intersects(window.frame) }
    }

    @MainActor func openMenuFromMenuBar() {
        guard !isMenuBarIconHidden else { return }
        statusItemButton?.performClick(nil)
    }

    private var menuNoticeActions: MenuNoticeActions {
        MenuNoticeActions(
            findRoon: { [weak self] in
                Task { @MainActor in
                    _ = await RoonLink.post("/discovery/start")
                    self?.pollStatus()
                }
            },
            openRoon: { RoonLink.openRoon() },
            chooseZone: { [weak self] identifier in
                Task { @MainActor in
                    guard let zone = self?.availableZones.first(where: { $0.identifier == identifier }) else { return }
                    _ = await RoonLink.chooseZone(zone)
                    self?.pollStatus()
                }
            },
            showGuide: { [weak self] in
                guard let self else { return }
                if self.isSystemPanelVisible { self.compactPanelContentView?.window?.close() }
                self.showSetupGuide(resume: true)
            },
            showUpdate: { [weak self] in
                if self?.isSystemPanelVisible == true { self?.compactPanelContentView?.window?.close() }
                AppUpdater.shared.checkForUpdates()
            },
            restartHelper: { [weak self] in
                PlaybackService.shared.stop()
                self?.hasRequestedDaemonStart = false
                self?.consecutiveStatusFailures = 0
                // Give the old helper a moment to free its port.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self?.requestDaemonStartIfNeeded()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.pollStatus() }
                }
            }
        )
    }

    // The same view the menu shows, for the simulator's live preview and pictures.
    @MainActor func makeMenuPreviewView() -> NSView {
        makeCompactPopoverContent()
    }

    @MainActor private func startSimulation(exportTo folder: URL?) {
        let simulator = JourneySimulator()
        RoonLink.simulator = simulator
        simulator.onChange = { [weak self] in
            self?.pollStatus()
            self?.setupGuideController?.refresh()
        }
        simulator.onStartJourney = { [weak self] journey in
            guard let self else { return }
            SetupGuide.isCompleted = !journey.isFirstRun
            self.setupGuideController?.model.reset()
            self.setupGuideController?.window?.close()
            if journey.isFirstRun { self.showSetupGuide() }
        }
        hasHandledFirstStatus = true
        if let folder {
            Task { @MainActor in
                await JourneyExport.run(
                    to: folder,
                    simulator: simulator,
                    ingest: { [weak self] in self?.ingestStatus($0) },
                    menu: { [weak self] in self?.makeCompactPopoverContent() ?? NSView() },
                    menuBarImage: self.makeMenuBarIcon(badged: false)
                )
                NSApp.terminate(nil)
            }
            return
        }
        let windows = JourneySimulatorWindows(simulator: simulator) { [weak self] in
            self?.makeCompactPopoverContent() ?? NSView()
        }
        simulatorWindows = windows
        windows.show()
        simulator.start(.happyPath)
    }

    @MainActor func applicationWillTerminate(_ notification: Notification) {
        PlaybackService.shared.stop()
    }

    @MainActor private func requestDaemonStartIfNeeded() {
        if !PlaybackService.shared.usesLaunchAgent {
            PlaybackService.shared.start()
            return
        }
        guard !hasRequestedDaemonStart else { return }
        hasRequestedDaemonStart = true
        Task.detached {
            _ = runProcess("/bin/launchctl", ["kickstart", "gui/\(getuid())/\(launchAgentLabel)"])
        }
    }

    private func describeStatus(_ status: RoonStatusSnapshot) -> String {
        if status.ok {
            let zoneName = status.selectedZone.name
            let count = status.playingZoneCount
            if count > 1 {
                return "Controlling \(zoneName); \(count) zones are playing"
            }
            return "Controlling \(zoneName)"
        }
        if !status.paired, status.setupNeeded["roonNotFound"] == true { return "Can't find Roon. Open Settings for help" }
        if !status.paired { return "Authorize in Roon Extensions" }
        if status.setupNeeded["zoneSelection"] == true { return "Choose a Roon zone" }
        if status.setupNeeded["zoneMissing"] == true { return "Selected zone not found" }
        return "Volume for Roon needs attention"
    }

    // The template image adapts to light and dark menu bars, so draw it once.
    private func makeMenuBarImage() {
        menuBarImage = makeMenuBarIcon(badged: isMenuBarBadged)
    }

    // The dot marks setup or a problem that needs attention.
    func makeMenuBarIcon(badged: Bool) -> NSImage {
        let h = NSStatusBar.system.thickness
        let itemWidth: CGFloat = 24
        let image = NSImage(size: NSSize(width: itemWidth, height: h), flipped: false) { _ in
            let diameter: CGFloat = 20
            let rect = NSRect(x: 2, y: (h - diameter) / 2, width: diameter, height: diameter)
            NSColor.black.setFill()
            NSBezierPath(ovalIn: rect).fill()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .bold),
                .foregroundColor: NSColor.white,
            ]
            let text = "R" as NSString
            let size = text.size(withAttributes: attrs)
            drawCutoutText("R", at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2 - 0.5), attributes: attrs)
            if badged {
                let center = NSPoint(x: rect.maxX - 2, y: rect.maxY - 2)
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: NSRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = badged ? "Volume for Roon, needs attention" : "Volume for Roon"
        return image
    }

    private func zoneVolumeText(_ zone: RoonZoneSnapshot) -> String {
        guard let value = zone.volume else { return "" }
        return formattedRoonVolume(value, type: zone.volumeType)
    }

    private func updateCompactPopoverVolume() {
        updateMiniPlayer()
        guard isSystemPanelVisible else { return }
        let zones = displayedCompactZones()
        let nextIDs = Set(zones.compactMap(\.identifier))
        if nextIDs != compactDisplayedZoneIDs {
            rebuildCompactPopoverContent()
            return
        }
        let hasAllArtwork = zones.allSatisfy { zone in
            guard let identifier = zone.identifier,
                  let imageKey = zone.imageKey,
                  !imageKey.isEmpty else { return true }
            return zoneArtworkKeys[identifier] == imageKey || failedArtworkKeys[identifier]?.key == imageKey
        }
        guard hasAllArtwork else { return }
        updateCompactZoneViews(with: zones)
    }

    private func refreshSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.pollStatus()
        }
    }

    // The menu's zones, and while the mini player is open every zone it can
    // swipe to, so the next zone's artwork is ready as it slides in.
    private func artworkZones() -> [RoonZoneSnapshot] {
        var zones = displayedCompactZones()
        guard miniPlayer?.isVisible == true else { return zones }
        for zone in miniPlayerZones() where !zones.contains(where: { $0.identifier == zone.identifier }) {
            zones.append(zone)
        }
        return zones
    }

    private func refreshNowPlayingIfNeeded() {
        for zone in artworkZones() {
            guard let identifier = zone.identifier else { continue }
            guard let imageKey = zone.imageKey, !imageKey.isEmpty else {
                zoneArtworkImages.removeValue(forKey: identifier)
                zoneArtworkKeys.removeValue(forKey: identifier)
                pendingArtworkKeys.removeValue(forKey: identifier)
                continue
            }
            guard zoneArtworkKeys[identifier] != imageKey else { continue }
            if let failure = failedArtworkKeys[identifier], failure.key == imageKey,
               Date().timeIntervalSince(failure.at) < 30 { continue }
            if let cachedImage = artworkImagesByKey[imageKey] {
                zoneArtworkImages[identifier] = cachedImage
                zoneArtworkKeys[identifier] = imageKey
                pendingArtworkKeys.removeValue(forKey: identifier)
                continue
            }
            guard pendingArtworkKeys[identifier] != imageKey else { continue }
            pendingArtworkKeys[identifier] = imageKey
            let encodedIdentifier = encodedURLComponent(identifier)
            Task { @MainActor in
                var components = URLComponents(string: "\(daemonBaseURL)/zone-art/\(encodedIdentifier)")
                components?.queryItems = [URLQueryItem(name: "image_key", value: imageKey)]
                guard let url = components?.url,
                      let request = daemonURLRequest(url, timeout: 2),
                      let (data, _) = try? await daemonSession.data(for: request),
                      let image = NSImage(data: data) else {
                    // Note the failure, so a zone whose artwork Roon cannot supply
                    // does not hold back the menu's live updates. Try again later.
                    if self.pendingArtworkKeys[identifier] == imageKey {
                        self.pendingArtworkKeys.removeValue(forKey: identifier)
                        self.failedArtworkKeys[identifier] = (imageKey, Date())
                        self.updateCompactPopoverVolume()
                    }
                    return
                }
                if self.artworkImagesByKey.updateValue(image, forKey: imageKey) == nil {
                    self.artworkKeyOrder.append(imageKey)
                }
                while self.artworkKeyOrder.count > 64 {
                    self.artworkImagesByKey.removeValue(forKey: self.artworkKeyOrder.removeFirst())
                }
                guard self.pendingArtworkKeys[identifier] == imageKey,
                      self.artworkZones().contains(where: {
                          $0.identifier == identifier && $0.imageKey == imageKey
                      }) else { return }
                self.pendingArtworkKeys.removeValue(forKey: identifier)
                self.zoneArtworkKeys[identifier] = imageKey
                self.zoneArtworkImages[identifier] = image
                self.failedArtworkKeys.removeValue(forKey: identifier)
                self.updateCompactPopoverVolume()
            }
        }
    }

    private func pruneArtworkCache() {
        let availableIDs = Set(availableZones.compactMap(\.identifier))
        zoneArtworkImages = zoneArtworkImages.filter { availableIDs.contains($0.key) }
        zoneArtworkKeys = zoneArtworkKeys.filter { availableIDs.contains($0.key) }
        pendingArtworkKeys = pendingArtworkKeys.filter { availableIDs.contains($0.key) }
        failedArtworkKeys = failedArtworkKeys.filter { availableIDs.contains($0.key) }
    }

    @objc private func appearanceChanged() {
        showVolumeNumber = userDefaultBool(showVolumeNumberKey, default: true)
        showMuteControl = userDefaultBool(showMuteControlKey, default: true)
        showSkipControls = userDefaultBool(showSkipControlsKey, default: true)
        showRandomAlbum = userDefaultBool(showRandomAlbumKey, default: true)
        miniPlayerShowsAllZones = userDefaultBool(miniPlayerShowsAllZonesKey, default: false)
        miniPlayerOnAllDesktops = userDefaultBool(miniPlayerOnAllDesktopsKey, default: true)
        miniPlayer?.showsOnAllDesktops = miniPlayerOnAllDesktops
        clearCompactViewReferences()
        refreshNowPlayingIfNeeded()
        // Redraw an open menu now, so a change made in Settings beside it shows.
        rebuildCompactPopoverContentAnimated()
        updateMiniPlayer()
    }

    @MainActor private func showSetup(on screen: NSScreen?, besideMenu menuFrame: NSRect? = nil) {
        if setupWindow == nil {
            setupWindow = SetupWindowController { [weak self] in
                self?.pollStatus()
            }
            setupWindow?.onShowGuide = { [weak self] in self?.showSetupGuide(resume: true) }
            // Recording a shortcut needs the keyboard, so the menu closes first.
            setupWindow?.shortcuts.willRecord = { [weak self] in
                guard let self else { return }
                if self.isSystemPanelVisible { self.compactPanelContentView?.window?.close() }
                self.setupWindow?.keepsMenuOpen = false
                self.setupWindow?.window?.makeKeyAndOrderFront(nil)
            }
        }
        setupWindow?.show(on: screen, besideMenu: isSystemPanelVisible ? menuFrame : nil)
        updatePollInterval()
    }

    private func clearCompactViewReferences() {
        compactDisplayedZoneIDs.removeAll()
        compactZoneLayouts.removeAll()
        compactZonePlayButtons.removeAll()
        compactZoneMuteButtons.removeAll()
        compactZoneSkipButtons.removeAll()
    }

    fileprivate func systemPanelDidAppear() {
        isSystemPanelVisible = true
        // Settings already open leaves the keyboard to the menu, so using it keeps the menu open.
        if setupWindow?.window?.isVisible == true { setupWindow?.keepsMenuOpen = true }
        panelScreen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
        isCompactPlaylistListExpanded = false
        isRandomAlbumListExpanded = false
        compactPlaylistScrollOffset = 0
        compactPlaylistQuery = ""
        resetLibrarySearch()
        libraryZoneItem = nil
        installKeyboardMonitor()
        // The menu was built when it last closed; catch up with what changed since.
        updateCompactPopoverVolume()
        refreshNowPlayingIfNeeded()
        pollStatus()
        Task { @MainActor in self.updatePollInterval() }
    }

    fileprivate func systemPanelDidDisappear() {
        isSystemPanelVisible = false
        setupWindow?.keepsMenuOpen = false
        // Check once more soon after closing, then settle to the slower pace.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            self?.updatePollInterval()
        }
        panelScreen = nil
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        keyboardMonitor = nil
        transferSource = nil
        confirmTarget = nil
        panelRevision += 1
        clearCompactViewReferences()
    }

    private var transferSource: String?
    private var confirmTarget: String?
    private var pendingTransferTarget: String?
    private var transferScrollOffset: CGFloat = 0
    private var transferring = false
    private var awaitingPlayback: (move: PlaybackMove, order: [String], origin: RoonZoneSnapshot)?
    private var transferFailed = false

    // Zones set to Never are left out here too, as in Library and the mini player.
    private var transferTargets: [RoonZoneSnapshot] {
        availableZones.filter { zone in
            guard zone.zoneID != nil, zone.zoneID != transferSource else { return false }
            return zone.identifier.map { zoneVisibility.rule(for: $0) != .never } ?? true
        }
    }

    fileprivate var transferHeight: CGFloat {
        guard transferSource != nil else { return 0 }
        return 48 + CGFloat(min(6, transferTargets.count + 1)) * 32
    }

    private func addTransferButton(_ source: String, name: String, rowY: CGFloat, in view: MenuPopoverContainerView) {
        let expanded = transferSource == source
        let label = expanded ? "Close transfer list" : "Transfer playback from " + name
        let button = NSButton(frame: NSRect(x: 0, y: rowY - 3, width: 26, height: 24))
        button.isBordered = false
        button.title = ""
        button.image = NSImage(systemSymbolName: expanded ? "xmark" : "arrow.left.arrow.right",
                               accessibilityDescription: label)
        button.image = button.image?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )
        button.imageScaling = .scaleNone
        button.contentTintColor = .labelColor
        button.setAccessibilityLabel(label)
        button.identifier = NSUserInterfaceItemIdentifier(source)
        button.target = self
        button.action = #selector(toggleTransfer)
        button.isEnabled = !transferring
        if expanded { button.keyEquivalent = "\u{1b}" }
        view.transferButtons[source] = button
        view.positionTransferButtons()
        view.addSubview(button)
        guard expanded else { return }

        let drawer = NSView(frame: NSRect(x: 0, y: rowY - transferHeight, width: compactMenuWidth, height: transferHeight))
        drawer.wantsLayer = true
        drawer.layer?.masksToBounds = true
        view.drawer = drawer
        view.addSubview(drawer)
        // Keep one order, so rows stay put when the current output changes.
        let targets = availableZones.filter { $0.zoneID != nil }
        var heading = "Output"
        if transferFailed { heading = "Roon did not confirm the transfer." }
        if confirmTarget != nil { heading = "Select again to replace playback" }
        if transferring { heading = "Moving playback…" }
        let title = NSTextField(labelWithString: heading)
        title.font = .systemFont(ofSize: 12, weight: .bold)
        title.textColor = .labelColor
        title.frame = NSRect(x: 13, y: transferHeight - 42, width: compactMenuWidth - 30, height: 18)
        drawer.addSubview(title)
        guard !targets.isEmpty else { return }

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0,
                                                 width: compactMenuWidth, height: transferHeight - 48))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = targets.count > 6
        scroll.autohidesScrollers = true
        let list = FlippedPlaylistView(frame: NSRect(x: 0, y: 0, width: compactMenuWidth, height: CGFloat(targets.count) * 32))
        for (index, zone) in targets.enumerated() {
            guard let id = zone.zoneID else { continue }
            let row = OutputMenuButton(frame: NSRect(x: 0, y: CGFloat(index) * 32, width: compactMenuWidth, height: 32))
            row.isCurrent = id == source
            // Mark the chosen output while Roon moves playback to it.
            row.showsRestingBackground = transferring && id == pendingTransferTarget
            row.symbolName = OutputMenuButton.symbol(for: zone.name)
            let name = zone.name + (zone.isPlaying && id != source && !row.isCurrent ? "  ·  Playing" : "")
            row.hoverColor = NSColor.labelColor.withAlphaComponent(0.12)
            row.hoverInsetY = 1
            row.title = confirmTarget == id ? "Move to " + zone.name + "?" : name
            row.setAccessibilityLabel(row.isCurrent ? name + ", current output" : row.title)
            row.identifier = NSUserInterfaceItemIdentifier(id)
            row.target = self
            row.action = #selector(movePlayback)
            row.isEnabled = !row.isCurrent && !transferring
            list.addSubview(row)
            row.installIcon()
        }
        scroll.documentView = list
        drawer.addSubview(scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: transferScrollOffset))
    }

    private var keyboardMonitor: Any?

    // Works the menu from the keyboard as soon as it opens, like a native menu:
    // the arrow keys move the highlight through the rows, Return chooses one and
    // Escape closes the menu. While the playlist search has the keyboard, its own
    // handling runs instead.
    private func installKeyboardMonitor() {
        guard keyboardMonitor == nil else { return }
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.compactPanelContentView?.window, event.window === window,
                  !(window.firstResponder is NSTextView) else { return event }
            switch event.keyCode {
            case 53: // Escape
                window.close()
            case 125, 126: // Down, Up
                self.movePanelHighlight(down: event.keyCode == 125)
            case 36, 76: // Return, Enter
                guard let row = self.panelKeyboardRows.first(where: \.isPointerHighlighted) else { return event }
                row.performClick(nil)
            default:
                return event
            }
            return nil
        }
    }

    // The menu's rows from top to bottom: the output list when it is open, then
    // Open Roon, Library..., Random Album... (and its zones when open) and Settings...
    private var panelKeyboardRows: [FooterMenuButton] {
        guard let container = compactPanelContentView else { return [] }
        var rows: [FooterMenuButton] = []
        func collect(_ view: NSView) {
            for child in view.subviews where !child.isHidden {
                if let row = child as? FooterMenuButton {
                    if row.isEnabled, !row.visibleRect.isEmpty { rows.append(row) }
                } else {
                    collect(child)
                }
            }
        }
        collect(container)
        func origin(_ row: NSView) -> NSPoint { row.convert(row.bounds, to: nil).origin }
        return rows.sorted {
            let a = origin($0), b = origin($1)
            return abs(a.y - b.y) < 1 ? a.x < b.x : a.y > b.y
        }
    }

    private func movePanelHighlight(down: Bool) {
        let rows = panelKeyboardRows
        guard !rows.isEmpty else { return }
        let index: Int
        if let current = rows.firstIndex(where: \.isPointerHighlighted) {
            index = down ? min(current + 1, rows.count - 1) : max(current - 1, 0)
        } else {
            index = down ? 0 : rows.count - 1
        }
        rows[index].setPointerInside(true)
        rows[index].scrollToVisible(rows[index].bounds)
    }

    // The screen whose menu bar opened the panel, taken from the click.
    private var panelScreen: NSScreen?

    fileprivate func resizePanel(width: CGFloat, height: CGFloat) {
        guard let window = compactPanelContentView?.window, window.isVisible,
              let screen = panelScreen ?? window.screen else { return }
        var frame = window.frame
        // Pin the top edge only while the window hangs from this screen's menu bar.
        // Opened from another display, the window briefly keeps its old position;
        // pinning it there would leave the panel half off screen.
        let menuBarBottom = screen.visibleFrame.maxY
        guard frame.maxY > menuBarBottom - 24, frame.maxY <= screen.frame.maxY,
              screen.frame.minX...screen.frame.maxX ~= frame.midX else { return }
        let top = frame.maxY
        // Width too: left to SwiftUI it follows a frame late, and a narrower
        // menu shows a strip of empty window down its right edge.
        frame.size = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: height)).size
        frame.origin.y = top - frame.height
        guard frame.minY >= screen.visibleFrame.minY else { return }
        guard frame != window.frame else { return }
        window.setFrame(frame, display: false, animate: false)
    }

    @objc private func toggleTransfer(_ sender: NSButton) {
        guard !transferring else { return }
        let source = sender.identifier?.rawValue
        transferScrollOffset = 0
        transferSource = transferSource == source ? nil : source
        confirmTarget = nil
        transferFailed = false
        rebuildCompactPopoverContent()
    }

    @objc private func movePlayback(_ sender: NSButton) {
        guard !transferring, let source = transferSource, let target = sender.identifier?.rawValue,
              let zone = transferTargets.first(where: { $0.zoneID == target }) else { return }
        transferScrollOffset = sender.enclosingScrollView?.contentView.bounds.minY ?? 0
        let confirmed = confirmTarget == target
        if zone.isPlaying && !confirmed {
            confirmTarget = target
            rebuildCompactPopoverContent()
            return
        }
        let current = displayedCompactZones()
        guard let origin = current.first(where: { $0.identifier == source }) else { return }
        let originalOrder = current.compactMap(\.identifier)
        transferring = true
        pendingTransferTarget = target
        confirmTarget = nil
        rebuildCompactPopoverContent()
        Task { @MainActor in
            let response = await daemonRequest("/transfer", method: "POST",
                body: ["from": source, "to": target, "confirmed": confirmed])
            if response?["ok"] as? Bool == true {
                let move = PlaybackMove(source: source, destination: target, deadline: Date().addingTimeInterval(10))
                awaitingPlayback = (move, originalOrder, origin)
                pollStatus()
                refreshSoon()
                return
            }
            transferring = false
            pendingTransferTarget = nil
            if response?["needsConfirmation"] as? Bool == true {
                confirmTarget = target
            } else {
                transferFailed = true
            }
            rebuildCompactPopoverContent()
            pollStatus()
        }
    }

    fileprivate var playlistAreaHeight: CGFloat {
        isCompactPlaylistListExpanded ? libraryAreaHeight : 0
    }

    // The Library area is as tall as its zone list needs, so a Library item's
    // zones fit with room to spare: the Back row, the heading, each zone, and
    // a little space below. Never shorter than six results under the search
    // field, and from eight zones on the list scrolls instead.
    fileprivate var libraryAreaHeight: CGFloat {
        let zones = CGFloat(min(max(libraryZoneChoices.count, 1), 7))
        return max(compactPlaylistAreaHeight, libraryZoneHeaderHeight + zones * 32 + 12)
    }

    private var libraryListViewportHeight: CGFloat {
        libraryAreaHeight - compactPlaylistSearchHeight
    }

    // Six rows at most; more scroll, as in the transfer list.
    fileprivate var randomAlbumListHeight: CGFloat {
        guard showRandomAlbum, isRandomAlbumListExpanded else { return 0 }
        return CGFloat(min(6, libraryZoneChoices.count)) * 32 + 4
    }

    // 300 points, or wider when a zone's controls need it: previous and next
    // with the volume number take the row past 300. Widths come from the
    // reserved volume slot, so the menu does not change width as volume moves.
    var compactMenuWidth: CGFloat {
        let widest = displayedCompactZones().map { compactZoneDisplay($0).controlsTrailingEdge }.max() ?? 0
        return max(300, ceil(widest + 15))
    }

    // Every zone is hidden or set to Never, so say so instead of showing nothing.
    private var showsNoZonesMessage: Bool {
        menuNotice == nil && isRoonReady && displayedCompactZones().isEmpty
    }
    private let noZonesMessageHeight: CGFloat = 64

    fileprivate func compactPopoverSize() -> NSSize {
        let count = displayedCompactZones().count
        let sectionHeight: CGFloat = 72
        let separatorHeight = CGFloat(max(0, count - 1)) * 21
        let playlistHeight = playlistAreaHeight
        let footerHeight = compactFooterHeight(showsRandomAlbum: showRandomAlbum) + compactFooterBottomInset + playlistHeight
            + randomAlbumListHeight
        let zonePadding: CGFloat = count > 0 ? 32 : 0
        return NSSize(
            width: compactMenuWidth,
            height: CGFloat(count) * sectionHeight + separatorHeight + zonePadding + footerHeight + transferHeight
                + noticeHeight + (showsNoZonesMessage ? noZonesMessageHeight : 0)
        )
    }

    // Keeps the first zone if the service ever reports a duplicate identifier.
    private var availableZonesByID: [String: RoonZoneSnapshot] {
        Dictionary(
            availableZones.compactMap { zone in zone.identifier.map { ($0, zone) } },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func displayedCompactZones() -> [RoonZoneSnapshot] {
        zoneVisibility.menuZones(available: availableZones, playOrder: compactZoneOrder,
                                 playing: playingZones, controlled: controlledZone)
    }

    private func restoreVisibleActiveAndDefaultZones() {
        guard zoneVisibility.restore(availableZones) else { return }
        saveHiddenCompactZoneIDs()
    }

    // Right-click on a zone: hide it for now, or choose how it shows from
    // now on. The same choices are in Settings → Zones to Show.
    private func showZoneMenu(for identifier: String, with event: NSEvent, in view: NSView) {
        guard let zone = availableZonesByID[identifier] else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let link = NSMenuItem(title: "Copy Song Link", action: #selector(zoneMenuCopyLink(_:)), keyEquivalent: "")
        link.target = self
        link.representedObject = identifier
        link.isEnabled = SongLinkQuery(zone) != nil
        link.toolTip = "Copies a MusicLink address that opens this song in TIDAL, Qobuz, Spotify, Apple Music and more."
        menu.addItem(link)
        menu.addItem(.separator())
        let hide = NSMenuItem(title: "Hide Until It Plays", action: #selector(zoneMenuHide(_:)), keyEquivalent: "")
        hide.target = self
        hide.representedObject = identifier
        hide.isEnabled = ZoneVisibility.canHideUntilPlayed(zone)
        if zone.isPlayingOrLoading {
            hide.toolTip = "A zone can be hidden once it stops playing."
        } else if zone.isDefault {
            hide.toolTip = "This is the zone the menu controls when nothing is playing. Choose Never to hide it."
        }
        menu.addItem(hide)
        menu.addItem(.separator())
        let heading = NSMenuItem(title: "Show \(zone.name)", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        let current = zoneVisibility.rule(for: identifier)
        for rule in ZoneShowRule.allCases {
            let item = NSMenuItem(title: rule.title, action: #selector(zoneMenuSetRule(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [identifier, rule.rawValue]
            item.state = rule == current ? .on : .off
            item.indentationLevel = 1
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Zone Settings…", action: #selector(zoneMenuOpenSettings(_:)), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    @objc private func zoneMenuCopyLink(_ sender: NSMenuItem) {
        guard let identifier = sender.representedObject as? String else { return }
        copySongLink(for: identifier)
    }

    // Looks up the song a zone is playing and copies a link to it.
    // The menu's row and the mini player say how it went for two seconds.
    private func copySongLink(for identifier: String) {
        guard songLinkNotices[identifier] != .looking,
              let query = availableZonesByID[identifier].flatMap({ SongLinkQuery($0) }) else { return }
        showSongLinkNotice(.looking, for: identifier)
        Task { @MainActor in
            let notice: SongLinkNotice
            switch await SongLinkFinder.find(query) {
            case .found(let link):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.absoluteString, forType: .string)
                notice = .copied
            case .notFound: notice = .notFound
            case .failed: notice = .failed
            }
            showSongLinkNotice(notice, for: identifier)
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: notice.text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            // Unless another copy has begun meanwhile.
            if songLinkNotices[identifier] == notice { showSongLinkNotice(nil, for: identifier) }
        }
    }

    private func showSongLinkNotice(_ notice: SongLinkNotice?, for identifier: String) {
        songLinkNotices[identifier] = notice
        updateCompactPendingDisplay()
        miniPlayer?.model.linkNotices = songLinkNotices
    }

    @objc private func zoneMenuHide(_ sender: NSMenuItem) {
        guard let identifier = sender.representedObject as? String else { return }
        hideCompactZone(identifier)
    }

    @objc private func zoneMenuSetRule(_ sender: NSMenuItem) {
        guard let values = sender.representedObject as? [String], values.count == 2,
              let rule = ZoneShowRule(rawValue: values[1]) else { return }
        setZoneShowRule(rule, for: values[0])
    }

    @MainActor @objc private func zoneMenuOpenSettings(_ sender: NSMenuItem) {
        showSetup(on: compactPanelContentView?.window?.screen, besideMenu: compactPanelContentView?.window?.frame)
    }

    // From a zone's right-click menu. Choosing how a zone shows also undoes Hide.
    private func setZoneShowRule(_ rule: ZoneShowRule, for identifier: String) {
        guard !identifier.isEmpty else { return }
        zoneVisibility.rules[identifier] = rule == .whilePlaying ? nil : rule
        zoneVisibility.hiddenUntilPlayed.remove(identifier)
        saveHiddenCompactZoneIDs()
        rebuildCompactPopoverContent()
        updateMiniPlayer()
    }

    private func updateCompactZoneOrder(transferredFromZoneIDs: Set<String>) {
        compactZoneOrder.removeAll { transferredFromZoneIDs.contains($0) }

        for zone in playingZones {
            guard let identifier = zone.identifier, !compactZoneOrder.contains(identifier) else { continue }
            compactZoneOrder.append(identifier)
        }

        let availableByID = availableZonesByID
        compactZoneOrder.removeAll { identifier in
            guard let zone = availableByID[identifier] else { return true }
            return zone.state == "stopped" && zone.track.isEmpty
        }
    }

    private func beginPausingStatus(for identifier: String) {
        compactPendingStatuses[identifier] = CompactPendingStatus()
        updateCompactPendingDisplay()
        startCompactStatusAnimation()
        schedulePendingStatusPollIfNeeded()
    }

    private func reconcileCompactPendingStatuses() {
        let availableByID = availableZonesByID
        for identifier in Array(compactPendingStatuses.keys) {
            guard let zone = availableByID[identifier],
                  !zone.isPlaying else { continue }
            compactPendingStatuses[identifier]?.isConfirmed = true
        }
    }

    private func failPausingStatus(for identifier: String) {
        guard compactPendingStatuses[identifier] != nil else { return }
        compactPendingStatuses[identifier]?.isFailed = true
        compactPendingStatuses[identifier]?.failedAt = Date()
        updateCompactPendingDisplay()
    }

    private func startCompactStatusAnimation() {
        guard compactStatusAnimationTimer == nil else { return }
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.compactStatusAnimationTick += 1
            for identifier in Array(self.compactPendingStatuses.keys) {
                guard var status = self.compactPendingStatuses[identifier] else { continue }
                let elapsed = Date().timeIntervalSince(status.startedAt)
                if !status.isConfirmed, !status.isFailed, elapsed >= 5 {
                    status.isFailed = true
                    status.failedAt = Date()
                }
                if status.isConfirmed, elapsed >= 0.8 {
                    status.isDismissing = true
                }
                if let failedAt = status.failedAt,
                   Date().timeIntervalSince(failedAt) >= 1.2 {
                    status.isDismissing = true
                }
                if status.isDismissing {
                    status.alpha = max(0, status.alpha - 0.2)
                    if status.alpha == 0 {
                        self.compactPendingStatuses.removeValue(forKey: identifier)
                        continue
                    }
                } else if elapsed >= 0.6, !status.isConfirmed, !status.isFailed {
                    if self.compactStatusAnimationTick.isMultiple(of: 3) {
                        status.dotCount = status.dotCount == 3 ? 1 : status.dotCount + 1
                    }
                }
                self.compactPendingStatuses[identifier] = status
            }
            self.updateCompactPendingDisplay()
            if self.compactPendingStatuses.isEmpty {
                self.compactStatusAnimationTimer?.invalidate()
                self.compactStatusAnimationTimer = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        compactStatusAnimationTimer = timer
    }

    private func updateCompactPendingDisplay() {
        compactPanelContentView?.zones = displayedCompactZones().map(compactZoneDisplay)
    }

    private func schedulePendingStatusPollIfNeeded() {
        let hasPendingPause = compactPendingStatuses.values.contains {
            !$0.isConfirmed && !$0.isFailed && !$0.isDismissing
        }
        guard hasPendingPause, !isPendingStatusPollScheduled else { return }
        isPendingStatusPollScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.isPendingStatusPollScheduled = false
            self.pollStatus()
        }
    }

    private func zoneControls(_ zone: RoonZoneSnapshot) -> [MenuControl] {
        let isZonePlaying = zone.isPlayingOrLoading
        let isZoneMuted = zone.isMuted
        var controls = [
            MenuControl(title: "Volume Down", symbol: "minus", action: .volumeDown),
            MenuControl(title: "Volume Up", symbol: "plus", action: .volumeUp),
        ]
        if showMuteControl {
            controls.append(MenuControl(title: isZoneMuted ? "Unmute" : "Mute", symbol: isZoneMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", action: .mute))
        }
        if showSkipControls {
            controls.append(MenuControl(title: "Previous Track", symbol: "backward.fill", action: .previous,
                                        enabled: zone.canPrevious))
        }
        controls.append(MenuControl(title: isZonePlaying ? "Pause" : "Play", symbol: isZonePlaying ? "pause.fill" : "play.fill", action: .playPause))
        if showSkipControls {
            controls.append(MenuControl(title: "Next Track", symbol: "forward.fill", action: .next,
                                        enabled: zone.canNext))
        }
        return controls
    }

    // The mini player's skip symbols, at the size that matches the menu's
    // play and pause.
    private func skipControlImage(_ symbol: String, title: String) -> NSImage? {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 9.5, weight: .regular))
        image?.isTemplate = true
        return image
    }

    private func compactControlImage(for control: MenuControl) -> NSImage? {
        switch control.action {
        case .volumeDown, .volumeUp:
            return nil
        case .mute:
            if control.symbol == "speaker.slash.fill" {
                let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
                let image = NSImage(systemSymbolName: control.symbol, accessibilityDescription: control.title)?
                    .withSymbolConfiguration(config)
                image?.isTemplate = true
                return image
            }
            return bundledTemplateImage("compact-speaker")
        case .playPause:
            return bundledTemplateImage(control.symbol == "pause.fill" ? "compact-pause" : "compact-play")
        case .previous, .next:
            return skipControlImage(control.symbol, title: control.title)
        }
    }

    private func compactZoneDisplay(_ zone: RoonZoneSnapshot) -> CompactZoneDisplay {
        let identifier = zone.identifier ?? ""
        let track = zone.track
        return CompactZoneDisplay(
            identifier: identifier,
            name: zone.name,
            track: track.isEmpty ? "Not playing" : track,
            // Two lines here, so Roon's two-line text: right for radio too.
            artist: zone.subtitle,
            volume: showVolumeNumber && zone.hasVolume ? zoneVolumeText(zone) : "",
            artwork: zoneArtworkImages[identifier],
            controlCount: zoneControls(zone).count,
            volumeIsDecibels: zone.volumeType == "db",
            pendingText: compactPendingStatuses[identifier].map {
                $0.isFailed ? "Could not pause" : "Pausing" + String(repeating: ".", count: $0.dotCount)
            } ?? songLinkNotices[identifier]?.text,
            pendingAlpha: compactPendingStatuses[identifier]?.alpha ?? 1,
            canHide: ZoneVisibility.offersHoverHide(zone, after: hoverHideDelay),
            canHideUntilPlayed: ZoneVisibility.canHideUntilPlayed(zone),
            showRule: zoneVisibility.rule(for: identifier)
        )
    }

    fileprivate func makeCompactPopoverContent() -> MenuPopoverContainerView {
        clearCompactViewReferences()
        let frame = NSRect(origin: .zero, size: compactPopoverSize())
        return makeCompactPopoverForeground(frame: frame)
    }

    private func makeCompactPopoverForeground(frame: NSRect) -> MenuPopoverContainerView {
        let container = MenuPopoverContainerView(frame: frame)
        container.autoresizingMask = [.width, .height]

        let zones = displayedCompactZones()
        compactDisplayedZoneIDs = Set(zones.compactMap(\.identifier))
        container.showsPlaylistList = isCompactPlaylistListExpanded
        container.showsRandomAlbum = showRandomAlbum
        container.randomAlbumListExtra = randomAlbumListHeight
        container.playlistExtra = playlistAreaHeight
        container.expandedIndex = zones.firstIndex { $0.identifier == transferSource && transferSource != nil }
        container.extraHeight = transferHeight
        container.topInset = noticeHeight
        container.zones = zones.map(compactZoneDisplay)
        container.onHideZone = { [weak self] identifier in
            self?.hideCompactZone(identifier)
        }
        container.onZoneMenu = { [weak self] identifier, event, view in
            self?.showZoneMenu(for: identifier, with: event, in: view)
        }
        container.onSetZoneRule = { [weak self] identifier, rule in
            self?.setZoneShowRule(rule, for: identifier)
        }
        compactPanelContentView = container
        if let menuNotice {
            let notice = NSHostingView(rootView: MenuNoticeView(notice: menuNotice, actions: menuNoticeActions))
            notice.frame = NSRect(x: 0, y: frame.height - noticeHeight, width: frame.width, height: noticeHeight)
            container.addSubview(notice)
        }
        if showsNoZonesMessage {
            let message = NSHostingView(rootView: NoZonesShownView { [weak self] in
                self?.showSetup(on: self?.compactPanelContentView?.window?.screen,
                                besideMenu: self?.compactPanelContentView?.window?.frame)
            })
            message.frame = NSRect(x: 0, y: frame.height - noZonesMessageHeight,
                                   width: frame.width, height: noZonesMessageHeight)
            container.addSubview(message)
        }

        for (index, zone) in zones.enumerated() {
            let identifier = zone.identifier ?? ""
            let zoneName = zone.name
            let rowY = container.zoneY(index)
            if let source = zone.zoneID {
                addTransferButton(source, name: zoneName, rowY: rowY, in: container)
            }
            let display = compactZoneDisplay(zone)
            compactZoneLayouts[identifier] = compactZoneLayout(zone, display: display)
            let summary = ZoneSummaryAccessibilityView(
                frame: NSRect(x: 15, y: rowY + 22, width: container.bounds.width - 30, height: 52)
            )
            summary.container = container
            summary.zoneIdentifier = identifier
            container.addSubview(summary)
            for (slot, control) in zoneControls(zone).enumerated() {
                let size = PlaybackGrid.diameter
                let frame = NSRect(x: display.controlCenter(slot) - size / 2, y: rowY, width: size, height: size)
                let button = MenuSymbolButton(frame: frame)
                button.target = self
                button.action = #selector(zonePopoverControlClicked(_:))
                button.zoneIdentifier = identifier
                button.controlAction = control.action
                button.toolTip = "\(control.title) \(zoneName)"
                button.setAccessibilityLabel(button.toolTip)
                button.image = compactControlImage(for: control)
                button.setControlEnabled(control.enabled)
                container.addSubview(button)
                if control.action == .playPause { compactZonePlayButtons[identifier] = button }
                if control.action == .mute { compactZoneMuteButtons[identifier] = button }
                if control.action == .previous || control.action == .next {
                    compactZoneSkipButtons[identifier, default: [:]][control.action] = button
                }
            }
        }

        let playlistHeight = playlistAreaHeight
        // Rows above Settings move down one when Random Album is turned off.
        let random: CGFloat = showRandomAlbum ? 1 : 0
        let randomList = randomAlbumListHeight
        let openRoonButton = FooterMenuButton(
            frame: NSRect(
                x: 0,
                y: compactFooterBottomInset + compactFooterRowHeight * (3 + random) + randomList + playlistHeight,
                width: container.bounds.width,
                height: compactFooterRowHeight
            )
        )
        openRoonButton.title = "Open Roon"
        openRoonButton.target = self
        openRoonButton.action = #selector(openRoon)
        openRoonButton.setAccessibilityLabel("Open Roon")
        container.addSubview(openRoonButton)

        let miniPlayerButton = FooterMenuButton(
            frame: NSRect(
                x: 0,
                y: compactFooterBottomInset + compactFooterRowHeight * (2 + random) + randomList + playlistHeight,
                width: container.bounds.width,
                height: compactFooterRowHeight
            )
        )
        let showsMiniPlayer = miniPlayer?.isVisible == true
        miniPlayerButton.title = showsMiniPlayer ? "Hide Mini Player" : "Show Mini Player"
        miniPlayerButton.target = self
        miniPlayerButton.action = #selector(toggleMiniPlayer)
        miniPlayerButton.setAccessibilityLabel(miniPlayerButton.title)
        container.addSubview(miniPlayerButton)

        let playlistsButton = FooterMenuButton(
            frame: NSRect(
                x: 0,
                y: compactFooterBottomInset + compactFooterRowHeight * (1 + random) + randomList + playlistHeight,
                width: container.bounds.width,
                height: compactFooterRowHeight
            )
        )
        playlistsButton.title = "Library..."
        playlistsButton.target = self
        playlistsButton.action = #selector(toggleCompactPlaylists)
        playlistsButton.setAccessibilityLabel(isCompactPlaylistListExpanded ? "Collapse Library" : "Expand Library")
        playlistsButton.isEnabled = isRoonReady || isCompactPlaylistListExpanded
        container.addSubview(playlistsButton)

        if isCompactPlaylistListExpanded {
            let area = makePlaylistArea(width: container.bounds.width)
            area.frame.origin.y = compactFooterBottomInset + compactFooterRowHeight * (1 + random) + randomList
            container.addSubview(area)
            container.playlistArea = area
            area.scrollView?.updateFadeVisibility()
        }

        if showRandomAlbum {
            if randomList > 0 {
                container.addSubview(makeRandomAlbumZoneList(
                    frame: NSRect(x: 0, y: compactFooterBottomInset + compactFooterRowHeight,
                                  width: container.bounds.width, height: randomList)
                ))
            }
            let randomAlbumButton = FooterMenuButton(
                frame: NSRect(
                    x: 0,
                    y: compactFooterBottomInset + compactFooterRowHeight + randomList,
                    width: container.bounds.width,
                    height: compactFooterRowHeight
                )
            )
            randomAlbumButton.title = "Random Album..."
            randomAlbumButton.target = self
            randomAlbumButton.action = #selector(compactRandomAlbumClicked(_:))
            randomAlbumButton.setAccessibilityLabel(isRandomAlbumListExpanded ? "Close Random Album zones" : "Play a Random Album")
            randomAlbumButton.isEnabled = isRoonReady
            container.addSubview(randomAlbumButton)
        }

        let settingsButton = FooterMenuButton(
            frame: NSRect(
                x: 0,
                y: compactFooterBottomInset,
                width: container.bounds.width,
                height: compactFooterRowHeight
            )
        )
        settingsButton.title = "Settings..."
        settingsButton.target = self
        settingsButton.action = #selector(openCompactSettings(_:))
        settingsButton.setAccessibilityLabel("Settings")
        container.addSubview(settingsButton)
        return container
    }

    private func hideCompactZone(_ identifier: String) {
        guard !identifier.isEmpty else { return }
        hiddenCompactZoneIDs.insert(identifier)
        saveHiddenCompactZoneIDs()
        rebuildCompactPopoverContent()
        updateMiniPlayer()
    }

    @objc private func toggleCompactPlaylists() {
        isCompactPlaylistListExpanded.toggle()
        compactPlaylistScrollOffset = 0
        compactPlaylistQuery = ""
        resetLibrarySearch()
        if isCompactPlaylistListExpanded, compactPlaylists.isEmpty {
            isLoadingCompactPlaylists = true
            compactPlaylistLoadFailed = false
        }
        rebuildCompactPopoverContent()
        if isCompactPlaylistListExpanded {
            loadCompactPlaylists()
        }
    }

    private func makePlaylistArea(width: CGFloat) -> PlaylistAreaView {
        let area = PlaylistAreaView(frame: NSRect(x: 0, y: 0, width: width, height: libraryAreaHeight))

        let scrollView = PlaylistScrollView(frame: .zero)
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        // The list sits inside the menu, so it needs no room for window bars.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.onScrollOffsetChanged = { [weak self] offset in
            self?.compactPlaylistScrollOffset = offset
        }
        area.addSubview(scrollView)
        area.scrollView = scrollView
        compactPlaylistScrollView = scrollView

        let field = PlaylistSearchField(frame: NSRect(x: 0, y: 0, width: width - 20, height: 28))
        field.font = .systemFont(ofSize: 13)
        field.focusRingType = .none
        field.placeholderString = "Search Library"
        field.stringValue = compactPlaylistQuery
        field.sendsSearchStringImmediately = true
        field.delegate = self
        field.target = self
        field.action = #selector(compactPlaylistSearchChanged(_:))
        field.setAccessibilityLabel("Search Library")
        area.addSubview(field)
        area.searchField = field

        area.resizeSubviews(withOldSize: area.bounds.size)
        fillPlaylistRows(in: scrollView)
        return area
    }

    private var filteredCompactPlaylists: [String] {
        let query = compactPlaylistQuery.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return compactPlaylists }
        return compactPlaylists.filter { $0.localizedStandardContains(query) }
    }

    @objc private func compactPlaylistSearchChanged(_ sender: NSSearchField) {
        guard sender.stringValue != compactPlaylistQuery else { return }
        compactPlaylistQuery = sender.stringValue
        compactPlaylistScrollOffset = 0
        if libraryZoneItem != nil { closeLibraryZones(restoringScroll: false) }
        scheduleLibrarySearch()
        if let scrollView = compactPlaylistScrollView { fillPlaylistRows(in: scrollView) }
    }

    private var trimmedPlaylistQuery: String {
        compactPlaylistQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func resetLibrarySearch() {
        librarySearchTask?.cancel()
        librarySearchTask = nil
        librarySearchQuery = ""
        librarySearchSections = []
        isSearchingLibrary = false
        librarySearchFailed = false
    }

    // Searches the library a moment after typing stops. Earlier results stay
    // on screen until the new ones arrive, so the list does not flicker.
    private func scheduleLibrarySearch() {
        librarySearchTask?.cancel()
        let query = trimmedPlaylistQuery
        guard query.count >= 2 else {
            resetLibrarySearch()
            return
        }
        isSearchingLibrary = true
        librarySearchFailed = false
        librarySearchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            let response = await daemonRequest("/search?q=\(encodedURLComponent(query))", timeout: 10)
            guard !Task.isCancelled, query == self.trimmedPlaylistQuery,
                  response?["superseded"] as? Bool != true else { return }
            self.isSearchingLibrary = false
            guard let response, response["error"] == nil else {
                self.librarySearchFailed = true
                self.librarySearchSections = []
                self.refreshPlaylistRows()
                return
            }
            self.librarySearchQuery = query
            self.librarySearchSections = (response["sections"] as? [[String: Any]] ?? []).compactMap { section in
                guard let title = section["title"] as? String else { return nil }
                let source = section["source"] as? String ?? "search"
                let items = (section["items"] as? [[String: Any]] ?? []).compactMap { item -> LibrarySearchResult? in
                    guard let itemTitle = item["title"] as? String, let index = item["index"] as? Int else { return nil }
                    if let key = item["image_key"] as? String, let encoded = item["image"] as? String {
                        SearchArtwork.shared.store(base64: encoded, for: key)
                    }
                    return LibrarySearchResult(source: source, section: title, index: index, title: itemTitle,
                                               subtitle: item["subtitle"] as? String ?? "",
                                               imageKey: item["image_key"] as? String)
                }
                return items.isEmpty ? nil : (title, items)
            }
            self.refreshPlaylistRows()
        }
    }

    private func refreshPlaylistRows() {
        guard let scrollView = compactPlaylistScrollView else { return }
        compactPlaylistScrollOffset = scrollView.contentView.bounds.minY
        fillPlaylistRows(in: scrollView)
    }

    private enum PlaylistRow {
        case playlist(String)
        case result(LibrarySearchResult)
        case header(String)
        case message(String)
    }

    private var playlistRows: [PlaylistRow] {
        if isLoadingCompactPlaylists && compactPlaylists.isEmpty { return [.message("Loading playlists...")] }
        if compactPlaylistLoadFailed && compactPlaylists.isEmpty && trimmedPlaylistQuery.isEmpty {
            return [.message("Playlists unavailable")]
        }
        let matches = filteredCompactPlaylists
        guard !trimmedPlaylistQuery.isEmpty else {
            return matches.isEmpty ? [.message("No playlists")] : matches.map(PlaylistRow.playlist)
        }

        var rows: [PlaylistRow] = []
        if !matches.isEmpty {
            rows.append(.header("Playlists"))
            rows += matches.map(PlaylistRow.playlist)
        }
        guard trimmedPlaylistQuery.count >= 2 else {
            return rows.isEmpty ? [.message("No matching playlists")] : rows
        }
        for section in librarySearchSections {
            rows.append(.header(section.title))
            rows += section.items.map(PlaylistRow.result)
        }
        if librarySearchSections.isEmpty {
            if isSearchingLibrary {
                rows.append(.message("Searching..."))
            } else if librarySearchFailed {
                rows.append(.message("Search unavailable"))
            } else if rows.isEmpty {
                rows.append(.message("No results"))
            }
        }
        return rows
    }

    private func fillPlaylistRows(in scrollView: PlaylistScrollView) {
        if let item = libraryZoneItem {
            fillLibraryZones(for: item, in: scrollView)
            return
        }
        let width = scrollView.frame.width
        let rows = playlistRows
        let documentView = FlippedPlaylistView(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        var y: CGFloat = 0
        for row in rows {
            switch row {
            case .header(let title):
                let header = SearchSectionHeader(frame: NSRect(x: 0, y: y, width: width, height: compactPlaylistHeaderHeight))
                header.title = title
                header.isEnabled = false
                header.setAccessibilityRole(.staticText)
                documentView.addSubview(header)
                y += compactPlaylistHeaderHeight
                continue
            case .message(let text):
                let button = PlaylistMenuButton(frame: NSRect(x: 0, y: y, width: width, height: compactPlaylistRowHeight))
                button.title = text
                button.textOriginY = 5
                button.isEnabled = false
                documentView.addSubview(button)
            case .playlist(let title):
                let button = PlaylistMenuButton(frame: NSRect(x: 0, y: y, width: width, height: compactPlaylistRowHeight))
                button.title = title
                button.playlistTitle = title
                configurePlaylistRow(button, label: "Play \(title)")
                documentView.addSubview(button)
            case .result(let result):
                let button = SearchResultButton(frame: NSRect(x: 0, y: y, width: width, height: compactPlaylistRowHeight))
                button.title = result.title
                button.playlistTitle = result.title
                button.searchResult = result
                let verb = result.section == "Artists" ? "Shuffle" : "Play"
                configurePlaylistRow(button, label: "\(verb) \(result.title)")
                button.toolTip = result.section == "Artists" ? "Shuffle \(result.title)" : nil
                if let key = result.imageKey {
                    if let image = SearchArtwork.shared.cachedImage(key) {
                        button.thumbnail = image
                    } else {
                        SearchArtwork.shared.load(key) { [weak button] image in button?.thumbnail = image }
                    }
                }
                documentView.addSubview(button)
            }
            y += compactPlaylistRowHeight
        }
        let viewport = libraryListViewportHeight
        let documentHeight = max(viewport, y)
        documentView.frame.size.height = documentHeight
        scrollView.hasVerticalScroller = y > viewport
        scrollView.documentView = documentView
        let maxOffset = max(0, documentHeight - viewport)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(compactPlaylistScrollOffset, maxOffset)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func configurePlaylistRow(_ button: PlaylistMenuButton, label: String) {
        button.textOriginY = 5
        button.hoverInsetY = 2
        button.target = self
        button.action = #selector(compactPlaylistClicked(_:))
        button.setAccessibilityLabel(label)
        button.onChooseZone = { [weak self] row in self?.openLibraryZones(for: row) }
    }

    // The zones a Library item can be played in, from its speaker arrow: every zone
    // not set to Never, the one a click plays in first, then by name.
    private var libraryZoneChoices: [RoonZoneSnapshot] {
        let target = controlledZone?.identifier
        var seen = Set<String>()
        return availableZones
            .filter { zone in
                guard let identifier = zone.identifier, zone.zoneID != nil,
                      zoneVisibility.rule(for: identifier) != .never else { return false }
                return seen.insert(identifier).inserted
            }
            .sorted { first, second in
                if (first.identifier == target) != (second.identifier == target) { return first.identifier == target }
                return first.name.localizedStandardCompare(second.name) == .orderedAscending
            }
    }

    // The speaker arrow on a Library row shows the zones to play it in, in
    // place of the list, with the Output list's look; Back returns to the list.
    private func openLibraryZones(for row: PlaylistMenuButton) {
        guard !isStartingPlayback, let scrollView = compactPlaylistScrollView else { return }
        libraryZoneReturnOffset = scrollView.contentView.bounds.minY
        slideLibraryArea(forward: true) {
            libraryZoneItem = (row.playlistTitle, row.searchResult)
            (scrollView.superview as? PlaylistAreaView)?.showsSearch = false
            compactPlaylistScrollOffset = 0
            fillPlaylistRows(in: scrollView)
        }
    }

    private func closeLibraryZones(restoringScroll: Bool = true) {
        guard libraryZoneItem != nil else { return }
        libraryZoneItem = nil
        guard let scrollView = compactPlaylistScrollView else { return }
        slideLibraryArea(forward: false, animated: restoringScroll) {
            (scrollView.superview as? PlaylistAreaView)?.showsSearch = true
            compactPlaylistScrollOffset = restoringScroll ? libraryZoneReturnOffset : 0
            fillPlaylistRows(in: scrollView)
        }
    }

    // Going into a Library item's zones slides the list off to the left and
    // the zones in from the right, like a page in Settings; Back slides the
    // other way. A picture of the old view leaves while the new one arrives.
    private func slideLibraryArea(forward: Bool, animated: Bool = true, change: () -> Void) {
        guard animated, isSystemPanelVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let area = compactPlaylistScrollView?.superview as? PlaylistAreaView,
              area.window != nil, let picture = area.bitmapImageRepForCachingDisplay(in: area.bounds) else {
            change()
            return
        }
        area.cacheDisplay(in: area.bounds, to: picture)
        change()

        let image = NSImage(size: area.bounds.size)
        image.addRepresentation(picture)
        let leaving = NSImageView(frame: area.bounds)
        leaving.image = image
        leaving.imageScaling = .scaleNone
        leaving.wantsLayer = true
        area.addSubview(leaving)

        let width = area.bounds.width
        let timing = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
        let duration: CFTimeInterval = 0.32
        func slide(_ view: NSView, from start: CGFloat, to end: CGFloat, fade: (CGFloat, CGFloat)? = nil) {
            view.wantsLayer = true
            guard let layer = view.layer else { return }
            let move = CABasicAnimation(keyPath: "transform.translation.x")
            move.fromValue = start
            move.toValue = end
            var animations: [CAAnimation] = [move]
            if let fade {
                let opacity = CABasicAnimation(keyPath: "opacity")
                opacity.fromValue = fade.0
                opacity.toValue = fade.1
                animations.append(opacity)
            }
            let group = CAAnimationGroup()
            group.animations = animations
            group.duration = duration
            group.timingFunction = timing
            group.fillMode = .forwards
            group.isRemovedOnCompletion = false
            layer.add(group, forKey: "librarySlide")
        }
        // The old view moves a third of the way and fades, the new one comes
        // in the whole width, so the eye follows the new one.
        let direction: CGFloat = forward ? 1 : -1
        slide(leaving, from: 0, to: -direction * width / 3, fade: (1, 0))
        for view in area.subviews where view !== leaving {
            slide(view, from: direction * width, to: 0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak area, weak leaving] in
            leaving?.removeFromSuperview()
            for view in area?.subviews ?? [] { view.layer?.removeAnimation(forKey: "librarySlide") }
        }
    }

    @objc private func libraryZonesBackClicked(_ sender: Any?) {
        closeLibraryZones()
    }

    private func fillLibraryZones(for item: (title: String, result: LibrarySearchResult?), in scrollView: PlaylistScrollView) {
        let width = scrollView.frame.width
        let zones = libraryZoneChoices
        let isArtist = item.result?.section == "Artists"
        let documentView = FlippedPlaylistView(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        var y: CGFloat = 0

        // libraryAreaHeight leaves room for these two rows and the zones.
        let back = LibraryBackButton(frame: NSRect(x: 0, y: y, width: width, height: 26))
        back.title = item.title
        back.hoverColor = NSColor.labelColor.withAlphaComponent(0.12)
        back.hoverInsetY = 1
        back.target = self
        back.action = #selector(libraryZonesBackClicked(_:))
        back.setAccessibilityLabel("Back to Library")
        documentView.addSubview(back)
        y += 26

        let header = SearchSectionHeader(frame: NSRect(x: 0, y: y, width: width, height: 20))
        header.title = isArtist ? "Shuffle In" : "Play In"
        header.isEnabled = false
        header.setAccessibilityRole(.staticText)
        documentView.addSubview(header)
        y += 20

        if zones.isEmpty {
            let none = PlaylistMenuButton(frame: NSRect(x: 0, y: y, width: width, height: compactPlaylistRowHeight))
            none.title = "No zones available"
            none.textOriginY = 5
            none.isEnabled = false
            documentView.addSubview(none)
            y += compactPlaylistRowHeight
        }
        let target = controlledZone?.identifier
        for zone in zones {
            guard let identifier = zone.identifier else { continue }
            let button = OutputMenuButton(frame: NSRect(x: 0, y: y, width: width, height: 32))
            button.symbolName = OutputMenuButton.symbol(for: zone.name)
            button.isCurrent = identifier == target
            button.title = zone.name + (zone.isPlayingOrLoading ? "  ·  Playing" : "")
            // The same hover as the transfer and Random Album lists.
            button.hoverColor = NSColor.labelColor.withAlphaComponent(0.12)
            button.hoverInsetY = 1
            button.setAccessibilityLabel("\(isArtist ? "Shuffle" : "Play") \(item.title) in \(zone.name)")
            button.identifier = NSUserInterfaceItemIdentifier(identifier)
            button.target = self
            button.action = #selector(libraryZoneChosen(_:))
            button.isEnabled = isRoonReady
            documentView.addSubview(button)
            button.installIcon()
            y += 32
        }
        let viewport = libraryAreaHeight
        documentView.frame.size.height = max(viewport, y)
        scrollView.hasVerticalScroller = y > viewport
        scrollView.documentView = documentView
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    @objc private func libraryZoneChosen(_ sender: OutputMenuButton) {
        guard let identifier = sender.identifier?.rawValue, let item = libraryZoneItem else { return }
        startCompactPlaylist(item.title, result: item.result, on: identifier, sender: sender) { [weak self] in
            self?.closeLibraryZones()
        }
    }

    private func loadCompactPlaylists() {
        guard !isLoadingCompactPlaylists || compactPlaylists.isEmpty else { return }
        isLoadingCompactPlaylists = true
        compactPlaylistLoadFailed = false
        Task { @MainActor in
            let response = await daemonRequest("/playlists", timeout: 15)
            var seen = Set<String>()
            let playlists = (response?["playlists"] as? [[String: Any]] ?? []).compactMap { item -> String? in
                guard let rawTitle = item["title"] as? String else { return nil }
                let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, seen.insert(title).inserted else { return nil }
                return title
            }
            self.isLoadingCompactPlaylists = false
            self.compactPlaylistLoadFailed = response == nil || response?["error"] != nil
            if !playlists.isEmpty {
                self.compactPlaylists = playlists
            }
            if self.isCompactPlaylistListExpanded, self.isSystemPanelVisible {
                self.rebuildCompactPopoverContent()
            }
        }
    }

    // The rows you can reach with the arrow keys, top to bottom and left to right:
    // playlists and search results.
    private var keyboardPlaylistItems: [FooterMenuButton] {
        guard let documentView = compactPlaylistScrollView?.documentView else { return [] }
        var items: [FooterMenuButton] = []
        func collect(_ view: NSView) {
            for child in view.subviews {
                if let button = child as? FooterMenuButton {
                    if button.isEnabled { items.append(button) }
                } else {
                    collect(child)
                }
            }
        }
        collect(documentView)
        func origin(_ button: NSView) -> NSPoint { documentView.convert(button.bounds.origin, from: button) }
        return items.sorted {
            let a = origin($0), b = origin($1)
            return a.y == b.y ? a.x < b.x : a.y < b.y
        }
    }

    private func highlightKeyboardItem(_ item: FooterMenuButton) {
        item.setPointerInside(true)
        guard let documentView = compactPlaylistScrollView?.documentView else { return }
        var rect = documentView.convert(item.bounds, from: item)
        // Keep a section heading in view with the first row under it, and scroll
        // fully to the top for the first row, so the list never starts cut off.
        if let header = documentView.subviews.first(where: {
            $0 is SearchSectionHeader && abs($0.frame.maxY - rect.minY) < 1
        }) {
            rect = rect.union(header.frame)
        }
        if keyboardPlaylistItems.first === item { rect = rect.union(NSRect(x: 0, y: 0, width: 1, height: 1)) }
        documentView.scrollToVisible(rect)
    }

    // The arrow keys move the highlight through the list, as in a menu, and
    // Return plays the highlighted playlist (the first one if none is highlighted).
    // Option-Return shows its zones instead; Escape or Left goes back.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // Escape clears the search first (the field's own behaviour), then closes the menu.
        if libraryZoneItem != nil,
           selector == #selector(NSResponder.cancelOperation(_:)) || selector == #selector(NSResponder.moveLeft(_:)) {
            closeLibraryZones()
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            guard control.stringValue.isEmpty else { return false }
            control.window?.close()
            return true
        }
        let items = keyboardPlaylistItems
        guard !items.isEmpty else { return false }
        let current = items.firstIndex(where: \.isPointerHighlighted)
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            highlightKeyboardItem(items[current.map { min($0 + 1, items.count - 1) } ?? 0])
            return true
        case #selector(NSResponder.moveUp(_:)):
            highlightKeyboardItem(items[current.map { max($0 - 1, 0) } ?? 0])
            return true
        case #selector(NSResponder.insertNewline(_:)):
            let item = items[current ?? 0]
            item.performClick(nil)
            return true
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            guard let row = items[current ?? 0] as? PlaylistMenuButton else { return false }
            openLibraryZones(for: row)
            if let first = keyboardPlaylistItems.first(where: { $0 is OutputMenuButton }) {
                highlightKeyboardItem(first)
            }
            return true
        default:
            return false
        }
    }

    @objc private func compactPlaylistClicked(_ sender: PlaylistMenuButton) {
        let playlistTitle = sender.playlistTitle
        guard !playlistTitle.isEmpty else { return }
        compactPlaylistScrollOffset = sender.enclosingScrollView?.contentView.bounds.origin.y ?? 0

        // The zone the menu controls: the one that last started playing, or
        // the fallback zone. Its speaker arrow picks another.
        startCompactPlaylist(playlistTitle, result: sender.searchResult, on: controlledZone?.identifier, sender: sender)
    }

    private func startCompactPlaylist(_ playlistTitle: String, result: LibrarySearchResult?,
                                      on zoneIdentifier: String?, sender: FooterMenuButton?,
                                      completion: (() -> Void)? = nil) {
        guard !isStartingPlayback else { return }
        isStartingPlayback = true
        sender?.isBusy = true

        let encodedTitle = encodedURLComponent(playlistTitle)
        var path = "/play-playlist/\(encodedTitle)"
        if let zoneIdentifier {
            let encodedZone = encodedURLComponent(zoneIdentifier)
            path += "?zone=\(encodedZone)"
        }
        let query = librarySearchQuery
        Task { @MainActor in
            let response: [String: Any]?
            if let result {
                // Search results are found again by the daemon, so this can take a second.
                var body: [String: Any] = ["query": query, "section": result.section, "source": result.source,
                                           "index": result.index, "title": result.title]
                if let zoneIdentifier { body["zone"] = zoneIdentifier }
                response = await daemonRequest("/play-search-result", method: "POST", body: body, timeout: 15)
            } else {
                // Roon pages through every playlist first, which can take a few seconds.
                response = await daemonRequest(path, method: "POST", timeout: 15)
            }
            self.isStartingPlayback = false
            sender?.isBusy = false
            if response?["error"] != nil || response == nil {
                NSSound.beep()
                return
            }
            completion?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.pollStatus()
            }
        }
    }

    // With more than one zone to choose from, opens a list of them below,
    // like the transfer list; clicking again closes it.
    @objc private func compactRandomAlbumClicked(_ sender: FooterMenuButton) {
        guard !isStartingPlayback else { return }
        let zones = libraryZoneChoices
        guard zones.count > 1 || isRandomAlbumListExpanded else {
            startCompactRandomAlbum(on: zones.first?.identifier ?? controlledZone?.identifier, sender: sender)
            return
        }
        isRandomAlbumListExpanded.toggle()
        rebuildCompactPopoverContent()
    }

    // The zones Random Album can play in, drawn like the transfer list's rows.
    private func makeRandomAlbumZoneList(frame: NSRect) -> NSView {
        let zones = libraryZoneChoices
        let area = NSView(frame: frame)
        area.wantsLayer = true
        area.layer?.masksToBounds = true
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 2, width: frame.width, height: frame.height - 4))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = zones.count > 6
        scroll.autohidesScrollers = true
        let list = FlippedPlaylistView(frame: NSRect(x: 0, y: 0, width: frame.width, height: CGFloat(zones.count) * 32))
        for (index, zone) in zones.enumerated() {
            guard let identifier = zone.identifier else { continue }
            let row = OutputMenuButton(frame: NSRect(x: 0, y: CGFloat(index) * 32, width: frame.width, height: 32))
            row.symbolName = OutputMenuButton.symbol(for: zone.name)
            row.hoverColor = NSColor.labelColor.withAlphaComponent(0.12)
            row.hoverInsetY = 1
            row.title = zone.name + (zone.isPlayingOrLoading ? "  ·  Playing" : "")
            row.setAccessibilityLabel("Play a Random Album in \(zone.name)")
            row.identifier = NSUserInterfaceItemIdentifier(identifier)
            row.target = self
            row.action = #selector(randomAlbumZoneChosen(_:))
            row.isEnabled = isRoonReady
            list.addSubview(row)
            row.installIcon()
        }
        scroll.documentView = list
        area.addSubview(scroll)
        return area
    }

    @objc private func randomAlbumZoneChosen(_ sender: OutputMenuButton) {
        guard let identifier = sender.identifier?.rawValue else { return }
        startCompactRandomAlbum(on: identifier, sender: sender)
    }

    private func startCompactRandomAlbum(on zoneIdentifier: String?, sender: FooterMenuButton) {
        guard !isStartingPlayback else { return }
        isStartingPlayback = true
        sender.isBusy = true

        var path = "/play-random-album"
        if let zoneIdentifier {
            let encodedZone = encodedURLComponent(zoneIdentifier)
            path += "?zone=\(encodedZone)"
        }
        Task { @MainActor in
            let response = await daemonRequest(path, method: "POST", timeout: 15)
            self.isStartingPlayback = false
            sender.isBusy = false
            if response?["error"] != nil || response == nil {
                NSSound.beep()
                return
            }
            if self.isRandomAlbumListExpanded {
                self.isRandomAlbumListExpanded = false
                self.rebuildCompactPopoverContent()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.pollStatus()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.pollStatus()
            }
        }
    }

    @MainActor @objc private func openRoon() {
        RoonLink.openRoon()
    }

    // ── Mini player ─────────────────────────────────────────────────────────

    @MainActor @objc private func toggleMiniPlayer() {
        if miniPlayer?.isVisible == true {
            hideMiniPlayer()
        } else {
            showMiniPlayer()
        }
        rebuildCompactPopoverContent()
    }

    @MainActor private func showMiniPlayer() {
        if miniPlayer == nil {
            let controller = MiniPlayerWindowController()
            controller.model.onAction = { [weak self] action in self?.miniPlayerAction(action) }
            controller.model.onChooseZone = { [weak self] identifier in self?.chooseMiniPlayerZone(identifier) }
            controller.model.onTransfer = { [weak self] target in self?.miniPlayerTransfer(to: target) }
            controller.model.onCopyLink = { [weak self] identifier in self?.copySongLink(for: identifier) }
            controller.model.linkNotices = songLinkNotices
            controller.model.onClose = { [weak self] in
                self?.hideMiniPlayer()
                self?.rebuildCompactPopoverContent()
            }
            controller.model.onQueueVisibilityChange = { [weak self] visible in
                self?.isMiniPlayerQueueVisible = visible
                if visible { self?.refreshMiniPlayerQueue(force: true) }
            }
            controller.model.onReveal = { [weak self] in self?.pollStatus() }
            controller.model.onPlayQueueItem = { [weak self] zone, item in
                self?.playMiniPlayerQueueItem(zone: zone, item: item)
            }
            controller.showsOnAllDesktops = miniPlayerOnAllDesktops
            miniPlayer = controller
        }
        miniPlayer?.show()
        if !RoonLink.isSimulating { UserDefaults.standard.set(true, forKey: miniPlayerVisibleKey) }
        refreshNowPlayingIfNeeded()
        updateMiniPlayer()
        updatePollInterval()
    }

    @MainActor private func hideMiniPlayer() {
        miniPlayer?.hide()
        if !RoonLink.isSimulating { UserDefaults.standard.set(false, forKey: miniPlayerVisibleKey) }
        updatePollInterval()
    }

    // The chosen zone, or else the first playing zone in the menu, or its first zone.
    // The zones the mini player swipes through: the menu's, in its order,
    // then with Settings → Mini player → All zones the rest by name. Zones
    // set to Never or hidden until they play are left out.
    private func miniPlayerZones() -> [RoonZoneSnapshot] {
        zoneVisibility.miniPlayerZones(menuZones: displayedCompactZones(), available: availableZones,
                                       showsAll: miniPlayerShowsAllZones)
    }

    // The zone last swiped to, or until then the first one playing.
    private func miniPlayerZone() -> RoonZoneSnapshot? {
        let zones = miniPlayerZones()
        // The zone last swiped to, unless it has since been hidden.
        if let identifier = miniPlayerZoneID, let zone = zones.first(where: { $0.identifier == identifier }) {
            return zone
        }
        return zones.first(where: \.isPlayingOrLoading) ?? zones.first
    }

    private func chooseMiniPlayerZone(_ identifier: String?) {
        miniPlayerZoneID = identifier
        if !isSimulatorLaunch {
            UserDefaults.standard.set(identifier, forKey: miniPlayerZoneIDKey)
        }
        refreshNowPlayingIfNeeded()
        updateMiniPlayer()
    }

    private func miniPlayerAction(_ action: MiniPlayerAction) {
        guard let identifier = miniPlayerZone()?.identifier else { return }
        let encoded = encodedURLComponent(identifier)
        Task { @MainActor in
            _ = await daemonRequest("/zone/\(encoded)/\(action.rawValue)", method: "POST")
            refreshSoon()
        }
    }

    // Moves the mini player's music to another zone, as the menu's transfer
    // list does, asking first if that zone is playing something else. A mini
    // player kept on the old zone moves with the music.
    private func miniPlayerTransfer(to target: String) {
        guard !transferring, let source = miniPlayerZone()?.zoneID,
              let destination = availableZonesByID[target] else { return }
        if destination.isPlayingOrLoading {
            let alert = NSAlert()
            alert.messageText = "Replace what is playing in \(destination.name)?"
            alert.informativeText = "The music moves there and \(destination.name) stops what it is playing now."
            alert.addButton(withTitle: "Move")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task { @MainActor in
            // As in the menu: one move at a time.
            self.transferring = true
            let response = await daemonRequest("/transfer", method: "POST",
                body: ["from": source, "to": target, "confirmed": true])
            self.transferring = false
            if response?["ok"] as? Bool == true {
                // The mini player goes with the music.
                chooseMiniPlayerZone(target)
            } else {
                NSSound.beep()
            }
            pollStatus()
            refreshSoon()
        }
    }

    private func updateMiniPlayer() {
        guard let miniPlayer, miniPlayer.isVisible else { return }
        var state = MiniPlayerState()
        state.showsSkip = showSkipControls
        state.choices = miniPlayerZones().compactMap { zone in
            zone.identifier.map {
                MiniPlayerZoneChoice(id: $0, name: zone.name, track: zone.track, artist: zone.subtitle,
                                     canReceive: zone.zoneID != nil, isPlaying: zone.isPlayingOrLoading)
            }
        }
        var artwork: NSImage?
        if consecutiveStatusFailures >= 3 {
            state.track = "Can’t reach Roon"
        } else if isRoonPaired {
            // Connected, but every zone is hidden from the menu.
            state.track = "No zones to show"
        }
        if let zone = miniPlayerZone(), let identifier = zone.identifier {
            state.zoneID = identifier
            state.zoneName = zone.name
            state.track = zone.track.isEmpty ? "Not playing" : zone.track
            state.artist = zone.artist
            state.album = zone.album
            state.subtitle = zone.subtitle
            state.hasVolume = zone.hasVolume && zone.volume != nil
            state.volumeText = zoneVolumeText(zone)
            state.isPlaying = zone.isPlayingOrLoading
            state.isMuted = zone.isMuted
            state.canPrevious = zone.canPrevious
            state.canNext = zone.canNext
            state.canCopyLink = SongLinkQuery(zone) != nil
            if let imageKey = zone.imageKey, !imageKey.isEmpty {
                artwork = imageKey == miniPlayerArtworkKey
                    ? miniPlayerArtwork ?? zoneArtworkImages[identifier]
                    : zoneArtworkImages[identifier]
                loadMiniPlayerArtwork(imageKey)
            }
        }
        // Every zone's picture, for the row the mini player swipes through.
        var pictures: [String: NSImage] = [:]
        for choice in state.choices { pictures[choice.id] = zoneArtworkImages[choice.id] }
        let changed = pictures.count != miniPlayer.model.zoneArtwork.count
            || pictures.contains { miniPlayer.model.zoneArtwork[$0.key] !== $0.value }
        if miniPlayer.model.state != state { miniPlayer.model.state = state }
        if miniPlayer.model.artwork !== artwork { miniPlayer.model.artwork = artwork }
        if changed { miniPlayer.model.zoneArtwork = pictures }
        refreshMiniPlayerQueue(force: false)
    }

    // 512 pixels, enough for a large window on a Retina screen.
    private func loadMiniPlayerArtwork(_ imageKey: String) {
        // A picture that failed to load is tried again after 30 seconds.
        let retries = miniPlayerArtwork == nil
            && Date().timeIntervalSince(miniPlayerArtworkFailedAt ?? .distantFuture) > 30
        guard imageKey != miniPlayerArtworkKey || retries, !isLoadingMiniPlayerArtwork,
              imageKey.allSatisfy({ $0.isLetter || $0.isNumber }),
              let url = URL(string: "\(daemonBaseURL)/image/\(imageKey)?size=512"),
              let request = daemonURLRequest(url, timeout: 5) else { return }
        isLoadingMiniPlayerArtwork = true
        Task { @MainActor in
            let image = await (try? daemonSession.data(for: request)).flatMap { NSImage(data: $0.0) }
            self.isLoadingMiniPlayerArtwork = false
            // Remember the key even when loading fails, so it is not retried
            // on every check; the menu's smaller copy shows meanwhile.
            self.miniPlayerArtworkKey = imageKey
            self.miniPlayerArtwork = image
            self.miniPlayerArtworkFailedAt = image == nil ? Date() : nil
            self.updateMiniPlayer()
        }
    }

    // Read Up Next when it appears, when the track changes, and every 30
    // seconds, and the lists of the zones either side, ready for a swipe.
    private func refreshMiniPlayerQueue(force: Bool) {
        guard isMiniPlayerQueueVisible, miniPlayer?.isVisible == true,
              let zone = miniPlayerZone(), let identifier = zone.identifier else { return }
        fetchMiniPlayerQueue(zone, force: force)
        let zones = miniPlayerZones()
        if let index = zones.firstIndex(where: { $0.identifier == identifier }) {
            for neighbour in [index - 1, index + 1] where zones.indices.contains(neighbour) {
                fetchMiniPlayerQueue(zones[neighbour], force: false)
            }
        }
        publishMiniPlayerQueue()
    }

    private func fetchMiniPlayerQueue(_ zone: RoonZoneSnapshot, force: Bool) {
        guard let identifier = zone.identifier, !fetchingMiniPlayerQueues.contains(identifier) else { return }
        if !force, miniPlayerQueueTracks[identifier] == zone.track,
           let fetched = miniPlayerQueueFetchedAt[identifier],
           Date().timeIntervalSince(fetched) < 30 { return }
        fetchingMiniPlayerQueues.insert(identifier)
        miniPlayerQueueTracks[identifier] = zone.track
        miniPlayerQueueFetchedAt[identifier] = Date()
        let encoded = encodedURLComponent(identifier)
        Task { @MainActor in
            // A little longer than the helper waits for Roon, so its answer arrives.
            let response = await daemonRequest("/zone/\(encoded)/queue", timeout: 20)
            self.fetchingMiniPlayerQueues.remove(identifier)
            if let items = response?["items"] as? [[String: Any]] {
                var queue = items.compactMap { item -> MiniPlayerQueueItem? in
                    guard let id = (item["id"] as? NSNumber)?.intValue else { return nil }
                    return MiniPlayerQueueItem(id: id, track: item["track"] as? String ?? "",
                                               artist: item["artist"] as? String ?? "",
                                               length: (item["length"] as? NSNumber)?.intValue,
                                               work: item["work"] as? String)
                }
                // Roon's queue starts with the track that is playing.
                if let first = queue.first, first.track == zone.track { queue.removeFirst() }
                self.miniPlayerQueues[identifier] = queue
                self.miniPlayerQueueIsCut[identifier] = (response?["truncated"] as? Bool) == true
                self.miniPlayerQueueSeconds[identifier] = (response?["seconds"] as? NSNumber)?.intValue
            }
            self.publishMiniPlayerQueue()
        }
    }

    // Shows the current zone's list, in the same update as its name and
    // track when it is already known, so they change together.
    private func publishMiniPlayerQueue() {
        guard let model = miniPlayer?.model, let identifier = miniPlayerZone()?.identifier else { return }
        let queue = miniPlayerQueues[identifier] ?? []
        let isLoading = miniPlayerQueues[identifier] == nil && fetchingMiniPlayerQueues.contains(identifier)
        let failed = miniPlayerQueues[identifier] == nil && !isLoading && miniPlayerQueueFetchedAt[identifier] != nil
        let isCut = miniPlayerQueueIsCut[identifier] == true
        if model.queueZoneID != identifier { model.queueZoneID = identifier }
        if model.queue != queue { model.queue = queue }
        if model.isLoadingQueue != isLoading { model.isLoadingQueue = isLoading }
        if model.queueFailed != failed { model.queueFailed = failed }
        if model.queueIsCut != isCut { model.queueIsCut = isCut }
        let seconds = miniPlayerQueueSeconds[identifier]
        if model.queueSeconds != seconds { model.queueSeconds = seconds }
    }

    // Only for the zone the list belongs to: a click on a list fading out
    // after a swipe does nothing.
    private func playMiniPlayerQueueItem(zone: String, item queueItemID: Int) {
        guard let identifier = miniPlayerZone()?.identifier, identifier == zone else { return }
        let encoded = encodedURLComponent(identifier)
        Task { @MainActor in
            _ = await daemonRequest("/zone/\(encoded)/play-from-here", method: "POST",
                                    body: ["queue_item_id": queueItemID], timeout: 10)
            refreshSoon()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            refreshMiniPlayerQueue(force: true)
        }
    }

    @MainActor @objc private func openCompactSettings(_ sender: NSButton) {
        showSetup(on: sender.window?.screen, besideMenu: sender.window?.frame)
    }

    private func rebuildCompactPopoverContent() {
        guard isSystemPanelVisible else { return }
        panelRevision += 1
        refreshNowPlayingIfNeeded()
    }

    // A change made in Settings beside the open menu: the menu eases to its
    // new width and each zone's buttons slide to their new places.
    fileprivate var animatesNextRebuild = false

    private func rebuildCompactPopoverContentAnimated() {
        guard isSystemPanelVisible else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            rebuildCompactPopoverContent()
            return
        }
        animatesNextRebuild = true
        withAnimation(.timingCurve(0.2, 0, 0, 1, duration: menuChangeDuration)) {
            rebuildCompactPopoverContent()
        }
    }

    // The controls in order, their positions, the volume's and the menu width.
    private func compactZoneLayout(_ zone: RoonZoneSnapshot, display: CompactZoneDisplay) -> [CGFloat] {
        zoneControls(zone).enumerated().flatMap { slot, control in
            [CGFloat(control.action.rawValue), display.controlCenter(slot)]
        } + [display.volumeCenter, display.transferCenter, compactMenuWidth]
    }

    private func updateCompactZoneViews(with zones: [RoonZoneSnapshot]) {
        let displays = zones.map(compactZoneDisplay)
        let moved = zip(zones, displays).contains { zone, display in
            guard let identifier = zone.identifier else { return false }
            return compactZoneLayouts[identifier] != compactZoneLayout(zone, display: display)
        }
        if moved {
            rebuildCompactPopoverContent()
            return
        }
        compactPanelContentView?.zones = displays
        for zone in zones {
            guard let identifier = zone.identifier else { continue }
            let controls = zoneControls(zone)
            if let play = controls.first(where: { $0.action == .playPause }),
               let button = compactZonePlayButtons[identifier] {
                button.image = compactControlImage(for: play)
                button.toolTip = "\(play.title) \(zone.name)"
                button.setAccessibilityLabel(button.toolTip)
            }
            if let mute = controls.first(where: { $0.action == .mute }),
               let button = compactZoneMuteButtons[identifier] {
                button.image = compactControlImage(for: mute)
                button.toolTip = "\(mute.title) \(zone.name)"
                button.setAccessibilityLabel(button.toolTip)
            }
            for control in controls where control.action == .previous || control.action == .next {
                compactZoneSkipButtons[identifier]?[control.action]?.setControlEnabled(control.enabled)
            }
        }
    }

    @objc private func zonePopoverControlClicked(_ sender: ZoneControlButton) {
        sendZoneControl(sender.controlAction, to: sender.zoneIdentifier)
    }

    // A keyboard shortcut from Settings, for the zone the menu bar controls:
    // the zone music last started in while it plays, else the default zone.
    private func performShortcut(_ action: ShortcutAction) {
        let target = action == .playPause ? playPauseShortcutTarget() : controlledZone?.identifier
        guard let target else {
            NSSound.beep()
            return
        }
        sendZoneControl(action.controlAction, to: target)
    }

    // The zone a play or pause shortcut last paused, and the zones still
    // playing then. Pausing hands control to another zone, so without this a
    // second press would start or pause that zone instead of resuming.
    private var shortcutPause: (zone: String, othersPlaying: Set<String>)?

    private func playPauseShortcutTarget() -> String? {
        let controlled = controlledZone
        if let pause = shortcutPause,
           let paused = availableZones.first(where: { $0.identifier == pause.zone }), !paused.isPlayingOrLoading {
            // Resume it, unless music has since started in another zone.
            let startedElsewhere = controlled?.isPlayingOrLoading == true
                && !pause.othersPlaying.contains(controlled?.identifier ?? "")
            if !startedElsewhere {
                shortcutPause = nil
                return pause.zone
            }
        }
        shortcutPause = nil
        guard let controlled, let identifier = controlled.identifier else { return nil }
        if controlled.isPlayingOrLoading {
            let others = availableZones.filter(\.isPlayingOrLoading).compactMap(\.identifier).filter { $0 != identifier }
            shortcutPause = (identifier, Set(others))
        }
        return identifier
    }

    private func sendZoneControl(_ action: ControlAction, to zoneIdentifier: String) {
        let isPausing = action == .playPause
            && availableZones.contains { zone in
                zone.identifier == zoneIdentifier && zone.isPlayingOrLoading
            }
        if isPausing {
            beginPausingStatus(for: zoneIdentifier)
        }
        let actionPath: String
        switch action {
        case .playPause: actionPath = "playpause"
        case .volumeDown: actionPath = "down"
        case .mute: actionPath = "mute"
        case .volumeUp: actionPath = "up"
        case .previous: actionPath = "previous"
        case .next: actionPath = "next"
        }
        let identifier = encodedURLComponent(zoneIdentifier)
        Task { @MainActor in
            let response = await daemonRequest("/zone/\(identifier)/\(actionPath)", method: "POST")
            if isPausing, response == nil {
                failPausingStatus(for: zoneIdentifier)
            }
            refreshSoon()
        }
    }

}

// The menu grows down from the status item. Keep the child at the top
// even when AppKit applies the window resize one frame after SwiftUI.
private final class TopAlignedPanelHost: NSView {
    override var isFlipped: Bool { true }

}

private struct CompactPanelHost: NSViewRepresentable {
    let appDelegate: AppDelegate
    let revision: Int
    let visibleWidth: CGFloat
    let visibleBaseHeight: CGFloat
    let visibleHeight: CGFloat
    let visiblePlaylistHeight: CGFloat

    final class Coordinator {
        var installedRevision = -1
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        TopAlignedPanelHost(frame: .zero)
    }

    func updateNSView(_ host: NSView, context: Context) {
        let previous = host.subviews.first as? MenuPopoverContainerView
        let fullHeight = appDelegate.transferHeight
        let height = max(0, visibleHeight)
        let fullPlaylistHeight = appDelegate.playlistAreaHeight
        let playlistHeight = max(0, visiblePlaylistHeight)
        // Apply the same height to the window and its contents in this frame, with
        // the top edge fixed. Left to SwiftUI, the window resizes from its bottom
        // edge and jumps away from the menu bar for a frame, as when the playlist
        // list opens or closes. resizePanel does nothing when the size is unchanged.
        appDelegate.resizePanel(width: visibleWidth, height: visibleBaseHeight + height + playlistHeight)
        // Keep the outgoing list until the last frame of the closing animation.
        if fullHeight == 0, height > 0, let previous, previous.drawer != nil {
            previous.revealDrawer(height: height)
            return
        }
        if fullPlaylistHeight == 0, playlistHeight > 0, let previous, previous.playlistArea != nil {
            previous.revealPlaylist(height: playlistHeight)
            return
        }
        if context.coordinator.installedRevision == revision {
            previous?.revealDrawer(height: min(height, fullHeight))
            previous?.revealPlaylist(height: min(playlistHeight, fullPlaylistHeight))
            return
        }
        let content = appDelegate.makeCompactPopoverContent()
        content.autoresizingMask = []
        content.revealDrawer(height: min(height, fullHeight))
        content.revealPlaylist(height: min(playlistHeight, fullPlaylistHeight))
        let animates = appDelegate.animatesNextRebuild
        appDelegate.animatesNextRebuild = false
        let oldButtons = animates ? previous.map(Self.zoneButtonPositions) ?? [:] : [:]
        previous?.removeFromSuperview()
        host.addSubview(content)
        content.adoptPointer(from: previous)
        context.coordinator.installedRevision = revision
        if animates, let previous {
            Self.slideZoneButtons(in: content, from: oldButtons)
            let hadVolume = Set(previous.zones.filter { !$0.volume.isEmpty }.map(\.identifier))
            content.fadeInVolumes(of: Set(content.zones.filter {
                !$0.volume.isEmpty && !hadVolume.contains($0.identifier)
            }.map(\.identifier)))
        }
    }
}

extension CompactPanelHost {
    // Where each zone button sits across its row, by zone and action.
    static func zoneButtonPositions(in container: NSView) -> [String: CGFloat] {
        var positions: [String: CGFloat] = [:]
        for view in container.subviews {
            if let key = slideKey(view) { positions[key] = view.frame.minX }
        }
        return positions
    }

    // Only the zone's own buttons move. Rows, text and divider lines change
    // in place: fading or moving those through the menu's material flickers.
    private static func slideKey(_ view: NSView) -> String? {
        if let button = view as? ZoneControlButton {
            return "\(button.zoneIdentifier)|\(button.controlAction.rawValue)"
        }
        if let button = view as? NSButton, !(button is FooterMenuButton), let identifier = button.identifier?.rawValue {
            return "transfer|\(identifier)"
        }
        return nil
    }

    // Buttons that were already there slide from where they were; buttons
    // just turned on fade in where they belong.
    // They move only across: a setting never moves a button to another row.
    static func slideZoneButtons(in container: NSView, from oldPositions: [String: CGFloat]) {
        // The layers move, not the frames: the menu may still lay its rows
        // out after this, and a frame animation would fight that layout.
        let timing = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
        for view in container.subviews {
            guard let key = slideKey(view) else { continue }
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            let animation: CABasicAnimation
            if let oldX = oldPositions[key] {
                let offset = oldX - view.frame.minX
                guard abs(offset) > 0.5 else { continue }
                animation = CABasicAnimation(keyPath: "transform.translation.x")
                animation.fromValue = offset
                animation.toValue = 0
            } else {
                animation = CABasicAnimation(keyPath: "opacity")
                animation.fromValue = 0
                animation.toValue = 1
            }
            animation.duration = menuChangeDuration
            animation.timingFunction = timing
            layer.add(animation, forKey: "zoneSlide")
        }
    }
}

private struct AnimatedPanel: View, Animatable {
    let appDelegate: AppDelegate
    let revision: Int
    // The width eases only when a change in Settings asks for it. The
    // height of the rows changes at once: rows and divider lines do not move.
    var baseWidth: CGFloat
    let baseHeight: CGFloat
    var drawerHeight: CGFloat
    var playlistHeight: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(baseWidth, AnimatablePair(drawerHeight, playlistHeight)) }
        set {
            baseWidth = newValue.first
            drawerHeight = newValue.second.first
            playlistHeight = newValue.second.second
        }
    }

    var body: some View {
        let width = baseWidth.rounded()
        let base = baseHeight.rounded()
        let height = drawerHeight.rounded()
        let playlist = playlistHeight.rounded()
        CompactPanelHost(appDelegate: appDelegate, revision: revision, visibleWidth: width,
                         visibleBaseHeight: base, visibleHeight: height, visiblePlaylistHeight: playlist)
            .frame(width: width, height: base + height + playlist, alignment: .top)
            .transaction { $0.animation = nil }
    }
}

private struct RoonMenuContent: View {
    @ObservedObject var appDelegate: AppDelegate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let size = appDelegate.compactPopoverSize()
        let height = appDelegate.transferHeight
        let playlist = appDelegate.playlistAreaHeight
        let base = NSSize(width: size.width, height: size.height - height - playlist)
        AnimatedPanel(appDelegate: appDelegate, revision: appDelegate.panelRevision,
                      baseWidth: base.width, baseHeight: base.height, drawerHeight: height, playlistHeight: playlist)
            .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.32), value: height)
            .animation(reduceMotion ? nil : .timingCurve(0.2, 0, 0, 1, duration: 0.22), value: playlist)
            .onAppear { appDelegate.systemPanelDidAppear() }
            .onDisappear { appDelegate.systemPanelDidDisappear() }
    }
}

@main
private struct RoonVolumeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            RoonMenuContent(appDelegate: appDelegate)
        } label: {
            Image(nsImage: appDelegate.menuBarImage)
                .help(appDelegate.statusMessage)
        }
        .menuBarExtraStyle(.window)
    }
}
