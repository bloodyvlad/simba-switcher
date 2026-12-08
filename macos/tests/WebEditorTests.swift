import AppKit
import ApplicationServices
import WebKit

// Exercise the system WebKit AX provider using a local, disposable rich-text composer.
@main
private final class WebEditorTests: NSObject, WKNavigationDelegate {
    let window: NSWindow
    let web: WKWebView
    let root = AXUIElementCreateApplication(getpid())

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let fixture = WebEditorTests()
        fixture.web.navigationDelegate = fixture
        fixture.web.loadHTMLString("""
            <!doctype html><meta charset="utf-8"><div role="textbox" contenteditable id="box">before ghbdtn after</div>
            <script>
            function choose(a,b) {
              box.focus(); let r = new Range(); r.setStart(box.firstChild, a); r.setEnd(box.firstChild, b);
              let s=getSelection(); s.removeAllRanges(); s.addRange(r);
            }
            </script>
            """, baseURL: nil)
        withExtendedLifetime(fixture) { app.run() }
    }

    override init() {
        let frame = NSRect(x: 0, y: 0, width: 400, height: 140)
        window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: frame, configuration: configuration)
        super.init()
        window.contentView = web
        window.alphaValue = 0
        window.orderBack(nil)
        window.makeFirstResponder(web)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        runJS("choose(7,13)") { _ in self.checkSelection() }
    }

    private func runJS(_ script: String, _ done: @escaping (Any?) -> Void) {
        web.evaluateJavaScript(script) { value, error in
            if let error { self.fail("fixture script: \(error)") }
            done(value)
        }
    }

    private func checkSelection(_ tries: Int = 0) {
        guard let field = webField(root), let word = FocusedEditor.manualWord(in: field), word.text == "ghbdtn", word.start == 7 else {
            if tries >= 40 { fail("contenteditable did not expose the selected test word") }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { self.checkSelection(tries + 1) }
            return
        }
        guard FocusedEditor.stillMatches(word) else { fail("initial selected contenteditable snapshot stale") }
        guard let result = FocusedEditor.replace(word, with: "привет") else { fail("selected contenteditable write/readback") }
        guard FocusedEditor.stillMatches(result) else { fail("selected contenteditable receipt") }
        runJS("box.textContent") { value in
            guard value as? String == "before привет after" else { self.fail("selected DOM replacement") }
            self.runJS("box.textContent='before ghbdtn after'; choose(14,14)") { _ in self.checkSpace() }
        }
    }

    private func checkSpace(_ tries: Int = 0, nonbreaking: Bool = false) {
        let space = nonbreaking ? "\u{00a0}" : " "
        guard let field = webField(root), let word = FocusedEditor.word(allowTrailingSpace: true, in: field),
              word.text == "ghbdtn", word.trailing == space else {
            if tries >= 40 { fail("contenteditable did not expose the word before Space") }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { self.checkSpace(tries + 1, nonbreaking: nonbreaking) }
            return
        }
        guard FocusedEditor.replace(word, with: "привет") != nil else { fail("post-Space contenteditable write/readback") }
        let expected = "before привет" + space + (nonbreaking ? "" : "after")
        confirmDOM(expected, caret: 14) {
            if nonbreaking {
                self.startLineEnd()
                return
            }
            self.runJS("box.textContent='before ghbdtn\\u00a0'; choose(14,14)") { _ in self.checkSpace(nonbreaking: true) }
        }
    }

    private func startLineEnd(selected: Bool = false, secondParagraph: Bool = false) {
        let space = selected ? "" : "\u{00a0}"
        let boundary = secondParagraph ? "</p><p>" : "<br>"
        runJS("""
            box.style.whiteSpace = 'pre-wrap';
            box.innerHTML = '<p>before ghbdtn\(space)\(boundary)next line</p>';
            box.focus();
            (() => {const r=new Range(), t=box.firstChild.firstChild, sel=getSelection();
                r.setStart(t,\(selected ? 7 : 14)); r.setEnd(t,\(selected ? 13 : 14));
                sel.removeAllRanges(); sel.addRange(r); })();
            window.lineEvents=[]; box.onbeforeinput = e => lineEvents.push(e.inputType); true;
            """) { _ in self.checkLineEnd(selected: selected, secondParagraph: secondParagraph) }
    }

    private func checkLineEnd(selected: Bool, secondParagraph: Bool, tries: Int = 0) {
        let space = selected ? "" : "\u{00a0}"
        guard let field = webField(root),
              let word = FocusedEditor.manualWord(in: field), word.hasSelection == selected,
              word.text == "ghbdtn", word.trailing == space else {
            if tries >= 40 { fail("word before Shift+Enter line break") }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) {
                self.checkLineEnd(selected: selected, secondParagraph: secondParagraph, tries: tries + 1)
            }
            return
        }
        FocusedEditor.replace(word, with: "привет") { result in
            guard case .success = result else { self.fail("line-end replacement: \(result)") }
            self.runJS("""
                (() => {const s=getSelection(), p=box.firstElementChild, br=p.querySelector('br');
                    const r=new Range(); r.selectNodeContents(p); r.setEnd(s.focusNode,s.focusOffset);
                    const probe = r.toString(), first = p.innerText;
                    if (!\(selected)) document.execCommand('insertText', false, 'ж');
                    const next = \(secondParagraph) ? p.nextElementSibling : br?.nextSibling;
                    return [first,probe,next?.textContent === 'next line',p.querySelectorAll('br').length,
                        lineEvents.includes('insertParagraph') || lineEvents.includes('insertLineBreak'),p.innerText];})()
                """) { value in
                let first = "before привет" + space
                let rest = secondParagraph ? "" : "\nnext line"
                guard let v = value as? [Any], v.count == 6, v[0] as? String == first + rest,
                      v[1] as? String == first, v[2] as? Bool == true, v[3] as? Int == (secondParagraph ? 0 : 1),
                      v[4] as? Bool == false, v[5] as? String == first + (selected ? "" : "ж") + rest else {
                    self.fail("unexpected insertion point before following line: \(String(describing: value))")
                }
                if secondParagraph { self.startParagraph() }
                else if selected { self.startLineEnd(secondParagraph: true) }
                else { self.startLineEnd(selected: true) }
            }
        }
    }

    private func startParagraph() {
        let original = String(repeating: "ghbdtn,\tghbdtn! 👩🏽‍💻\n", count: 16) + "tnj."
        let translated = original.replacingOccurrences(of: "ghbdtn", with: "привітик")
        let before = "before |", after = "| after"
        let literal = String(decoding: try! JSONEncoder().encode(before + original + after), as: UTF8.self)
        runJS("""
          box.style.whiteSpace='pre-wrap'; box.textContent=\(literal);
          window.actions=[]; for(const type of ['keydown','submit','paste']) document.addEventListener(type, () => actions.push(type));
          choose(\(before.utf16.count),\(before.utf16.count + original.utf16.count));
          """) { _ in
            self.replaceParagraph(original: original, translated: translated, before: before, after: after)
        }
    }

    private func replaceParagraph(original: String, translated: String, before: String, after: String, tries: Int = 0) {
        guard let field = webField(root), let block = FocusedEditor.manualWord(in: field),
              block.text.utf16.elementsEqual(original.utf16), block.hasSelection else {
            if tries >= 40 { fail("multiline DOM did not expose the original range") }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) {
                self.replaceParagraph(original: original, translated: translated, before: before, after: after, tries: tries + 1)
            }
            return
        }
        FocusedEditor.replace(block, with: translated) { result in
            guard case let .success(receipt) = result else { self.fail("multiline DOM write: \(result)") }
            self.runJS("box.innerText") { value in
                guard let current = value as? String, current.utf16.elementsEqual((before + translated + after).utf16)
                else { self.fail("multiline DOM content or surrounding text changed") }
                FocusedEditor.replace(receipt, with: original) { result in
                    guard case .success = result else { self.fail("multiline DOM reverse: \(result)") }
                    self.runJS("[box.innerText,actions.length]") { value in
                        guard let pair = value as? [Any], pair.count == 2, let text = pair[0] as? String,
                              text.utf16.elementsEqual((before + original + after).utf16), pair[1] as? Int == 0 else {
                            self.fail("multiline DOM restoration and zero keyboard, paste or submit events")
                        }
                        self.startDocument()
                    }
                }
            }
        }
    }

    // Editing the document itself exposes a marker-only AXWebArea, unlike the
    // AXTextArea that WebKit creates for a contenteditable child.
    private func startDocument() {
        runJS("""
            document.body.textContent = 'before штмшеу after';
            document.body.id = 'box';
            document.designMode = 'on';
            choose(14,14);
            """) { _ in self.checkDocument(selected: false) }
    }

    private func checkDocument(selected: Bool, tries: Int = 0) {
        let expected = selected ? "invite" : "штмшеу"
        let replacement = selected ? "штмшеу" : "invite"
        guard let area = webField(root, document: true),
              let word = selected ? FocusedEditor.manualWord(in: area) : FocusedEditor.word(allowTrailingSpace: true, in: area),
              word.hasSelection == selected, word.text == expected, word.trailing == (selected ? "" : " ") else {
            if tries >= 40 { fail("document marker snapshot, selected=\(selected)") }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) {
                self.checkDocument(selected: selected, tries: tries + 1)
            }
            return
        }
        FocusedEditor.replace(word, with: replacement) { result in
            guard case .success = result else { self.fail("document marker replacement: \(result)") }
            if selected {
                self.runJS("document.designMode = 'off'; box.normalize(); choose(7,13); [box.textContent, getSelection().toString(), actions.length]") { value in
                    guard let values = value as? [Any], values.count == 3, values[0] as? String == "before штмшеу after",
                          values[1] as? String == "штмшеу", values[2] as? Int == 0 else { self.fail("document manual DOM edit") }
                    self.checkReadOnlyDocument()
                }
            } else {
                self.confirmDOM("before invite after", caret: 14) {
                    self.runJS("box.normalize(); choose(7,13)") { _ in self.checkDocument(selected: true) }
                }
            }
        }
    }

    private func checkReadOnlyDocument(_ tries: Int = 0) {
        // A read-only message still exposes a settable selection. Wait for the
        // provider to reflect designMode before testing the editability gate.
        var writable = DarwinBoolean(true)
        guard let area = webField(root, document: true),
              AXUIElementIsAttributeSettable(area, kAXValueAttribute as CFString, &writable) == .success, !writable.boolValue else {
            if tries >= 40 { fail("read-only document fixture") }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { self.checkReadOnlyDocument(tries + 1) }
            return
        }
        guard FocusedEditor.focusIdentity(in: area) == nil, FocusedEditor.manualWord(in: area) == nil else {
            fail("read-only document accepted as an editor")
        }
        print("WebEditorTests passed for text fields, multiline edits, editable WebKit documents and read-only views.")
        exit(0)
    }

    private func confirmDOM(_ expected: String, caret: Int, tries: Int = 0, _ done: @escaping () -> Void) {
        // A remote web editor can apply its AX caret collapse after the setter returns.
        // Confirm the DOM selection and text; each correction was dispatched only once.
        runJS("""
          (() => { let s=getSelection(), r=new Range();
            if (!s.rangeCount || !s.isCollapsed) return null;
            r.selectNodeContents(box); r.setEnd(s.focusNode,s.focusOffset);
            return [box.textContent,r.toString().length] })()
          """) { value in
            if let pair = value as? [Any], pair.count == 2, pair[0] as? String == expected, pair[1] as? Int == caret {
                done()
            } else if tries < 30 {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(20)) { self.confirmDOM(expected, caret: caret, tries: tries + 1, done) }
            } else { self.fail("post-Space DOM text and caret") }
        }
    }

    private func webField(_ parent: AXUIElement, document: Bool = false, depth: Int = 0) -> AXUIElement? {
        // An inactive WKWebView exposes its DOM focus in its own AX tree, but its
        // application does not claim the system keyboard focus. Never activate it.
        var role: CFTypeRef?, focus: CFTypeRef?, children: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(parent, kAXRoleAttribute as CFString, &role)
        if document, role as? String == "AXWebArea" { return parent }
        if !document, role as? String == kAXTextAreaRole {
            _ = AXUIElementCopyAttributeValue(parent, kAXFocusedAttribute as CFString, &focus)
            if (focus as? NSNumber)?.boolValue == true { return parent }
        }
        guard depth < 9, AXUIElementCopyAttributeValue(parent, kAXChildrenAttribute as CFString, &children) == .success,
              let elements = children as? [AXUIElement] else { return nil }
        for child in elements.prefix(10) {
            if let editor = webField(child, document: document, depth: depth + 1) { return editor }
        }
        return nil
    }

    private func fail(_ reason: String) -> Never {
        fputs("WebEditorTests failed: \(reason)\n", stderr)
        exit(1)
    }
}
