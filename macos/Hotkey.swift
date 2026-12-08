import AppKit
import Carbon

/// A shortcut refers to a physical key, even when the input source changes.
enum Hotkey: Equatable {
    case rightOption, leftOption, singleShift, doubleShift, bothShifts
    case custom(code: UInt16, modifiers: NSEvent.ModifierFlags)

    static let presets: [Hotkey] = [.rightOption, .leftOption, .singleShift, .doubleShift, .bothShifts]
    private static let preferenceKey = "manualHotkey"
    private static let modifierMask: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    private static let functions: [UInt16] = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90
    ]

    var titleKey: String {
        switch self {
        case .rightOption: return "Right Option"
        case .leftOption: return "Left Option"
        case .singleShift: return "Shift"
        case .doubleShift: return "Double Shift"
        case .bothShifts: return "Left Shift + Right Shift"
        case .custom: return "Custom"
        }
    }

    private var storedValue: String {
        switch self {
        case .rightOption: return "rightOption"
        case .leftOption: return "leftOption"
        case .singleShift: return "singleShift"
        case .doubleShift: return "doubleShift"
        case .bothShifts: return "bothShifts"
        case let .custom(code, modifiers): return "\(code):\(modifiers.rawValue)"
        }
    }

    static var current: Hotkey {
        get { read(from: .standard) }
        set { newValue.save(to: .standard) }
    }

    static func read(from defaults: UserDefaults) -> Hotkey {
        guard let value = defaults.string(forKey: preferenceKey) else { return .rightOption }
        if let preset = presets.first(where: { $0.storedValue == value }) { return preset }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let code = UInt16(parts[0]), let raw = UInt(parts[1]),
              let result = validated(code: code, modifiers: .init(rawValue: raw)) else { return .rightOption }
        return result
    }

    func save(to defaults: UserDefaults) {
        defaults.set(storedValue, forKey: Self.preferenceKey)
    }

    static func record(_ event: NSEvent) -> Hotkey? {
        guard event.type == .keyDown, !event.isARepeat,
              !event.modifierFlags.contains(.function) || functions.contains(event.keyCode) else { return nil }
        return validated(code: event.keyCode, modifiers: event.modifierFlags.intersection(modifierMask))
    }

    private static func validated(code: UInt16, modifiers: NSEvent.ModifierFlags) -> Hotkey? {
        guard modifiers.isSubset(of: modifierMask) else { return nil }
        if !functions.contains(code) {
            // Avoid swallowing plain typing, accents, navigation and common editing/system commands.
            guard (code <= 50 && ![36, 48].contains(code)),
                  !modifiers.intersection([.command, .control]).isEmpty else { return nil }
            if modifiers == .command && [0, 6, 7, 8, 9, 12, 13, 35, 46, 49].contains(code) { return nil }
            if modifiers == [.command, .shift] && [12, 20, 21, 23].contains(code) { return nil }
            if modifiers == [.command, .control] && [12, 49].contains(code) { return nil }
            if code == 49 && (modifiers == .control || modifiers == [.control, .option]) { return nil }
        }
        return .custom(code: code, modifiers: modifiers)
    }

    var customLabel: String? {
        guard case let .custom(code, modifiers) = self else { return nil }
        let symbols: [(NSEvent.ModifierFlags, String)] = [
            (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")
        ]
        let prefix = symbols.compactMap { modifiers.contains($0.0) ? $0.1 : nil }.joined()
        if let index = Self.functions.firstIndex(of: code) { return prefix + "F\(index + 1)" }
        if code == 49 { return prefix + "␣" }
        return prefix + Self.keyName(code)
    }

    private static func keyName(_ code: UInt16) -> String {
        // Use the user's Latin layout for the label, e.g. AZERTY rather than hardcoded QWERTY.
        let fallback = "#\(code)"
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return fallback }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard CFDataGetLength(data) >= MemoryLayout<UCKeyboardLayout>.size,
              let bytes = CFDataGetBytePtr(data) else { return fallback }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var state: UInt32 = 0, count = 0
        var units = [UniChar](repeating: 0, count: 8)
        guard UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                             OptionBits(kUCKeyTranslateNoDeadKeysMask), &state, units.count, &count, &units) == noErr,
              count > 0 else { return fallback }
        return String(decoding: units.prefix(count), as: UTF16.self).uppercased()
    }

    var isCustom: Bool {
        if case .custom = self { return true }
        return false
    }

    func matches(code: CGKeyCode, flags: CGEventFlags) -> Bool {
        guard case let .custom(expected, modifiers) = self, code == expected,
              !flags.contains(.maskSecondaryFn) || Self.functions.contains(code) else { return false }
        let actual = NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue)).intersection(Self.modifierMask)
        return actual == modifiers
    }
}

/// Resolve a tap on release so normal shifted typing, Option accents, clicks
/// and other shortcuts cannot also invoke manual conversion.
struct ModifierGesture {
    let hotkey: Hotkey
    private var held = Set<CGKeyCode>()
    private var depressed = Set<CGKeyCode>()
    private var armed = false
    private var paired = false
    private var firstTap: TimeInterval?

    init(_ hotkey: Hotkey = .rightOption) { self.hotkey = hotkey }

    static func isModifier(_ code: CGKeyCode) -> Bool {
        code == 56 || code == 60 || code == 58 || code == 61
    }

    mutating func keyDown(_ code: CGKeyCode) {
        depressed.insert(code)
        cancel()
    }
    mutating func keyUp(_ code: CGKeyCode) { depressed.remove(code) }
    mutating func cancel() { armed = false; firstTap = nil }

    mutating func flagsChanged(code: Int64, flags: CGEventFlags,
                               isDown: ((CGKeyCode) -> Bool)? = nil,
                               time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let key = CGKeyCode(truncatingIfNeeded: code)
        let family: CGEventFlags
        let ownBit: UInt64, bothBits: UInt64
        switch key {
        case 56, 60:
            family = .maskShift
            ownBit = key == 56 ? 0x02 : 0x04  // NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK
            bothBits = 0x06
        case 58, 61:
            family = .maskAlternate
            ownBit = key == 58 ? 0x20 : 0x40  // NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK
            bothBits = 0x60
        default:
            cancel()
            return false
        }
        // Some keyboards supply only the aggregate flag when both sides are held.
        let down = flags.rawValue & bothBits != 0 ? flags.rawValue & ownBit != 0 :
            flags.contains(family) && !(held.count > 1 && held.contains(key))
        return changed(key, down: down, flags: flags, isDown: isDown, time: time)
    }

    mutating func changed(_ code: CGKeyCode, down: Bool, flags: CGEventFlags,
                          isDown: ((CGKeyCode) -> Bool)? = nil,
                          time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let shift = code == 56 || code == 60
        let others: CGEventFlags = shift ? [.maskAlternate, .maskControl, .maskCommand, .maskSecondaryFn] :
            [.maskShift, .maskControl, .maskCommand, .maskSecondaryFn]
        let clean = flags.intersection(others).isEmpty
        if down {
            guard held.insert(code).inserted else { return false }
            if held.count == 1 {
                // A previous app or secure field may have withheld key-up.
                if let isDown { depressed = depressed.filter(isDown) }
                paired = false
                let candidate: Bool
                switch hotkey {
                case .rightOption: candidate = code == 61 && flags.rawValue & 0x20 == 0
                case .leftOption: candidate = code == 58 && flags.rawValue & 0x40 == 0
                case .singleShift, .doubleShift, .bothShifts: candidate = shift
                case .custom: candidate = false
                }
                armed = candidate && clean && depressed.isEmpty
                if !armed { firstTap = nil }
            } else if hotkey == .bothShifts && held == [56, 60] && clean {
                paired = true
            } else {
                cancel()
            }
            return false
        }
        guard held.remove(code) != nil else { return false }
        if !clean { cancel() }
        guard held.isEmpty, armed else { return false }
        armed = false
        if hotkey == .bothShifts { return paired }
        if hotkey == .doubleShift {
            if let firstTap, time >= firstTap, time - firstTap <= 0.45 {
                self.firstTap = nil
                return true
            }
            firstTap = time
            return false
        }
        return true
    }
}

/// Keep repeats and the matching key-up out of the editor even when modifiers
/// were released before the key. An already-held key can never start a chord.
struct CustomChord {
    enum Result { case pass, consume, trigger }
    private var captured: CGKeyCode?

    mutating func handle(_ hotkey: Hotkey, code: CGKeyCode, flags: CGEventFlags,
                         down: Bool, repeating: Bool) -> Result {
        if captured == code {
            if !down { captured = nil; return .consume }
            if repeating { return .consume }
            captured = nil // a previous key-up may have been lost
        }
        guard down, !repeating, hotkey.matches(code: code, flags: flags) else { return .pass }
        captured = code
        return .trigger
    }
}
