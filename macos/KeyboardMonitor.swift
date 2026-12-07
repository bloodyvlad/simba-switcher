import AppKit
import CoreGraphics

/// The only information exposed by the listen-only tap. Typed characters never enter this API.
enum KeyboardAction: Equatable {
    case typed, space, supersededSpace, boundary, navigate, leftArrow, rightArrow, pointer, unsettledNavigation, manual
}

struct RightOptionGesture {
    private var armed = false
    private var held = false
    private var leftHeld = false
    // Only depressed keys are retained, so repeats/duplicate downs cannot leave
    // an inflated key count that silently disables all future Option taps.
    private var depressed = Set<CGKeyCode>()

    mutating func flagsChanged(code: Int64, flags: CGEventFlags, isDown: ((CGKeyCode) -> Bool)? = nil) -> Bool {
        if code == 58 {
            leftHeld = flags.rawValue & 0x20 != 0 || (flags.contains(.maskAlternate) && !held)
        }
        guard code == 61 else { armed = false; return false }
        let alternate = flags.contains(.maskAlternate)
        let rightDown = flags.rawValue & 0x40 != 0 || (alternate && !leftHeld && flags.rawValue & 0x20 == 0)
        return rightChanged(down: rightDown, flags: flags, isDown: isDown)
    }

    mutating func rightChanged(down: Bool, flags: CGEventFlags, isDown: ((CGKeyCode) -> Bool)? = nil) -> Bool {
        let leftOption = leftHeld || flags.rawValue & 0x20 != 0 // NX_DEVICELALTKEYMASK
        let others = flags.intersection([.maskShift, .maskControl, .maskCommand, .maskSecondaryFn])
        if down {
            if !held {
                // A previous app/secure input mode may have withheld key-up.
                // Check only keys we still believe are down, on the tap itself.
                if let isDown { depressed = depressed.filter(isDown) }
                armed = depressed.isEmpty && others.isEmpty && !leftOption
            }
            held = true
            return false
        }
        let tapped = held && armed && others.isEmpty && !leftOption
        held = false
        armed = false
        return tapped
    }

    mutating func keyDown(_ code: CGKeyCode) {
        depressed.insert(code)
        armed = false
    }
    mutating func keyUp(_ code: CGKeyCode) { depressed.remove(code) }
    mutating func cancel() { armed = false }
}

final class KeyboardMonitor {
    private let onAction: (KeyboardAction, pid_t) -> Void
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var gesture = RightOptionGesture()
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

    @discardableResult func start() -> Bool {
        if isRunning { return true }
        if hasTap { stop() }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
                                          options: .listenOnly, eventsOfInterest: mask, callback: { _, type, event, context in
            if let context { Unmanaged<KeyboardMonitor>.fromOpaque(context).takeUnretainedValue().receive(type, event) }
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
            $0.tappingProcess == getpid() && $0.tapPoint == .cgSessionEventTap && $0.options == .listenOnly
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
        gesture = RightOptionGesture()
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
            epoch &+= 1
            gesture = RightOptionGesture()
            deliver(.navigate)
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            gesture.cancel()
            if ignorePointer?() != true { deliver(.pointer) }
        case .keyUp:
            if code == 61 {
                if gesture.rightChanged(down: false, flags: event.flags) { deliver(.manual) }
            } else { gesture.keyUp(code) }
        case .flagsChanged:
            if gesture.flagsChanged(code: Int64(code), flags: event.flags, isDown: isDown) { deliver(.manual) }
        case .keyDown:
            if code == 61 {
                _ = gesture.rightChanged(down: true, flags: event.flags, isDown: isDown)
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
