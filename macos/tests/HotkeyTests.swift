import AppKit

@main
struct HotkeyTests {
    static func main() {
        let suite = "com.otcsoft.switcher.hotkeys.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(Hotkey.read(from: defaults) == .rightOption)
        let custom = Hotkey.custom(code: 40, modifiers: [.control, .shift])
        for option in Hotkey.presets + [custom] {
            option.save(to: defaults)
            precondition(Hotkey.read(from: defaults) == option)
        }
        defaults.set("40:0", forKey: "manualHotkey")
        precondition(Hotkey.read(from: defaults) == .rightOption)

        func record(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> Hotkey? {
            Hotkey.record(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code)!)
        }
        precondition(record(40, [.control, .shift, .capsLock]) == custom)
        precondition(record(40, .shift) == nil && record(40, .option) == nil)
        precondition(record(49, .command) == nil && record(12, .command) == nil)
        precondition(record(53, .control) == nil && record(36, .command) == nil)
        precondition(record(111, .function)?.customLabel == "F12")
        precondition(custom.matches(code: 40, flags: [.maskControl, .maskShift, .maskAlphaShift]))
        precondition(!custom.matches(code: 40, flags: [.maskControl, .maskShift, .maskAlternate]))
        precondition(!custom.matches(code: 39, flags: [.maskControl, .maskShift]))

        var chord = CustomChord()
        let flags: CGEventFlags = [.maskControl, .maskShift]
        precondition(chord.handle(custom, code: 40, flags: flags, down: true, repeating: true) == .pass)
        precondition(chord.handle(custom, code: 40, flags: flags, down: true, repeating: false) == .trigger)
        precondition(chord.handle(custom, code: 40, flags: [], down: true, repeating: true) == .consume)
        precondition(chord.handle(custom, code: 40, flags: [], down: false, repeating: false) == .consume)
        precondition(chord.handle(custom, code: 40, flags: [], down: true, repeating: false) == .pass)

        func tap(_ gesture: inout ModifierGesture, _ code: Int64, at time: TimeInterval) -> Bool {
            let flags: CGEventFlags = (code == 56 || code == 60) ? .maskShift : .maskAlternate
            precondition(!gesture.flagsChanged(code: code, flags: flags, time: time))
            return gesture.flagsChanged(code: code, flags: [], time: time + 0.05)
        }

        var gesture = ModifierGesture(.leftOption)
        precondition(!tap(&gesture, 61, at: 1) && tap(&gesture, 58, at: 2))
        gesture = ModifierGesture(.singleShift)
        precondition(tap(&gesture, 56, at: 1) && tap(&gesture, 60, at: 2))
        _ = gesture.flagsChanged(code: 56, flags: .maskShift)
        gesture.keyDown(0)
        gesture.keyUp(0)
        precondition(!gesture.flagsChanged(code: 56, flags: []))
        _ = gesture.flagsChanged(code: 60, flags: .maskShift)
        gesture.cancel()
        precondition(!gesture.flagsChanged(code: 60, flags: []))

        gesture = ModifierGesture(.doubleShift)
        precondition(!tap(&gesture, 56, at: 1))
        precondition(!tap(&gesture, 60, at: 2))
        precondition(tap(&gesture, 56, at: 2.2))
        precondition(!tap(&gesture, 56, at: 2.3))
        gesture.keyDown(16)
        gesture.keyUp(16)
        precondition(!tap(&gesture, 56, at: 2.5))

        gesture = ModifierGesture(.bothShifts)
        precondition(!tap(&gesture, 56, at: 1) && !tap(&gesture, 60, at: 1.2))
        let shift = CGEventFlags.maskShift.rawValue
        precondition(!gesture.flagsChanged(code: 56, flags: .init(rawValue: shift | 2)))
        precondition(!gesture.flagsChanged(code: 60, flags: .init(rawValue: shift | 6)))
        precondition(!gesture.flagsChanged(code: 56, flags: .init(rawValue: shift | 4)))
        precondition(gesture.flagsChanged(code: 60, flags: []))
        precondition(!gesture.flagsChanged(code: 60, flags: .maskShift))
        precondition(!gesture.flagsChanged(code: 56, flags: .maskShift))
        gesture.keyDown(8)
        gesture.keyUp(8)
        precondition(!gesture.flagsChanged(code: 60, flags: .maskShift))
        precondition(!gesture.flagsChanged(code: 56, flags: []))
        print("Hotkey persistence, recording, shortcut isolation and modifier gestures passed")
    }
}
