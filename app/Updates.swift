import AppKit
import Sparkle

// Checks for new versions with Sparkle. Updates are signed with the
// developer's key, and so is the feed that lists them.
//
// A menu bar app has no window in front, so an update found on a scheduled
// check is offered quietly: a dot on the menu bar icon and a banner in the
// menu. Sparkle's own window opens when someone chooses to see it.
@MainActor
final class AppUpdater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = AppUpdater()

    private var controller: SPUStandardUpdaterController?

    // The version waiting to be installed, while Sparkle holds it back.
    private(set) var availableVersion: String?
    var onAvailableVersionChange: (@MainActor (String?) -> Void)?

    var isRunning: Bool { controller != nil }

    func start() {
        guard controller == nil else { return }
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: self
        )
    }

    var checksAutomatically: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    // Opens Sparkle's window: the waiting update if there is one, otherwise a fresh check.
    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }

    private func setAvailableVersion(_ version: String?) {
        guard version != availableVersion else { return }
        availableVersion = version
        onAvailableVersionChange?(version)
    }

    // ── SPUStandardUserDriverDelegate ───────────────────────────────────────

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        // Never open a window on its own; the menu shows the update instead.
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        let version = update.displayVersionString
        MainActor.assumeIsolated {
            if !handleShowingUpdate { setAvailableVersion(version) }
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { setAvailableVersion(nil) }
    }
}
