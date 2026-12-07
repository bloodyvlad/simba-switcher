import Foundation

@main struct SwitchingPreferencesTests {
    static func main() {
        let suite = "SimbaPreferencesTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = SwitchingPreferences(defaults: defaults)
        let selected: Set<String> = ["en", "uk"]
        let editor = "org.example.Editor", browser = "org.example.Browser"
        let none = AppSwitchingPolicy()
        let manual = AppSwitchingPolicy(manual: true)
        let automatic = AppSwitchingPolicy(manual: true, automatic: true)
        let bound = AppSwitchingPolicy(manual: true, focusLayout: "uk")

        precondition(prefs.mode == .manual && prefs.filter == nil)
        prefs.setMembers([browser], of: .blacklist)
        precondition(prefs.filter == nil)  // A membership edit never enables the filter.

        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: "automatic")
        defaults.set([browser], forKey: "excludedApps")
        defaults.set([editor: "uk"], forKey: "layoutByApp")
        precondition(prefs.mode == .automatic && prefs.filter == .blacklist)
        precondition(prefs.policy(for: browser, selected: selected) == manual)
        precondition(prefs.policy(for: editor, selected: selected) == bound)
        defaults.set(true, forKey: "paused")
        precondition(prefs.mode == .disabled && prefs.policy(for: editor, selected: selected) == none)

        prefs.setMembers([editor], of: .whitelist)
        prefs.bindings = [:]
        for filter: AppList? in [nil, .whitelist, .blacklist] {
            prefs.filter = filter
            for mode in SwitchingMode.allCases {
                prefs.mode = mode
                let restored = SwitchingPreferences(defaults: UserDefaults(suiteName: suite)!)
                precondition(restored.mode == mode && restored.filter == filter)
                precondition(restored.members(of: .whitelist) == [editor] && restored.members(of: .blacklist) == [browser])
                precondition(restored.policy(for: nil, selected: selected) == none)
                for app in [editor, browser, "org.example.Other"] {
                    let allowed = filter == nil || (filter == .whitelist ? app == editor : app != browser)
                    let expected = mode == .disabled ? none : (mode == .automatic && allowed ? automatic : manual)
                    precondition(restored.policy(for: app, selected: selected) == expected)
                    restored.bindings[app] = "uk"
                    let expectedBound = mode == .disabled ? none : (mode == .manual || allowed ? bound : manual)
                    precondition(restored.policy(for: app, selected: selected) == expectedBound)
                    restored.bindings[app] = nil
                }
            }
        }
        prefs.mode = .automatic
        prefs.filter = .whitelist
        prefs.setMembers([], of: .whitelist)
        precondition(prefs.policy(for: editor, selected: selected) == manual)
        prefs.filter = .blacklist
        prefs.setMembers([], of: .blacklist)
        precondition(prefs.policy(for: browser, selected: selected) == automatic)
        prefs.bindings[browser] = "ru" // Installed but outside the user's chosen layout set.
        precondition(prefs.policy(for: browser, selected: selected) == automatic)
        precondition(prefs.policy(for: browser, selected: ["en"]) == none)
        print("App filters, focus bindings, mode precedence, persistence and upgrade checks passed.")
    }
}
