import AppKit
import CoreGraphics
import Carbon

/// The only information exposed by the event tap. Typed characters never enter this API.
enum KeyboardAction: Equatable {
    case typed, space, supersededSpace, boundary, navigate, leftArrow, rightArrow, pointer, unsettledNavigation, manual
}

final class KeyboardMonitor {
    private let onAction: (KeyboardAction, pid_t) -> Void
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var hotkey = Hotkey.rightOption
    private var manualEnabled = false
    private var gesture = ModifierGesture()
    private var chord = CustomChord()
    private var tapOptions: CGEventTapOptions { hotkey.isCustom ? .defaultTap : .listenOnly }
    private var focusedPID: pid_t?
    private var epoch: UInt64 = 0
    private var realInput: UInt64 = 0
    var onRealInput: (() -> Void)?
    var ignorePointer: (() -> Bool)?
    var hasTap: Bool { tap != nil }
    var isRunning: Bool {
        guard let tap else { return false }
        return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
    }

    init(_ onAction: @escaping (KeyboardAction, pid_t) -> Void) { self.onAction = onAction }

    func configure(hotkey: Hotkey, manualEnabled: Bool) {
        guard hotkey != self.hotkey || manualEnabled != self.manualEnabled else { return }
        // Presets only listen. A custom chord must suppress the chosen key so
        // the frontmost app cannot also execute its own shortcut or type text.
        if self.hotkey.isCustom != hotkey.isCustom && hasTap { stop() }
        self.hotkey = hotkey
        self.manualEnabled = manualEnabled
        contextChanged()
    }

    @discardableResult func start() -> Bool {
        if isRunning { return true }
        if hasTap { stop() }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
                                          options: tapOptions, eventsOfInterest: mask, callback: { _, type, event, context in
            if let context {
                let monitor = Unmanaged<KeyboardMonitor>.fromOpaque(context).takeUnretainedValue()
                if monitor.consumeChord(type, event) { return nil }
                monitor.receive(type, event)
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }
        self.tap = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        guard isRunning, hasKeyboardEvents() else { stop(); return false }
        return true
    }

    // Quartz can remove denied event types from a mixed tap. Verify once at
    // startup so a tap that only receives clicks cannot report a working shortcut.
    private func hasKeyboardEvents() -> Bool {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return false }
        var entries = [CGEventTapInformation](repeating: .init(), count: Int(count))
        guard CGGetEventTapList(count, &entries, &count) == .success else { return false }
        let required = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        return entries.prefix(Int(count)).contains {
            $0.tappingProcess == getpid() && $0.tapPoint == .cgSessionEventTap && $0.options == tapOptions
                && $0.enabled && ($0.eventsOfInterest & required) == required
        }
    }

    func stop() {
        contextChanged()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    deinit { stop() }

    func contextChanged() {
        epoch &+= 1
        gesture = ModifierGesture(hotkey)
        chord = CustomChord()
    }

    func focusChanged(to pid: pid_t?) {
        guard pid != focusedPID else { return }
        focusedPID = pid
        contextChanged()
    }

    private func deliver(_ action: KeyboardAction) {
        // Leave the event tap before calling AX or a dictionary. Preserve the observed order.
        if action != .manual {
            realInput &+= 1
            onRealInput?()
        }
        let input = realInput
        let version = epoch
        let pid = focusedPID
        DispatchQueue.main.async { [weak self] in
            guard let self, self.epoch == version, let pid,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            // A newer physical key may already be waiting on the main queue.
            // Preserve token boundaries, but do not start a stale edit.
            if input != self.realInput {
                if action == .manual { return }
                if action == .space { self.onAction(.supersededSpace, pid); return }
                if action == .navigate { self.onAction(.unsettledNavigation, pid); return }
            }
            self.onAction(action, pid)
        }
    }

    static func isOwnKeyboardEvent(_ type: CGEventType, _ event: CGEvent) -> Bool {
        (type == .keyDown || type == .keyUp || type == .flagsChanged)
            && event.getIntegerValueField(.eventSourceUserData) == FocusedEditor.ownEventTag
    }

    // Option is also a text modifier on layouts such as Polish Pro. Count a
    // complete letter or supported punctuation mark, never a navigation key.
    static func optionAction(_ event: CGEvent, code: CGKeyCode) -> KeyboardAction {
        guard code < 50 else { return .navigate }
        return withUnsafeTemporaryAllocation(of: UniChar.self, capacity: 2) { units in
            var length = 0
            event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: units.baseAddress)
            guard length == 1, let scalar = UnicodeScalar(units[0]),
                  scalar.properties.isCased || "¿¡…«»“”‘’".unicodeScalars.contains(scalar) else { return .navigate }
            return .typed
        }
    }

    private func consumeChord(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard manualEnabled, case let .custom(code, _) = hotkey, type == .keyDown || type == .keyUp,
              event.getIntegerValueField(.keyboardEventKeycode) == Int64(code),
              !Self.isOwnKeyboardEvent(type, event), !IsSecureEventInputEnabled(),
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              app.bundleIdentifier != nil else { return false }
        focusChanged(to: app.processIdentifier)
        switch chord.handle(hotkey, code: code, flags: event.flags, down: type == .keyDown,
                            repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0) {
        case .pass: return false
        case .consume: return true
        case .trigger: deliver(.manual); return true
        }
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) {
        // Targeted editor input is our output. It must not affect the gesture,
        // typing counter, generation, or undo receipt.
        if Self.isOwnKeyboardEvent(type, event) { return }
        // The activation notification can arrive after the first key in the new app.
        focusChanged(to: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        let code = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let isDown: (CGKeyCode) -> Bool = { CGEventSource.keyState(.combinedSessionState, key: $0) }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            contextChanged()
            deliver(.navigate)
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            gesture.cancel()
            if ignorePointer?() != true { deliver(.pointer) }
        case .keyUp:
            if ModifierGesture.isModifier(code) {
                if gesture.changed(code, down: false, flags: event.flags) { deliver(.manual) }
            } else { gesture.keyUp(code) }
        case .flagsChanged:
            if gesture.flagsChanged(code: Int64(code), flags: event.flags, isDown: isDown) { deliver(.manual) }
        case .keyDown:
            if ModifierGesture.isModifier(code) {
                _ = gesture.changed(code, down: true, flags: event.flags, isDown: isDown)
                return
            }
            gesture.keyDown(code)
            if !event.flags.intersection([.maskCommand, .maskControl]).isEmpty {
                deliver(.navigate)
            } else if event.flags.contains(.maskAlternate) {
                deliver(Self.optionAction(event, code: code))
            } else if !event.flags.contains(.maskShift), code == 123 { deliver(.leftArrow) }
            else if !event.flags.contains(.maskShift), code == 124 { deliver(.rightArrow) }
            else if code == 49 { deliver(.space) }
            else if [36, 48, 76].contains(code) { deliver(.boundary) }
            // Whether a printable key inserted a letter is verified by the editor.
            else if code < 51 { deliver(.typed) }
            else { deliver(.navigate) }
        default: break
        }
    }
}
