import AppKit

@main
struct AccessTests {
    static func unexpectedPreflight() -> Bool {
        preconditionFailure("A functioning keyboard listener needs no separate grant")
    }

    @MainActor static func main() {
        _ = NSApplication.shared
        let helper = URL(fileURLWithPath: "/Applications/Teams.app/Contents/Helpers/Microsoft Teams WebView.app")
        for target in [AccessTarget(id: "org.mozilla.firefox", name: "Firefox", helperURL: nil),
                       AccessTarget(id: "test.helper", name: "Microsoft Teams WebView", helperURL: helper)] {
            let alert = target.makeAccessAlert()
            precondition(alert.buttons.map { $0.title } == [SwitcherAccess.controlTitle, L10n.text("Don’t Ask Again")])
            precondition(alert.informativeText.hasPrefix(SwitcherAccess.openControl + "\n\n" + SwitcherAccess.allApps))
            precondition(alert.informativeText.contains(target.name) && alert.informativeText.contains("Always"))
            precondition(alert.informativeText.contains("System Settings") && !alert.informativeText.contains("Input Monitoring"))
            let note = alert.accessoryView!
            if let url = target.helperURL {
                let labels = note.subviews.compactMap { $0 as? NSTextField }
                precondition(labels.contains { $0.isSelectable && $0.stringValue == url.path })
                precondition(labels.contains { $0.stringValue == SwitcherAccess.privacy })
            } else {
                precondition((note as? NSTextField)?.stringValue == SwitcherAccess.privacy)
            }
        }
        print("Verified two-button app access instructions and Teams helper path")
        let chrome = "com.google.Chrome"
        let mail = "com.apple.mail"
        for trusted in [true, false] {
            let legacy = EditorGrant.resolve(bundle: chrome, trusted: trusted, scoped: false) { _ in
                preconditionFailure("Older systems have no target-specific check")
            }
            precondition(legacy == (trusted ? .all : .none))
        }
        let full = EditorGrant.resolve(bundle: chrome, trusted: true, scoped: true) {
            precondition($0 == nil, "A full grant should not request individual targets")
            return true
        }
        precondition(full.allows(chrome) && full.allows(mail))
        let limited = EditorGrant.resolve(bundle: chrome, trusted: true, scoped: true) { $0 == mail }
        precondition(!limited.allows(chrome))
        let permitted = EditorGrant.resolve(bundle: mail, trusted: true, scoped: true) { $0 == mail }
        precondition(permitted.allows(mail) && !permitted.allows(chrome))
        let missing = EditorGrant.resolve(bundle: chrome, trusted: false, scoped: true) { _ in false }
        let scopedOnly = EditorGrant.resolve(bundle: chrome, trusted: false, scoped: true, knownApp: mail) { $0 == mail }
        precondition(scopedOnly == .restricted && !scopedOnly.allows(chrome))
        let revoked = EditorGrant.resolve(bundle: chrome, trusted: false, scoped: true, knownApp: mail) { _ in false }
        precondition(revoked == .none)
        func stage(_ grant: EditorGrant, running: Bool = false, custom: Bool = false,
                   listen: Bool = false, disabled: Bool = false) -> SwitcherAccess {
            SwitcherAccess.resolve(disabled: disabled, grant: grant, running: running,
                                   custom: custom, canListen: listen)
        }
        precondition(stage(missing) == .editor && stage(missing, listen: true) == .editor)
        precondition(stage(limited) == .input && stage(limited).menuBarWarning == "!")
        precondition(stage(limited, listen: true) == .limited && stage(limited, running: true) == .limited)
        precondition(stage(limited, custom: true) == .limited)
        precondition(stage(permitted).menuBarWarning == "!" && stage(permitted, running: true).menuBarWarning.isEmpty)
        precondition(stage(full, running: true).menuBarWarning.isEmpty && stage(limited, disabled: true).menuBarWarning.isEmpty)
        precondition(SwitcherAccess.input.instructions.contains(SwitcherAccess.input.setupButton))
        if EditorGrant.scoped {
            precondition(SwitcherAccess.editor.instructions.hasPrefix(SwitcherAccess.openControl))
            let initial = SwitcherAccess.editor.makeSetupAlert()
            precondition(initial.informativeText.contains("Add Apps"))
            precondition((initial.accessoryView as? NSTextField)?.stringValue == SwitcherAccess.privacy)
            let input = SwitcherAccess.input.makeSetupAlert()
            precondition(input.accessoryView == nil && input.buttons.first?.title == SwitcherAccess.input.setupButton)
        }
        let suite = "SimbaAccessTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let offers = AppAccessOffers(defaults: defaults)
        precondition(!stage(limited, listen: true).needsSetup && stage(missing).needsSetup)
        precondition(offers.shouldOfferSetup(.editor))
        offers.didOfferSetup(.editor)
        precondition(!offers.shouldOfferSetup(.editor) && offers.shouldOfferSetup(stage(permitted)))
        offers.didOfferSetup(.input)
        precondition(!offers.shouldOfferSetup(stage(limited)) && !offers.shouldOfferSetup(stage(permitted)))
        precondition(AppAccessOffers(defaults: defaults).shouldOfferSetup(.input))
        offers.listenerStarted()
        precondition(!offers.shouldOfferSetup(.ready) && offers.shouldOfferSetup(.input))
        for state: SwitcherAccess in [.ready, .disabled, .editor, .input, .reconnect] {
            precondition(!offers.begin(chrome, access: state))
        }
        precondition(!offers.begin("com.apple.systempreferences", access: .limited))
        precondition(!offers.begin("", access: .limited))
        precondition(offers.shouldOffer(chrome, access: .limited))
        precondition(offers.begin(chrome, access: .limited))
        precondition(!offers.begin(chrome, access: .limited))
        let reopened = AppAccessOffers(defaults: UserDefaults(suiteName: suite)!)
        precondition(reopened.begin(chrome, access: .limited))
        reopened.dismiss(chrome)
        let afterDismissal = AppAccessOffers(defaults: defaults)
        precondition(!afterDismissal.shouldOffer(chrome, access: .limited))
        precondition(reopened.begin(mail, access: .limited))
        precondition(!reopened.shouldOffer(chrome, access: .limited))
        let grantedLater = EditorGrant.resolve(bundle: chrome, trusted: true, scoped: true) { $0 == chrome }
        precondition(stage(grantedLater, running: true) == .ready)
        precondition(stage(grantedLater, listen: true).needsSetup)
        precondition(stage(grantedLater).needsSetup)
        precondition(stage(full).shouldGuideToInput && stage(permitted).shouldGuideToInput)
        precondition(stage(full, custom: true) == .reconnect)
        precondition(stage(full, listen: true) == .reconnect)
        precondition(stage(permitted, listen: true) == .input)
        precondition(stage(permitted, custom: true) == .reconnect)
        precondition(!EditorGrant.hasTargetAccess(nil) && !EditorGrant.hasTargetAccess(""))
        let working = SwitcherAccess.resolve(disabled: false, grant: full, running: true,
                                              custom: false, canListen: unexpectedPreflight())
        precondition(working == .ready && !working.shouldGuideToInput)
        precondition(!stage(missing).shouldGuideToInput && !stage(limited, listen: true).shouldGuideToInput)
        precondition(!stage(permitted, running: true).needsSetup)
        precondition(!stage(missing, disabled: true).needsSetup)
        precondition(SwitcherAccess.Pane.input.url.query == "Privacy_ListenEvent")
        precondition(SwitcherAccess.Pane.control.url.query == "Privacy_Accessibility")
        print("Verified first run, full and partial grants, listener recovery and disabled mode")
    }
}
