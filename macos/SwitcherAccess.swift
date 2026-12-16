import AppKit
import ApplicationServices

// A general AX trust check can succeed for an app-specific grant. Never probe
// the focused field to discover whether the user authorized that application.
enum EditorGrant: Equatable {
    case none, all, application(String), restricted

    func allows(_ bundle: String?) -> Bool {
        switch self {
        case .all: return true
        case .application(let id): return bundle == id
        case .none, .restricted: return false
        }
    }

    static func resolve(bundle: String?, trusted: Bool, scoped: Bool, knownApp: String? = nil,
                        check: (String?) -> Bool) -> Self {
        guard scoped else { return trusted ? .all : .none }
        if check(nil) { return .all }
        if let bundle, check(bundle) { return .application(bundle) }
        if trusted { return .restricted }
        // A system-wide trust check can be false with selected apps. Recheck
        // one previously authorized app to distinguish this from first run.
        if let knownApp, knownApp != bundle, check(knownApp) { return .restricted }
        return .none
    }

    static var scoped: Bool {
        if #available(macOS 27.3, *) { return true }
        return false
    }

    // These public AX constants postdate the 27.0 SDK used to build Simba.
    // Resolve them only when exported by the running OS. A missing target
    // check must not turn a partial grant into permission to access every app.
    private static func axConstant(_ name: String) -> String? {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, name) else { return nil }
        return symbol.load(as: Unmanaged<CFString>.self).takeUnretainedValue() as String
    }
    private static let targetKey = axConstant("kAXTrustedCheckOptionTargetBundleIdentifier")
    private static let allTargets = axConstant("kAXTrustedCheckTargetAllApplications")

    private static func check(_ target: String?, prompt: Bool) -> Bool {
        guard let key = targetKey, let value = target ?? allTargets else { return false }
        let option = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: value, option: prompt] as CFDictionary)
    }

    static func current(for bundle: String?) -> Self {
        let trusted = AXIsProcessTrusted()
        guard scoped else { return trusted ? .all : .none }
        let key = "knownScopedEditor"
        let known = UserDefaults.standard.string(forKey: key)
        let result = resolve(bundle: bundle, trusted: trusted, scoped: true, knownApp: known) {
            check($0, prompt: false)
        }
        if case .application(let id) = result, known == nil, id != Bundle.main.bundleIdentifier {
            UserDefaults.standard.set(id, forKey: key)
        } else if result == .none, known != nil {
            UserDefaults.standard.removeObject(forKey: key)
        }
        return result
    }

    // macOS answers asynchronously. Only a subsequent silent check can
    // enable editing. Never substitute a system-wide request here.
    static func requestAccess(to bundle: String) {
        guard scoped, !bundle.isEmpty else { return }
        _ = check(bundle, prompt: true)
    }
}

struct AppAccessOffers {
    let defaults: UserDefaults
    private let key = "appAccessOffersShown"

    func shouldOffer(_ bundle: String, access: SwitcherAccess) -> Bool {
        access == .limited && !bundle.isEmpty && bundle != Bundle.main.bundleIdentifier
            && bundle != "com.apple.systempreferences"
            && !(defaults.stringArray(forKey: key) ?? []).contains(bundle)
    }

    /// Record the offer before the modal run loop can re-enter the focus
    /// handler. Declining either the Simba or system dialog stays quiet.
    func begin(_ bundle: String, access: SwitcherAccess) -> Bool {
        guard shouldOffer(bundle, access: access) else { return false }
        var shown = defaults.stringArray(forKey: key) ?? []
        shown.append(bundle)
        defaults.set(shown, forKey: key)
        return true
    }
}

enum SwitcherAccess: Equatable {
    case disabled, editor, limited, input, reconnect, ready

    static func resolve(disabled: Bool, grant: EditorGrant, running: Bool,
                        custom: Bool, canListen: @autoclosure () -> Bool) -> Self {
        if disabled { return .disabled }
        if grant == .none { return .editor }
        if grant == .restricted { return .limited }
        if !running {
            // Custom shortcuts use a modifying tap. Input Monitoring cannot
            // authorize that tap, and a working tap needs no second grant.
            return !custom && !canListen() ? .input : .reconnect
        }
        return .ready
    }

    var shouldGuideToInput: Bool { self == .input }

    var needsSetup: Bool { self == .editor || self == .input || self == .reconnect }

    var title: String {
        switch self {
        case .editor: return L10n.text("Set up word replacement")
        case .limited: return L10n.text("Word replacement unavailable in this app")
        case .input: return L10n.text("Allow Input Monitoring")
        case .reconnect: return L10n.text("Reconnect keyboard monitor")
        case .disabled: return L10n.text("Disabled")
        case .ready: return L10n.text("Done")
        }
    }

    enum Pane: String {
        case control = "Privacy_Accessibility"
        case input = "Privacy_ListenEvent"
        case automation = "Privacy_Automation"

        var url: URL {
            URL(string: "x-apple.systempreferences:com.apple.preference.security?" + rawValue)!
        }

        func open() {
            if !NSWorkspace.shared.open(url) {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security")!)
            }
        }
    }

    static var controlTitle: String {
        if EditorGrant.scoped { return L10n.text("Open System & App Protection Override…") }
        if #available(macOS 27, *) { return L10n.text("Open Device Control and Data Access…") }
        return L10n.text("Open Accessibility Settings…")
    }

    var instructions: String {
        if self == .input {
            return L10n.text("Enable Simba Switcher in Input Monitoring to detect keystrokes. If missing, use + to add it. Reopen Simba if macOS asks.")
        }
        if self == .reconnect {
            return L10n.text("The keyboard monitor could not start. Check the permissions below, then reconnect.")
        }
        if EditorGrant.scoped {
            return L10n.text("Simba reads and replaces text in the active app. Add Simba Switcher with +. Choose Apps and At Any Time for selected apps, or Bypass System Protections for all apps. The latter grants full control of your Mac and access to your data.")
        }
        return L10n.text("Simba needs permission to read and replace text in the active app. Enable Simba Switcher in System Settings. If missing, use + to add it from Applications.")
    }
}
