import Foundation

@main
struct AccessTests {
    static func unexpectedPreflight() -> Bool {
        preconditionFailure("A functioning keyboard listener needs no separate grant")
    }

    static func main() {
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
        func stage(_ grant: EditorGrant, running: Bool = false, custom: Bool = false,
                   listen: Bool = false, disabled: Bool = false) -> SwitcherAccess {
            SwitcherAccess.resolve(disabled: disabled, grant: grant, running: running,
                                   custom: custom, canListen: listen)
        }
        precondition(stage(missing) == .editor && stage(missing, listen: true) == .editor)
        precondition(stage(limited) == .limited && stage(limited, running: true) == .limited)
        precondition(stage(full).shouldGuideToInput && stage(permitted).shouldGuideToInput)
        precondition(stage(full, custom: true) == .reconnect)
        precondition(stage(full, listen: true) == .reconnect)
        let working = SwitcherAccess.resolve(disabled: false, grant: full, running: true,
                                              custom: false, canListen: unexpectedPreflight())
        precondition(working == .ready && !working.shouldGuideToInput)
        precondition(!stage(missing).shouldGuideToInput && !stage(limited).shouldGuideToInput)
        precondition(!stage(permitted, running: true).needsSetup)
        precondition(!stage(missing, disabled: true).needsSetup)
        precondition(SwitcherAccess.Pane.input.url.query == "Privacy_ListenEvent")
        precondition(SwitcherAccess.Pane.control.url.query == "Privacy_Accessibility")
        print("Verified first run, full and partial grants, listener recovery and disabled mode")
    }
}
