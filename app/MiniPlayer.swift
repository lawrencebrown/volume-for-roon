import AppKit
import SwiftUI

// A small window that stays above other windows and shows one zone: artwork,
// track and artist, previous, play or pause, next, volume and mute. Drag it
// anywhere. It follows the zone at the top of the menu unless a zone is chosen
// from its name.

struct MiniPlayerZoneChoice: Identifiable, Equatable {
    let id: String
    let name: String
    var track = ""
    var artist = ""
    // Playback can move only to a zone, not a lone output.
    var canReceive = true
    var isPlaying = false
}

struct MiniPlayerState: Equatable {
    var zoneID = ""
    // Until Roon answers, which takes a few seconds after the app opens.
    var zoneName = "Roon"
    var track = "Connecting…"
    var artist = ""
    var album = ""
    // Under the track when there is no album line. See RoonZoneSnapshot.subtitle.
    var subtitle = ""
    var volumeText = ""
    var hasVolume = false
    var isPlaying = false
    var isMuted = false
    var canPrevious = false
    var canNext = false
    // Settings → Show previous and next.
    var showsSkip = true
    var choices: [MiniPlayerZoneChoice] = []
    // There is a song to look up. See SongLinkQuery.
    var canCopyLink = false
}

// Where copying a song's link has got to, shown for a moment.
enum SongLinkNotice: Equatable {
    case looking, copied, notFound, failed

    var text: String {
        switch self {
        case .looking: return "Finding link…"
        case .copied: return "Link copied"
        case .notFound: return "No link found"
        case .failed: return "Can’t get link"
        }
    }

    var symbol: String {
        switch self {
        case .looking: return "ellipsis.circle.fill"
        case .copied: return "checkmark.circle.fill"
        case .notFound, .failed: return "exclamationmark.circle.fill"
        }
    }
}

struct MiniPlayerQueueItem: Identifiable, Equatable {
    let id: Int
    let track: String
    let artist: String
    let length: Int?
    // The work this song is part of. Roon queues a work as one item, so its
    // songs cannot be played from the list.
    var work: String?
}

enum MiniPlayerAction: String {
    case previous, playpause, next, down, up, mute
}

final class MiniPlayerModel: ObservableObject {
    @Published var state = MiniPlayerState()
    @Published var artwork: NSImage?
    // While the window glides to another layout, the contents are laid out
    // at the size it is heading for, pinned to the edges that stay put, and
    // the window reveals or covers them. Nil the rest of the time.
    @Published var layoutSize: NSSize?
    @Published var layoutAlignment: Alignment = .topLeading
    var onAction: (MiniPlayerAction) -> Void = { _ in }
    var onChooseZone: (String?) -> Void = { _ in }
    // Slides to a zone: from a page dot or the zone list. Set by the window.
    var onSelectZone: (String) -> Void = { _ in }
    // The artwork is a pager: every zone's picture in one row, in the zones'
    // order, that moves with the fingers. Progress is in artwork widths;
    // positive moves the row right, bringing in the zone to the left.
    @Published var swipeProgress: CGFloat = 0
    @Published var swipeAnimates = true
    @Published var isSwiping = false
    // How the row settles: a spring that starts at the fingers' speed.
    @Published var settleAnimation: Animation = .spring(response: 0.32, dampingFraction: 1)
    // Each zone's picture by zone ID.
    @Published var zoneArtwork: [String: NSImage] = [:]
    // Which way the last change went, so the text drifts the same way.
    @Published var slideDirection: CGFloat = 1
    var onTransfer: (String) -> Void = { _ in }
    // Copies a link to the song playing in a zone.
    var onCopyLink: (String) -> Void = { _ in }
    @Published var linkNotices: [String: SongLinkNotice] = [:]
    var onClose: () -> Void = {}
    // Up Next, shown when the window is pulled down far enough.
    @Published var queue: [MiniPlayerQueueItem] = []
    @Published var isLoadingQueue = false
    // The zone the list belongs to; a new one cross-fades the whole list.
    @Published var queueZoneID = ""
    // The list was longer than the helper reads, so the count is a minimum.
    @Published var queueIsCut = false
    // The list's length when the songs do not add up to it: those inside a
    // work come without their own lengths.
    @Published var queueSeconds: Int?
    // The list could not be read, rather than being empty.
    @Published var queueFailed = false
    var onQueueVisibilityChange: (Bool) -> Void = { _ in }
    // The window came out from behind others, so its details may be old.
    var onReveal: () -> Void = {}
    // The zone the list belongs to, and the song's ID in that zone's queue.
    var onPlayQueueItem: (String, Int) -> Void = { _, _ in }
}

private final class MiniPlayerPanel: NSPanel {
    // Lets the window take clicks and Space without bringing the app forward.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var onClose: () -> Void = {}

    // Esc and Command-W close it, as they do other panels. The app has no
    // menu bar of its own, so Command-W arrives here.
    override func cancelOperation(_ sender: Any?) { onClose() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            onClose()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// Anywhere that is not a control moves the window.
private struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// Four layouts, chosen by the window's shape:
// - strip: artwork down the left edge, details beside it
// - artwork: a square of artwork, with the details and controls over it on hover
// - details: artwork the full width, with the details and controls below it
// - queue: that, with Up Next below
enum MiniPlayerMode: Equatable {
    case strip, artwork, details, queue
}

enum MiniPlayerLayout {
    static let stripHeight: CGFloat = 102
    // The 102-point artwork, 12 points, the controls (about 220) and the margin.
    static let stripMinimumWidth: CGFloat = 360
    // Room for a longer song name, but no wider: past this it is just empty bar.
    static let stripMaximumWidth: CGFloat = 420
    static let margin: CGFloat = 15
    // Zone, track, artist and album (58), a gap (10) and the controls (18).
    static let detailsHeight: CGFloat = 58 + 10 + 18
    static let detailsGap: CGFloat = 12
    // Under edge-to-edge artwork: a gap, the details and a margin.
    static let detailsBlock: CGFloat = detailsGap + detailsHeight + margin
    // Wide enough for the controls over the artwork: minus, volume, plus,
    // speaker, previous, play, next and transfer come to about 213 points,
    // plus the margin on each side.
    static let minimumArtwork: CGFloat = 250
    static let minimumQueueHeight: CGFloat = 140
    // Up Next grows to six and a half songs and no further, the half
    // showing in the fade so a longer list says it scrolls. A fixed limit,
    // not one that follows each zone's list, so swiping never resizes the
    // window. From the divider to the first song is 29 points; a song is
    // 39.5. Like the minimum, it counts from under the details block, and
    // the list runs to the window's edge, past the margin.
    static let queueHeaderHeight: CGFloat = 29
    static let queueRowHeight: CGFloat = 39.5
    static let maximumQueueHeight: CGFloat = queueHeaderHeight + 6.5 * queueRowHeight + detailsGap - margin
    // How far Up Next fades at its edges while there is more to scroll.
    static let queueFadeBottom: CGFloat = 32
    static let queueFadeTop: CGFloat = 14
    // The list reaches this far up into the gap under its heading.
    static let queueTopInset: CGFloat = 6

    static func mode(for size: NSSize) -> MiniPlayerMode {
        if size.height < (stripHeight + minimumArtwork) / 2 { return .strip }
        let extra = size.height - size.width
        if extra < detailsBlock / 2 { return .artwork }
        if extra < detailsBlock + minimumQueueHeight / 2 { return .details }
        return .queue
    }

    // The window size for a size the pointer asks for, so the artwork is
    // always square: the width follows the pointer, and the height steps to
    // the nearest layout, with Up Next taking any height beyond that.
    static func fittedSize(for size: NSSize, maximum: NSSize) -> NSSize {
        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            min(max(value, low), max(low, high))
        }
        switch mode(for: size) {
        case .strip:
            return NSSize(width: clamp(size.width, stripMinimumWidth, stripMaximumWidth), height: stripHeight)
        case .artwork:
            let side = clamp(size.width, minimumArtwork, min(maximum.width, maximum.height))
            return NSSize(width: side, height: side)
        case .details:
            let side = clamp(size.width, minimumArtwork, min(maximum.width, maximum.height - detailsBlock))
            return NSSize(width: side, height: side + detailsBlock)
        case .queue:
            let side = clamp(size.width, minimumArtwork,
                             min(maximum.width, maximum.height - detailsBlock - minimumQueueHeight))
            return NSSize(width: side,
                          height: clamp(size.height, side + detailsBlock + minimumQueueHeight,
                                        min(maximum.height, side + detailsBlock + maximumQueueHeight)))
        }
    }
}

final class MiniPlayerWindowController: NSWindowController, NSWindowDelegate {
    // The strip: 102-point artwork down the left edge, the details beside it.
    static let size = NSSize(width: 360, height: 102)
    let model = MiniPlayerModel()

    init() {
        let panel = MiniPlayerPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            // A real window with its title bar hidden, so macOS draws the
            // rounded corners, edge and shadow as it does for its own windows.
            styleMask: [.titled, .fullSizeContentView, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = Self.collectionBehavior(onAllDesktops: true)
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.title = "Mini Player"
        panel.setAccessibilitySubrole(.floatingWindow)
        // Short, it is a strip like a menu row. Pull it down for large artwork,
        // and further for Up Next.
        panel.contentMinSize = NSSize(width: MiniPlayerLayout.minimumArtwork, height: MiniPlayerLayout.stripHeight)
        panel.contentMaxSize = NSSize(width: 640, height: 1200)

        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.size))
        background.material = .menu
        background.blendingMode = .behindWindow
        background.state = .active
        // Clip edge-to-edge artwork to the window's rounded corners: 10 points
        // before macOS 26, which rounds its windows more.
        background.wantsLayer = true
        background.layer?.cornerRadius = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? 16 : 10
        background.layer?.cornerCurve = .continuous
        background.layer?.masksToBounds = true
        let host = NSHostingView(rootView: MiniPlayerView(model: model))
        host.frame = background.bounds
        host.autoresizingMask = [.width, .height]
        // The title bar is hidden, so use the whole window.
        host.safeAreaRegions = []
        background.addSubview(host)
        panel.contentView = background

        super.init(window: panel)
        panel.delegate = self
        if !panel.setFrameUsingName("MiniPlayer") {
            placeInCorner(panel)
        }
        panel.setFrameAutosaveName("MiniPlayer")
        settle(panel)
        model.onSelectZone = { [weak self] identifier in self?.slide(to: identifier) }
        panel.onClose = { [weak self] in self?.model.onClose() }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleScroll(event)
        }
    }

    // MARK: Swiping between zones

    private var scrollMonitor: Any?
    private var swipeIsCandidate = false
    private var swipeIsTracking = false
    private var swipeConsumesMomentum = false
    private var swipeDistance: CGFloat = 0
    private var swipeVelocity: CGFloat = 0
    private var lastSwipeTime: TimeInterval = 0
    private var lastWheelStep: TimeInterval = 0

    // The artwork's width: the strip's square, or the window's width.
    private var trackWidth: CGFloat {
        guard let window else { return 300 }
        return MiniPlayerLayout.mode(for: window.frame.size) == .strip
            ? MiniPlayerLayout.stripHeight : window.frame.width
    }

    // A two-finger sideways swipe anywhere on the player moves to the next or
    // previous zone. The artwork follows the fingers one to one; a flick or a
    // third of the way across commits. Up and down scrolling passes through.
    private func handleScroll(_ event: NSEvent) -> NSEvent? {
        guard event.window === window else { return event }
        let dx = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : event.scrollingDeltaX * 10
        let dy = event.scrollingDeltaY
        // The glide after the fingers lift belongs to the swipe that started it.
        if event.momentumPhase != [] {
            let consumes = swipeConsumesMomentum
            if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                swipeConsumesMomentum = false
            }
            return consumes ? nil : event
        }
        // A mouse with a sideways wheel, or Shift and the wheel: one step a click.
        // A free-spinning wheel sends many at once, so take one a quarter second.
        if event.phase == [] {
            guard abs(dx) > abs(dy), abs(dx) > 0 else { return event }
            if event.timestamp - lastWheelStep > 0.25 {
                lastWheelStep = event.timestamp
                swipeVelocity = 0
                step(dx > 0 ? -1 : 1, from: 0)
            }
            return nil
        }
        if event.phase.contains(.began) {
            swipeConsumesMomentum = false
            swipeIsCandidate = true
            swipeIsTracking = false
            swipeDistance = 0
            swipeVelocity = 0
            lastSwipeTime = event.timestamp
            return event
        }
        if event.phase.contains(.changed) {
            if swipeIsCandidate && !swipeIsTracking && (dx != 0 || dy != 0) {
                swipeIsCandidate = false
                // Clearly sideways, so a slightly slanted scroll through Up
                // Next stays a scroll.
                swipeIsTracking = abs(dx) > abs(dy) * 1.5
                if swipeIsTracking {
                    model.swipeAnimates = false
                    model.isSwiping = true
                    swipeConsumesMomentum = true
                    // A new swipe takes over from one still settling.
                    swipeDistance = model.swipeProgress * trackWidth
                }
            }
            guard swipeIsTracking else { return event }
            swipeDistance += dx
            let elapsed = event.timestamp - lastSwipeTime
            if elapsed > 0 { swipeVelocity = swipeVelocity * 0.6 + (dx / CGFloat(elapsed)) * 0.4 }
            lastSwipeTime = event.timestamp
            var progress = swipeDistance / trackWidth
            // Past the first or last zone the picture stretches a little
            // instead, with growing resistance; see the artwork view.
            if neighbour(progress > 0 ? -1 : 1) == nil {
                progress = progress / (1 + abs(progress) * 2)
            }
            model.swipeProgress = max(-1, min(1, progress))
            return nil
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            swipeIsCandidate = false
            guard swipeIsTracking else { return event }
            swipeIsTracking = false
            let progress = model.swipeProgress
            let direction = progress > 0 ? -1 : 1
            let flicked = abs(swipeVelocity) > 350 && (swipeVelocity > 0) == (progress > 0)
            if event.phase.contains(.ended), neighbour(direction) != nil, abs(progress) > 0.33 || flicked {
                step(direction, from: progress)
            } else {
                settle(to: 0, from: progress)
            }
            // The list saw this gesture begin, so let it see it end.
            return event
        }
        return swipeIsTracking ? nil : event
    }

    private func neighbour(_ direction: Int) -> String? {
        let choices = model.state.choices
        guard let index = choices.firstIndex(where: { $0.id == model.state.zoneID }) else {
            return choices.first?.id
        }
        let next = index + direction
        return choices.indices.contains(next) ? choices[next].id : nil
    }

    private func step(_ direction: Int, from progress: CGFloat) {
        guard let identifier = neighbour(direction) else {
            settle(to: 0, from: progress)
            return
        }
        change(to: identifier, direction: direction, from: progress)
    }

    // From a page dot or the zone list: the row moves to that zone.
    private func slide(to identifier: String) {
        let choices = model.state.choices
        guard identifier != model.state.zoneID else { return }
        let from = choices.firstIndex(where: { $0.id == model.state.zoneID }) ?? 0
        let to = choices.firstIndex(where: { $0.id == identifier }) ?? from + 1
        change(to: identifier, direction: to > from ? 1 : -1, from: 0, distance: CGFloat(abs(to - from)))
    }

    // The zone changes and the row moves to it in one step, so the pictures
    // never swap places and the text cross-fades straight away.
    private func change(to identifier: String, direction: Int, from progress: CGFloat, distance: CGFloat = 1) {
        model.slideDirection = CGFloat(direction)
        // How far the row still has to go, in artwork widths.
        settle(to: 0, from: progress + CGFloat(direction) * distance, apply: {
            self.model.onChooseZone(identifier)
        })
    }

    // Springs the row home, starting at the speed the fingers left it, with
    // no overshoot. Reduce Motion skips the movement.
    private func settle(to target: CGFloat, from start: CGFloat, apply: (() -> Void)? = nil) {
        let remaining = target - start
        let fingers = swipeVelocity / max(trackWidth, 1)
        swipeVelocity = 0
        let initial = remaining == 0 ? 0 : max(0, min(8, fingers / remaining))
        let stiffness: Double = 260
        model.settleAnimation = .interpolatingSpring(mass: 1, stiffness: stiffness,
                                                     damping: 2 * stiffness.squareRoot(),
                                                     initialVelocity: Double(initial))
        model.swipeAnimates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.isSwiping = true
        apply?()
        model.swipeProgress = target
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        perform(#selector(finishChange), with: nil, afterDelay: 0.5)
    }

    @objc private func finishChange() {
        guard !swipeIsTracking else { return }
        model.isSwiping = false
        // Once settled, the row stops animating: when the zone order changes
        // (a zone starts playing and joins the menu's list), the picture should
        // stay put, not slide across the other zones to its new place.
        model.swipeAnimates = false
    }

    // The window keeps a layout's shape while it is dragged, so the artwork
    // is never cropped. Within a layout it follows the pointer; when the drag
    // crosses into another layout, it glides to the new size.
    private var glideTarget: NSSize?
    private var glideStart: NSSize?
    private var glideTimer: Timer?
    private var glideAnchorsRight = false
    private var glideAnchorsBottom = false
    // Set while this code moves the window itself, so the resize rules
    // don't run again on the way.
    private var isApplyingFrame = false

    // No larger than the screen the window is on.
    private func maximumSize(for window: NSWindow) -> NSSize {
        let limit = window.contentMaxSize
        guard let screen = window.screen ?? NSScreen.main else { return limit }
        return NSSize(width: min(limit.width, screen.visibleFrame.width),
                      height: min(limit.height, screen.visibleFrame.height))
    }

    // Which edges the pointer drags is fixed when the drag starts; the others stay put.
    func windowWillStartLiveResize(_ notification: Notification) {
        guard let window else { return }
        let pointer = NSEvent.mouseLocation
        glideAnchorsRight = pointer.x < window.frame.midX
        glideAnchorsBottom = pointer.y > window.frame.midY
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        if isApplyingFrame { return frameSize }
        let target = MiniPlayerLayout.fittedSize(for: frameSize, maximum: maximumSize(for: sender))
        let current = sender.frame.size
        let changesLayout = MiniPlayerLayout.mode(for: target) != MiniPlayerLayout.mode(for: current)
        guard glideTimer != nil || changesLayout,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return target }
        let start = glideTimer == nil ? current : (glideStart ?? current)
        // Growing, the window reveals the new layout. Shrinking, it closes
        // over the old one and switches when it gets there. Either way the
        // artwork stays square and no gap opens. A change that grows one way
        // and shrinks the other, such as strip to square, has no clean shape
        // in between, so it switches at once.
        let slack: CGFloat = 8
        let dw = target.width - start.width
        let dh = target.height - start.height
        // Within the slack the other side may move the opposite way a little.
        // The window must never be larger than the layout it shows, or its
        // background shows past the artwork's edge, so growing, the layout is
        // the target and a side that shrinks does so at once; shrinking, the
        // layout covers both sizes and a side that grows does so at once.
        let layout: NSSize
        if dw >= -slack && dh >= -slack {
            layout = target
        } else if dw <= slack && dh <= slack {
            layout = NSSize(width: max(start.width, target.width), height: max(start.height, target.height))
        } else {
            finishGlide()
            return target
        }
        glideStart = start
        glideTarget = target
        model.layoutSize = layout
        model.layoutAlignment = Alignment(horizontal: glideAnchorsRight ? .trailing : .leading,
                                          vertical: glideAnchorsBottom ? .bottom : .top)
        if glideTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 120, target: self, selector: #selector(glideStep(_:)),
                              userInfo: nil, repeats: true)
            // Common modes, so it runs while the window is being dragged.
            RunLoop.main.add(timer, forMode: .common)
            glideTimer = timer
        }
        // Any side moving the opposite way takes its new size now.
        var size = current
        if layout == target {
            // Growing: never wider or taller than the target.
            size.width = min(current.width, target.width)
            size.height = min(current.height, target.height)
        } else {
            // Shrinking: a side that grows a little does so at once.
            size.width = max(current.width, target.width) == target.width ? target.width : current.width
            size.height = max(current.height, target.height) == target.height ? target.height : current.height
        }
        return size
    }

    // Eases out: each step covers a share of what is left, about 0.15 seconds in all.
    @objc private func glideStep(_ timer: Timer) {
        guard let window, let target = glideTarget else {
            finishGlide()
            return
        }
        var frame = window.frame
        let dw = target.width - frame.width
        let dh = target.height - frame.height
        // At least a point a step, so it always arrives.
        func move(_ gap: CGFloat) -> CGFloat {
            let share = gap * 0.16
            return abs(share) >= 1 ? share : max(-abs(gap), min(abs(gap), gap < 0 ? -1 : 1))
        }
        let done = abs(dw) < 1 && abs(dh) < 1
        let size = done ? target : NSSize(width: frame.width + move(dw), height: frame.height + move(dh))
        if glideAnchorsRight { frame.origin.x = frame.maxX - size.width }
        if !glideAnchorsBottom { frame.origin.y = frame.maxY - size.height }
        frame.size = size
        window.setFrame(frame, display: true)
        if done { finishGlide() }
    }

    private func finishGlide() {
        glideTimer?.invalidate()
        glideTimer = nil
        glideTarget = nil
        glideStart = nil
        model.layoutSize = nil
    }

    // AppKit can leave the window at the size it last asked for when the
    // pointer lets go mid-glide. Finish at the layout's size either way.
    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window else { return }
        if let target = glideTarget {
            var frame = window.frame
            if glideAnchorsRight { frame.origin.x = frame.maxX - target.width }
            if !glideAnchorsBottom { frame.origin.y = frame.maxY - target.height }
            frame.size = target
            // Keep the contents at the target size until the window gets there.
            glideTimer?.invalidate()
            glideTimer = nil
            isApplyingFrame = true
            window.setFrame(frame, display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            isApplyingFrame = false
            finishGlide()
        } else {
            settle(window)
        }
    }

    // Keep the top-left corner where it is.
    private func settle(_ window: NSWindow) {
        var frame = window.frame
        let size = MiniPlayerLayout.fittedSize(for: frame.size, maximum: maximumSize(for: window))
        guard size != frame.size else { return }
        frame.origin.y += frame.height - size.height
        frame.size = size
        isApplyingFrame = true
        window.setFrame(frame, display: true, animate: false)
        isApplyingFrame = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var isVisible: Bool { window?.isVisible == true }

    // On every desktop, or only the one it was opened on, from Settings.
    var showsOnAllDesktops = true {
        didSet {
            guard showsOnAllDesktops != oldValue, let window else { return }
            window.collectionBehavior = Self.collectionBehavior(onAllDesktops: showsOnAllDesktops)
        }
    }

    private static func collectionBehavior(onAllDesktops: Bool) -> NSWindow.CollectionBehavior {
        onAllDesktops ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.managed, .fullScreenAuxiliary]
    }

    func show() {
        guard let window else { return }
        // Bring it back if the screen it was on has gone.
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) {
            placeInCorner(window)
        }
        window.orderFrontRegardless()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if isOnScreen { model.onReveal() }
    }

    // Whether any of it can be seen: not hidden, minimised or covered.
    var isOnScreen: Bool { isVisible && window?.occlusionState.contains(.visible) == true }

    func hide() {
        window?.orderOut(nil)
        // A swipe cut short by closing does not carry over to next time.
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        swipeIsCandidate = false
        swipeIsTracking = false
        swipeConsumesMomentum = false
        model.swipeProgress = 0
        model.isSwiping = false
        finishGlide()
    }

    private func placeInCorner(_ window: NSWindow) {
        guard let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        // Fit the screen first, in case it is smaller than the one it was on.
        let size = MiniPlayerLayout.fittedSize(for: window.frame.size, maximum: visible.size)
        window.setFrame(NSRect(x: visible.maxX - size.width - 20, y: visible.minY + 20,
                               width: size.width, height: size.height), display: false)
    }
}

private struct MiniPlayerView: View {
    @ObservedObject var model: MiniPlayerModel
    @State private var isHovering = false
    // Where Up Next's songs start and end, measured from the top of the
    // visible list, for fades that show only while there is more to scroll.
    @State private var queueExtent: ClosedRange<CGFloat> = 0...0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Text beside the artwork needs at least this much width.
    private static let minimumSideTextWidth: CGFloat = 170

    var body: some View {
        GeometryReader { proxy in
            let size = model.layoutSize ?? proxy.size
            let width = size.width
            let height = size.height
            let margin = MiniPlayerLayout.margin
            let mode = MiniPlayerLayout.mode(for: size)
            Group {
                switch mode {
                case .strip:
                    strip(width: width, height: height)
                case .artwork:
                    artworkCard(width: width, height: height)
                case .details, .queue:
                    // A square the window's width; Up Next takes any height left.
                    let artHeight = width
                    VStack(spacing: 0) {
                        artwork(width: width, height: max(artHeight, 0), cornerRadius: 0)
                            .overlay(alignment: .bottom) { dotsPill(compact: false).padding(.bottom, 10) }
                            .overlay(alignment: .topTrailing) { linkButton(showsText: true) }
                        details(isStacked: true)
                            // Held to the left margin. At the narrowest width a
                            // long volume can make the controls wider than this;
                            // centred, they would push the text left of Up Next.
                            .frame(width: max(0, width - 2 * margin), height: MiniPlayerLayout.detailsHeight,
                                   alignment: .leading)
                            .padding(.top, MiniPlayerLayout.detailsGap)
                        if mode == .queue {
                            // Whatever height is left, from nothing upwards.
                            upNext
                                .padding(.horizontal, margin)
                                // Runs to the window's bottom edge, where it fades.
                                .frame(width: width, height: max(0, height - width
                                    - MiniPlayerLayout.detailsBlock - MiniPlayerLayout.detailsGap
                                    + margin),
                                    alignment: .top)
                                .clipped()
                                .padding(.top, MiniPlayerLayout.detailsGap)
                                .transition(.opacity)
                        }
                    }
                    .padding(.bottom, mode == .queue ? 0 : margin)
                    .frame(width: width, height: height, alignment: .top)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: model.layoutAlignment)
            .clipped()
            // The artwork follows the pointer; the rest springs into each layout.
            .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86), value: mode)
            // Runs when the view appears and whenever Up Next shows or hides.
            .task(id: mode == .queue) { model.onQueueVisibilityChange(mode == .queue) }
        }
        .foregroundStyle(Color(nsColor: .labelColor))
        .background(WindowDragArea())
        .ignoresSafeArea()
        .overlay(alignment: .topLeading) { closeButton }
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isHovering)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mini Player")
    }

    // A square of artwork edge to edge down the left, the details beside it.
    private func strip(width: CGFloat, height: CGFloat) -> some View {
        let margin = MiniPlayerLayout.margin
        return HStack(alignment: .center, spacing: 12) {
            artwork(width: height, height: height, cornerRadius: 0)
                .overlay(alignment: .bottom) { dotsPill(compact: true).padding(.bottom, 6) }
                .overlay(alignment: .topTrailing) { linkButton(showsText: false) }
                .layoutPriority(1)
            details(isStacked: false)
                .frame(height: 72)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, margin)
        }
        .frame(width: width, height: height)
    }

    // Artwork filling the square window, with the details and controls over
    // a shade at the bottom while the pointer is over it.
    private func artworkCard(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            artwork(width: width, height: height, cornerRadius: 0)
                // The song and controls take the bottom on hover, so the dots go on top.
                .overlay(alignment: .top) { dotsPill(compact: false).padding(.top, 10) }
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [.black.opacity(0), .black.opacity(0.72)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: min(height, 150))
                VStack(alignment: .leading, spacing: 0) {
                    info(showsAlbum: false, onArtwork: true)
                    controls(onArtwork: true, fillsWidth: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 10)
                }
                // Placed as in the details layout, so the controls keep their
                // distance from the window's edges when it changes to that.
                .frame(width: max(0, width - 2 * MiniPlayerLayout.margin), alignment: .leading)
                .padding(.bottom, MiniPlayerLayout.margin)
            }
            .frame(width: width)
            .opacity(isHovering ? 1 : 0)
        }
        .frame(width: width, height: height)
        .overlay(alignment: .topTrailing) { linkButton(showsText: true) }
    }

    // Beside the artwork: zone, track and artist, with the controls below them.
    // Under it: the album too. The controls line up with the text either way.
    private func details(isStacked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            info(showsAlbum: isStacked, onArtwork: false)
            Spacer(minLength: 0)
            controls(onArtwork: false, fillsWidth: isStacked)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // The old and new zone's text sit on top of each other while they cross.
    private func info(showsAlbum: Bool, onArtwork: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            zoneText(showsAlbum: showsAlbum, onArtwork: onArtwork)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: model.state.zoneID)
    }

    private func zoneText(showsAlbum: Bool, onArtwork: Bool) -> some View {
        let state = model.state
        return VStack(alignment: .leading, spacing: 0) {
            // As the menu writes it: "Kitchen:". Click for the list of zones.
            ZoneNameButton(state: state, onArtwork: onArtwork, onSelect: model.onSelectZone)
                // A long name, such as a group of zones, ends in an ellipsis.
                .frame(maxWidth: .infinity, alignment: .leading)
                // A borderless button keeps a small inset; line the name up with the track.
                .padding(.leading, -2)
                .frame(height: 14)
            Text(state.track)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .frame(height: 16)
                .help(state.track)
            // Two lines of text use Roon's two-line text, three use its
            // three-line text; they differ for radio.
            let artist = showsAlbum ? state.artist : state.subtitle
            Text(artist.isEmpty ? " " : artist)
                .font(.system(size: 11))
                .lineLimit(1)
                .frame(height: 14)
                .help(artist)
            if showsAlbum {
                Text(state.album.isEmpty ? " " : state.album)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(height: 14)
                    .help(state.album)
            }
        }
        .foregroundStyle(onArtwork ? Color.white : Color(nsColor: .labelColor))
        // A new zone's text fades in where it is, with a touch of blur and a
        // small drift the way the artwork went; the old fades out the same way.
        .id(state.zoneID)
        .transition(textTransition)
    }

    private var textTransition: AnyTransition {
        let drift = 8 * model.slideDirection
        return .asymmetric(
            insertion: .modifier(active: SoftFade(x: drift, isHidden: true), identity: SoftFade(x: 0, isHidden: false)),
            removal: .modifier(active: SoftFade(x: -drift, isHidden: true), identity: SoftFade(x: 0, isHidden: false))
        )
    }

    // The zones as dots in a pill on the artwork, the current one bright,
    // shown on hover and while swiping. Click a dot to go to its zone.
    @ViewBuilder
    private func dotsPill(compact: Bool) -> some View {
        let state = model.state
        let dot: CGFloat = compact ? 4 : 5
        let gap: CGFloat = compact ? 4 : 5
        if state.choices.count > 1 && state.choices.count <= (compact ? 8 : 12) {
            HStack(spacing: gap) {
                ForEach(state.choices) { choice in
                    let isCurrent = choice.id == state.zoneID
                    Button { model.onSelectZone(choice.id) } label: {
                        Circle()
                            .fill(Color.white)
                            .opacity(isCurrent ? 1 : 0.42)
                            .frame(width: dot, height: dot)
                            .contentShape(Rectangle().inset(by: -gap / 2))
                    }
                    .buttonStyle(.plain)
                    .help(choice.name)
                        .accessibilityElement()
                        .accessibilityLabel(choice.name)
                        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.zoneID)
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 4 : 5)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
            .opacity(isHovering || model.isSwiping ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.isSwiping)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Zones")
        }
    }

    // "18 songs, 1 hr 12 min"
    private var queueSummary: String {
        let count = model.queue.count
        // Past what the helper reads, the length of the rest is unknown.
        if model.queueIsCut { return "\(count)+ songs" }
        let songs = count == 1 ? "1 song" : "\(count) songs"
        let seconds = model.queueSeconds ?? model.queue.compactMap(\.length).reduce(0, +)
        guard seconds > 0 else { return songs }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
        formatter.unitsStyle = .short
        return [songs, formatter.string(from: TimeInterval(seconds))].compactMap { $0 }.joined(separator: ", ")
    }

    private var upNext: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Text("Up Next")
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 8)
                ZStack(alignment: .trailing) {
                    if !model.queue.isEmpty {
                        Text(queueSummary)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .id(queueSummary)
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: queueSummary)
            }
            .padding(.top, 6)
            // A new zone's list fades in where it is, like its name and
            // track above and in the same moment; the old one fades out.
            // Full width: the fade's blur draws nothing outside its own
            // frame, so a narrower frame would cut off the hover highlights.
            ZStack(alignment: .topLeading) {
                queueList
                    .id(model.queueZoneID)
                    .transition(textTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, -MiniPlayerLayout.margin)
            // The top fade sits in the gap under the heading, so the list's
            // text stays where it was.
            .padding(.top, -MiniPlayerLayout.queueTopInset)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: model.queueZoneID)
        }
    }

    // The list runs to the window's edges, with the margin inside it, so the
    // scroller sits in the margin rather than over the song lengths, and
    // hover highlights are not cut off. Songs that arrive fade up in turn;
    // a song that finishes leaves and the rest move up.
    private var queueList: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            // Each edge fades only while there is more to scroll that way,
            // growing over the first few points, so the list rests at either
            // end with its first or last song crisp.
            let top = min(MiniPlayerLayout.queueFadeTop, max(0, -queueExtent.lowerBound))
            let bottom = min(MiniPlayerLayout.queueFadeBottom, max(0, queueExtent.upperBound - height))
            // Only a song wholly clear of the fades highlights on hover.
            let clear = (top - 1)...(height - bottom + 6)
            ScrollView {
                // At most 100 songs, so all are laid out and the list's full
                // height is known exactly.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.queue.enumerated()), id: \.element.id) { index, item in
                        QueueRow(item: item, clear: clear) { model.onPlayQueueItem(model.queueZoneID, item.id) }
                            .mask(QueueFade(viewport: height, top: top, bottom: bottom))
                            .transition(reduceMotion ? .opacity : .asymmetric(
                                insertion: .modifier(active: SoftFade(x: 0, y: 4, isHidden: true),
                                                     identity: SoftFade(x: 0, y: 0, isHidden: false))
                                    .animation(.easeOut(duration: 0.24).delay(Double(min(index, 8)) * 0.03)),
                                removal: .opacity))
                    }
                }
                // The rows' own inset brings the text back to the margin.
                .padding(.horizontal, MiniPlayerLayout.margin - QueueRow.inset)
                .padding(.top, MiniPlayerLayout.queueTopInset)
                // The last song's text ends a margin above the window's edge.
                .padding(.bottom, MiniPlayerLayout.margin - 5)
                .background(GeometryReader { content in
                    let frame = content.frame(in: .named(QueueRow.space))
                    Color.clear
                        .task(id: frame) { measureQueue(frame) }
                })
            }
            .coordinateSpace(name: QueueRow.space)
        }
        .overlay(alignment: .topLeading) {
            if model.queue.isEmpty && !model.queueZoneID.isEmpty {
                // Only a slow list says it is loading; a quick one just appears.
                Text(model.isLoadingQueue ? "Loading…"
                     : model.queueFailed ? "Couldn’t load Up Next." : "Nothing else is queued.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2 + MiniPlayerLayout.queueTopInset)
                    .padding(.leading, MiniPlayerLayout.margin)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)
                        .delay(model.isLoadingQueue ? 0.5 : 0.15)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: model.queue)
    }

    private func measureQueue(_ frame: CGRect) {
        let extent = frame.minY...max(frame.minY, frame.maxY)
        if extent != queueExtent { queueExtent = extent }
    }

    // As in the menu: rounded corners, or a plain tile when there is no picture.
    // Fills the frame it is given, which the window keeps square.
    private func artwork(width: CGFloat, height: CGFloat, cornerRadius: CGFloat) -> some View {
        let choices = model.state.choices
        let index = choices.firstIndex(where: { $0.id == model.state.zoneID })
        let progress = model.swipeProgress
        // Past either end there is no zone to bring in: the picture stretches
        // toward the fingers instead of sliding off to show the background.
        let atStart = index == 0 && progress > 0
        let atEnd = index.map { $0 == choices.count - 1 } == true && progress < 0
        let overscroll = atStart || atEnd || index == nil
        let position = (overscroll ? 0 : progress) - CGFloat(index ?? 0)
        let stretch = overscroll ? abs(progress) * 0.12 : 0
        return Group {
            if let index {
                HStack(spacing: 0) {
                    ForEach(choices) { choice in
                        artworkPage(choice.id == model.state.zoneID ? model.artwork : model.zoneArtwork[choice.id],
                                    width: width, height: height)
                    }
                }
                .frame(width: width * CGFloat(choices.count), height: height, alignment: .leading)
                .offset(x: position * width)
                .frame(width: width, height: height, alignment: .leading)
                .scaleEffect(1 + stretch, anchor: atStart ? .leading : .trailing)
                .accessibilityValue("\(index + 1) of \(choices.count)")
            } else {
                artworkPage(model.artwork, width: width, height: height)
            }
        }
        .animation(model.swipeAnimates && !reduceMotion ? model.settleAnimation : nil, value: position)
        .animation(model.swipeAnimates && !reduceMotion ? model.settleAnimation : nil, value: stretch)
        .frame(width: width, height: height)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }

    // One zone's picture, filling the square; a plain tile when there is none.
    private func artworkPage(_ image: NSImage?, width: CGFloat, height: CGFloat) -> some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                // A plain tile a shade off the window, like a picture still loading.
                Color.primary.opacity(0.08)
            }
        }
        .frame(width: width, height: height)
        .clipped()
    }

    // The menu's order and spacing: minus, volume, plus, speaker, then
    // previous, play or pause and next, and the menu's transfer arrows last.
    // With `fillsWidth` the arrows sit at the right, over the divider's end.
    private func controls(onArtwork: Bool, fillsWidth: Bool = false) -> some View {
        let state = model.state
        // A volume in decibels is wider, so the rest sits closer to fit.
        let gap: CGFloat = state.volumeText.hasSuffix("dB") ? 7 : 9
        // At the narrowest width this puts the bar midway between next and
        // the arrows; in a wider window the bar stays with the arrows.
        let barGap = fillsWidth && gap == 9 ? 14 : gap
        return HStack(spacing: gap) {
            if state.hasVolume {
                HStack(spacing: 0) {
                    control(.down, nil, "Volume Down", enabled: true, onArtwork: onArtwork)
                    Text(state.volumeText)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .frame(minWidth: volumeSlotWidth)
                        .padding(.horizontal, 6)
                        .foregroundStyle(onArtwork ? Color.white : Color(nsColor: .labelColor))
                        .accessibilityLabel("Volume \(state.volumeText)")
                    control(.up, nil, "Volume Up", enabled: true, onArtwork: onArtwork)
                }
                control(.mute, state.isMuted ? Self.mutedImage : bundledTemplateImage("compact-speaker"),
                        state.isMuted ? "Unmute" : "Mute", enabled: true, onArtwork: onArtwork)
            }
            if state.showsSkip {
                control(.previous, Self.symbol("backward.fill"), "Previous Track", enabled: state.canPrevious, onArtwork: onArtwork)
            }
            control(.playpause, bundledTemplateImage(state.isPlaying ? "compact-pause" : "compact-play"),
                    state.isPlaying ? "Pause" : "Play", enabled: !state.zoneID.isEmpty, onArtwork: onArtwork)
            if state.showsSkip {
                control(.next, Self.symbol("forward.fill"), "Next Track", enabled: state.canNext, onArtwork: onArtwork)
            }
            // A thin bar sets the transfer arrows apart, as in the menu.
            HStack(spacing: 0) {
                if fillsWidth { Spacer(minLength: 0) }
                Rectangle()
                    .fill(onArtwork ? Color.white.opacity(0.35) : Color(nsColor: .labelColor).opacity(0.18))
                    .frame(width: 1, height: 12)
                    .accessibilityHidden(true)
                    .padding(.trailing, barGap)
                TransferMenuButton(state: state, onArtwork: onArtwork, onTransfer: model.onTransfer)
                    .frame(width: 18, height: 18)
                    // The arrows are drawn 3 points inside their button.
                    .padding(.trailing, fillsWidth ? -3 : 0)
            }
        }
        .frame(height: 18)
    }

    private var volumeSlotWidth: CGFloat {
        ceil(("100" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width)
    }

    private static func symbol(_ name: String, size: CGFloat = 9.5) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
        image?.isTemplate = true
        return image
    }

    private static let mutedImage = symbol("speaker.slash.fill", size: 13)

    private func control(_ action: MiniPlayerAction, _ image: NSImage?, _ title: String, enabled: Bool,
                         onArtwork: Bool) -> some View {
        MenuControlButton(action: action, image: image, title: title, enabled: enabled, onArtwork: onArtwork) {
            model.onAction(action)
        }
        .frame(width: 18, height: 18)
    }

    // Opposite the close button, and drawn like it. It says what happened
    // for a moment, even once the pointer has left; the small artwork of the
    // strip has room only for the symbol.
    private func linkButton(showsText: Bool) -> some View {
        let zone = model.state.zoneID
        let notice = model.linkNotices[zone]
        return Button {
            model.onCopyLink(zone)
        } label: {
            HStack(spacing: 4) {
                if showsText, let notice {
                    Text(notice.text)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .frame(height: 16)
                        .background(Capsule().fill(Color.black.opacity(0.45)))
                        .transition(.opacity)
                }
                Image(systemName: notice?.symbol ?? "link.circle.fill")
                    .font(.system(size: 14))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.black.opacity(0.45))
            }
        }
        .buttonStyle(.plain)
        .disabled(notice == .looking)
        .padding(6)
        .opacity(notice != nil || (isHovering && model.state.canCopyLink) ? 1 : 0)
        .allowsHitTesting(model.state.canCopyLink)
        .accessibilityHidden(!model.state.canCopyLink)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: notice)
        .help(notice?.text ?? "Copy Song Link")
        .accessibilityLabel(notice?.text ?? "Copy Song Link")
    }

    private var closeButton: some View {
        Button {
            model.onClose()
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.black.opacity(0.45))
        }
        .buttonStyle(.plain)
        .padding(6)
        .opacity(isHovering ? 1 : 0)
        .help("Close Mini Player")
        .accessibilityLabel("Close Mini Player")
    }
}

// The menu's own control button: solid discs for minus and plus, its icons,
// and its press animation.
private struct MenuControlButton: NSViewRepresentable {
    let action: MiniPlayerAction
    let image: NSImage?
    let title: String
    let enabled: Bool
    // Over artwork, the controls are drawn light, as in Dark Mode.
    let onArtwork: Bool
    let onPress: () -> Void

    final class Coordinator: NSObject {
        var onPress: () -> Void = {}
        @objc func pressed(_ sender: NSButton) { onPress() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MenuSymbolButton {
        let button = MenuSymbolButton(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        button.target = context.coordinator
        button.action = #selector(Coordinator.pressed(_:))
        switch action {
        case .down: button.controlAction = .volumeDown
        case .up: button.controlAction = .volumeUp
        case .mute: button.controlAction = .mute
        case .previous, .playpause, .next: button.controlAction = .playPause
        }
        if action == .playpause {
            // Space plays or pauses once the window has been clicked.
            button.keyEquivalent = " "
        }
        return button
    }

    func updateNSView(_ button: MenuSymbolButton, context: Context) {
        context.coordinator.onPress = onPress
        if button.image !== image { button.image = image }
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.isEnabled = enabled
        button.alphaValue = enabled ? 1 : 0.35
        button.appearance = onArtwork ? NSAppearance(named: .darkAqua) : nil
        button.needsDisplay = true
    }
}

// A zone in a menu as Roon lists it: the name, and under it what is playing.
private func zoneMenuTitle(name: String, track: String, artist: String) -> NSAttributedString {
    let title = NSMutableAttributedString(string: name, attributes: [.font: NSFont.menuFont(ofSize: 0)])
    let playing = [track, artist].filter { !$0.isEmpty }.joined(separator: " – ")
    if !playing.isEmpty {
        title.append(NSAttributedString(string: "\n" + playing, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
    }
    return title
}

// The zone name, written as the menu writes it ("Kitchen:"). Click it for
// the list of zones, the current one ticked, to show another.
private struct ZoneNameButton: NSViewRepresentable {
    let state: MiniPlayerState
    let onArtwork: Bool
    let onSelect: (String) -> Void

    final class Coordinator: NSObject {
        var state = MiniPlayerState()
        var onSelect: (String) -> Void = { _ in }

        @objc func open(_ sender: NSButton) {
            let menu = NSMenu()
            for choice in state.choices {
                let item = NSMenuItem(title: choice.name, action: #selector(choose(_:)), keyEquivalent: "")
                item.attributedTitle = zoneMenuTitle(name: choice.name, track: choice.track, artist: choice.artist)
                item.target = self
                item.representedObject = choice.id
                item.state = choice.id == state.zoneID ? .on : .off
                menu.addItem(item)
            }
            let y = sender.isFlipped ? sender.bounds.height + 4 : -4
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: sender)
        }

        @objc func choose(_ item: NSMenuItem) {
            guard let identifier = item.representedObject as? String else { return }
            onSelect(identifier)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.open(_:)))
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.focusRingType = .none
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.cell?.lineBreakMode = .byTruncatingTail
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.state = state
        context.coordinator.onSelect = onSelect
        let name = state.zoneName.hasSuffix(":") ? state.zoneName : "\(state.zoneName):"
        button.attributedTitle = NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: onArtwork ? NSColor.white : NSColor.labelColor,
        ])
        button.toolTip = state.choices.count > 1 ? "\(state.zoneName). Choose a zone, or swipe sideways" : state.zoneName
        button.setAccessibilityLabel("Zone: \(state.zoneName). Choose a zone")
    }
}

// The menu's transfer arrows. Click to move the music to another zone, in
// Roon's layout: this zone and what it plays, then the zones to move it to.
private struct TransferMenuButton: NSViewRepresentable {
    let state: MiniPlayerState
    let onArtwork: Bool
    let onTransfer: (String) -> Void

    final class Coordinator: NSObject {
        var state = MiniPlayerState()
        var onTransfer: (String) -> Void = { _ in }

        @objc func open(_ sender: NSButton) {
            let menu = NSMenu()
            let current = state.choices.first(where: { $0.id == state.zoneID })
            let header = NSMenuItem(title: state.zoneName, action: nil, keyEquivalent: "")
            header.attributedTitle = zoneMenuTitle(name: state.zoneName, track: current?.track ?? "",
                                                   artist: current?.artist ?? "")
            header.isEnabled = false
            menu.addItem(header)
            menu.addItem(.separator())
            let targets = state.choices.filter { $0.canReceive && $0.id != state.zoneID }
            let title = NSMenuItem(title: targets.isEmpty ? "No Other Zones" : "Transfer To",
                                   action: nil, keyEquivalent: "")
            title.isEnabled = false
            menu.addItem(title)
            for target in targets {
                let item = NSMenuItem(title: target.name, action: #selector(transfer(_:)), keyEquivalent: "")
                item.attributedTitle = zoneMenuTitle(name: target.name, track: target.track, artist: target.artist)
                item.target = self
                item.representedObject = target.id
                menu.addItem(item)
            }
            let y = sender.isFlipped ? sender.bounds.height + 4 : -4
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: sender)
        }

        @objc func transfer(_ item: NSMenuItem) {
            guard let target = item.representedObject as? String else { return }
            onTransfer(target)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.open(_:)))
        button.isBordered = false
        button.focusRingType = .none
        button.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        button.imageScaling = .scaleNone
        button.toolTip = "Transfer Zone"
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.state = state
        context.coordinator.onTransfer = onTransfer
        // A lone output, rather than a zone, cannot be moved. A tinted
        // button does not dim itself, so dim it here.
        let enabled = state.choices.first(where: { $0.id == state.zoneID })?.canReceive == true
        button.isEnabled = enabled
        button.contentTintColor = (onArtwork ? NSColor.white : .labelColor).withAlphaComponent(enabled ? 1 : 0.3)
        button.setAccessibilityLabel("Transfer playback from \(state.zoneName)")
    }
}

// A song in Up Next, highlighted on hover like the menu's Library rows.
// Click to play from it.
private struct QueueRow: View {
    static let inset: CGFloat = 8
    static let space = "UpNext"
    let item: MiniPlayerQueueItem
    // The part of the list, top to bottom, clear of its fades.
    let clear: ClosedRange<CGFloat>
    let onPlay: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onPlay) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.track.isEmpty ? "Unknown track" : item.track)
                    .font(.system(size: 12))
                    .lineLimit(1)
                if !item.artist.isEmpty {
                    Text(item.artist)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.trailing, (item.length ?? 0) > 0 ? 40 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) {
                if let length = item.length, length > 0 {
                    Text(String(format: "%d:%02d", length / 60, length % 60))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Self.inset)
            .padding(.vertical, 5)
            .background(
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .named(Self.space))
                    let isClear = clear.contains(frame.minY) && clear.contains(frame.maxY)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isHovering && isClear ? 0.08 : 0))
                }
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(QueueRowStyle())
        .disabled(item.work != nil)
        .onHover { isHovering = $0 && item.work == nil }
        .help(item.work.map { "Part of \($0), which Roon plays as one" } ?? "Play from here")
        .accessibilityLabel("\(item.work == nil ? "Play from " : "")\(item.track.isEmpty ? "unknown track" : item.track)\(item.artist.isEmpty ? "" : " by \(item.artist)")")
    }
}

// Plain, and without the dimming a plain button gets when it is disabled:
// a song inside a work reads like any other.
private struct QueueRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// The songs fade out into the window's bottom edge, and softly under the
// heading as they scroll, instead of being cut off. Each row masks itself by
// where it sits in the visible list, so the scroller is never faded.
private struct QueueFade: View {
    let viewport: CGFloat
    let top: CGFloat
    let bottom: CGFloat

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: top)
                Color.black
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: bottom)
            }
            .frame(width: proxy.size.width, height: max(viewport, top + bottom))
            .offset(y: -proxy.frame(in: .named(QueueRow.space)).minY)
        }
    }
}

// Fades with a little blur and drift, for text that changes in place.
private struct SoftFade: ViewModifier {
    let x: CGFloat
    var y: CGFloat = 0
    let isHidden: Bool

    func body(content: Content) -> some View {
        content
            .offset(x: x, y: y)
            .blur(radius: isHidden ? 3 : 0)
            .opacity(isHidden ? 0 : 1)
    }
}
