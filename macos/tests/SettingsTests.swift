import Foundation
import ServiceManagement

private final class TestLoginService: SettingsLoginService {
    var status: SMAppService.Status = .notRegistered
    var needsApproval = false
    var fail = false
    func register() throws {
        status = needsApproval ? .requiresApproval : .enabled
    }
    func unregister() throws {
        if fail { throw CocoaError(.fileWriteNoPermission) }
        status = .notRegistered
    }
}

@main struct SettingsTests {
    static func main() {
        let suite = "SimbaSettingsTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = SwitchingPreferences(defaults: defaults), login = TestLoginService()
        let model = SettingsModel(preferences: prefs, readLayouts: { ([], []) }, toggleLayout: { _ in },
                                  readWords: { ([], []) }, editWords: { _ in }, didChange: {}, loginService: login)
        precondition(model.state.showInMenuBar && model.state.menuBarIconStyle == .realisticPaw)
        defaults.set("bigLayoutButton", forKey: "menuBarIconStyle")
        model.refresh()
        precondition(model.state.menuBarIconStyle == .realisticPaw)
        let styles: [MenuBarIconStyle] = [.catTappingButton, .monochromePaw, .drawnPaw, .realisticPaw, .longMonochromePaw]
        precondition(MenuBarIconStyle.allCases == styles)
        for style in styles {
            model.change { prefs.menuBarIconStyle = style }
            precondition(model.state.menuBarIconStyle == style)
            precondition(SwitchingPreferences(defaults: UserDefaults(suiteName: suite)!).menuBarIconStyle == style)
        }
        model.change { prefs.menuBarIconStyle = .catTappingButton }
        model.change { prefs.showInMenuBar = false }
        let saved = SwitchingPreferences(defaults: UserDefaults(suiteName: suite)!)
        precondition(!saved.showInMenuBar && saved.menuBarIconStyle == .catTappingButton)
        model.change { prefs.showInMenuBar = true }
        precondition(model.state.showInMenuBar && model.state.menuBarIconStyle == .catTappingButton)
        precondition(model.state.login == .notRegistered)
        model.setLogin(true)
        precondition(model.state.login == .enabled)
        model.setLogin(false)
        precondition(model.state.login == .notRegistered)
        login.needsApproval = true
        model.setLogin(true)
        precondition(model.state.login == .requiresApproval)
        login.status = .enabled
        model.refresh()
        precondition(model.state.login == .enabled)
        login.fail = true
        model.setLogin(false)
        precondition(model.state.login == .enabled && model.problem != nil)

        let editor = "com.example.Editor"
        model.editMembers(.whitelist, adding: [editor])
        model.setPreferred("es", for: [editor])
        precondition(model.state.whitelist.contains(editor) && model.state.bindings[editor] == "es")
        // A tray action edits the shared preferences while the window stays open.
        prefs.bindings[editor] = nil
        prefs.mode = .disabled
        model.refresh()
        precondition(model.state.bindings[editor] == nil && model.state.mode == .disabled)
        print("Settings reflect login service status, errors and external app preference changes.")
    }
}
