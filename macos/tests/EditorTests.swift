import AppKit
import ApplicationServices

private final class ObservedTextView: NSTextView {
    var axSelectionWrites: [NSRange] = []
    var axTextWrites: [String?] = []
    var limitedSelectionEditor = false
    var deferNextSelection = false
    var deferNextTextWrite = false
    var denySelectedTextSetter = false
    enum RangeSupport { case normal, temporarilyUnavailable, valueOnly }
    var rangeSupport = RangeSupport.normal
    var selectedTextAnswer: String?

    @available(macOS, deprecated: 10.10)
    override func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
        if denySelectedTextSetter && attribute.rawValue == kAXSelectedTextAttribute { return false }
        return super.accessibilityIsAttributeSettable(attribute)
    }

    @available(macOS, deprecated: 10.10)
    override func accessibilityParameterizedAttributeNames() -> [NSAccessibility.ParameterizedAttribute] {
        let names = super.accessibilityParameterizedAttributeNames()
        guard rangeSupport == .valueOnly else { return names }
        return names.filter { ![kAXStringForRangeParameterizedAttribute, kAXAttributedStringForRangeParameterizedAttribute].contains($0.rawValue) }
    }

    override func accessibilitySelectedText() -> String? {
        selectedTextAnswer ?? super.accessibilitySelectedText()
    }

    var rangeEdits: [NSRange] = []
    var rangeText: [String] = []
    var collapseRangeEditAtStart = false
    @objc(accessibilityReplaceRange:withText:)
    func replaceFixtureRange(_ range: NSRange, with string: String) -> Bool {
        rangeEdits.append(range)
        rangeText.append(string)
        insertText(string, replacementRange: range)
        if collapseRangeEditAtStart { setSelectedRange(NSRange(location: range.location, length: 0)) }
        return true
    }

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if rangeSupport != .normal, ["accessibilityStringForRange:", "accessibilityAttributedStringForRange:"].contains(NSStringFromSelector(selector)) {
            return false
        }
        if NSStringFromSelector(selector) == "accessibilityReplaceRange:withText:" { return true }
        if denySelectedTextSetter && NSStringFromSelector(selector) == "setAccessibilitySelectedText:" { return false }
        if limitedSelectionEditor,
           ["accessibilityNumberOfCharacters", "setAccessibilitySelectedTextRange:",
            "accessibilityStringForRange:", "accessibilitySelectedTextRanges", "accessibilitySelectedText"].contains(NSStringFromSelector(selector)) {
            return false
        }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    override func setAccessibilitySelectedTextRange(_ value: NSRange) {
        axSelectionWrites.append(value)
        if deferNextSelection {
            deferNextSelection = false
            let before = selectedRange()
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(12)) {
                if self.selectedRange() == before { self.setSelectedRange(value) }
            }
            return
        }
        super.setAccessibilitySelectedTextRange(value)
    }

    override func setAccessibilitySelectedText(_ value: String?) {
        axTextWrites.append(value)
        if denySelectedTextSetter { return }
        if deferNextTextWrite {
            deferNextTextWrite = false
            let before = selectedRange()
            let publishedCaret = NSRange(location: before.location, length: 0)
            setSelectedRange(publishedCaret)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(15)) {
                guard self.selectedRange() == publishedCaret, let value else { return }
                self.textStorage?.replaceCharacters(in: before, with: value)
                self.setSelectedRange(NSRange(location: before.location + value.utf16.count, length: 0))
            }
            return
        }
        super.setAccessibilitySelectedText(value)
    }
}

// Standalone native integration test. It addresses only the current PID's AX tree.
// Run with a logged-in GUI session. It never activates the test application.
@main
enum EditorTests {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let editor = ObservedTextView(frame: NSRect(x: 0, y: 40, width: 300, height: 160))
        let other = NSTextView(frame: NSRect(x: 150, y: 0, width: 150, height: 40))
        let secure = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 150, height: 40))
        editor.allowsUndo = true
        window.contentView?.addSubview(editor)
        window.contentView?.addSubview(other)
        window.contentView?.addSubview(secure)
        window.alphaValue = 0
        window.orderBack(nil)
        // Supplies the application's own AX focus, while .prohibited prevents
        // the invisible test application from becoming the foreground process.
        window.makeKey()
        window.makeFirstResponder(editor)
        let root = AXUIElementCreateApplication(getpid())
        DispatchQueue.main.async {
            // AppKit services AX calls to its own PID synchronously on the caller's thread.
            run(root, window, editor, other, secure)
        }
        app.run()
    }

    private static func fail(_ message: String) -> Never {
        fputs("EditorTests failed: \(message)\n", stderr)
        exit(1)
    }

    private static func check(_ condition: Bool, _ message: String) {
        if !condition { fail(message) }
    }

    @MainActor private static func run(_ root: AXUIElement, _ window: NSWindow, _ editor: ObservedTextView,
                            _ other: NSTextView, _ secure: NSSecureTextField) {
        func axElement(_ owner: AXUIElement, _ name: String) -> AXUIElement? {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(owner, name as CFString, &raw) == .success,
                  let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            return (raw as! AXUIElement)
        }
        guard let nativeField = axElement(root, kAXFocusedUIElementAttribute),
              let nativeWindow = axElement(root, kAXFocusedWindowAttribute) else { fail("fixture focus endpoints") }
        check(FocusedEditor.applicationEditor(under: nil, in: root).map { CFEqual($0, nativeField) } == true,
              "missing system focus uses the application's confirmed editable focus")
        check(FocusedEditor.applicationEditor(under: nativeWindow, in: root).map { CFEqual($0, nativeField) } == true,
              "focused window wrapper resolves its own editor")

        let search = NSSearchField(frame: NSRect(x: 0, y: 0, width: 120, height: 20))
        search.setAccessibilityIdentifier("SpotlightSearchField")
        window.contentView?.addSubview(search)
        check(window.makeFirstResponder(search), "focus a search field")
        guard let searchField = axElement(root, kAXFocusedUIElementAttribute) else { fail("missing search field") }
        check(FocusedEditor.isSpotlightSearchField(searchField), "identified Spotlight search field is accepted")
        search.setAccessibilityIdentifier("OtherSearchField")
        check(!FocusedEditor.isSpotlightSearchField(searchField), "another search field is rejected")
        check(!FocusedEditor.isSpotlightSearchField(nativeField), "ordinary editor cannot impersonate Spotlight")
        search.removeFromSuperview()
        check(window.makeFirstResponder(editor), "restore focus after search field checks")

        let label = NSTextField(labelWithString: "Fixture label")
        label.setAccessibilityIdentifier("simba-focus-label")
        window.contentView?.addSubview(label)
        func fixtureLabel(_ parent: AXUIElement, depth: Int = 0) -> AXUIElement? {
            var raw: CFTypeRef?
            if AXUIElementCopyAttributeValue(parent, kAXIdentifierAttribute as CFString, &raw) == .success,
               raw as? String == "simba-focus-label" { return parent }
            guard depth < 6, AXUIElementCopyAttributeValue(parent, kAXChildrenAttribute as CFString, &raw) == .success,
                  let children = raw as? [AXUIElement] else { return nil }
            return children.lazy.compactMap { fixtureLabel($0, depth: depth + 1) }.first
        }
        guard let staticLabel = fixtureLabel(nativeWindow) else { fail("fixture static label") }
        check(FocusedEditor.applicationEditor(under: staticLabel, in: root) == nil,
              "static focus cannot redirect input into another field")
        label.setAccessibilityParent(editor)
        // AppKit labels don't implement the web provider's AXEditableAncestor.
        // Supply that one reported relationship and use actual AX windows/parents for validation.
        check(FocusedEditor.validatedEditingAncestor(of: staticLabel, declared: nativeField, in: nativeWindow)
                .map { CFEqual($0, nativeField) } == true, "declared edit root owns the text leaf in the same window")
        check(FocusedEditor.validatedEditingAncestor(of: staticLabel, declared: nil, in: nativeWindow) == nil,
              "a leaf without an edit relationship stays ineligible")
        label.setAccessibilityParent(window.contentView)
        check(FocusedEditor.validatedEditingAncestor(of: staticLabel, declared: nativeField, in: nativeWindow) == nil,
              "unrelated label cannot impersonate a leaf of the editor")
        label.removeFromSuperview()

        let background = NSWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: false)
        background.alphaValue = 0
        background.orderBack(nil)
        var windows: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &windows)
        guard let wrongWindow = (windows as? [AXUIElement])?.first(where: { !CFEqual($0, nativeWindow) }) else {
            fail("fixture second window")
        }
        check(FocusedEditor.applicationEditor(under: wrongWindow, in: root) == nil, "stale window wrapper rejected")
        background.orderOut(nil)

        check(window.makeFirstResponder(secure), "fixture secure focus")
        guard let secureField = axElement(root, kAXFocusedUIElementAttribute) else { fail("fixture protected field") }
        check(FocusedEditor.applicationEditor(under: nativeWindow, in: root) == nil, "secure candidate rejected")
        check(window.makeFirstResponder(editor), "fixture returned to editable input")
        check(FocusedEditor.applicationEditor(under: secureField, in: root) == nil,
              "secure system focus blocks the app-reported ordinary editor")
        other.isEditable = false
        check(window.makeFirstResponder(other), "fixture read-only selected text")
        check(FocusedEditor.applicationEditor(under: nativeWindow, in: root) == nil, "read-only fallback rejected")
        other.isEditable = true
        check(window.makeFirstResponder(editor), "restore native editor fixture")

        for name in ["MSWebView2.framework", "Microsoft Edge Framework.framework", "Electron Framework.framework",
                     "Chromium Framework.framework", "Google Chrome Framework.framework"] {
            check(FocusedEditor.isChromiumFramework(name), "Chromium runtime recognized from \(name)")
        }
        for name in ["WebKit.framework", "MacRenderer.framework", "MSWebView2.dylib"] {
            check(!FocusedEditor.isChromiumFramework(name), "unrelated runtime rejected: \(name)")
        }
        var uptime = 10.0, requests = 0, treeAvailable = false
        let recovery = FocusedEditor.AccessibilityRecovery(uptime: { uptime }) {
            requests += 1
            // Simulate a renderer which does not accept the first setup request.
            treeAvailable = requests > 1
            return treeAvailable
        }
        func readFixtureFocus() -> FocusedEditor.FocusLookup {
            guard treeAvailable else { return .unavailable }
            return FocusedEditor.applicationEditor(under: nativeWindow, in: root)
                .map(FocusedEditor.FocusLookup.found) ?? .ineligible
        }
        check(!recovery.requestIfDue(), "initial setup failure")
        for _ in 0..<4 {
            check(recovery.focusedField(readFixtureFocus) == nil && requests == 1, "throttle repeated missing focus")
        }
        uptime += 1
        check(recovery.focusedField(readFixtureFocus).map { CFEqual($0, nativeField) } == true && requests == 2,
              "failed setup recovers through a fresh, verified field lookup")
        uptime += 3
        check(recovery.focusedField(readFixtureFocus) != nil && requests == 2, "healthy focus needs no tree refresh")
        treeAvailable = false
        check(recovery.focusedField(readFixtureFocus).map { CFEqual($0, nativeField) } == true && requests == 3,
              "same process recovers after renderer loses its tree")
        check(window.makeFirstResponder(secure), "focus a protected fixture after renderer reset")
        uptime += 3
        treeAvailable = false
        check(recovery.focusedField(readFixtureFocus) == nil && requests == 4,
              "a reacquired tree still rejects protected focus")
        uptime += 1
        check(recovery.focusedField(readFixtureFocus) == nil && requests == 4,
              "an explicitly ineligible control never requests a different tree")
        check(window.makeFirstResponder(editor), "restore focus after renderer recovery")
        var rendererReadyAt = 0.0, delayedRequests = 0
        let delayedRecovery = FocusedEditor.AccessibilityRecovery(uptime: { uptime }) {
            delayedRequests += 1
            rendererReadyAt = uptime + 2
            return true
        }
        check(delayedRecovery.requestIfDue(), "Electron accepted delayed tree activation")
        for _ in 1...8 {
            uptime += 0.25
            let field = delayedRecovery.focusedField { uptime >= rendererReadyAt ? .found(nativeField) : .unavailable }
            check((field != nil) == (uptime >= rendererReadyAt) && delayedRequests == 1,
                  "steady input allows the two-second Electron activation timer to complete")
        }
        editor.setAccessibilityIdentifier("XLIncellEditor")
        editor.setAccessibilityEnabled(true)
        check(FocusedEditor.isNamedRangeEditor(nativeField, host: .excel), "recognize focused Excel cell text editor")
        check(!FocusedEditor.isNamedRangeEditor(nativeField, host: .messages), "cell editor cannot impersonate Messages")
        check(window.makeFirstResponder(other), "clear fixture cell focus")
        check(!FocusedEditor.isNamedRangeEditor(nativeField, host: .excel), "reject unfocused cell editor")
        check(window.makeFirstResponder(editor), "restore fixture cell focus")
        editor.setAccessibilityIdentifier("XLGrid")
        check(!FocusedEditor.isNamedRangeEditor(nativeField, host: .excel), "reject worksheet grid identity")
        check(FocusedEditor.RangeEditorHost(rawValue: "com.tdesktop.Telegram") == .telegramDesktop
              && FocusedEditor.RangeEditorHost(rawValue: "ru.keepcoder.Telegram") == nil,
              "only Telegram Desktop uses the Qt editor")
        let telegramPath = "10MainWindow.N11HistoryView10ChatWidgetE.N2Ui10InputFieldE"
        editor.setAccessibilityIdentifier(telegramPath)
        check(!FocusedEditor.isNamedRangeEditor(nativeField, host: .telegramDesktop), "reject outer Telegram field")
        editor.setAccessibilityIdentifier(telegramPath + ".N2Ui10InputField5InnerE")
        editor.denySelectedTextSetter = true
        check(FocusedEditor.isNamedRangeEditor(nativeField, host: .telegramDesktop),
              "recognize Telegram Desktop's inner editor with read-only selected text")
        check(window.makeFirstResponder(other), "move focus outside Telegram fixture")
        check(!FocusedEditor.isNamedRangeEditor(nativeField, host: .telegramDesktop), "reject inactive Telegram composer")
        check(window.makeFirstResponder(editor), "restore Telegram fixture focus")
        let qtPath = "Application.MainWindow.toolBar.QWidget.LineEdit"
        editor.setAccessibilityIdentifier(qtPath)
        check(FocusedEditor.isQtRangeEditor(nativeField, in: root), "editable Qt field supports exact range writes")
        check(FocusedEditor.applicationEditor(under: nativeWindow, in: root).map { CFEqual($0, nativeField) } == true,
              "Qt editor can be recovered from a focused window")
        editor.setAccessibilityIdentifier("Application.MainWindow.passwordEdit")
        check(FocusedEditor.focusIdentity(in: root) == nil, "password widget blocked before a text read")
        editor.setAccessibilityIdentifier("Unrelated.LineEdit")
        check(!FocusedEditor.isQtRangeEditor(nativeField, in: root), "no general range fallback for unrelated editors")
        editor.setAccessibilityIdentifier(qtPath)
        editor.isEditable = false
        check(!FocusedEditor.isQtRangeEditor(nativeField, in: root), "read-only view cannot accept a Qt edit")
        editor.isEditable = true
        editor.denySelectedTextSetter = false
        check(!FocusedEditor.isQtRangeEditor(nativeField, in: root), "keep the normal setter when available")
        let entry = "Application.MainWindow.EditEntryWidgetMain.qt_scrollarea_viewport.container."
        check(FocusedEditor.allowsKeePassXCField("Application.MainWindow.toolBar.SearchWidget.searchEdit")
              && FocusedEditor.allowsKeePassXCField(entry + "titleEdit")
              && FocusedEditor.allowsKeePassXCField(entry + "notesEdit"), "known KeePassXC non-credential fields")
        for id in [nil, entry + "passwordEdit.passwordEdit", entry + "usernameComboBox.QLineEdit",
                   entry + "unknown", "Application.UnlockDialog.QLineEdit"] {
            check(!FocusedEditor.allowsKeePassXCField(id), "reject credentials and unknown KeePassXC fields")
        }
        editor.setAccessibilityIdentifier(nil)
        let rendered = "ghbdtn\nnext line"
        let flattened = "ghbdtnnext line" as NSString
        var fullReads = 0
        func chromiumRead(_ range: NSRange, through offset: Int) -> String? {
            FocusedEditor.chromiumString(in: range, documentLength: rendered.utf16.count, alignedThrough: offset,
                readRange: { NSMaxRange($0) <= flattened.length ? flattened.substring(with: $0) : nil },
                readValue: { fullReads += 1; return rendered })
        }
        check(chromiumRead(NSRange(location: 0, length: 7), through: 6) == "ghbdtn\n",
              "rendered line boundary recovered when a range read silently elides it")
        check(chromiumRead(NSRange(location: 0, length: rendered.utf16.count), through: 6) == rendered,
              "whole rendered window available despite an unsupported final AX range")
        check(chromiumRead(NSRange(location: 7, length: 4), through: 7) == nil && fullReads == 3,
              "ambiguous offsets after a missing line break are rejected")
        let beyondLimit = FocusedEditor.chromiumString(in: NSRange(location: 0, length: 7), documentLength: 100_000,
            alignedThrough: 6, readRange: { _ in nil }, readValue: { fail("large document copied from host") })
        check(beyondLimit == nil, "large inconsistent editor skipped")
        let paragraphs = "😺prior\n\nghbdtn \nfinal "
        let flat = paragraphs.replacingOccurrences(of: "\n", with: "") as NSString
        func readFlat(_ r: NSRange) -> String? {
            NSMaxRange(r) <= flat.length ? flat.substring(with: r) : nil
        }
        let middle = FocusedEditor.flattenedParagraph(in: paragraphs, caret: 11, readRange: readFlat)
        let last = FocusedEditor.flattenedParagraph(in: paragraphs, caret: flat.length, readRange: readFlat)
        check(middle?.start == 7 && middle?.text == "ghbdtn ", "word window stays inside its paragraph with flattened UTF-16 offsets")
        check(last?.start == 14 && last?.text == "final ", "last paragraph can include its final Space")
        check(FocusedEditor.flattenedParagraph(in: paragraphs, caret: 14, readRange: readFlat) == nil,
              "ambiguous inter-paragraph insertion offset rejected")
        check(FocusedEditor.flattenedParagraph(in: paragraphs, caret: 11, readRange: { r in
            NSMaxRange(r) <= flat.length ? String(repeating: "x", count: r.length) : nil
        }) == nil, "a different range spelling rejects the paragraph")
        check(FocusedEditor.flattenedParagraph(in: paragraphs, caret: 11, readRange: { readFlat($0) ?? "x" }) == nil,
              "renderer must agree about the end of its range stream")
        func prepare(_ text: String, _ caret: Int) {
            window.makeFirstResponder(editor)
            editor.string = text
            editor.setSelectedRange(NSRange(location: caret, length: 0))
            editor.undoManager?.removeAllActions()
        }
        func word(_ trailing: Bool = true) -> EditorWord? {
            FocusedEditor.word(allowTrailingSpace: trailing, in: root)
        }

        let pairStart = "😺 "
        let pairCaret = (pairStart + "ГШ и ГЧ ").utf16.count
        prepare(pairStart + "ГШ и ГЧ after", pairCaret)
        guard let last = word(), let pair = FocusedEditor.prepending("ГШ и ", to: last) else { fail("abbreviation pair") }
        check(FocusedEditor.prepending("Ш и ", to: last) == nil, "cannot expand across a partial token")
        check(FocusedEditor.prepending("АБ и ", to: last) == nil, "stale prefix is ineligible")
        check(FocusedEditor.replace(pair, with: "UI\nи UX") == nil, "pair cannot insert another line")
        check(FocusedEditor.replace(pair, with: "UI a UX") == nil, "pair cannot change the conjunction")
        guard let correctedPair = FocusedEditor.replace(pair, with: "UI и UX") else { fail("pair replacement") }
        check(editor.string == pairStart + "UI и UX after" && editor.selectedRange().location == pairCaret,
              "corrected abbreviation pair preserves delimiter and caret")
        check(FocusedEditor.replace(correctedPair, with: "ГШ и ГЧ") != nil && editor.string == pairStart + "ГШ и ГЧ after",
              "paired edit reverses as a unit")

        prepare("ghbdtn after", 7)
        let firstWord = NSRange(location: 0, length: 6)
        check(FocusedEditor.select(nativeField, firstWord, via: kAXSelectedTextRangesAttribute)
              && editor.selectedRange() == firstWord, "select one native span using the plural setter")
        var missing = AXError.attributeUnsupported, primaryRange = CFRange(location: 5, length: 1)
        let unsupported = AXValueCreate(.axError, &missing)!, different = AXValueCreate(.cfRange, &primaryRange)!
        var nativeRanges: CFTypeRef?
        guard AXUIElementCopyAttributeValue(nativeField, kAXSelectedTextRangesAttribute as CFString, &nativeRanges) == .success,
              let ranges = nativeRanges as? [AXValue], ranges.count == 1 else { fail("native selected ranges") }
        check(FocusedEditor.singleSelection(from: unsupported, alternatives: ranges as CFArray) == firstWord,
              "one plural selection is sufficient when the singular attribute is absent")
        check(FocusedEditor.singleSelection(from: different, alternatives: ranges as CFArray) == nil
              && FocusedEditor.singleSelection(from: unsupported, alternatives: [ranges[0], different] as CFArray) == nil,
              "conflicting and disjoint selections are ineligible")

        let lead = "🙋🏽‍♀️ e\u{301} "
        let typed = lead + "ghbdtn  "
        let initial = typed + "after"
        prepare(initial, typed.utf16.count)
        guard let original = word() else { fail("fixture did not expose its native text range") }
        check(original.text == "ghbdtn" && original.trailing == "  ", "UTF-16 word boundaries")
        check(original.start == lead.utf16.count && FocusedEditor.insertionOffset(in: original.field) == typed.utf16.count,
              "UTF-16 start and insertion point")
        check(word(false) == nil, "trailing whitespace rejected when exact caret requested")
        editor.axSelectionWrites = []
        editor.axTextWrites = []
        guard let edited = FocusedEditor.replace(original, with: "привітик") else { fail("first replace") }
        check(editor.string == lead + "привітик  after", "preserved surrounding text")
        check(editor.axSelectionWrites == [NSRange(location: lead.utf16.count, length: 8)], "one AX selection")
        check(editor.axTextWrites == ["привітик  "], "one AX text write including both spaces")
        check(FocusedEditor.stillMatches(edited), "restored the caret after both spaces")
        check(!FocusedEditor.stillMatches(original), "original snapshot expired")
        guard let undone = FocusedEditor.replace(edited, with: original.text) else { fail("explicit undo") }
        check(editor.string == initial && FocusedEditor.stillMatches(undone), "explicit undo restored editor")

        prepare("abc", 3)
        guard let exact = word(false), FocusedEditor.replace(exact, with: "дом") != nil else {
            fail("word immediately at caret")
        }
        prepare("abc after", 4)
        guard let spaced = word(), FocusedEditor.replace(spaced, with: "дома") != nil else { fail("post-space word") }
        guard let manager = editor.undoManager, manager.canUndo else { fail("native undo unavailable") }
        manager.undo()
        check(editor.string == "abc after", "one native NSTextView undo should restore the word and space")

        let originalSelection = NSRange(location: lead.utf16.count, length: 6)
        prepare(lead + "ghbdtn, after", lead.utf16.count)
        editor.setSelectedRange(originalSelection)
        editor.limitedSelectionEditor = true
        guard let picked = FocusedEditor.manualWord(in: root), picked.text == "ghbdtn",
              picked.start == lead.utf16.count, FocusedEditor.stillMatches(picked) else { fail("manual UTF-16 selection") }
        check(word() == nil, "automatic lookup rejects a selection")
        editor.axSelectionWrites = []
        editor.axTextWrites = []
        guard let changed = FocusedEditor.replace(picked, with: "привітик") else { fail("direct selection edit") }
        check(editor.axSelectionWrites.isEmpty && editor.axTextWrites == ["привітик"], "one write to existing selection")
        check(editor.string == lead + "привітик, after" && FocusedEditor.stillMatches(changed), "selected span and suffix")
        editor.limitedSelectionEditor = false
        guard let reversed = FocusedEditor.replace(changed, with: picked.text),
              FocusedEditor.stillMatches(reversed), editor.string == lead + "ghbdtn, after" else { fail("selected edit reversal") }

        prepare("one two", 0)
        editor.setSelectedRange(NSRange(location: 0, length: 7))
        check(FocusedEditor.manualWord(in: root)?.text == "one two", "manual captures a whole selected phrase")
        editor.selectedRanges = [NSValue(range: NSRange(location: 0, length: 3)), NSValue(range: NSRange(location: 4, length: 3))]
        check(FocusedEditor.manualWord(in: root) == nil, "manual ignores multiple selections")
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        guard let oldSelection = FocusedEditor.manualWord(in: root) else { fail("single selection fixture") }
        editor.setSelectedRange(NSRange(location: 4, length: 3))
        check(FocusedEditor.replace(oldSelection, with: "три") == nil && editor.string == "one two", "changed selection")

        let paragraph = String(repeating: "ghbdtn,\tcnj! 👩🏽‍💻\r\n", count: 24) + "   \n"
        let translated = paragraph.replacingOccurrences(of: "ghbdtn", with: "привітик")
        prepare("[" + paragraph + "]", 1)
        editor.setSelectedRange(NSRange(location: 1, length: paragraph.utf16.count))
        guard let block = FocusedEditor.manualWord(in: root), block.text.utf16.elementsEqual(paragraph.utf16) else {
            fail("multiline selection snapshot")
        }
        editor.axTextWrites.removeAll()
        var changedBlock: EditorWord?
        FocusedEditor.replace(block, with: translated) { changedBlock = try? $0.get() }
        guard let changedBlock, !changedBlock.hasSelection, FocusedEditor.stillMatches(changedBlock) else {
            fail("multiline collapsed receipt")
        }
        check(editor.string.utf16.elementsEqual(("[" + translated + "]").utf16), "multiline boundaries preserved")
        var undoneBlock: EditorWord?
        FocusedEditor.replace(changedBlock, with: paragraph) { undoneBlock = try? $0.get() }
        check(undoneBlock != nil && editor.axTextWrites == [translated, paragraph], "one text replacement each way")
        check(editor.string.utf16.elementsEqual(("[" + paragraph + "]").utf16), "original CRLF, tabs and emoji restored")
        #if OTC_EDITOR_TESTS
        for command in ["\r", "\n", "\t", "\r\n\t", "\u{1B}A", "\u{f700}"] {
            FocusedEditor.testTextInput(block, with: command, post: { _ in fail("command dispatched as a key") }) {
                guard case .failure(.invalidReplacement) = $0 else { fail("standalone command rejected before posting") }
            }
        }
        #endif
        let maximum = String(repeating: "x", count: StrokeSelection.maxUTF16)
        prepare(maximum + "y", 0)
        editor.setSelectedRange(NSRange(location: 0, length: StrokeSelection.maxUTF16))
        check(FocusedEditor.manualWord(in: root)?.text == maximum, "65,536 UTF-16 units accepted")
        editor.setSelectedRange(NSRange(location: 0, length: StrokeSelection.maxUTF16 + 1))
        check(FocusedEditor.manualWord(in: root) == nil, "oversized selection rejected")

        prepare("a  б", 2)
        guard let activeField = FocusedEditor.focusIdentity(in: root) else { fail("insertion fixture") }
        check(FocusedEditor.freshInsertionOffset(in: activeField, root: root) == 2, "independent whitespace boundaries")
        prepare("a  б", 1)
        check(FocusedEditor.freshInsertionOffset(in: activeField, root: root) == nil, "preceding text is inside a word")
        prepare("a  б", 3)
        check(FocusedEditor.freshInsertionOffset(in: activeField, root: root) == nil, "next text is inside a word")
        prepare("", 0)
        check(FocusedEditor.freshInsertionOffset(in: activeField, root: root) == 0, "empty editor insertion")

        prepare("hello world", 5)
        guard let beforeSpace = FocusedEditor.manualWord(in: root) else { fail("manual caret fallback") }
        prepare("hello  world", 6)
        guard let withSpace = FocusedEditor.afterSingleSpace(beforeSpace) else { fail("one new Space receipt") }
        check(withSpace.trailing == " " && FocusedEditor.stillMatches(withSpace), "extended receipt text and caret")
        prepare("hello к world", 7)
        check(FocusedEditor.keptThroughNextLetter(withSpace), "retained word verified after one Cyrillic letter")
        check(FocusedEditor.keptThroughNextLetter(beforeSpace, afterNewSpace: true), "Space and a letter delivered in one update")
        prepare("hello\u{00a0}ł world", 7)
        check(FocusedEditor.keptThroughNextLetter(beforeSpace, afterNewSpace: true), "nonbreaking space and a Polish option letter")
        prepare("hello 7 world", 7)
        check(!FocusedEditor.keptThroughNextLetter(withSpace), "a digit does not imply a kept correction")
        check(!FocusedEditor.keptThroughNextLetter(beforeSpace, afterNewSpace: true), "a digit cannot confirm a batched continuation")
        prepare("hello!к world", 7)
        check(!FocusedEditor.keptThroughNextLetter(beforeSpace, afterNewSpace: true), "the inserted delimiter must be a space")
        prepare("HELLO к world", 7)
        check(!FocusedEditor.keptThroughNextLetter(withSpace), "edited token cannot be learned as retained")
        check(!FocusedEditor.keptThroughNextLetter(beforeSpace, afterNewSpace: true), "batched continuation must preserve the saved word")
        prepare("hello к WORLD", 7)
        check(!FocusedEditor.keptThroughNextLetter(withSpace), "changed suffix invalidates retained-word evidence")
        prepare("hello  WORLD", 6)
        check(FocusedEditor.afterSingleSpace(beforeSpace) == nil, "extended receipt verifies suffix")
        prepare("hello   world", 7)
        check(FocusedEditor.afterSingleSpace(beforeSpace) == nil, "extended receipt rejects two new spaces")

        for delimiter in ["\n", "\r\n", "\t", "\u{2029} "] {
            let text = "first" + delimiter
            prepare(text, text.utf16.count)
            check(word() == nil, "manual lookup stopped at \(delimiter.debugDescription)")
        }
        for lineBreak in ["\n", "\r\n", "\u{2028}", "\u{2029}"] {
            let start = "first ghbdtn "
            let following = lineBreak + "next line"
            prepare(start + following, start.utf16.count)
            guard let token = word(), token.text == "ghbdtn", token.trailing == " " else { fail("line-end token") }
            editor.axSelectionWrites.removeAll()
            editor.axTextWrites.removeAll()
            var result: Result<EditorWord, EditorEditFailure>?
            FocusedEditor.replace(token, with: "привітик") { result = $0 }
            let corrected = "first привітик "
            guard case .success(let receipt) = result else { fail("line-end edit: \(String(describing: result))") }
            check(editor.axSelectionWrites.first == NSRange(location: 6, length: 6) && editor.axTextWrites == ["привітик"],
                  "wrote only the word before the line break")
            check(editor.string.utf16.elementsEqual((corrected + following).utf16)
                    && editor.selectedRange() == NSRange(location: corrected.utf16.count, length: 0)
                    && FocusedEditor.stillMatches(receipt), "preserved line break, following text and caret")
        }
        prepare("abc\u{00A0}", 4)
        check(word()?.text == "abc" && word()?.trailing == "\u{00a0}", "NBSP independent of AX marker capabilities")
        prepare("abc after", 4)
        editor.textStorage?.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 3, length: 1))
        guard let styled = word() else { fail("styled delimiter fixture") }
        check(FocusedEditor.replace(styled, with: "дом") == nil, "preserved separately styled delimiter")
        check(editor.string == "abc after" && editor.selectedRange() == NSRange(location: 4, length: 0),
              "styled delimiter skipped before selection")

        prepare("one two", 5)
        check(word() == nil, "caret inside word")
        prepare(String(repeating: "x", count: 220), 220)
        check(word() == nil, "truncated token")
        prepare("one two ", 8)
        guard let stale = word() else { fail("stale fixture") }
        prepare("ONE two ", 8)
        check(FocusedEditor.replace(stale, with: "три") == nil && editor.string == "ONE two ", "changed prefix")
        prepare("one two ", 8)
        editor.setSelectedRange(NSRange(location: 1, length: 2))
        check(word() == nil && FocusedEditor.replace(stale, with: "три") == nil, "nonempty selection")
        check(window.makeFirstResponder(other), "focus second editor")
        check(!FocusedEditor.stillMatches(stale), "different field in the same app")
        check(FocusedEditor.word(allowTrailingSpace: true, expectedFocus: stale.field, in: root) == nil,
              "focus identity after deferral")
        check(window.makeFirstResponder(secure), "focus secure editor")
        check(FocusedEditor.focusIdentity(in: root) == nil && word() == nil && FocusedEditor.manualWord(in: root) == nil,
              "secure text control")
        #if OTC_EDITOR_TESTS
        check(window.makeFirstResponder(editor), "refocus local text-input fixture")
        testLimitedRangeReader(root, editor) { testInput(root, editor) }
        #else
        print("EditorTests passed. The native NSTextView also restored the word with one host undo.")
        exit(0)
        #endif
    }

    #if OTC_EDITOR_TESTS
    @MainActor private static func testLimitedRangeReader(_ root: AXUIElement, _ editor: ObservedTextView, then: @escaping () -> Void) {
        let target = NSRange(location: 3, length: 2)
        let text = "🙂 ab!"
        func readValue(_ value: String, length: Int) -> String? {
            FocusedEditor.plainValueSubstring(in: target, documentLength: length, readValue: { value })
        }
        check(readValue(text, length: 6) == "ab", "single-line AXValue at UTF-16 offset")
        check(readValue("🙂 ab\n", length: 6) == nil && readValue(text, length: 5) == nil,
              "multiline or inconsistent values rejected")
        check(FocusedEditor.plainValueSubstring(in: target, documentLength: 16_385) { fail("large full-value read") } == nil,
              "full-value reads bounded before copying")
        editor.rangeSupport = .temporarilyUnavailable
        editor.string = text
        editor.setSelectedRange(target)
        check(FocusedEditor.manualWord(in: root) == nil, "advertised range with transient no-value cannot trigger full-value fallback")
        editor.rangeSupport = .valueOnly
        guard let word = FocusedEditor.manualWord(in: root), word.text == "ab" else { fail("value-only AX selection fixture") }
        editor.selectedTextAnswer = "xy"
        FocusedEditor.testTextInput(word, with: "юя", post: { _ in fail("conflicting selected spelling was replaced") }) { result in
            guard case .failure(.selectionText) = result else { fail("conflicting selection must stop the edit") }
            editor.selectedTextAnswer = ""
            FocusedEditor.testTextInput(word, with: "юя", post: { _ in
                editor.insertText("юя", replacementRange: target)
            }) { result in
                guard case .success = result, editor.string == "🙂 юя!" else { fail("empty AXSelectedText corroboration: \(result)") }
                editor.selectedTextAnswer = nil
                editor.rangeSupport = .normal
                then()
            }
        }
    }

    /// Delivers the constructed event directly to this fixture only. The tests never
    /// post to a PID, change the foreground app, or depend on the installed Codex.
    @MainActor private static func testInput(_ root: AXUIElement, _ editor: ObservedTextView) {
        func prepare(_ text: String, range: NSRange) -> EditorWord {
            editor.string = text
            editor.setSelectedRange(range)
            guard let snapshot = FocusedEditor.manualWord(in: root) else { fail("input fixture snapshot") }
            return snapshot
        }
        func deliver(_ event: CGEvent, _ expected: String) {
            guard event.type == .keyDown, event.flags.isEmpty,
                  event.getIntegerValueField(.eventSourceUserData) == FocusedEditor.ownEventTag,
                  let key = NSEvent(cgEvent: event), key.characters == expected else { fail("tagged Unicode text event") }
            // Let the AX reader observe the old selection on its first polls.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(15)) {
                editor.keyDown(with: key)
            }
        }
        func timedOut() {
            let word = prepare("abc", range: NSRange(location: 0, length: 3))
            var attempts = 0
            FocusedEditor.testTextInput(word, with: "абв", post: { _ in attempts += 1 }) { outcome in
                guard case .failure(.inputReadback) = outcome else { fail("missing text acknowledgement: \(outcome)") }
                check(EditorEditFailure.inputReadback.writeIssued && attempts == 1 && editor.string == "abc",
                      "one unconfirmed input was never repeated")
                print("EditorTests passed, including tagged Unicode insertion, delayed readback, reversal, cancellation and timeout.")
                exit(0)
            }
        }
        func monacoSpace() {
            let word = prepare("ghbdtn ", range: NSRange(location: 7, length: 0))
            FocusedEditor.testTextInput(word, with: "привет", includeSpace: true, post: { event in
                check(editor.selectedRange() == NSRange(location: 0, length: 7), "Monaco selects the verified space")
                deliver(event, "привет ")
            }) { result in
                guard case let .success(receipt) = result, receipt.text == "привет", receipt.trailing == " ",
                      editor.selectedRange() == NSRange(location: 7, length: 0) else { fail("Monaco caret after Space") }
                FocusedEditor.testTextInput(receipt, with: "ghbdtn", includeSpace: true, post: { deliver($0, "ghbdtn ") }) { result in
                    guard case .success = result, editor.string == "ghbdtn ", editor.selectedRange().location == 7
                    else { fail("Monaco undo preserves the delimiter and caret") }
                    timedOut()
                }
            }
        }
        func deniedParagraph() {
            let source = "alpha\tbeta\n🙂 delta"
            let block = prepare(source, range: NSRange(location: 0, length: source.utf16.count))
            editor.denySelectedTextSetter = true
            editor.axTextWrites.removeAll()
            FocusedEditor.replace(block, with: "альфа\tбета\n🙂 дельта") { result in
                guard case let .failure(reason) = result, reason == .notWritable || reason == .axReadback else {
                    fail("denied paragraph should never return a receipt: \(result)")
                }
                check(editor.axTextWrites.count <= 1 && editor.string == source, "denied selection untouched without retry")
                editor.denySelectedTextSetter = false
                monacoSpace()
            }
        }
        func selectedLineEnd() {
            let word = prepare("before ghbdtn\r\nnext", range: NSRange(location: 7, length: 8))
            FocusedEditor.testReplacementRange(word, with: "привітик\r\n") { result in
                guard case let .success(receipt) = result,
                      editor.rangeEdits == [NSRange(location: 7, length: 6)], editor.rangeText == ["привітик"],
                      editor.string.utf16.elementsEqual("before привітик\r\nnext".utf16),
                      FocusedEditor.stillMatches(receipt) else { fail("selected CRLF boundary replacement: \(result), field \(editor.string.debugDescription), selection \(editor.selectedRange())") }
                let automatic = prepare("ghbdtn \nnext", range: NSRange(location: 7, length: 0))
                editor.collapseRangeEditAtStart = true
                FocusedEditor.testReplacementRange(automatic, with: "привет") { result in
                    guard case let .success(word) = result, editor.string == "привет \nnext",
                          editor.selectedRange() == NSRange(location: 7, length: 0), FocusedEditor.stillMatches(word)
                    else { fail("restored line-end typing caret after host collapsed to its start") }
                    editor.collapseRangeEditAtStart = false
                    deniedParagraph()
                }
            }
        }
        func unicodeParagraph() {
            let source = String(repeating: "abc\tdef\r\n👩🏽‍💻 ", count: 18) + "ghi!"
            let target = source.replacingOccurrences(of: "abc", with: "жил")
            let block = prepare("[" + source + "]", range: NSRange(location: 1, length: source.utf16.count))
            var posts = 0
            func commit(_ event: CGEvent, expected: String) {
                guard event.type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 0, event.flags.isEmpty,
                      event.getIntegerValueField(.eventSourceUserData) == FocusedEditor.ownEventTag,
                      let payload = NSEvent(cgEvent: event)?.characters, payload.utf16.elementsEqual(expected.utf16) else {
                    fail("complete multiline text commit; no Return/Tab key code")
                }
                posts += 1
                // Model Chromium ImeCommitText on this isolated, already verified
                // selection. The constructed event is never posted outside the fixture.
                editor.insertText(payload, replacementRange: editor.selectedRange())
            }
            FocusedEditor.testTextInput(block, with: target, post: { commit($0, expected: target) }) { result in
                guard case let .success(receipt) = result, editor.string == "[" + target + "]" else {
                    fail("long multiline text commit")
                }
                FocusedEditor.testTextInput(receipt, with: source, post: { commit($0, expected: source) }) { result in
                    guard case .success = result, posts == 2, editor.string == "[" + source + "]" else {
                        fail("original multiline text restored by one inverse commit")
                    }
                    selectedLineEnd()
                }
            }
        }
        func delayedParagraph() {
            let original = "first\tword!\r\n🙂  second line"
            let translated = "первая\tстрока!\r\n🙂  вторая строка"
            editor.limitedSelectionEditor = true
            let block = prepare("[" + original + "]", range: NSRange(location: 1, length: original.utf16.count))
            editor.deferNextTextWrite = true
            editor.axTextWrites.removeAll()
            var finished = false
            FocusedEditor.replace(block, with: translated) { outcome in
                guard case let .success(updated) = outcome else { fail("asynchronous AX range confirmation: \(outcome); text changed \(editor.string == "[" + translated + "]"), selection \(editor.selectedRange()), writes \(editor.axTextWrites.count)") }
                finished = true
                check(editor.axTextWrites == [translated] && editor.string == "[" + translated + "]"
                      && FocusedEditor.stillMatches(updated), "one asynchronous range write with limited AX capabilities")
                editor.limitedSelectionEditor = false
                unicodeParagraph()
            }
            check(!finished, "a delayed AX range write cannot return an optimistic receipt")
        }
        func cancelled() {
            let word = prepare("abc", range: NSRange(location: 0, length: 3))
            FocusedEditor.testTextInput(word, with: "абв", isCurrent: { false }, post: { _ in fail("cancelled event posted") }) { outcome in
                guard case .failure(.stale) = outcome else { fail("pre-input cancellation") }
                check(!EditorEditFailure.stale.writeIssued, "pre-input failure has no write")
            }
            var active = true
            var attempts = 0
            FocusedEditor.testTextInput(word, with: "абв", isCurrent: { active }, post: { _ in
                attempts += 1
                active = false
            }) { outcome in
                guard case .failure(.inputInterrupted) = outcome else { fail("post-input cancellation") }
                check(EditorEditFailure.inputInterrupted.writeIssued && attempts == 1, "post-input failure reports the write")
                delayedParagraph()
            }
        }
        func firefoxComposer() {
            let original = "тест ьщтун "
            let caret = NSRange(location: original.utf16.count, length: 0)
            let word = prepare(original, range: caret)
            editor.rangeEdits.removeAll()
            editor.axTextWrites.removeAll()
            FocusedEditor.testTextInput(word, with: "money", includeSpace: true, post: { event in
                check(editor.selectedRange() == NSRange(location: 5, length: 6),
                      "Firefox includes the trailing space and leaves the preceding space intact")
                deliver(event, "money ")
            }) { result in
                guard case let .success(receipt) = result, editor.string == "тест money ",
                      editor.selectedRange() == caret else { fail("Firefox word and caret after Space") }
                FocusedEditor.testTextInput(receipt, with: "ьщтун", includeSpace: true, post: { deliver($0, "ьщтун ") }) { undo in
                    guard case .success = undo, editor.string == original, editor.selectedRange() == caret,
                          editor.rangeEdits.isEmpty, editor.axTextWrites.isEmpty else { fail("Firefox inverse input") }
                    cancelled()
                }
            }
        }
        func afterSpace() {
            let word = prepare("before ghbdtn  suffix", range: NSRange(location: 15, length: 0))
            editor.deferNextSelection = true
            var attempts = 0
            FocusedEditor.testTextInput(word, with: "привітик", post: { event in
                attempts += 1
                check(editor.selectedRange() == NSRange(location: 7, length: 6), "selected only token, preserving spaces")
                deliver(event, "привітик")
            }) { outcome in
                guard case let .success(receipt) = outcome else { fail("delayed input after Space: \(outcome)") }
                check(attempts == 1 && editor.string == "before привітик  suffix" && FocusedEditor.stillMatches(receipt),
                      "delimiters, suffix and caret survived delayed input")
                firefoxComposer()
            }
            check(attempts == 0, "held text input until the remote selection acknowledged")
        }
        let lead = "🙂 "
        let word = prepare(lead + "ghbdtn, tail", range: NSRange(location: lead.utf16.count, length: 6))
        var attempts = 0
        FocusedEditor.testTextInput(word, with: "привет", post: { event in
            attempts += 1
            deliver(event, "привет")
        }) { outcome in
            guard case let .success(receipt) = outcome else { fail("selected Unicode insertion: \(outcome)") }
            check(attempts == 1 && editor.string == lead + "привет, tail", "one input to exact UTF-16 selection")
            FocusedEditor.testTextInput(receipt, with: "ghbdtn", post: { event in
                attempts += 1
                deliver(event, "ghbdtn")
            }) { undo in
                guard case let .success(restored) = undo else { fail("second tap inverse: \(undo)") }
                check(attempts == 2 && editor.string == lead + "ghbdtn, tail" && FocusedEditor.stillMatches(restored),
                      "one write per immediate inverse, preserving punctuation and caret")
                afterSpace()
            }
        }
    }
    #endif
}
