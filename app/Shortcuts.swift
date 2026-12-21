import AppKit
import Carbon.HIToolbox
import SwiftUI

// Keyboard shortcuts that work in any app, set in Settings. They act on the
// zone the menu bar controls. Carbon hot keys need no Accessibility
// permission, unlike watching every key press.

enum ShortcutAction: String, CaseIterable, Identifiable {
    case playPause, previous, next, volumeUp, volumeDown, mute

    var id: String { rawValue }

    var title: String {
        switch self {
        case .playPause: return "Play or pause"
        case .previous: return "Previous"
        case .next: return "Next"
        case .volumeUp: return "Volume up"
        case .volumeDown: return "Volume down"
        case .mute: return "Mute"
        }
    }

    var controlAction: ControlAction {
        switch self {
        case .playPause: return .playPause
        case .previous: return .previous
        case .next: return .next
        case .volumeUp: return .volumeUp
        case .volumeDown: return .volumeDown
        case .mute: return .mute
        }
    }
}

struct KeyShortcut: Equatable {
    static let allowedModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    let keyCode: UInt32
    let modifiers: NSEvent.ModifierFlags

    init(keyCode: UInt32, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(Self.allowedModifiers)
    }

    // A key with ⌘, ⌥ or ⌃, or a function key on its own. Shift alone would
    // take over typing capitals.
    init?(event: NSEvent) {
        let shortcut = KeyShortcut(keyCode: UInt32(event.keyCode), modifiers: event.modifierFlags)
        guard !shortcut.modifiers.intersection([.command, .option, .control]).isEmpty
                || Self.functionKeys[Int(shortcut.keyCode)] != nil else { return nil }
        self = shortcut
    }

    init?(stored: String) {
        let parts = stored.split(separator: ":").compactMap { UInt($0) }
        guard parts.count == 2 else { return nil }
        self.init(keyCode: UInt32(parts[0]), modifiers: NSEvent.ModifierFlags(rawValue: parts[1]))
    }

    var stored: String { "\(keyCode):\(modifiers.rawValue)" }

    var carbonModifiers: UInt32 {
        var flags = 0
        if modifiers.contains(.command) { flags |= cmdKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.control) { flags |= controlKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        return UInt32(flags)
    }

    // In the order macOS menus show them: ⌃⌥⇧⌘.
    var displayString: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + Self.keyName(Int(keyCode))
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    private static let namedKeys: [Int: String] = [
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_ANSI_KeypadEnter: "⌤",
    ]

    // The character the key types on the current keyboard layout, so an
    // AZERTY keyboard shows A where a QWERTY one shows Q.
    static func keyName(_ keyCode: Int) -> String {
        if let name = functionKeys[keyCode] ?? namedKeys[keyCode] { return name }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return "Key \(keyCode)"
        }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes -> OSStatus in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count,
                                  &length, &characters)
        }
        guard status == noErr, length > 0 else { return "Key \(keyCode)" }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }
}

private let shortcutsKey = "KeyboardShortcuts"

enum ShortcutStore {
    static func load() -> [ShortcutAction: KeyShortcut] {
        let stored = UserDefaults.standard.dictionary(forKey: shortcutsKey) as? [String: String] ?? [:]
        var shortcuts: [ShortcutAction: KeyShortcut] = [:]
        for (name, value) in stored {
            if let action = ShortcutAction(rawValue: name), let shortcut = KeyShortcut(stored: value) {
                shortcuts[action] = shortcut
            }
        }
        return shortcuts
    }

    static func save(_ shortcuts: [ShortcutAction: KeyShortcut]) {
        var stored: [String: String] = [:]
        for (action, shortcut) in shortcuts { stored[action.rawValue] = shortcut.stored }
        UserDefaults.standard.set(stored, forKey: shortcutsKey)
    }
}

// Registers the shortcuts with the system and calls onAction when one is pressed.
@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    var onAction: ((ShortcutAction) -> Void)?
    // Shortcuts another app already holds; Settings says so beside them.
    private(set) var unavailable: Set<ShortcutAction> = []
    var onUnavailableChange: (() -> Void)?

    private var references: [EventHotKeyRef] = []
    private var actionsByID: [UInt32: ShortcutAction] = [:]
    private var handler: EventHandlerRef?

    // Off while Settings records a shortcut, so pressing one already set
    // records it instead of playing or pausing.
    var isPaused = false {
        didSet { if isPaused != oldValue { reload() } }
    }

    func reload() {
        installHandlerIfNeeded()
        for reference in references { UnregisterEventHotKey(reference) }
        references = []
        actionsByID = [:]
        var failed: Set<ShortcutAction> = []
        if !isPaused {
            let signature = OSType(0x52_56_6F_6C) // "RVol"
            for (index, action) in ShortcutAction.allCases.enumerated() {
                guard let shortcut = ShortcutStore.load()[action] else { continue }
                let id = UInt32(index + 1)
                var reference: EventHotKeyRef?
                let status = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers,
                                                 EventHotKeyID(signature: signature, id: id),
                                                 GetApplicationEventTarget(), 0, &reference)
                if status == noErr, let reference {
                    references.append(reference)
                    actionsByID[id] = action
                } else {
                    failed.insert(action)
                }
            }
            if failed != unavailable {
                unavailable = failed
                onUnavailableChange?()
            }
        }
    }

    fileprivate func fire(_ id: UInt32) {
        guard let action = actionsByID[id] else { return }
        onAction?(action)
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr else { return status }
            let id = hotKeyID.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { HotKeyCenter.shared.fire(id) }
            }
            return noErr
        }, 1, &eventType, nil, &handler)
    }
}

// The Keyboard Shortcuts section of Settings.
@MainActor
final class ShortcutSettings: ObservableObject {
    @Published private(set) var shortcuts = ShortcutStore.load()
    @Published private(set) var recording: ShortcutAction?
    @Published private(set) var unavailable = HotKeyCenter.shared.unavailable
    private var monitor: Any?

    init() {
        HotKeyCenter.shared.onUnavailableChange = { [weak self] in
            self?.unavailable = HotKeyCenter.shared.unavailable
        }
    }

    // Called before recording starts, to give Settings the keyboard.
    var willRecord: (() -> Void)?

    func record(_ action: ShortcutAction) {
        stopRecording()
        willRecord?()
        recording = action
        HotKeyCenter.shared.isPaused = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return nil
        }
    }

    func clear(_ action: ShortcutAction) {
        shortcuts[action] = nil
        save()
    }

    func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording != nil {
            recording = nil
            HotKeyCenter.shared.isPaused = false
        }
    }

    private func handle(_ event: NSEvent) {
        guard let action = recording else { return }
        let plain = event.modifierFlags.intersection(KeyShortcut.allowedModifiers).isEmpty
        if plain, Int(event.keyCode) == kVK_Escape {
            stopRecording()
            return
        }
        if plain, Int(event.keyCode) == kVK_Delete || Int(event.keyCode) == kVK_ForwardDelete {
            shortcuts[action] = nil
            stopRecording()
            save()
            return
        }
        guard let shortcut = KeyShortcut(event: event) else {
            NSSound.beep()
            return
        }
        // One shortcut does one thing: take it from any other action.
        for (other, existing) in shortcuts where existing == shortcut { shortcuts[other] = nil }
        shortcuts[action] = shortcut
        stopRecording()
        save()
    }

    private func save() {
        ShortcutStore.save(shortcuts)
        HotKeyCenter.shared.reload()
        unavailable = HotKeyCenter.shared.unavailable
    }
}

struct ShortcutRecorder: View {
    let action: ShortcutAction
    @ObservedObject var settings: ShortcutSettings

    var body: some View {
        let isRecording = settings.recording == action
        let shortcut = settings.shortcuts[action]
        HStack(spacing: 6) {
            if settings.unavailable.contains(action), !isRecording {
                Text("Used by another app")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Button {
                if isRecording { settings.stopRecording() } else { settings.record(action) }
            } label: {
                Text(isRecording ? "Type Shortcut" : shortcut?.displayString ?? "Record Shortcut")
                    .frame(minWidth: 96)
                    .foregroundStyle(shortcut == nil && !isRecording ? .secondary : .primary)
            }
            .accessibilityLabel(isRecording ? "Type a shortcut for \(action.title)"
                                : "\(action.title) shortcut: \(shortcut?.displayString ?? "none")")
            if shortcut != nil, !isRecording {
                Button {
                    settings.clear(action)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(action.title) shortcut")
            }
        }
    }
}
