import AppKit
import Sparkle

// A separate bundle and preferences domain keep these probes away from the
// running copy of Simba. Information-only checks cannot install an update.
@main final class UpdateTests: NSObject, SPUUpdaterDelegate {
    private var outcome: String?
    private var failure: Error?

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        outcome = item.versionString
    }
    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        outcome = "current"
    }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        if outcome == nil { failure = error }
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let id = Bundle.main.bundleIdentifier!
        precondition(id.hasPrefix("com.otcsoft.UpdateTests."))
        defer { UserDefaults.standard.removePersistentDomain(forName: id) }
        let expected = CommandLine.arguments[1]
        if expected == "settings" {
            let updates = AppUpdater.shared
            updates.start { false }
            precondition(updates.canCheck && updates.automaticChecks && !updates.automaticInstall)
            precondition(updates.checkInterval == 4 * 60 * 60)
            updates.setAutomaticInstall(true)
            precondition(updates.automaticInstall)
            updates.setAutomaticInstall(false)
            precondition(!updates.automaticInstall)
            updates.setAutomaticInstall(true)
            updates.setAutomaticChecks(false)
            precondition(!updates.automaticChecks && !updates.automaticInstall && updates.canCheck)
            updates.setAutomaticInstall(true)
            precondition(!updates.automaticInstall)
            updates.setAutomaticChecks(true)
            precondition(updates.automaticChecks && !updates.automaticInstall)
            precondition(updates.checkInterval == 4 * 60 * 60)
            print("Four-hour checks default on, silent install opt-in and dependency verified")
            return
        }
        let probe = UpdateTests()
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: probe, userDriverDelegate: nil)
        controller.updater.automaticallyChecksForUpdates = false
        controller.startUpdater()
        controller.updater.checkForUpdateInformation()
        let timeout = Date().addingTimeInterval(30)
        while probe.outcome == nil && probe.failure == nil && Date() < timeout {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        if let error = probe.failure as NSError? {
            print("Sparkle rejected feed", error.domain, error.code, error.localizedDescription)
            guard expected == "invalid", error.domain == SUSparkleErrorDomain,
                  [1000, 1002, 3001, 3002].contains(error.code) else { exit(1) }
        } else if probe.outcome != expected {
            print("Expected", expected, "got", probe.outcome ?? "timeout")
            exit(1)
        } else { print("Sparkle check passed", expected) }
        withExtendedLifetime(controller) {}
    }
}
