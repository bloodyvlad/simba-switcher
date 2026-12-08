import AppKit
import Combine
import Sparkle

// Sparkle owns the schedule and persists both preferences. Keep one controller
// alive even when Settings and the menu bar item are hidden.
@MainActor
final class AppUpdater: NSObject, ObservableObject, @preconcurrency SPUStandardUserDriverDelegate {
    static let shared = AppUpdater()
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self)
    @Published private(set) var canCheck = false
    @Published private(set) var automaticChecks = false
    @Published private(set) var automaticInstall = false
    private(set) var showingUpdate = false
    private var settingsVisible: (() -> Bool)?

    func start(settingsVisible: @escaping () -> Bool) {
        guard self.settingsVisible == nil else { return }
        self.settingsVisible = settingsVisible
        controller.startUpdater()
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticChecks)
        updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$automaticInstall)
    }

    var checkInterval: TimeInterval { controller.updater.updateCheckInterval }

    func setAutomaticChecks(_ enabled: Bool) {
        let updater = controller.updater
        // Sparkle stores these separately. Turning checks back on must not
        // silently restore a previously hidden installation preference.
        if !enabled || !updater.automaticallyChecksForUpdates {
            updater.automaticallyDownloadsUpdates = false
        }
        updater.automaticallyChecksForUpdates = enabled
    }

    func setAutomaticInstall(_ enabled: Bool) {
        guard automaticChecks else { return }
        controller.updater.automaticallyDownloadsUpdates = enabled
    }

    func check() {
        guard canCheck else { return }
        controller.checkForUpdates(nil)
    }

    // A scheduled alert can open behind another app. Give it a Dock presence
    // without taking focus from the editor or asking for notification access.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                  forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        showingUpdate = true
        NSApp.setActivationPolicy(.regular)
        if !state.userInitiated { NSApp.dockTile.badgeLabel = "1" }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        NSApp.dockTile.badgeLabel = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        guard showingUpdate else { return }
        showingUpdate = false
        NSApp.dockTile.badgeLabel = nil
        if settingsVisible?() != true { NSApp.setActivationPolicy(.accessory) }
    }
}
