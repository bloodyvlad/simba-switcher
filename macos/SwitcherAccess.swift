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

    private static func check(_ target: String?) -> Bool {
        guard let key = targetKey, let value = target ?? allTargets else { return false }
        let option = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: value, option: false] as CFDictionary)
    }

    static func hasTargetAccess(_ bundle: String?) -> Bool {
        guard scoped, let bundle, !bundle.isEmpty else { return false }
        return check(bundle)
    }

    static func current(for bundle: String?) -> Self {
        let trusted = AXIsProcessTrusted()
        guard scoped else { return trusted ? .all : .none }
        let key = "knownScopedEditor"
        let known = UserDefaults.standard.string(forKey: key)
        let result = resolve(bundle: bundle, trusted: trusted, scoped: true, knownApp: known) {
            check($0)
        }
        if case .application(let id) = result, known == nil, id != Bundle.main.bundleIdentifier {
            UserDefaults.standard.set(id, forKey: key)
        } else if result == .none, known != nil {
            UserDefaults.standard.removeObject(forKey: key)
        }
        return result
    }
}

// Teams hosts its composer in a separately authorized WebView. macOS can
// report the parent as allowed even while the renderer denies every read.
struct AccessTarget {
    let id: String
    let name: String
    let helperURL: URL?

    static func missing(in app: NSRunningApplication, grant: EditorGrant) -> Self? {
        guard let id = app.bundleIdentifier, app.activationPolicy == .regular,
              id != Bundle.main.bundleIdentifier, id != "com.apple.systempreferences" else { return nil }
        if grant == .restricted {
            return Self(id: id, name: app.localizedName ?? id, helperURL: nil)
        }
        guard id == "com.microsoft.teams2", grant == .application(id),
              let url = app.bundleURL?.appendingPathComponent("Contents/Helpers/Microsoft Teams WebView.app"),
              let helper = Bundle(url: url), let helperID = helper.bundleIdentifier,
              !EditorGrant.hasTargetAccess(helperID) else { return nil }
        return Self(id: helperID, name: url.deletingPathExtension().lastPathComponent, helperURL: url)
    }

    func makeAccessAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = L10n.format("Enable word replacement in %@?", name)
        var steps = [SwitcherAccess.openControl, SwitcherAccess.allApps,
                     L10n.format("For selected apps, click ⓘ beside Simba Switcher in System Settings. Add %@ with + and choose Always.", name)]
        if helperURL != nil {
            steps.append(L10n.text("Teams also needs its WebView. In the Add dialog, press ⇧⌘G and paste this path."))
        }
        alert.informativeText = steps.joined(separator: "\n\n")
        alert.accessoryView = SwitcherAccess.privacyNote(helperURL: helperURL)
        alert.addButton(withTitle: SwitcherAccess.controlTitle)
        alert.addButton(withTitle: L10n.text("Don’t Ask Again")).keyEquivalent = "\u{1b}"
        return alert
    }
}

final class AppAccessOffers {
    let defaults: UserDefaults
    private let key = "appAccessOffersShown"
    private var presented = Set<String>()
    private var offeredInput = false

    // Editor access and keyboard access can be granted on different launches.
    // Avoid nagging on each timer tick or when focus moves to an unlisted app.
    func shouldOfferSetup(_ stage: SwitcherAccess) -> Bool {
        if stage == .input { return !offeredInput }
        return stage.needsSetup && !defaults.bool(forKey: "shownAccessSetup")
    }

    func didOfferSetup(_ stage: SwitcherAccess) {
        if stage == .input { offeredInput = true }
        else { defaults.set(true, forKey: "shownAccessSetup") }
    }

    func listenerStarted() { offeredInput = false }

    init(defaults: UserDefaults) { self.defaults = defaults }

    func shouldOffer(_ bundle: String, access: SwitcherAccess) -> Bool {
        access == .limited && !bundle.isEmpty && bundle != Bundle.main.bundleIdentifier
            && bundle != "com.apple.systempreferences"
            && !presented.contains(bundle)
            && !(defaults.stringArray(forKey: key) ?? []).contains(bundle)
    }

    // Prevent re-entry during a modal alert. Only an explicit opt-out
    // persists across launches. The menu can retry even legacy offers.
    func begin(_ bundle: String, access: SwitcherAccess) -> Bool {
        guard shouldOffer(bundle, access: access) else { return false }
        return presented.insert(bundle).inserted
    }

    func dismiss(_ bundle: String) {
        var shown = defaults.stringArray(forKey: key) ?? []
        guard !shown.contains(bundle) else { return }
        shown.append(bundle)
        defaults.set(shown, forKey: key)
    }
}

enum SwitcherAccess: Equatable {
    case disabled, editor, limited, input, reconnect, ready

    static func resolve(disabled: Bool, grant: EditorGrant, running: Bool,
                        custom: Bool, canListen: @autoclosure () -> Bool) -> Self {
        if disabled { return .disabled }
        if grant == .none { return .editor }
        if grant == .restricted {
            // The listener is intentionally stopped over unapproved apps.
            // A missing global listening permission still needs attention.
            return !running && !custom && !canListen() ? .input : .limited
        }
        if !running {
            // Custom shortcuts use a modifying tap. Input Monitoring cannot
            // authorize that tap, and a working tap needs no second grant.
            if custom { return .reconnect }
            // Preflight can retain the previous full grant until a relaunch.
            if case .application = grant { return .input }
            return canListen() ? .reconnect : .input
        }
        return .ready
    }

    var menuBarWarning: String { needsSetup ? "!" : "" }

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

    static var openControl: String {
        L10n.format("1. Click “%@”.", controlTitle)
    }

    static var selectedApps: String {
        L10n.text("For selected apps, choose Add Apps and set each app to Always.")
    }

    static var allApps: String {
        L10n.text("2. For all apps, choose Override System Protections (recommended). This gives Simba full control of your Mac.")
    }

    static var privacy: String {
        L10n.text("macOS warns about access to photos and files. Simba doesn’t open them for corrections. Your typing stays on your Mac. Only dictionary downloads and app updates use the internet.")
    }

    // Keep the steps prominent and the warning visible without another button.
    static func privacyNote(helperURL: URL? = nil) -> NSView {
        let width: CGFloat = 390
        func label(_ text: String, font: NSFont) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = font
            field.preferredMaxLayoutWidth = width
            field.frame.size = NSSize(width: width, height: field.intrinsicContentSize.height)
            return field
        }
        let note = label(privacy, font: .systemFont(ofSize: NSFont.smallSystemFontSize))
        note.textColor = .secondaryLabelColor
        guard let helperURL else { return note }

        // Keep the path independently selectable so Select All copies only the path.
        let path = label(helperURL.path, font: .monospacedSystemFont(ofSize: 11, weight: .regular))
        path.isSelectable = true
        path.frame.origin.y = note.frame.maxY + 12
        let group = NSView(frame: NSRect(x: 0, y: 0, width: width, height: path.frame.maxY))
        group.addSubview(path)
        group.addSubview(note)
        return group
    }

    func makeSetupAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = instructions
        if self == .editor && EditorGrant.scoped { alert.accessoryView = Self.privacyNote() }
        alert.addButton(withTitle: setupButton)
        alert.addButton(withTitle: L10n.text("Cancel"))
        return alert
    }

    var setupButton: String {
        shouldGuideToInput ? L10n.text("Open Input Monitoring Settings…") : Self.controlTitle
    }

    var instructions: String {
        if self == .input {
            return L10n.format("Click “%@” and turn on Simba Switcher so it can detect keystrokes. Use + if it’s missing. Reopen Simba if macOS asks.", setupButton)
        }
        if self == .reconnect {
            return L10n.text("The keyboard monitor could not start. Check the permissions below, then reconnect.")
        }
        if EditorGrant.scoped {
            return [Self.openControl + " " + L10n.text("In System Settings, click + and select Simba Switcher."), Self.allApps,
                    Self.selectedApps].joined(separator: "\n\n")
        }
        return L10n.text("Simba needs permission to read and replace text in the active app. Enable Simba Switcher in System Settings. If missing, use + to add it from Applications.")
    }
}
