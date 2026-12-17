import Foundation

enum SwitchingMode: String, CaseIterable {
    case automatic, manual, disabled

    var title: String { L10n.text(rawValue.capitalized) }
}

enum MenuBarIconStyle: String, CaseIterable {
    case catTappingButton, monochromePaw, drawnPaw, realisticPaw, longMonochromePaw

    var title: String {
        switch self {
        case .catTappingButton: return L10n.text("Cat tapping the button")
        case .monochromePaw: return L10n.text("Big button paw (monochrome)")
        case .drawnPaw: return L10n.text("Big button paw (drawn)")
        case .realisticPaw: return L10n.text("Big button paw (realistic)")
        case .longMonochromePaw: return L10n.text("Long button with paw (monochrome)")
        }
    }
}

enum AppList: String, CaseIterable {
    case whitelist, blacklist

    var title: String { L10n.text(rawValue.capitalized) }

    var preferenceKey: String {
        switch self {
        case .whitelist: return "whitelistedApps"
        case .blacklist: return "excludedApps"  // Existing per-app exclusions.
        }
    }
}

struct AppSwitchingPolicy: Equatable {
    var manual = false
    var automatic = false
    var focusLayout: String?
}

struct SwitchingPreferences {
    let defaults: UserDefaults

    // Older versions used an absent selection to mean "follow installed layouts".
    // Check for an existing profile before NativeLayouts populates its history.
    func prepareLayoutSetup() {
        guard defaults.stringArray(forKey: "selectedLayouts") == nil,
              ["recentInputSourceIDs", "shownAccessSetup", "SUHasLaunchedBefore", "switchingMode",
               "automatic", "paused", "NSWindow Frame SimbaSettingsWindow"].allSatisfy({
                  defaults.object(forKey: $0) == nil
              }) else { return }
        defaults.set([String](), forKey: "selectedLayouts")
        defaults.set(true, forKey: "choosingFirstLayouts")
    }

    var choosingFirstLayouts: Bool { defaults.bool(forKey: "choosingFirstLayouts") }

    func saveLayouts(_ ids: Set<String>) {
        defaults.set(ids.sorted(), forKey: "selectedLayouts")
        if ids.count >= 2 { defaults.removeObject(forKey: "choosingFirstLayouts") }
    }

    var showInMenuBar: Bool {
        get { defaults.object(forKey: "showInMenuBar") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "showInMenuBar") }
    }

    var menuBarIconStyle: MenuBarIconStyle {
        // The older generic "bigLayoutButton" setting follows the new keycap default.
        get { defaults.string(forKey: "menuBarIconStyle").flatMap(MenuBarIconStyle.init(rawValue:)) ?? .realisticPaw }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "menuBarIconStyle") }
    }

    var mode: SwitchingMode {
        get {
            if let value = defaults.string(forKey: "switchingMode"), let saved = SwitchingMode(rawValue: value) { return saved }
            if defaults.bool(forKey: "paused") { return .disabled }
            return defaults.bool(forKey: "automatic") ? .automatic : .manual
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "switchingMode") }
    }

    // nil means that Automatic runs in all apps. Existing exclusions stay active on upgrade.
    var filter: AppList? {
        get {
            if let value = defaults.string(forKey: "automaticAppFilter") { return AppList(rawValue: value) }
            return members(of: .blacklist).isEmpty ? nil : .blacklist
        }
        nonmutating set { defaults.set(newValue?.rawValue ?? "all", forKey: "automaticAppFilter") }
    }

    func members(of list: AppList) -> Set<String> { Set(defaults.stringArray(forKey: list.preferenceKey) ?? []) }

    func setMembers(_ members: Set<String>, of list: AppList) {
        // Freeze the legacy default before editing either list. Membership edits never select a filter.
        if defaults.string(forKey: "automaticAppFilter") == nil { filter = filter }
        defaults.set(members.sorted(), forKey: list.preferenceKey)
    }

    var bindings: [String: String] {
        get { defaults.dictionary(forKey: "layoutByApp") as? [String: String] ?? [:] }
        nonmutating set { defaults.set(newValue, forKey: "layoutByApp") }
    }

    func allowsAutomatic(in appID: String) -> Bool {
        guard let list = filter else { return true }
        return members(of: list).contains(appID) == (list == .whitelist)
    }

    func policy(for appID: String?, selected: Set<String>) -> AppSwitchingPolicy {
        guard let appID, mode != .disabled else { return AppSwitchingPolicy() }
        var policy = AppSwitchingPolicy(manual: selected.count >= 2)
        if mode == .automatic && !allowsAutomatic(in: appID) { return policy }
        policy.focusLayout = bindings[appID].flatMap { selected.contains($0) ? $0 : nil }
        policy.automatic = policy.manual && mode == .automatic && policy.focusLayout == nil
        return policy
    }
}
