import AppKit
import ApplicationServices
import Carbon

/// Stages only. No editor text or application content is retained in diagnostics.
enum EditorEditFailure: String, Error, CustomStringConvertible {
    case invalidReplacement = "The replacement is outside the supported text range"
    case stale = "The word, selection, or focused editor changed before the edit"
    case process = "The focused field could not be verified as belonging to the foreground application"
    case notWritable = "The editor does not expose the required range or text setter"
    case styleBoundary = "The word crosses a formatting boundary"
    case selectRange = "The editor did not acknowledge selection of the exact word"
    case selectionText = "The editor did not confirm the selected spelling before input"
    case unicodeEvent = "macOS could not prepare a complete Unicode text event"
    case postPermission = "macOS did not grant permission to send text input"
    case axReadback = "Accessibility did not confirm the text after the write"
    case inputInterrupted = "Focus, selection, or input changed after text was sent"
    case inputReadback = "The editor did not confirm the text after Unicode input"
    case caretReadback = "The editor confirmed the text but did not confirm the resulting caret"

    var description: String { rawValue }
    var writeIssued: Bool {
        switch self {
        case .axReadback, .inputInterrupted, .inputReadback, .caretReadback: return true
        default: return false
        }
    }
}

/// Text and positions in an AX editor. All offsets are UTF-16 code units.
struct EditorWord {
    let text: String
    let trailing: String
    let field: AXUIElement
    fileprivate let root: AXUIElement
    let start: Int
    fileprivate let prefix: String
    fileprivate let suffix: String
    fileprivate let documentLength: Int?
    // Range APIs can flatten Chromium's visual paragraph breaks. Keep the raw
    // origin of this word's verified paragraph for subsequent readback and undo.
    fileprivate var paragraphStart: Int? = nil
    fileprivate var selected: Bool = false
    // Independent of the current caret. Editors may collapse the selection
    // after a manual replacement; its receipt still owns the entire span.
    fileprivate var fromSelection: Bool = false
    fileprivate var caretAtStart: Bool = false
    var hasSelection: Bool { selected }
    var nextIsBoundary: Bool { suffix.first?.isWhitespace ?? (paragraphStart != nil || documentLength == caret) }
    fileprivate var touchesLineBreak: Bool {
        suffix.first?.isNewline == true || (fromSelection && text.last?.isNewline == true)
    }

    fileprivate var editRange: NSRange { NSRange(location: start, length: text.utf16.count + trailing.utf16.count) }
    fileprivate var caret: Int { NSMaxRange(editRange) }
    fileprivate var expectedSelection: NSRange { selected ? editRange : NSRange(location: caretAtStart ? start : caret, length: 0) }
    fileprivate var context: String { prefix + text + trailing + suffix }
    fileprivate var contextStart: Int { start - prefix.utf16.count }
}

enum FocusedEditor {
    static let ownEventTag: Int64 = 0x4F54435357495443
    private static let system: AXUIElement = {
        let root = AXUIElementCreateSystemWide()
        // Applies to AX requests from this process. Give up on unresponsive hosts.
        _ = AXUIElementSetMessagingTimeout(root, 0.05)
        return root
    }()

    // All entry points run on the switcher's main thread, outside the event tap.
    private static let spotlightIDs = ["com.apple.campo", "com.apple.Spotlight"]

    private static func isSpotlight(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier, spotlightIDs.contains(id), let path = app.bundleURL?.path else { return false }
        return path.hasPrefix("/System/")
    }

    /// The Spotlight panel receives keyboard input without activating its process.
    /// Query focus on the main queue, outside the event tap.
    static func keyboardApplication() -> NSRunningApplication? {
        guard !IsSecureEventInputEnabled(), let front = NSWorkspace.shared.frontmostApplication else { return nil }
        if let focus = relatedElement(system, kAXFocusedApplicationAttribute)
            ?? relatedElement(system, kAXFocusedUIElementAttribute) {
            var owner: pid_t = 0
            if AXUIElementGetPid(focus, &owner) == .success, owner != front.processIdentifier,
               let app = NSRunningApplication(processIdentifier: owner), isSpotlight(app) { return app }
            return front
        }
        // If AX cannot identify the input owner while Spotlight has its panel
        // open, wait for focus to settle before accessing the app behind it.
        for id in spotlightIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) where isSpotlight(app) {
                if relatedElement(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute) != nil { return nil }
            }
        }
        return front
    }

    private static var spotlightApplication: AXUIElement?
    private static var preparedPID: pid_t?
    private static var accessibilityRecovery: AccessibilityRecovery?
    private static var preparedChromium = false
    private static var preparedKeePassXC = false
    private static var geckoApplication: AXUIElement?
    enum RangeEditorHost: String {
        case word = "com.microsoft.Word"
        case excel = "com.microsoft.Excel"
        case messages = "com.apple.MobileSMS"
        case telegramDesktop = "com.tdesktop.Telegram"
        case pages = "com.apple.Pages"
        case numbers = "com.apple.Numbers"

        var isIWork: Bool { self == .pages || self == .numbers }
    }
    private static var rangeHost: (kind: RangeEditorHost, application: AXUIElement)?

    enum FocusLookup {
        case found(AXUIElement), unavailable, ineligible

        var field: AXUIElement? {
            if case let .found(element) = self { return element }
            return nil
        }
    }

    /// The host can stop exposing its editor while the main PID stays alive.
    /// Re-read the same verified focus path after asking it to publish the tree again.
    final class AccessibilityRecovery {
        private let uptime: () -> TimeInterval
        private let enable: () -> Bool
        private var retryAfter: TimeInterval = 0

        init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
             enable: @escaping () -> Bool) {
            self.uptime = uptime
            self.enable = enable
        }

        @discardableResult func requestIfDue() -> Bool {
            let now = uptime()
            guard now >= retryAfter else { return false }
            // Throttle unsupported controls and unresponsive hosts on the typing path.
            let accepted = enable()
            // Electron defers activation for two seconds and restarts its timer
            // on each request. Leave the host time to publish the tree.
            retryAfter = now + (accepted ? 3 : 1)
            return accepted
        }

        func focusedField(_ lookup: () -> FocusLookup) -> AXUIElement? {
            let first = lookup()
            guard case .unavailable = first, requestIfDue() else { return first.field }
            return lookup().field
        }
    }

    static func isChromiumFramework(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower.hasSuffix(".framework") else { return false }
        // A WebView2 host can embed the Edge engine in a separate helper app.
        return lower == "mswebview2.framework" || lower == "microsoft edge framework.framework"
            || ["electron", "chromium", "chrome"].contains(where: lower.contains)
    }

    /// Electron and Chromium may initially expose only a window. The setters
    /// request a full tree for this running application. Some hosts support only one.
    static func prepareFrontmostApplication() {
        guard !IsSecureEventInputEnabled(), let app = keyboardApplication(),
              preparedPID != app.processIdentifier, let bundle = app.bundleURL else { return }
        preparedPID = app.processIdentifier
        preparedKeePassXC = app.bundleIdentifier == "org.keepassxc.keepassxc"
        spotlightApplication = isSpotlight(app) ? AXUIElementCreateApplication(app.processIdentifier) : nil
        let files = FileManager.default
        let frameworks = bundle.appendingPathComponent("Contents/Frameworks")
        rangeHost = app.bundleIdentifier.flatMap(RangeEditorHost.init(rawValue:)).map {
            ($0, AXUIElementCreateApplication(app.processIdentifier))
        }
        geckoApplication = nil
        if files.fileExists(atPath: bundle.appendingPathComponent("Contents/MacOS/XUL").path) {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            // Querying the application role asks Gecko to expose its web accessibility tree.
            _ = attribute(element, kAXRoleAttribute)
            geckoApplication = element
        }
        let isChromium = app.bundleIdentifier == "com.openai.codex"
            || files.fileExists(atPath: bundle.appendingPathComponent("Contents/Resources/app.asar").path)
            || ((try? files.contentsOfDirectory(atPath: frameworks.path)) ?? []).contains(where: isChromiumFramework)
        preparedChromium = isChromium
        accessibilityRecovery = nil
        let isIWorkEditor = rangeHost?.kind.isIWork == true
        guard isChromium || isIWorkEditor else { return }
        let pid = app.processIdentifier
        accessibilityRecovery = AccessibilityRecovery {
            guard !IsSecureEventInputEnabled(), keyboardApplication()?.processIdentifier == pid else { return false }
            let element = AXUIElementCreateApplication(pid)
            if isIWorkEditor {
                // iWork initially reports its canvas as a scroll area. Its native
                // editor and caret appear after the per-application AX opt-in.
                let key = "AXEnhancedUserInterface"
                if (attribute(element, key) as? Bool) == true { return true }
                let result = AXUIElementSetAttributeValue(element, key as CFString, kCFBooleanTrue)
                // Both Pages and Numbers can apply this even when the setter reports an error.
                return result == .success || (attribute(element, key) as? Bool) == true
            }
            var accepted = false
            for flag in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
                if AXUIElementSetAttributeValue(element, flag as CFString, kCFBooleanTrue) == .success { accepted = true }
            }
            return accepted
        }
        accessibilityRecovery?.requestIfDue()
    }

    private enum FocusKind { case editor, container, textLeaf, blocked, unavailable }

    // KeePassXC 2.8 exposes even its password editor as an ordinary Qt text
    // field. Only recognize known non-credential controls, before reading text.
    static func allowsKeePassXCField(_ identifier: String?) -> Bool {
        guard let identifier else { return false }
        return identifier == "Application.MainWindow.toolBar.SearchWidget.searchEdit"
            || identifier.hasSuffix(".EditEntryWidgetMain.qt_scrollarea_viewport.container.titleEdit")
            || identifier.hasSuffix(".EditEntryWidgetMain.qt_scrollarea_viewport.container.notesEdit")
    }

    private static func focusKind(_ element: AXUIElement) -> FocusKind {
        let names = [kAXRoleAttribute, kAXSubroleAttribute, NSAccessibility.Attribute.containsProtectedContent.rawValue,
                     kAXIdentifierAttribute]
        guard let values = attributes(element, names), let role = values[0] as? String else { return .unavailable }
        if let subrole = values[1] as? String {
            guard subrole != kAXSecureTextFieldSubrole else { return .blocked }
        } else if !unavailableAttribute(values[1]) { return .blocked }
        if let protected = values[2] as? NSNumber {
            guard !protected.boolValue else { return .blocked }
        } else if !unavailableAttribute(values[2]) { return .blocked }

        switch role {
        case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole:
            let identifier = values[3] as? String
            if preparedKeePassXC && !allowsKeePassXCField(identifier) { return .blocked }
            if let identifier, identifier.hasPrefix("Application."),
               identifier.localizedCaseInsensitiveContains("password") { return .blocked }
            return .editor
        case "AXWebArea":
            // A document can be selectable even when it is read-only. WebKit
            // advertises a writable value only on an editable document root.
            guard settable(element, kAXValueAttribute),
                  settable(element, kAXSelectedTextMarkerRangeAttribute),
                  supportsWebTextOperation(element) else { return .container }
            return .editor
        case kAXApplicationRole, kAXWindowRole, kAXGroupRole, kAXScrollAreaRole: return .container
        case kAXStaticTextRole: return .textLeaf
        default: return .blocked
        }
    }

    static func isSpotlightSearchField(_ field: AXUIElement) -> Bool {
        guard let values = attributes(field, [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute]) else { return false }
        return values[0] as? String == kAXTextFieldRole && values[1] as? String == kAXSearchFieldSubrole
            && values[2] as? String == "SpotlightSearchField"
    }

    private static func relatedElement(_ element: AXUIElement, _ attributeName: String) -> AXUIElement? {
        guard let value = attribute(element, attributeName), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func containsFocus(_ container: AXUIElement, descendant: AXUIElement, window: AXUIElement) -> Bool {
        var child = descendant
        for _ in 0..<10 {
            guard let parent = relatedElement(child, kAXParentAttribute), !CFEqual(parent, child) else { return false }
            if CFEqual(parent, container) { return true }
            if CFEqual(parent, window) { return false }
            child = parent
        }
        return false
    }

    // Hosts such as Chromium expose this relationship as AXEditableAncestor.
    // An ordinary label, or a provider pointing across the window, is insufficient.
    static func validatedEditingAncestor(of leaf: AXUIElement, declared ancestor: AXUIElement?,
                                         in window: AXUIElement) -> AXUIElement? {
        guard let ancestor, focusKind(leaf) == .textLeaf, focusKind(ancestor) == .editor,
              let leafWindow = relatedElement(leaf, kAXWindowAttribute), CFEqual(leafWindow, window),
              let editorWindow = relatedElement(ancestor, kAXWindowAttribute), CFEqual(editorWindow, window),
              containsFocus(ancestor, descendant: leaf, window: window) else { return nil }
        return ancestor
    }

    // Follow the application's explicit focus, including a focused web text leaf
    // whose provider names its editing ancestor. Never enumerate the window's controls.
    static func applicationEditor(under observed: AXUIElement?, in application: AXUIElement) -> AXUIElement? {
        applicationFocus(under: observed, in: application).field
    }

    private static func applicationFocus(under observed: AXUIElement?, in application: AXUIElement) -> FocusLookup {
        guard !IsSecureEventInputEnabled() else { return .ineligible }
        guard let window = relatedElement(application, kAXFocusedWindowAttribute),
              let reported = relatedElement(application, kAXFocusedUIElementAttribute) else { return .unavailable }
        func inWindow(_ e: AXUIElement) -> Bool {
            relatedElement(e, kAXWindowAttribute).map { CFEqual($0, window) } == true
        }
        let field: AXUIElement
        switch focusKind(reported) {
        case .editor: field = reported
        case .textLeaf:
            guard let ancestor = validatedEditingAncestor(of: reported, declared: relatedElement(reported, "AXEditableAncestor"),
                                                         in: window) else { return .ineligible }
            field = ancestor
        case .container, .unavailable: return .unavailable
        case .blocked: return .ineligible
        }
        let writesSelectedText = settable(field, kAXSelectedTextAttribute)
        let directRange = !writesSelectedText && (isRangeEditor(field, in: application)
            || isQtRangeEditor(field, in: application))
        // Excel's temporary cell editor is app focused but omits both AXParent
        // and AXWindow. Never extend this exception to a cell or the sheet grid.
        var cellWindow: CFTypeRef?
        let detachedCell = directRange && rangeHost?.kind == .excel && CFEqual(field, reported)
            && AXUIElementCopyAttributeValue(field, kAXWindowAttribute as CFString, &cellWindow) == .noValue
        guard inWindow(field) || detachedCell, writesSelectedText || directRange
              || isWebDocument(field),
              (attribute(reported, kAXFocusedAttribute) as? NSNumber)?.boolValue == true
              || (!CFEqual(reported, field) && (attribute(field, kAXFocusedAttribute) as? NSNumber)?.boolValue == true)
        else { return .ineligible }

        guard let observed else { return .found(field) }
        switch focusKind(observed) {
        case .container:
            if CFEqual(observed, window) || CFEqual(observed, application) { return .found(field) }
            return containsFocus(observed, descendant: field, window: window) ? .found(field) : .ineligible
        case .textLeaf:
            if CFEqual(observed, reported) { return .found(field) }
            // The two endpoints may name the leaf and its editing root. Distinct
            // leaves or an unrelated label cannot redirect a write to the editor.
            guard CFEqual(reported, field),
                  let ancestor = validatedEditingAncestor(of: observed, declared: relatedElement(observed, "AXEditableAncestor"),
                                                         in: window), CFEqual(ancestor, field) else { return .ineligible }
            return .found(field)
        default: return .ineligible
        }
    }

    /// The optional root lets a test address only its own fixture application or
    /// its own AXFocused text field inside an inactive WKWebView.
    static func focusIdentity(in root: AXUIElement = system) -> AXUIElement? {
        guard !IsSecureEventInputEnabled() else { return nil }
        let live = CFEqual(root, system)
        let frontPID = live ? keyboardApplication()?.processIdentifier : nil
        if live, frontPID == nil { return nil }
        if live, frontPID != preparedPID { prepareFrontmostApplication() }
        if live, preparedPID == frontPID, let recovery = accessibilityRecovery, let frontPID {
            return recovery.focusedField {
                let result = lookupFocus(in: root, live: true, frontPID: frontPID)
                guard !IsSecureEventInputEnabled(), keyboardApplication()?.processIdentifier == frontPID
                else { return .ineligible }
                return result
            }
        }
        return lookupFocus(in: root, live: live, frontPID: frontPID).field
    }

    private static func lookupFocus(in root: AXUIElement, live: Bool, frontPID: pid_t?) -> FocusLookup {
        if live, preparedPID == frontPID, let application = spotlightApplication {
            // Campo hosts other UI. Only edit its focused, writable search field.
            let focus = applicationFocus(under: nil, in: application)
            guard let field = focus.field, isSpotlightSearchField(field),
                  keyboardApplication()?.processIdentifier == frontPID else { return .ineligible }
            return focus
        }
        // Word can time out on system-wide focus. Validate the page through
        // the application's reported focused window and editor instead.
        if live, preparedPID == frontPID, let host = rangeHost, host.kind == .word {
            return applicationFocus(under: nil, in: host.application)
        }
        // Hidden in-process WKWebView fixtures have no active window. Only
        // accept a directly supplied document owned by this process here.
        if !live, isWebDocument(root) {
            var pid: pid_t = 0
            guard AXUIElementGetPid(root, &pid) == .success, pid == getpid(),
                  focusKind(root) == .editor else { return .ineligible }
            return .found(root)
        }
        let focusRoot = live && preparedPID == frontPID ? geckoApplication ?? root : root
        let field = relatedElement(focusRoot, kAXFocusedUIElementAttribute)
        if let field {
            switch focusKind(field) {
            case .editor:
                if isWebDocument(field) {
                    guard (attribute(field, kAXFocusedAttribute) as? Bool) == true,
                          !live || keyboardApplication()?.processIdentifier == frontPID else { return .ineligible }
                }
                return .found(field)
            case .blocked: return .ineligible
            case .unavailable: return .unavailable
            case .container, .textLeaf: break
            }
        } else if !live, (attribute(root, kAXFocusedAttribute) as? NSNumber)?.boolValue == true {
            return focusKind(root) == .editor ? .found(root) : .ineligible
        }
        guard live, let frontPID else { return .ineligible }
        let app = AXUIElementCreateApplication(frontPID)
        let fallback = applicationFocus(under: field, in: app)
        guard keyboardApplication()?.processIdentifier == frontPID else { return .ineligible }
        return fallback
    }

    /// UTF-16 insertion point for a previously identified editor, without reading its text.
    static func insertionOffset(in field: AXUIElement) -> Int? {
        guard !IsSecureEventInputEnabled(), let range = selection(field), range.length == 0 else { return nil }
        return range.location
    }

    static func freshInsertionOffset(in field: AXUIElement, root: AXUIElement = system) -> Int? {
        guard let focused = focusIdentity(in: root), CFEqual(focused, field), let caret = insertionOffset(in: field),
              let length = documentLength(field), length >= caret else { return nil }
        let left = min(caret, 1), right = min(length - caret, 1)
        if left + right > 0 {
            guard let sides = string(field, NSRange(location: caret - left, length: left + right), documentLength: length, alignedThrough: caret),
                  sides.allSatisfy(\.isWhitespace) else { return nil }
        }
        return insertionOffset(in: field) == caret ? caret : nil
    }

    static func word(allowTrailingSpace: Bool, expectedFocus: AXUIElement? = nil,
                     in root: AXUIElement = system) -> EditorWord? {
        guard let field = focusIdentity(in: root), expectedFocus.map({ CFEqual($0, field) }) ?? true,
              let caret = insertionOffset(in: field), caret > 0,
              let length = documentLength(field), length >= caret else { return nil }
        let fullRange = NSRange(location: max(0, caret - 192), length: min(192, caret) + min(16, length - caret))
        let content: NSString, windowStart: Int, paragraphStart: Int?
        if let window = string(field, fullRange, documentLength: length, alignedThrough: caret) {
            content = window as NSString
            windowStart = fullRange.location
            paragraphStart = nil
        } else if let row = flattenedParagraph(field, length: length, caret: caret) {
            windowStart = max(row.start, fullRange.location)
            let end = min(row.start + row.text.length, NSMaxRange(fullRange))
            content = row.text.substring(with: NSRange(location: windowStart - row.start, length: end - windowStart)) as NSString
            paragraphStart = row.start
        } else { return nil }
        let left = content.substring(to: caret - windowStart)
        let suffix = content.substring(from: caret - windowStart)
        var tokenEnd = left.endIndex
        if allowTrailingSpace {
            // Rich DOM editors can represent a typed trailing Space as NBSP.
            while tokenEnd > left.startIndex {
                let previous = left[left.index(before: tokenEnd)]
                guard previous == " " || previous == "\u{00a0}" else { break }
                tokenEnd = left.index(before: tokenEnd)
            }
        }
        // The caret may have been moved into the middle of a word.
        if tokenEnd == left.endIndex, suffix.first.map({ !$0.isWhitespace }) == true { return nil }
        let prefixAndWord = left[..<tokenEnd]
        let start = prefixAndWord.lastIndex(where: \.isWhitespace).map { left.index(after: $0) } ?? left.startIndex
        guard start < tokenEnd, start != left.startIndex || windowStart == (paragraphStart ?? 0) else { return nil }
        let prefix = String(left[..<start])
        return EditorWord(text: String(left[start..<tokenEnd]), trailing: String(left[tokenEnd...]),
                          field: field, root: root, start: windowStart + prefix.utf16.count,
                          prefix: prefix, suffix: suffix, documentLength: length, paragraphStart: paragraphStart)
    }

    /// A nonempty selection belongs to the user. Replace exactly that span or do
    /// nothing; never search a different word when the selection is ineligible.
    static func manualWord(in root: AXUIElement = system) -> EditorWord? {
        if CFEqual(root, system) { prepareFrontmostApplication() }
        guard let field = focusIdentity(in: root), let chosen = selection(field) else { return nil }
        if chosen.length == 0 {
            return word(allowTrailingSpace: true, expectedFocus: field, in: root)
        }
        guard chosen.length <= StrokeSelection.maxUTF16 else { return nil }
        let end = NSMaxRange(chosen)
        let length = documentLength(field)
        if let length, end > length { return nil }
        // When the host omits AXNumberOfCharacters, the chosen range and the text
        // preceding it are still proven to exist. Do not probe past its endpoint.
        let before = min(16, chosen.location), after = min(16, (length ?? end) - end)
        let windowRange = NSRange(location: chosen.location - before, length: before + chosen.length + after)
        guard let window = string(field, windowRange, documentLength: length, alignedThrough: end) as NSString? else { return nil }
        let text = window.substring(with: NSRange(location: before, length: chosen.length))
        return EditorWord(text: text, trailing: "", field: field, root: root, start: chosen.location,
                          prefix: window.substring(to: before), suffix: window.substring(from: before + chosen.length),
                          documentLength: length, selected: true, fromSelection: true)
    }

    static func stillMatches(_ snapshot: EditorWord) -> Bool {
        focused(snapshot) && selection(snapshot.field) == snapshot.expectedSelection
            && sameContent(snapshot)
    }

    // Expand only inside the already verified paragraph window, retaining the
    // exact separators the host uses. A web editor may turn NBSP into Space
    // once the next letter lands. The ordinary pre-write checks still apply.
    static func prepending(_ prefix: String, to word: EditorWord) -> EditorWord? {
        guard !word.selected, !word.fromSelection, prefix.last == " ",
              prefix.utf16.count + word.text.utf16.count <= 96 else { return nil }
        let actual = String(word.prefix.suffix(prefix.count))
        let leading = String(word.prefix.dropLast(prefix.count))
        let start = word.start - actual.utf16.count
        guard actual.replacingOccurrences(of: "\u{00a0}", with: " ").utf16.elementsEqual(prefix.utf16),
              leading.last?.isWhitespace == true || start == (word.paragraphStart ?? 0) else { return nil }
        return EditorWord(text: actual + word.text, trailing: word.trailing, field: word.field, root: word.root,
                          start: start, prefix: leading, suffix: word.suffix, documentLength: word.documentLength,
                          paragraphStart: word.paragraphStart)
    }

    /// The editor can finish collapsing a replaced selection after it has
    /// acknowledged the text. Only an existing cycle can reacquire that exact
    /// span, at either endpoint or still selected, before the next gesture.
    static func currentCycleSpan(_ original: EditorWord) -> EditorWord? {
        guard original.fromSelection, focused(original), let current = selection(original.field),
              sameContent(original) else { return nil }
        var word = original
        if current == original.editRange {
            word.selected = true
            word.caretAtStart = false
        } else if current.length == 0, current.location == original.start || current.location == original.caret {
            word.selected = false
            word.caretAtStart = current.location == original.start
        } else { return nil }
        return word
    }

    /// Rebind one live receipt only across the immediately observed insertion of
    /// one literal Space. The exact old window, plus this Space, must match.
    static func afterSingleSpace(_ original: EditorWord) -> EditorWord? {
        guard !original.selected, !original.caretAtStart, let oldLength = original.documentLength, oldLength < Int.max else { return nil }
        for space in [" ", "\u{00a0}"] {
            let next = EditorWord(text: original.text, trailing: original.trailing + space, field: original.field,
                                  root: original.root, start: original.start, prefix: original.prefix, suffix: original.suffix,
                                  documentLength: oldLength + 1, paragraphStart: original.paragraphStart, fromSelection: original.fromSelection)
            if stillMatches(next) { return next }
        }
        return nil
    }

    /// Read-only evidence for the controller after it observes the next real
    /// letter. The new character participates in this check only.
    static func keptThroughNextLetter(_ word: EditorWord, afterNewSpace: Bool = false) -> Bool {
        let added = afterNewSpace ? 2 : 1
        guard !word.selected, !word.caretAtStart,
              afterNewSpace ? word.trailing.isEmpty : (word.trailing == " " || word.trailing == "\u{00a0}"),
              let length = word.documentLength, length <= Int.max - added,
              focused(word), documentLength(word.field) == length + added,
              selection(word.field) == NSRange(location: word.caret + added, length: 0) else { return false }
        let before = word.prefix + word.text + word.trailing
        let index = before.utf16.count
        let window = NSRange(location: word.contextStart, length: index + added + word.suffix.utf16.count)
        guard let current = contextString(word, in: window, length: length + added, caret: word.caret + added) as NSString?,
              current.substring(to: index).utf16.elementsEqual(before.utf16),
              current.substring(from: index + added).utf16.elementsEqual(word.suffix.utf16) else { return false }
        if afterNewSpace, ![0x20, 0xa0].contains(current.character(at: index)) { return false }
        let unit = current.character(at: index + added - 1)
        return UnicodeScalar(unit).map(CharacterSet.letters.contains) ?? false
    }

    /// Replace the token and its trailing ASCII spaces together. NSTextView naturally
    /// places the caret after the spaces, ready for the next keystroke.
    /// A host controls its own undo stack. An uncertain write is never issued a second time.
    static func replace(_ snapshot: EditorWord, with replacement: String) -> EditorWord? {
        try? replaceAX(snapshot, with: replacement).get()
    }

    private static func replaceAX(_ snapshot: EditorWord, with replacement: String) -> Result<EditorWord, EditorEditFailure> {
        let field = snapshot.field
        guard snapshot.paragraphStart == nil else { return .failure(.notWritable) }
        let webOperation = supportsWebTextOperation(field)
        // A DOM editor can turn a replacement's trailing ASCII space into NBSP.
        // Keep the live delimiter outside the web edit and restore the caret.
        let trailing = webOperation ? "" : snapshot.trailing
        let oldSpan = snapshot.text + trailing
        let editRange = NSRange(location: snapshot.start, length: oldSpan.utf16.count)
        guard valid(replacement, for: snapshot) else { return .failure(.invalidReplacement) }
        guard snapshot.selected || selectionWriter(field) != nil,
              webOperation || settable(field, kAXSelectedTextAttribute) else { return .failure(.notWritable) }
        guard stillMatches(snapshot) else { return .failure(.stale) }
        guard webOperation || sameStyleThroughSpaces(snapshot) else { return .failure(.styleBoundary) }
        if !snapshot.selected {
            guard select(field, editRange), focused(snapshot), selection(field) == editRange,
                  sameContent(snapshot) else {
                restoreSelection(snapshot, ifSelected: editRange)
                return .failure(.selectRange)
            }
        }
        // Even a timeout may have applied the edit. Inspect the resulting text before
        // deciding whether to restore anything or hand an undo snapshot to the caller.
        let newSpan = replacement + trailing
        if webOperation {
            // WebKit and Chromium expose this marker-based operation. A DOM field
            // can report AXSelectedText as writable yet silently ignore that setter.
            guard let marker = selectedMarker(field, matching: oldSpan),
                  focused(snapshot), selection(field) == editRange else {
                restoreSelection(snapshot, ifSelected: editRange)
                return .failure(.selectionText)
            }
            replaceMarker(field, marker, with: newSpan)
        } else {
            _ = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, newSpan as CFString)
        }
        var updated = EditorWord(text: replacement, trailing: snapshot.trailing, field: field,
                                 root: snapshot.root, start: snapshot.start, prefix: snapshot.prefix,
                                 suffix: snapshot.suffix,
                                 documentLength: snapshot.documentLength.map { $0 - editRange.length + newSpan.utf16.count },
                                 fromSelection: snapshot.fromSelection)
        guard focused(updated), sameContent(updated) else {
            restoreSelection(snapshot, ifSelected: editRange)
            return .failure(.axReadback)
        }
        // Some controls leave the replaced span selected. Collapse only that exact
        // selection. A caret that has since moved belongs to the user.
        let replacedRange = NSRange(location: updated.start, length: newSpan.utf16.count)
        if let current = selection(field), current == replacedRange
            || (webOperation && !snapshot.trailing.isEmpty && current == NSRange(location: NSMaxRange(replacedRange), length: 0)) {
            if snapshot.selected && current == updated.editRange {
                // A host may leave the manual replacement selected. Match that
                // exact range on a subsequent undo, without disturbing the selection.
                updated.selected = true
            } else {
                _ = select(field, NSRange(location: updated.caret, length: 0))
            }
        }
        return .success(updated)
    }

    private static func valid(_ text: String, for snapshot: EditorWord) -> Bool {
        guard !text.isEmpty, !text.utf16.elementsEqual(snapshot.text.utf16) else { return false }
        if snapshot.fromSelection { return text.utf16.count <= StrokeSelection.maxUTF16 }
        guard text.utf16.count <= 192,
              !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        // A paired correction may only replace the two endpoints. It must
        // retain every intervening character, including a possible conjunction.
        func middle(_ s: String) -> Substring {
            guard let first = s.firstIndex(where: \.isWhitespace), let last = s.lastIndex(where: \.isWhitespace)
            else { return "" }
            return s[first...last]
        }
        let original = middle(snapshot.text)
        return original.utf16.elementsEqual(middle(text).utf16)
            && original.allSatisfy { !$0.isWhitespace || $0 == " " || $0 == "\u{00a0}" }
    }

    private enum RangeWrite {
        case webMarker
        case selectedText
        case replacementRange
        case input(CGEvent, trailing: String, (CGEvent) -> Void)

        static func commit(_ word: EditorWord, text: String, includeSpace: Bool,
                           post: @escaping (CGEvent) -> Void) -> Self? {
            // Firefox and Monaco can reset an AX caret move after committing the word.
            // Include the verified Space so the editor itself advances past it.
            let trailing = includeSpace && !word.fromSelection && word.trailing == " " ? " " : ""
            guard let event = textEvent(text + trailing) else { return nil }
            return .input(event, trailing: trailing, post)
        }

        var requiresSelection: Bool {
            if case .replacementRange = self { return false }
            return true
        }
    }

    private static func isMonacoEditor(_ field: AXUIElement) -> Bool {
        guard let classes = attribute(field, "AXDOMClassList") as? [String],
              classes.contains("native-edit-context") || classes.contains("inputarea"),
              let parent = relatedElement(field, kAXParentAttribute),
              let editor = relatedElement(parent, kAXParentAttribute),
              let container = attribute(editor, "AXDOMClassList") as? [String] else { return false }
        return container.contains("monaco-editor")
    }

    private static func supportsRangeReplacement(_ field: AXUIElement) -> Bool {
        var names: CFArray?
        return AXUIElementCopyParameterizedAttributeNames(field, &names) == .success
            && (names as? [String])?.contains("AXReplaceRangeWithText") == true
    }

    // Both statically and dynamically linked Qt apps expose widget paths.
    // A read-only view can also advertise AXReplaceRangeWithText, so require
    // an editable value as well. Never assign AXValue to replace a word.
    static func isQtRangeEditor(_ field: AXUIElement, in application: AXUIElement) -> Bool {
        var writable: DarwinBoolean = false
        guard rangeHost == nil, !preparedChromium, geckoApplication == nil, spotlightApplication == nil,
              AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable) == .success,
              !writable.boolValue, focusKind(field) == .editor,
              let info = attributes(field, [kAXRoleAttribute, kAXIdentifierAttribute, kAXEnabledAttribute, kAXFocusedAttribute]),
              let role = info[0] as? String, role == kAXTextFieldRole || role == kAXTextAreaRole,
              (info[1] as? String)?.hasPrefix("Application.") == true,
              info[2] as? Bool == true, info[3] as? Bool == true,
              settable(field, kAXValueAttribute), settable(field, kAXSelectedTextRangeAttribute),
              supportsRangeReplacement(field),
              let focus = relatedElement(application, kAXFocusedUIElementAttribute), CFEqual(focus, field),
              let window = relatedElement(application, kAXFocusedWindowAttribute),
              let owner = relatedElement(field, kAXWindowAttribute), CFEqual(window, owner) else { return false }
        var pid: pid_t = 0, fieldPID: pid_t = 0
        return AXUIElementGetPid(application, &pid) == .success && pid > 0
            && AXUIElementGetPid(field, &fieldPID) == .success && fieldPID == pid
    }

    private static func isRangeEditor(_ field: AXUIElement, in application: AXUIElement) -> Bool {
        guard let host = rangeHost, CFEqual(application, host.application) else { return false }
        var fieldPID: pid_t = 0
        guard AXUIElementGetPid(field, &fieldPID) == .success, fieldPID == preparedPID else { return false }
        if host.kind.isIWork {
            guard focusKind(field) == .editor,
                  let properties = attributes(field, [kAXRoleAttribute, kAXEnabledAttribute, kAXFocusedAttribute]),
                  properties[0] as? String == kAXTextAreaRole, properties[1] as? Bool == true,
                  properties[2] as? Bool == true,
                  let focused = relatedElement(application, kAXFocusedUIElementAttribute), CFEqual(focused, field),
                  let appWindow = relatedElement(application, kAXFocusedWindowAttribute),
                  let window = relatedElement(field, kAXWindowAttribute), CFEqual(window, appWindow)
            else { return false }
            // Only page text or the active in-cell editing view. The spreadsheet
            // grid, document canvas, toolbars and inspectors have different parents.
            let roles = host.kind == .pages ? ["AXPage", kAXLayoutAreaRole]
                : [kAXCellRole, kAXRowRole, kAXTableRole, kAXLayoutAreaRole]
            var node = field
            for role in roles {
                guard let parent = relatedElement(node, kAXParentAttribute),
                      attribute(parent, kAXRoleAttribute) as? String == role else { return false }
                node = parent
            }
            return true
        }
        if host.kind != .word {
            return isNamedRangeEditor(field, host: host.kind)
                && relatedElement(application, kAXFocusedUIElementAttribute).map { CFEqual(field, $0) } == true
        }
        guard attribute(field, kAXRoleAttribute) as? String == kAXTextAreaRole else { return false }
        // Word's page text area is nested inside groups in the document layout
        // area. Ribbon controls and sidebars are outside this hierarchy.
        var node = field
        for _ in 0..<6 {
            guard let parent = relatedElement(node, kAXParentAttribute),
                  let role = attribute(parent, kAXRoleAttribute) as? String else { return false }
            if role == kAXLayoutAreaRole { return true }
            guard role == kAXGroupRole else { return false }
            node = parent
        }
        return false
    }

    static func isNamedRangeEditor(_ field: AXUIElement, host: RangeEditorHost) -> Bool {
        guard focusKind(field) == .editor,
              let info = attributes(field, [kAXRoleAttribute, kAXIdentifierAttribute, kAXEnabledAttribute, kAXFocusedAttribute]),
              let role = info[0] as? String, let identifier = info[1] as? String,
              info[2] as? Bool == true, info[3] as? Bool == true
        else { return false }
        switch host {
        case .excel: return role == kAXTextAreaRole && identifier == "XLIncellEditor"
        case .messages: return role == kAXTextFieldRole && identifier == "messageBodyField"
        case .telegramDesktop:
            // Qt exposes a widget path ending in Ui::InputField::Inner. The
            // outer field and message history are not the writable text area.
            return role == kAXTextAreaRole && identifier.hasSuffix(".N2Ui10InputField5InnerE")
        case .word, .pages, .numbers: return false
        }
    }

    /// Production entry point. A posted event can outlive this call, so the
    /// controller invalidates pending work as soon as a real input event arrives.
    static func replace(_ snapshot: EditorWord, with replacement: String, isCurrent: @escaping () -> Bool = { true },
                        completion: @escaping (Result<EditorWord, EditorEditFailure>) -> Void) {
        guard isCurrent() else { completion(.failure(.stale)); return }
        guard valid(replacement, for: snapshot) else { completion(.failure(.invalidReplacement)); return }
        if let app = keyboardApplication() {
            let pid = app.processIdentifier
            var rootPID: pid_t = 0
            _ = AXUIElementGetPid(snapshot.root, &rootPID)
            // Scoped fixture roots must never redirect an edit to the user's front app.
            if CFEqual(snapshot.root, system) || rootPID == pid {
                prepareFrontmostApplication()
                if spotlightApplication != nil, preparedPID == pid, isSpotlightSearchField(snapshot.field) {
                    // Spotlight styles its query and trailing delimiter separately. Edit
                    // just the verified token, then restore the caret after the space.
                    replaceVerified(snapshot, with: replacement, write: .selectedText,
                                    ownsFocus: { focused(snapshot) }, isCurrent: isCurrent, completion: completion)
                    return
                }
                let nativeEditor = rangeHost.flatMap { host in
                    isRangeEditor(snapshot.field, in: host.application) ? host.kind : nil
                }
                // Telegram Desktop exposes a writable selection range but
                // read-only selected text. Like Word and Excel it supports
                // replacing a precise range without rewriting the whole field.
                let qtRange = isQtRangeEditor(snapshot.field, in: AXUIElementCreateApplication(pid))
                let nativeRange = nativeEditor == .word || nativeEditor == .excel || nativeEditor == .telegramDesktop
                if snapshot.paragraphStart == nil, preparedPID == pid,
                   qtRange || nativeRange || (preparedChromium && snapshot.touchesLineBreak) {
                    // A key event in a rich-text composer can run its editing
                    // handlers at a Shift+Return boundary. Address the UTF-16
                    // range directly and leave the existing break in the document.
                    if !qtRange {
                        guard supportsRangeReplacement(snapshot.field),
                              (nativeRange ? selectionWriter(snapshot.field) != nil : settable(snapshot.field, kAXSelectedTextAttribute))
                        else { completion(.failure(.notWritable)); return }
                    } else {
                        guard let original = rangeString(snapshot.field, snapshot.editRange),
                              original.utf16.elementsEqual((snapshot.text + snapshot.trailing).utf16)
                        else { completion(.failure(.selectionText)); return }
                    }
                    let cellOwner = nativeRange && rangeHost?.kind == .excel ? rangeHost?.application : nil
                    let cellWindow = cellOwner.flatMap { relatedElement($0, kAXFocusedWindowAttribute) }
                    func ownsFocus() -> Bool {
                        guard keyboardApplication()?.processIdentifier == pid else { return false }
                        if let cellOwner {
                            guard let cellWindow, let current = relatedElement(cellOwner, kAXFocusedWindowAttribute),
                                  CFEqual(current, cellWindow) else { return false }
                        }
                        return focused(snapshot)
                    }
                    replaceVerified(snapshot, with: replacement, write: .replacementRange,
                                    ownsFocus: ownsFocus, isCurrent: isCurrent, completion: completion)
                    return
                }
                // In Firefox contenteditable fields AXReplaceRangeWithText can
                // start a character early, and AXSelectedText can overwrite the
                // entire field. Commit only to a verified selection in Gecko.
                let gecko = preparedPID == pid && geckoApplication != nil
                if preparedPID == pid, gecko || preparedChromium || nativeEditor == .messages || nativeEditor?.isIWork == true,
                   let write = RangeWrite.commit(snapshot, text: replacement,
                                                 includeSpace: gecko || (preparedChromium && snapshot.trailing == " " && isMonacoEditor(snapshot.field)),
                                                 post: { $0.postToPid(pid) }) {
                    let owner = AXUIElementCreateApplication(pid)
                    func ownsFocus() -> Bool {
                        guard !app.isTerminated, keyboardApplication()?.processIdentifier == pid,
                              let global = focusIdentity(), CFEqual(global, snapshot.field) else { return false }
                        var fieldPID: pid_t = 0
                        guard AXUIElementGetPid(snapshot.field, &fieldPID) == .success, fieldPID > 0 else { return false }
                        if fieldPID == pid { return true }
                        // Remote web fields can belong to a renderer process.
                        guard preparedChromium || gecko, let current = attribute(owner, kAXFocusedUIElementAttribute),
                              CFGetTypeID(current) == AXUIElementGetTypeID() else { return false }
                        return CFEqual(current, snapshot.field)
                    }
                    guard ownsFocus() else { completion(.failure(.process)); return }
                    // Global event posting can be denied while macOS permits
                    // postToPid for this specific, verified foreground editor.
                    guard CGPreflightPostEventAccess() || EditorGrant.hasTargetAccess(app.bundleIdentifier) else {
                        completion(.failure(.postPermission)); return
                    }
                    replaceVerified(snapshot, with: replacement, write: write,
                                    ownsFocus: ownsFocus, isCurrent: isCurrent, completion: completion)
                    return
                }
                // Never fall back to a destructive AX setter if the whole
                // replacement cannot be represented in a single input event.
                if gecko { completion(.failure(.invalidReplacement)); return }
            }
        }
        // A raw AXReplaceRangeWithText can interpret the same numeric range
        // differently from AXSelectedTextRange in these paragraphs.
        guard snapshot.paragraphStart == nil else { completion(.failure(.notWritable)); return }
        if snapshot.fromSelection || snapshot.touchesLineBreak || isWebDocument(snapshot.field) {
            let write: RangeWrite
            if supportsWebTextOperation(snapshot.field) { write = .webMarker }
            else if settable(snapshot.field, kAXSelectedTextAttribute) {
                guard snapshot.fromSelection || sameStyleThroughSpaces(snapshot) else { completion(.failure(.styleBoundary)); return }
                write = .selectedText
            }
            else { completion(.failure(.notWritable)); return }
            replaceVerified(snapshot, with: replacement, write: write, ownsFocus: { focused(snapshot) },
                            isCurrent: isCurrent, completion: completion)
        } else {
            completion(replaceAX(snapshot, with: replacement))
        }
    }

    // At a Chromium paragraph boundary the end of the first line and start of
    // the next can have the same AXSelectedTextRange. The tagged position in
    // the line's own text node retains the distinction.
    private struct LineEndCaret {
        let node: AXUIElement
        let parent: AXUIElement?
        let expectedText: String

        static func capture(_ word: EditorWord, replacement: String) -> Self? {
            guard let count = word.documentLength, (1...16_384).contains(count),
                  let cursor = selectedMarkerEnd(word.field),
                  let leaf = markerNode(cursor, in: word.field), !CFEqual(leaf, word.field),
                  let span = nodeMarkerRange(leaf, in: word.field),
                  let length = parameter(word.field, kAXLengthForTextMarkerRangeParameterizedAttribute, span) as? NSNumber,
                  (0...count).contains(length.intValue),
                  let value = markerText(span, in: word.field),
                  value.utf16.suffix((word.text + word.trailing).utf16.count).elementsEqual((word.text + word.trailing).utf16),
                  let remainder = markerText(AXTextMarkerRangeCreate(nil, cursor, AXTextMarkerRangeCopyEndMarker(span)), in: word.field),
                  remainder.isEmpty else { return nil }
            let prefix = (value as NSString).substring(to: value.utf16.count - (word.text + word.trailing).utf16.count)
            let rawParent = attribute(leaf, kAXParentAttribute)
            let parent = rawParent.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
            return Self(node: leaf, parent: parent, expectedText: prefix + replacement + word.trailing)
        }

        func target(in field: AXUIElement) -> AXTextMarkerRange? {
            func end(of candidate: AXUIElement) -> AXTextMarkerRange? {
                guard let span = Self.nodeMarkerRange(candidate, in: field),
                      let length = parameter(field, kAXLengthForTextMarkerRangeParameterizedAttribute, span) as? NSNumber,
                      length.intValue == expectedText.utf16.count,
                      let value = markerText(span, in: field), value.utf16.elementsEqual(expectedText.utf16) else { return nil }
                let end = AXTextMarkerRangeCopyEndMarker(span)
                return AXTextMarkerRangeCreate(nil, end, end)
            }
            if let target = end(of: node) { return target }
            // The DOM provider can replace the text node along with its spelling.
            guard let parent, let current = Self.selectedMarkerEnd(field),
                  let candidate = Self.markerNode(current, in: field), let owner = attribute(candidate, kAXParentAttribute),
                  CFEqual(owner, parent) else { return nil }
            return end(of: candidate)
        }

        static func isCurrent(_ target: AXTextMarkerRange, in field: AXUIElement) -> Bool {
            guard let actual = selectedMarkerEnd(field) else { return false }
            let expected = AXTextMarkerRangeCopyEndMarker(target)
            if CFEqual(actual, expected) { return true }
            guard let a = markerNode(actual, in: field), let b = markerNode(expected, in: field), CFEqual(a, b) else { return false }
            return markerText(AXTextMarkerRangeCreate(nil, actual, expected), in: field) == ""
                && markerText(AXTextMarkerRangeCreate(nil, expected, actual), in: field) == ""
        }

        private static func selectedMarkerEnd(_ field: AXUIElement) -> AXTextMarker? {
            guard let raw = attribute(field, kAXSelectedTextMarkerRangeAttribute), CFGetTypeID(raw) == AXTextMarkerRangeGetTypeID() else { return nil }
            return AXTextMarkerRangeCopyEndMarker(raw as! AXTextMarkerRange)
        }

        private static func markerNode(_ marker: AXTextMarker, in field: AXUIElement) -> AXUIElement? {
            guard let raw = parameter(field, kAXUIElementForTextMarkerParameterizedAttribute, marker),
                  CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            return (raw as! AXUIElement)
        }

        private static func nodeMarkerRange(_ node: AXUIElement, in field: AXUIElement) -> AXTextMarkerRange? {
            guard let raw = parameter(field, kAXTextMarkerRangeForUIElementParameterizedAttribute, node),
                  CFGetTypeID(raw) == AXTextMarkerRangeGetTypeID() else { return nil }
            return (raw as! AXTextMarkerRange)
        }
    }

    private static func markerText(_ span: AXTextMarkerRange, in field: AXUIElement) -> String? {
        parameter(field, kAXStringForTextMarkerRangeParameterizedAttribute, span) as? String
    }

    private static func parameter(_ field: AXUIElement, _ name: String, _ value: CFTypeRef) -> CFTypeRef? {
        var raw: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(field, name as CFString, value, &raw) == .success ? raw : nil
    }

    private static func replaceVerified(_ original: EditorWord, with text: String, write: RangeWrite,
                                        ownsFocus: @escaping () -> Bool, isCurrent: @escaping () -> Bool,
                                        completion: @escaping (Result<EditorWord, EditorEditFailure>) -> Void) {
        guard valid(text, for: original) else { completion(.failure(.invalidReplacement)); return }
        guard isCurrent(), ownsFocus(), stillMatches(original) else { completion(.failure(.stale)); return }
        let field = original.field
        // Keep DOM delimiters in place except when the editor commits a
        // verified Space. The undo receipt always tracks the word separately.
        let included: String
        if case .input(_, let trailing, _) = write { included = trailing } else { included = "" }
        let expectedText = original.text + included
        var replacement = (text + included)[...]
        var originalLength = expectedText.utf16.count
        if case .replacementRange = write, original.fromSelection, original.text.last?.isNewline == true {
            // A selection can end just after a paragraph boundary. Converting
            // the letters must not delete and recreate those existing breaks.
            let end = original.text.lastIndex(where: { !$0.isNewline }).map { original.text.index(after: $0) }
                ?? original.text.startIndex
            let breaks = original.text[end...]
            guard replacement.utf16.suffix(breaks.utf16.count).elementsEqual(breaks.utf16) else {
                completion(.failure(.invalidReplacement)); return
            }
            replacement = replacement.dropLast(breaks.count)
            originalLength -= breaks.utf16.count
        }
        let oldRange = NSRange(location: original.start, length: originalLength)
        let newRange = NSRange(location: original.start, length: replacement.utf16.count)
        var updated = EditorWord(text: text, trailing: original.trailing, field: field, root: original.root,
                                 start: original.start, prefix: original.prefix, suffix: original.suffix,
                                 documentLength: original.documentLength.map { $0 - oldRange.length + newRange.length },
                                 paragraphStart: original.paragraphStart, fromSelection: original.fromSelection)
        let desiredCaret = NSRange(location: updated.caret, length: 0)
        let lineEnd: LineEndCaret?
        if case .replacementRange = write, preparedChromium, !original.fromSelection, original.suffix.first?.isNewline == true {
            guard let anchor = LineEndCaret.capture(original, replacement: text) else {
                completion(.failure(.selectRange)); return
            }
            lineEnd = anchor
        } else { lineEnd = nil }
        var movedCaret = false
        let delays = [4, 8, 16, 24, 40, 60]
        func later(_ round: Int, _ action: @escaping (Int) -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delays[round])) { action(round + 1) }
        }
        func confirm(_ round: Int) {
            guard isCurrent(), ownsFocus() else { completion(.failure(.inputInterrupted)); return }
            let current = selection(field)
            if sameContent(updated) {
                if let lineEnd {
                    guard current == desiredCaret || current == oldRange || current == newRange
                            || current == NSRange(location: updated.start, length: 0)
                            || current == NSRange(location: NSMaxRange(newRange), length: 0) || current == nil else {
                        completion(.failure(.inputInterrupted)); return
                    }
                    if let target = lineEnd.target(in: field) {
                        if current == desiredCaret, LineEndCaret.isCurrent(target, in: field) {
                            completion(.success(updated)); return
                        }
                        if let current, !movedCaret, isCurrent(), ownsFocus(),
                           selection(field) == current, sameContent(updated) {
                            movedCaret = true
                            _ = AXUIElementSetAttributeValue(field, kAXSelectedTextMarkerRangeAttribute as CFString, target)
                        }
                    }
                    if round < delays.count { later(round, confirm) } else { completion(.failure(.caretReadback)) }
                    return
                }
                if current == desiredCaret {
                    completion(.success(updated)); return
                }
                if original.selected && current == updated.editRange {
                    updated.selected = true
                    completion(.success(updated)); return
                }
                if original.fromSelection && current == NSRange(location: updated.start, length: 0) {
                    updated.caretAtStart = true
                    completion(.success(updated)); return
                }
                let atWordEnd = NSRange(location: NSMaxRange(newRange), length: 0)
                // A direct range edit can collapse at its start in Chromium. A
                // completed word must again own its original insertion boundary.
                let atRangeStart: Bool
                if case .replacementRange = write { atRangeStart = current == NSRange(location: updated.start, length: 0) }
                else { atRangeStart = false }
                if current == newRange || current == atWordEnd || atRangeStart {
                    if !movedCaret {
                        guard isCurrent(), ownsFocus(), selection(field) == current else {
                            completion(.failure(.inputInterrupted)); return
                        }
                        movedCaret = true
                        if select(field, desiredCaret), isCurrent(), ownsFocus(),
                           selection(field) == desiredCaret, sameContent(updated) {
                            completion(.success(updated)); return
                        }
                    }
                } else if current != nil && current != oldRange {
                    completion(.failure(.inputInterrupted)); return
                }
                if round < delays.count { later(round, confirm) } else { completion(.failure(.caretReadback)) }
                return
            }
            // A renderer may expose the edit's collapsed selection before its
            // text update. Only wait at positions this operation can produce.
            let canCollapseAtStart: Bool
            if case .replacementRange = write { canCollapseAtStart = true }
            else { canCollapseAtStart = original.fromSelection }
            if let current, current != oldRange && current != newRange && current != desiredCaret
                && current != NSRange(location: NSMaxRange(newRange), length: 0)
                && !(canCollapseAtStart && current == NSRange(location: updated.start, length: 0)) {
                completion(.failure(.inputInterrupted)); return
            }
            if round < delays.count { later(round, confirm) }
            else if case .input = write { completion(.failure(.inputReadback)) }
            else { completion(.failure(.axReadback)) }
        }
        func selectedTextMatches() -> Bool {
            guard write.requiresSelection else { return true }
            var raw: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(field, kAXSelectedTextAttribute as CFString, &raw)
            if error == .success {
                guard let selected = raw as? String else { return false }
                if !selected.isEmpty { return selected.utf16.elementsEqual(expectedText.utf16) }
            } else if !unsupportedTextAttribute(error) && error != .noValue { return false }

            // Some editors publish a real selection but leave AXSelectedText empty.
            // Prefer its text marker, then corroborate a fresh numeric range with its spelling.
            var marker: CFTypeRef?
            let markerError = AXUIElementCopyAttributeValue(field, kAXSelectedTextMarkerRangeAttribute as CFString, &marker)
            if markerError == .success {
                guard let marker, CFGetTypeID(marker) == AXTextMarkerRangeGetTypeID() else { return false }
                var spelling: CFTypeRef?
                let read = AXUIElementCopyParameterizedAttributeValue(field, kAXStringForTextMarkerRangeParameterizedAttribute as CFString,
                                                                      marker, &spelling)
                if read == .success {
                    guard let value = spelling as? String else { return false }
                    if !value.isEmpty { return value.utf16.elementsEqual(expectedText.utf16) }
                } else if !unsupportedTextAttribute(read) && read != .noValue { return false }
            } else if !unsupportedTextAttribute(markerError) && markerError != .noValue { return false }
            return selection(field) == oldRange
                && string(field, oldRange, documentLength: original.documentLength, alignedThrough: NSMaxRange(oldRange))?
                    .utf16.elementsEqual(expectedText.utf16) == true
        }
        func sendWhenReady(_ round: Int) {
            guard isCurrent(), ownsFocus(), sameContent(original) else { completion(.failure(.stale)); return }
            let current = selection(field)
            let expected = write.requiresSelection ? oldRange : original.expectedSelection
            if current == expected {
                if selectedTextMatches() {
                    guard isCurrent(), ownsFocus(), selection(field) == expected, sameContent(original) else {
                        completion(.failure(.stale)); return
                    }
                    switch write {
                    case .input(let event, _, let post):
                        post(event)
                    case .selectedText:
                        _ = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
                    case .replacementRange:
                        // Keep the surrounding text and line boundaries outside the edit.
                        guard let range = axRange(oldRange) else { completion(.failure(.invalidReplacement)); return }
                        if preparedChromium {
                            let spelling = (original.text as NSString).substring(to: originalLength)
                            guard rangeString(field, oldRange)?.utf16.elementsEqual(spelling.utf16) == true else {
                                completion(.failure(.selectionText)); return
                            }
                        }
                        let parameters: [String: Any] = ["AXReplacementRange": range, "AXReplacementText": String(replacement)]
                        var result: CFTypeRef?
                        _ = AXUIElementCopyParameterizedAttributeValue(field, "AXReplaceRangeWithText" as CFString,
                                                                        parameters as CFDictionary, &result)
                    case .webMarker:
                        guard let marker = selectedMarker(field, matching: original.text),
                              isCurrent(), ownsFocus(), selection(field) == oldRange else {
                            if round < delays.count { later(round, sendWhenReady) }
                            else { restoreSelection(original, ifSelected: oldRange); completion(.failure(.selectionText)) }
                            return
                        }
                        replaceMarker(field, marker, with: text)
                    }
                    confirm(0)
                    return
                }
                if round < delays.count { later(round, sendWhenReady) }
                else {
                    restoreSelection(original, ifSelected: oldRange)
                    completion(.failure(.selectionText))
                }
                return
            }
            if write.requiresSelection, !original.selected, (current == original.expectedSelection || current == nil), round < delays.count {
                later(round, sendWhenReady)
            } else { completion(.failure(.selectRange)) }
        }
        if write.requiresSelection && !original.selected {
            guard let writer = selectionWriter(field) else { completion(.failure(.notWritable)); return }
            guard select(field, oldRange, via: writer) else {
                restoreSelection(original, ifSelected: oldRange)
                completion(.failure(.selectRange)); return
            }
        }
        sendWhenReady(0)
    }

    private static func textEvent(_ text: String) -> CGEvent? {
        // Keycode zero (ANSI A) has no Return/Tab command meaning. Embedded tabs
        // or line breaks travel inside one Unicode text commit. Do not dispatch
        // whitespace-only text, C0/C1 commands, or AppKit function-key scalars.
        guard text.contains(where: { !$0.isWhitespace }), !text.unicodeScalars.contains(where: {
            let code = $0.value
            return (code < 32 && code != 9 && code != 10 && code != 13)
                || (0x7F...0x9F).contains(code) || (0xF700...0xF8FF).contains(code)
        }), let source = CGEventSource(stateID: .privateState),
              let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) else { return nil }
        event.flags = []
        event.setIntegerValueField(.eventSourceUserData, value: ownEventTag)
        let units = Array(text.utf16)
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        var actual = 0
        var roundTrip = [UniChar](repeating: 0, count: units.count)
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &actual, unicodeString: &roundTrip)
        return actual == units.count && roundTrip == units ? event : nil
    }

    #if OTC_EDITOR_TESTS
    static func testReplacementRange(_ snapshot: EditorWord, with text: String,
                                     completion: @escaping (Result<EditorWord, EditorEditFailure>) -> Void) {
        replaceVerified(snapshot, with: text, write: .replacementRange, ownsFocus: { focused(snapshot) },
                        isCurrent: { true }, completion: completion)
    }

    // Local fixture only. The test receives the event object and edits its own
    // view. Production posts only to the verified foreground editor's PID.
    static func testTextInput(_ snapshot: EditorWord, with text: String, includeSpace: Bool = false,
                              isCurrent: @escaping () -> Bool = { true },
                              post: @escaping (CGEvent) -> Void,
                              completion: @escaping (Result<EditorWord, EditorEditFailure>) -> Void) {
        guard valid(text, for: snapshot), let write = RangeWrite.commit(snapshot, text: text, includeSpace: includeSpace, post: post)
        else { completion(.failure(.invalidReplacement)); return }
        replaceVerified(snapshot, with: text, write: write, ownsFocus: { focused(snapshot) },
                        isCurrent: isCurrent, completion: completion)
    }
    #endif

    private static func restoreSelection(_ original: EditorWord, ifSelected temporary: NSRange) {
        // Only undo our own temporary selection, and only while the original text is intact.
        if !original.selected, focused(original), selection(original.field) == temporary, sameContent(original) {
            _ = select(original.field, original.expectedSelection)
        }
    }

    private static func sameStyleThroughSpaces(_ word: EditorWord) -> Bool {
        guard !word.trailing.isEmpty else { return true }
        // AXSelectedText takes plain text. Avoid flattening a styled delimiter if the
        // editor provides style ranges. Some plain-text controls do not implement them.
        var value: CFTypeRef?
        let error = AXUIElementCopyParameterizedAttributeValue(word.field, kAXStyleRangeForIndexParameterizedAttribute as CFString,
                                                               NSNumber(value: word.start), &value)
        if [.parameterizedAttributeUnsupported, .attributeUnsupported, .notImplemented, .noValue].contains(error) { return true }
        guard error == .success, let value, let style = range(value) else { return false }
        return style.location <= word.start && NSMaxRange(style) >= word.caret
    }

    private static func supportsWebTextOperation(_ field: AXUIElement) -> Bool {
        var parameters: CFArray?
        return AXUIElementCopyParameterizedAttributeNames(field, &parameters) == .success
            && (parameters as? [String])?.contains("AXTextOperation") == true
    }

    private static func selectedMarker(_ field: AXUIElement, matching text: String) -> CFTypeRef? {
        guard let marker = attribute(field, kAXSelectedTextMarkerRangeAttribute) else { return nil }
        var raw: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(field, "AXStringForTextMarkerRange" as CFString,
                                                         marker, &raw) == .success,
              let actual = raw as? String, actual.utf16.elementsEqual(text.utf16) else { return nil }
        return marker
    }

    private static func replaceMarker(_ field: AXUIElement, _ marker: CFTypeRef, with text: String) {
        let operation: [String: Any] = ["AXTextOperationType": "TextOperationReplacePreserveCase",
                                        "AXTextOperationMarkerRanges": [marker], "AXTextOperationReplacementString": text,
                                        "AXTextOperationSmartReplace": false]
        var result: CFTypeRef?
        _ = AXUIElementCopyParameterizedAttributeValue(field, "AXTextOperation" as CFString, operation as CFDictionary, &result)
    }

    private static func focused(_ word: EditorWord) -> Bool {
        guard let field = focusIdentity(in: word.root) else { return false }
        return CFEqual(field, word.field)
    }

    private static func sameContent(_ word: EditorWord) -> Bool {
        let context = word.context
        if let length = word.documentLength, documentLength(word.field) != length { return false }
        let range = NSRange(location: word.contextStart, length: context.utf16.count)
        guard let current = contextString(word, in: range, length: word.documentLength, caret: word.caret) else { return false }
        return current.utf16.elementsEqual(context.utf16)
    }

    private static func contextString(_ word: EditorWord, in range: NSRange, length: Int?, caret: Int) -> String? {
        if let start = word.paragraphStart {
            guard let length, let row = flattenedParagraph(word.field, length: length, caret: caret), row.start == start,
                  range.location >= start, NSMaxRange(range) <= start + row.text.length else { return nil }
            return row.text.substring(with: NSRange(location: range.location - start, length: range.length))
        }
        return string(word.field, range, documentLength: length, alignedThrough: word.start)
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
    }

    private static func attributes(_ element: AXUIElement, _ keys: [String]) -> [AnyObject]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &values) == .success,
              let list = values as? [AnyObject], list.count == keys.count else { return nil }
        return list
    }

    private static func unavailableAttribute(_ value: CFTypeRef) -> Bool {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        var error = AXError.failure
        return AXValueGetValue(value as! AXValue, .axError, &error)
            && (error == .attributeUnsupported || error == .noValue || error == .notImplemented)
    }

    // A WebKit editing host that owns the whole document exposes positions
    // through text markers. Keep document indices separate from field-local
    // offsets on embedded text boxes, even when both advertise marker APIs.
    private static func isWebDocument(_ field: AXUIElement) -> Bool {
        attribute(field, kAXRoleAttribute) as? String == "AXWebArea"
    }

    private static func index(_ marker: AXTextMarker, in field: AXUIElement) -> Int? {
        guard let n = parameter(field, "AXIndexForTextMarker", marker) as? Int,
              n >= 0, n < NSNotFound else { return nil }
        return n
    }

    private static func markerRange(_ range: NSRange, in field: AXUIElement) -> AXTextMarkerRange? {
        func marker(_ offset: Int) -> AXTextMarker? {
            guard let raw = parameter(field, "AXTextMarkerForIndex", NSNumber(value: offset)),
                  CFGetTypeID(raw) == AXTextMarkerGetTypeID() else { return nil }
            let point = raw as! AXTextMarker
            return index(point, in: field) == offset ? point : nil
        }
        guard let start = marker(range.location),
              let end = range.length == 0 ? start : marker(NSMaxRange(range)) else { return nil }
        return AXTextMarkerRangeCreate(nil, start, end)
    }

    static func documentLength(_ element: AXUIElement) -> Int? {
        if let n = attribute(element, kAXNumberOfCharactersAttribute) as? NSNumber { return n.intValue }
        guard isWebDocument(element), let end = attribute(element, "AXEndTextMarker"),
              CFGetTypeID(end) == AXTextMarkerGetTypeID() else { return nil }
        return index(end as! AXTextMarker, in: element)
    }

    private static func selection(_ element: AXUIElement) -> NSRange? {
        guard let values = attributes(element, [kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute]) else { return nil }
        if unavailableAttribute(values[0]), unavailableAttribute(values[1]), isWebDocument(element) {
            guard let raw = attribute(element, kAXSelectedTextMarkerRangeAttribute),
                  CFGetTypeID(raw) == AXTextMarkerRangeGetTypeID() else { return nil }
            let span = raw as! AXTextMarkerRange
            guard let a = index(AXTextMarkerRangeCopyStartMarker(span), in: element),
                  let b = index(AXTextMarkerRangeCopyEndMarker(span), in: element) else { return nil }
            return NSRange(location: min(a, b), length: abs(b - a))
        }
        return singleSelection(from: values[0], alternatives: values[1])
    }

    static func singleSelection(from primary: CFTypeRef, alternatives: CFTypeRef) -> NSRange? {
        let single = range(primary)
        guard single != nil || unavailableAttribute(primary) else { return nil }
        if let ranges = alternatives as? [AnyObject] {
            guard ranges.count == 1, let only = range(ranges[0]), single == nil || only == single else { return nil }
            return only
        }
        return unavailableAttribute(alternatives) ? single : nil
    }

    private static func range(_ value: CFTypeRef) -> NSRange? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var raw = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &raw), raw.location >= 0, raw.length >= 0,
              raw.location <= Int.max - raw.length else { return nil }
        return NSRange(location: raw.location, length: raw.length)
    }

    private static func axRange(_ range: NSRange) -> AXValue? {
        var raw = CFRange(location: range.location, length: range.length)
        return AXValueCreate(.cfRange, &raw)
    }

    private static func string(_ field: AXUIElement, _ range: NSRange, documentLength: Int?, alignedThrough: Int) -> String? {
        if isWebDocument(field) {
            guard let span = markerRange(range, in: field), let text = markerText(span, in: field),
                  text.utf16.count == range.length else { return nil }
            return text
        }
        func plainValue() -> String? {
            guard !IsSecureEventInputEnabled(), focusKind(field) == .editor else { return nil }
            return attribute(field, kAXValueAttribute) as? String
        }
        guard preparedChromium, keyboardApplication()?.processIdentifier == preparedPID,
              let documentLength else {
            return rangeString(field, range) {
                plainValueSubstring(in: range, documentLength: documentLength, readValue: plainValue)
            }
        }
        return chromiumString(in: range, documentLength: documentLength, alignedThrough: alignedThrough,
                              readRange: { rangeString(field, $0) }, readValue: plainValue)
    }

    static func plainValueSubstring(in range: NSRange, documentLength: Int?, readValue: () -> String?) -> String? {
        guard let length = documentLength, (0...16_384).contains(length),
              (0...length).contains(range.location), (0...(length - range.location)).contains(range.length),
              let value = readValue() as NSString?, value.length == length,
              value.rangeOfCharacter(from: .newlines).location == NSNotFound else { return nil }
        return value.substring(with: range)
    }

    /// Some rich editors expose the paragraph breaks only in AXValue. Confirm
    /// that removing exactly those breaks reproduces the *entire* range stream
    /// before using the text of one paragraph with its field-relative offsets.
    private static func flattenedParagraph(_ field: AXUIElement, length: Int, caret: Int) -> (start: Int, text: NSString)? {
        guard preparedChromium, keyboardApplication()?.processIdentifier == preparedPID,
              (1...16_384).contains(length), !IsSecureEventInputEnabled(),
              let value = attribute(field, kAXValueAttribute) as? String, value.utf16.count == length else { return nil }
        return flattenedParagraph(in: value, caret: caret, readRange: { rangeString(field, $0) })
    }

    static func flattenedParagraph(in value: String, caret: Int, readRange: (NSRange) -> String?) -> (start: Int, text: NSString)? {
        guard (1...16_384).contains(value.utf16.count), caret > 0, value.contains("\n") else { return nil }
        let rows = value.components(separatedBy: "\n")
        let stream = rows.joined(), size = stream.utf16.count
        guard caret <= size, let raw = readRange(NSRange(location: 0, length: size)),
              raw.utf16.elementsEqual(stream.utf16),
              readRange(NSRange(location: size, length: 1)) == nil else { return nil }
        var start = 0
        for (index, row) in rows.enumerated() {
            let end = start + row.utf16.count
            // An inter-paragraph boundary has two caret positions at the same
            // raw offset. The existing marker path handles the first line end.
            if start < caret && (caret < end || (caret == end && index == rows.count - 1)) {
                return (start, row as NSString)
            }
            start = end
        }
        return nil
    }

    /// A Chromium contenteditable may count rendered paragraph breaks in AXValue and
    /// AXNumberOfCharacters, yet omit them in AXStringForRange. Inspect the value
    /// only when the range provider cannot reach the advertised end of the field.
    static func chromiumString(in range: NSRange, documentLength: Int, alignedThrough: Int,
                               readRange: (NSRange) -> String?, readValue: () -> String?) -> String? {
        let direct = readRange(range)
        guard documentLength > 0, NSMaxRange(range) <= documentLength else { return direct }
        if let direct, NSMaxRange(range) == documentLength
            || readRange(NSRange(location: documentLength - 1, length: 1)) != nil { return direct }
        // Avoid copying a long document from the editor for a single correction.
        guard documentLength <= 16_384, alignedThrough >= 0, alignedThrough <= documentLength,
              let value = readValue() as NSString?, value.length == documentLength,
              value.rangeOfCharacter(from: .newlines).location != NSNotFound else { return nil }
        // Selections can use flattened offsets on later lines. Accept an index
        // only when the two representations agree up to the intended position.
        if alignedThrough > 0 {
            let beginning = NSRange(location: 0, length: alignedThrough)
            guard let raw = readRange(beginning),
                  raw.utf16.elementsEqual(value.substring(with: beginning).utf16) else { return nil }
        }
        return value.substring(with: range)
    }

    private static func unsupportedTextAttribute(_ error: AXError) -> Bool {
        error == .parameterizedAttributeUnsupported || error == .attributeUnsupported || error == .notImplemented
    }

    private static func rangeString(_ field: AXUIElement, _ range: NSRange, ifUnsupported: (() -> String?)? = nil) -> String? {
        guard let parameter = axRange(range) else { return nil }
        var raw: CFTypeRef?
        let error = AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString,
                                                               parameter, &raw)
        let text: String?
        switch error {
        case .success:
            text = raw as? String
        case .parameterizedAttributeUnsupported, .attributeUnsupported, .notImplemented, .noValue:
            let attributed = AXUIElementCopyParameterizedAttributeValue(field, kAXAttributedStringForRangeParameterizedAttribute as CFString,
                                                                         parameter, &raw)
            if let ifUnsupported {
                if unsupportedTextAttribute(error) && unsupportedTextAttribute(attributed) { return ifUnsupported() }
                // Some AX hosts return noValue even for a missing method. If a range
                // provider is advertised, a transient noValue cannot authorize an alternative.
                if (error == .noValue || attributed == .noValue),
                   unsupportedTextAttribute(attributed) || attributed == .noValue {
                    var names: CFArray?
                    if AXUIElementCopyParameterizedAttributeNames(field, &names) == .success,
                       let parameters = names as? [String],
                       !parameters.contains(kAXStringForRangeParameterizedAttribute),
                       !parameters.contains(kAXAttributedStringForRangeParameterizedAttribute) { return ifUnsupported() }
                }
            }
            guard attributed == .success else { return nil }
            text = (raw as? NSAttributedString)?.string
        default:
            return nil
        }
        guard let text, text.utf16.count == range.length else { return nil }
        return text
    }

    private static func settable(_ field: AXUIElement, _ key: String) -> Bool {
        var result: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(field, key as CFString, &result) == .success && result.boolValue
    }

    private static func selectionWriter(_ field: AXUIElement) -> String? {
        if settable(field, kAXSelectedTextRangeAttribute) { return kAXSelectedTextRangeAttribute }
        if settable(field, kAXSelectedTextRangesAttribute) { return kAXSelectedTextRangesAttribute }
        return isWebDocument(field) && focusKind(field) == .editor ? kAXSelectedTextMarkerRangeAttribute : nil
    }

    static func select(_ field: AXUIElement, _ range: NSRange, via writer: String? = nil) -> Bool {
        guard let key = writer ?? selectionWriter(field) else { return false }
        if key == kAXSelectedTextMarkerRangeAttribute {
            guard let span = markerRange(range, in: field) else { return false }
            return AXUIElementSetAttributeValue(field, key as CFString, span) == .success
        }
        guard let rangeValue = axRange(range) else { return false }
        let value: CFTypeRef = key == kAXSelectedTextRangesAttribute ? [rangeValue] as CFArray : rangeValue
        return AXUIElementSetAttributeValue(field, key as CFString, value) == .success
    }
}
