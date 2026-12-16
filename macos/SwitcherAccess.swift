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

    static func resolve(bundle: String?, trusted: Bool, scoped: Bool,
                        check: (String?) -> Bool) -> Self {
        guard scoped else { return trusted ? .all : .none }
        if check(nil) { return .all }
        if let bundle, check(bundle) { return .application(bundle) }
        return trusted ? .restricted : .none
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

    static func current(for bundle: String?) -> Self {
        resolve(bundle: bundle, trusted: AXIsProcessTrusted(), scoped: scoped) { target in
            guard let key = targetKey, let value = target ?? allTargets else { return false }
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            return AXIsProcessTrustedWithOptions([key: value, prompt: false] as CFDictionary)
        }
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

    var needsSetup: Bool { self != .ready && self != .disabled }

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

        var url: URL {
            URL(string: "x-apple.systempreferences:com.apple.preference.security?" + rawValue)!
        }

        func open() {
            if !NSWorkspace.shared.open(url) {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security")!)
            }
        }
    }

    var controlTitle: String {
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
