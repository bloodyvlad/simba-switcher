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
    private static func checkDictionaryOffers(_ preferences: SwitchingPreferences) throws {
        let uk = InputLayout(id: "uk-main", name: "Ukrainian", language: "uk")
        let legacy = InputLayout(id: "uk-legacy", name: "Ukrainian Legacy", language: "uk")
        let local = InputLayout(id: "other", name: "Local Only", language: "other")
        let catalog = try DictionaryEntry.load(from: URL(fileURLWithPath: "macos/Resources/Dictionaries.json"))
            + [.local(local.language)]
        var selected = Set<String>()
        var allowSelection = false
        let model = SettingsModel(preferences: preferences, readLayouts: { ([uk, legacy, local], selected) },
                                  toggleLayout: { id in
                                      guard allowSelection else { return }
                                      selected = selected.contains(id) ? [] : [id]
                                  }, readWords: { ([], []) }, editWords: { _ in }, didChange: {},
                                  loginService: TestLoginService())
        func select(_ layout: InputLayout, enabled: Bool = true, status: DictionaryStatus? = nil) -> String? {
            let states = status.map { [layout.language: $0] } ?? [:]
            return model.setLayout(layout, enabled: enabled, catalog: catalog, states: states)?.id
        }
        precondition(select(uk) == nil && selected.isEmpty)
        allowSelection = true
        precondition(select(uk) == "uk")
        // Dismissing an offer keeps the layout and never triggers a second offer on refresh.
        model.refresh()
        precondition(select(uk) == nil && selected == [uk.id])
        precondition(select(legacy) == nil && selected == [legacy.id])
        precondition(select(legacy, enabled: false) == nil && selected.isEmpty)
        precondition(select(local) == nil && selected == [local.id])
        for status in [DictionaryStatus.downloading(0.5), .preparing, .ready(10)] {
            precondition(select(uk, status: status) == nil && selected == [uk.id])
            precondition(select(uk, enabled: false) == nil)
        }
        precondition(select(uk, status: .failed("Offline")) == "uk")
        precondition(select(uk, enabled: false) == nil)
        let upgrade = model.setLayout(uk, enabled: true, catalog: catalog, states: ["uk": .ready(10)],
                                      needsAbbreviationUpdate: { $0 == "uk" })
        precondition(upgrade?.id == "uk")
        print("Verified dictionary offers for new layouts, retries and abbreviation upgrades.")
    }

    static func main() throws {
        let suite = "SimbaSettingsTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = SwitchingPreferences(defaults: defaults), login = TestLoginService()
        prefs.prepareLayoutSetup()
        precondition(prefs.choosingFirstLayouts && defaults.stringArray(forKey: "selectedLayouts") == [])
        prefs.saveLayouts(["en"])
        prefs.prepareLayoutSetup()
        precondition(prefs.choosingFirstLayouts && defaults.stringArray(forKey: "selectedLayouts") == ["en"])
        prefs.saveLayouts(["en", "uk"])
        prefs.prepareLayoutSetup()
        precondition(!prefs.choosingFirstLayouts && defaults.stringArray(forKey: "selectedLayouts") == ["en", "uk"])
        for key in ["recentInputSourceIDs", "shownAccessSetup", "SUHasLaunchedBefore", "switchingMode"] {
            defaults.removePersistentDomain(forName: suite)
            defaults.set(true, forKey: key)
            prefs.prepareLayoutSetup()
            precondition(!prefs.choosingFirstLayouts && defaults.object(forKey: "selectedLayouts") == nil)
        }
        defaults.removePersistentDomain(forName: suite)
        defaults.set(["ru", "uk"], forKey: "selectedLayouts")
        prefs.prepareLayoutSetup()
        precondition(!prefs.choosingFirstLayouts && defaults.stringArray(forKey: "selectedLayouts") == ["ru", "uk"])
        print("Verified fresh, interrupted, completed and upgraded layout setup.")
        try checkDictionaryOffers(prefs)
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
