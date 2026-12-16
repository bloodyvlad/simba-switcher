// Compile with CorrectionController.swift and KeyboardMonitor.swift, without the
// native adapters. No global event tap, real layout switch, or text edit is made.
import AppKit
import ApplicationServices

struct InputLayout: Equatable {
    let id: String
}
final class NativeLayouts {
    let en = InputLayout(id: "en"), ru = InputLayout(id: "ru")
    var active = "en"
    var unavailable: String?
    var selections = 0
    var order = ["en", "ru", "uk", "de", "pl"]
    var previousID: String?
    var dictionaryCalls = 0
    var renderedFrom: [(String, String)] = []
    func observeCurrent() {}
    func selectionCycle(from source: InputLayout, selected: Set<String>) -> [InputLayout] {
        let valid = order.filter(selected.contains)
        guard valid.count == selected.count, let start = valid.firstIndex(of: source.id) else { return [] }
        return (Array(valid[start...]) + Array(valid[..<start])).map(InputLayout.init(id:))
    }
    func manualCycle(from source: InputLayout, selected: Set<String>, previous: String? = nil) -> [InputLayout] {
        let other = selectionCycle(from: source, selected: selected).dropFirst()
        let preferred = previous.flatMap { id in other.contains(where: { $0.id == id }) ? id : nil } ?? previousID
        guard let index = other.firstIndex(where: { $0.id == preferred }) else {
            return [source] + other
        }
        return [source] + Array(other[index...]) + Array(other[..<index])
    }
    func convertSelection(word: String, in cycle: [InputLayout], to target: InputLayout) -> String? {
        guard let source = cycle.first else { return nil }
        renderedFrom.append((source.id, word))
        if source.id == target.id { return word }
        switch (source.id, target.id) {
        case ("en", "ru"):
            return ["ghbdtn": "привет", "ghcr": "прск", "ghbdtn ghbdtn\n": "привет привет\n",
                    "b? 🙂 b": "и, 🙂 и", "z": "я", "lf": "да", "xyz": "чня", "¿xyz?": "¿чня?"][word]
        case ("ru", "en"), ("ru", "pl"):
            return ["руддщ": "hello", "привет": "ghbdtn", "Пущкпу,": "George?", "морж": "vjh;"][word]
        case ("ru", "uk"): return ["привет": "прівет", "морж": "морж"][word]
        case ("en", "de") where word == "á": return "á"
        case ("en", "pl"), ("en", "de"): return word
        case ("en", "uk"): return ["b? 🙂 b": "і, 🙂 і", "ghbdtn": "прівет", "xyz": "чня"][word]
        default: return nil
        }
    }
    func current() -> InputLayout? { InputLayout(id: active) }
    func select(_ id: String) -> Bool {
        guard id != unavailable else { return false }
        if id != active { previousID = active }
        active = id
        selections += 1
        return true
    }
    func wrappingOverride(_ replacement: String, in edges: WordPunctuation, from source: InputLayout,
                          to targetID: String, selected: Set<String>, manual: Bool) -> String? {
        guard selected.contains(targetID) else { return nil }
        let trailing = source.id == "ru" && targetID == "en" && edges.trailing == "," ? "?" : String(edges.trailing)
        return String(edges.leading) + replacement + trailing
    }
    func abbreviationCandidate(word: String, source: InputLayout, selected: Set<String>) -> (layout: InputLayout, text: String, ambiguous: Bool)? {
        guard source == ru, selected.contains("en") else { return nil }
        if word == "ГШ" { return (en, "UI", true) }
        if word == "ГЧ" { return (en, "UX", false) }
        return nil
    }
    func decide(word: String, source: InputLayout, selected: Set<String>, manual: Bool, isExcluded: ((String) -> Bool)? = nil) -> (layout: InputLayout, text: String)? {
        dictionaryCalls += 1
        if word == "ГЧ" && source == ru { return (en, "UX") }
        if word == "robisz!", source.id == "en", selected.contains("pl") { return (InputLayout(id: "pl"), word) }
        if word == "z" && source.id == "en" { return (ru, "я") }
        if word == "lf" && source.id == "en" { return (ru, "да") }
        if word == "ghbdtn" && (source.id == "en" || manual) { return (ru, "привет") }
        if word == "руддщ" && source.id == "ru" { return (en, "hello") }
        if word == "Пущкпу," && source.id == "ru" { return (en, "George?") }
        return nil
    }
}
struct EditorWord {
    let text: String, trailing: String, field: AXUIElement, start: Int
    var hasSelection = false
    var nextIsBoundary = true
}
struct EditorEditFailure: Error { let description: String; let writeIssued: Bool }
enum FocusedEditor {
    static let ownEventTag: Int64 = 0x4F54435357495443
    static let initialField = AXUIElementCreateApplication(getpid())
    static var field = initialField
    static var text = "", trailing = "", start = 0, caret = 0, writes = 0
    static var before = ""
    static var writtenStarts = [Int]()
    static var failWrite = false
    static var selected = false
    static var freshBoundary = false, caretUnavailable = false, focusUnavailable = false, nextBoundary = true
    static var lengthReads = 0
    static var collapseAfterWrite = false
    static var nextLetterKept = false
    static var delayWrite = false, delayReadback = false, rejectReadback = false
    static var editorReads = 0
    static var finish: (() -> Void)?
    static func prepareFrontmostApplication() { editorReads += 1 }
    static func focusIdentity() -> AXUIElement? { editorReads += 1; return focusUnavailable ? nil : field }
    static func insertionOffset(in field: AXUIElement) -> Int? { caretUnavailable ? nil : caret }
    static func documentLength(_ field: AXUIElement) -> Int? {
        lengthReads += 1
        return start + text.utf16.count + trailing.utf16.count
    }
    static func freshInsertionOffset(in field: AXUIElement) -> Int? { freshBoundary && !selected ? caret : nil }
    static func word(allowTrailingSpace: Bool, expectedFocus: AXUIElement? = nil) -> EditorWord? {
        editorReads += 1
        guard !selected, !focusUnavailable, !caretUnavailable else { return nil }
        if let expectedFocus, !CFEqual(expectedFocus, field) { return nil }
        return EditorWord(text: text, trailing: trailing, field: field, start: start, nextIsBoundary: nextBoundary)
    }
    static func manualWord() -> EditorWord? {
        editorReads += 1
        guard selected || !text.contains(where: \.isWhitespace) else { return nil }
        return EditorWord(text: text, trailing: trailing, field: field, start: start, hasSelection: selected)
    }
    static func afterSingleSpace(_ word: EditorWord) -> EditorWord? {
        guard !word.hasSelection, !selected, CFEqual(word.field, field), word.text == text, start == word.start,
              trailing == word.trailing + " " else { return nil }
        return manualWord()
    }
    static func keptThroughNextLetter(_ word: EditorWord, afterNewSpace: Bool) -> Bool {
        nextLetterKept && !word.hasSelection && !selected && !focusUnavailable && CFEqual(word.field, field)
            && word.text == text && word.start == start && (trailing == " " || trailing == "\u{00a0}")
            && (afterNewSpace ? word.trailing.isEmpty : word.trailing == trailing)
    }
    static func stillMatches(_ word: EditorWord) -> Bool {
        let sameRange = (word.text == text && word.start == start) ||
            (word.text == before + text && word.start + before.utf16.count == start)
        return CFEqual(field, word.field) && sameRange && word.trailing == trailing && word.hasSelection == selected
    }
    static func prepending(_ prefix: String, to word: EditorWord) -> EditorWord? {
        guard before == prefix else { return nil }
        return EditorWord(text: before + word.text, trailing: word.trailing, field: word.field, start: word.start - before.utf16.count)
    }
    static func currentCycleSpan(_ word: EditorWord) -> EditorWord? {
        guard CFEqual(field, word.field), word.text == text, word.trailing == trailing, word.start == start else { return nil }
        var current = word
        current.hasSelection = selected
        return current
    }
    static func replace(_ word: EditorWord, with newText: String, isCurrent: @escaping () -> Bool,
                        completion: @escaping (Result<EditorWord, EditorEditFailure>) -> Void) {
        let perform = {
            guard isCurrent(), !failWrite, stillMatches(word) else {
                completion(.failure(EditorEditFailure(description: "Refused before posting", writeIssued: false))); return
            }
            start = word.start; text = newText; writes += 1; writtenStarts.append(start)
            if collapseAfterWrite { selected = false }
            let updated = EditorWord(text: text, trailing: trailing, field: field, start: start, hasSelection: selected)
            let confirm = {
                completion(rejectReadback ? .failure(EditorEditFailure(description: "Posted; editor did not acknowledge", writeIssued: true)) : .success(updated))
            }
            if delayReadback { finish = confirm } else { confirm() }
        }
        if delayWrite { finish = perform } else { perform() }
    }
}

struct SublimeFocus: Equatable {
    var pid: Int32 = 42
    var instance = "fixture"
    var window = 1, view = 2, revision = 3, anchor = 0, caret = 0
    var freshBoundary: Bool?
}
struct SublimeWord: Equatable {
    var focus: SublimeFocus
    var start = 0
    var text: String, trailing: String
    var hasSelection: Bool { focus.caret != focus.anchor }
    var nextIsBoundary: Bool? = true
}
enum SublimeBridge {
    static var isFrontmost = false
    static var displayed: SublimeWord?
    static func word(allowSelection: Bool = true) -> SublimeWord? {
        isFrontmost && (allowSelection || displayed?.hasSelection == false) ? displayed : nil
    }
    static func focus() -> SublimeFocus? { word()?.focus }
    static func keptThroughNextLetter(_ saved: SublimeWord, afterNewSpace: Bool) -> Bool { false }
    static func stillMatches(_ saved: SublimeWord) -> Bool { word() == saved }
    static func replace(_ saved: SublimeWord, with text: String) -> SublimeWord? {
        guard stillMatches(saved) else { return nil }
        var result = saved
        result.text = text
        result.focus.revision += 1
        displayed = result
        return result
    }
}

@main struct ControllerTests {
    static func make(_ automatic: Bool) -> (CorrectionController, NativeLayouts) {
        FocusedEditor.before = ""
        FocusedEditor.text = "ghbdtn"; FocusedEditor.trailing = ""; FocusedEditor.start = 5
        FocusedEditor.caret = 5; FocusedEditor.field = FocusedEditor.initialField
        FocusedEditor.writes = 0; FocusedEditor.failWrite = false
        FocusedEditor.writtenStarts = []
        FocusedEditor.lengthReads = 0
        FocusedEditor.selected = false; SublimeBridge.isFrontmost = false; SublimeBridge.displayed = nil
        FocusedEditor.freshBoundary = false; FocusedEditor.caretUnavailable = false; FocusedEditor.nextBoundary = true
        FocusedEditor.focusUnavailable = false
        FocusedEditor.delayWrite = false; FocusedEditor.delayReadback = false; FocusedEditor.finish = nil
        FocusedEditor.rejectReadback = false; FocusedEditor.collapseAfterWrite = false; FocusedEditor.nextLetterKept = false
        let layouts = NativeLayouts(), controller = CorrectionController(layouts: layouts)
        controller.configure(selected: ["en", "ru"], automatic: automatic, enabled: true)
        return (controller, layouts)
    }
    static func strokes(_ controller: CorrectionController) {
        for _ in 1...6 { controller.handle(.typed) }
    }
    static func waitForRetry() { RunLoop.main.run(until: Date().addingTimeInterval(0.12)) }
    static func composerClearedBetweenWords() {
        for oldStart in [0, 100] {
            let (control, layouts) = make(true)
            func typeWord(_ word: String, at offset: Int) {
                FocusedEditor.start = offset; FocusedEditor.caret = offset
                FocusedEditor.text = ""; FocusedEditor.trailing = ""
                for letter in word {
                    FocusedEditor.text.append(letter); FocusedEditor.caret += 1
                    control.noteRealInput(); control.handle(.typed)
                }
                FocusedEditor.trailing = " "; FocusedEditor.caret += 1
                control.noteRealInput(); control.handle(.space)
            }
            typeWord("a", at: oldStart)
            precondition(layouts.dictionaryCalls == 1 && FocusedEditor.lengthReads == 0)
            // Same field and PID, with no navigation or click between the two runs.
            typeWord("ghbdtn", at: 0)
            precondition(FocusedEditor.writtenStarts == [0] && FocusedEditor.text == "привет" && layouts.active == "ru")
            precondition(control.toggleCurrentWord() && FocusedEditor.text == "ghbdtn" && layouts.active == "en")
        }
    }
    static func abbreviationPairs() {
        func completed(_ control: CorrectionController, _ token: String, after prefix: String) {
            FocusedEditor.before = prefix
            FocusedEditor.start = 5 + prefix.utf16.count
            FocusedEditor.caret = FocusedEditor.start
            FocusedEditor.text = token
            for _ in token { control.handle(.typed); FocusedEditor.caret += 1 }
            FocusedEditor.trailing = " "; FocusedEditor.caret += 1
            control.handle(.space)
        }
        for joiner in ["", "и ", "та "] {
            let (control, layouts) = make(true)
            layouts.active = "ru"
            completed(control, "ГШ", after: "")
            if !joiner.isEmpty { completed(control, String(joiner.dropLast()), after: "ГШ ") }
            precondition(FocusedEditor.writes == 0 && layouts.active == "ru")
            completed(control, "ГЧ", after: "ГШ " + joiner)
            precondition(FocusedEditor.writtenStarts == [5] && FocusedEditor.text == "UI " + joiner + "UX")
            precondition(layouts.active == "en" && !control.canKeepForcedWord)
            precondition(control.toggleCurrentWord() && FocusedEditor.text == "ГШ " + joiner + "ГЧ" && layouts.active == "ru")
            precondition(control.toggleCurrentWord() && FocusedEditor.text == "UI " + joiner + "UX" && layouts.active == "en")
        }
        for mode in ["native", "changed", "focus", "separator", "excluded", "pointer", "unrelated"] {
            let (control, layouts) = make(true)
            layouts.active = "ru"
            completed(control, "ГШ", after: "")
            var prefix = "ГШ "
            switch mode {
            case "changed": prefix = "АБ "
            case "focus": FocusedEditor.field = AXUIElementCreateApplication(1)
            case "separator": prefix += " "
            case "excluded": control.isLearnedExclusion = { $0 == "ГШ" }
            case "pointer": control.handle(.pointer)
            case "unrelated": completed(control, "то", after: prefix); prefix += "то "
            default: break
            }
            completed(control, mode == "native" ? "ЗСУ" : "ГЧ", after: prefix)
            precondition(mode == "native" ? FocusedEditor.writes == 0 && layouts.active == "ru" :
                         FocusedEditor.writtenStarts == [5 + prefix.utf16.count] && FocusedEditor.text == "UX")
        }
    }
    static func singleCharacter() {
        var (control, layouts) = make(true)
        FocusedEditor.text = "z"; control.handle(.typed)
        FocusedEditor.trailing = " "; control.handle(.space)
        precondition(FocusedEditor.text == "я" && layouts.active == "ru" && layouts.dictionaryCalls == 1)
        precondition(control.undo() && FocusedEditor.text == "z" && FocusedEditor.trailing == " " && layouts.active == "en")
        (control, layouts) = make(false)
        FocusedEditor.text = "z"; precondition(control.toggleCurrentWord() && FocusedEditor.text == "я")

        (control, layouts) = make(true)
        FocusedEditor.text = "a"; control.handle(.typed); FocusedEditor.trailing = " "; control.handle(.space)
        precondition(FocusedEditor.text == "a" && layouts.active == "en" && layouts.dictionaryCalls == 1)

        // The activation-time empty caret can prove the first key even if AX
        // momentarily withholds the field at keydown and has already delivered Space.
        (control, layouts) = make(true)
        FocusedEditor.start = 0; FocusedEditor.caret = 0; FocusedEditor.freshBoundary = true
        control.contextChanged()
        FocusedEditor.focusUnavailable = true; control.handle(.typed)
        FocusedEditor.focusUnavailable = false; FocusedEditor.freshBoundary = false
        FocusedEditor.text = "z"; FocusedEditor.trailing = " "; FocusedEditor.caret = 2; control.handle(.space)
        precondition(FocusedEditor.text == "я" && layouts.active == "ru")

        // We know the field but not its insertion offset at the first and only
        // key. Its caret arrives before the host delivers the actual delimiter.
        (control, layouts) = make(true)
        FocusedEditor.text = "z"; FocusedEditor.caretUnavailable = true; control.handle(.typed)
        FocusedEditor.caretUnavailable = false; FocusedEditor.caret = 6; control.handle(.space)
        FocusedEditor.caret = 7; FocusedEditor.trailing = " "; waitForRetry()
        precondition(FocusedEditor.writtenStarts == [5] && layouts.active == "ru")

        (control, layouts) = make(true)
        FocusedEditor.text = "z"; FocusedEditor.caretUnavailable = true; control.handle(.typed)
        FocusedEditor.caretUnavailable = false; FocusedEditor.caret = 6
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        FocusedEditor.caret = 7; FocusedEditor.trailing = " "; control.handle(.space)
        precondition(FocusedEditor.text == "я" && layouts.active == "ru")

        for initialFocusWasAvailable in [false, true] {
            (control, layouts) = make(true)
            FocusedEditor.focusUnavailable = !initialFocusWasAvailable; FocusedEditor.caretUnavailable = true
            control.handle(.typed)
            FocusedEditor.focusUnavailable = false; FocusedEditor.caretUnavailable = false
            FocusedEditor.field = AXUIElementCreateApplication(1); FocusedEditor.text = "z"; FocusedEditor.trailing = " "
            control.handle(.space); waitForRetry()
            precondition(FocusedEditor.writes == 0 && layouts.active == "en" && layouts.dictionaryCalls == 0)
        }
        (control, layouts) = make(true)
        FocusedEditor.text = "z"; control.handle(.navigate); control.handle(.typed)
        FocusedEditor.trailing = " "; control.handle(.space); waitForRetry()
        precondition(FocusedEditor.writes == 0 && layouts.active == "en")
    }
    static func twoCharacters() {
        var (control, layouts) = make(true)
        FocusedEditor.text = "lf"; control.handle(.pointer)
        FocusedEditor.caret = 2; control.handle(.typed) // Prior caret still visible at first key.
        FocusedEditor.caret = 6; control.handle(.typed)
        FocusedEditor.trailing = " "; control.handle(.space)
        precondition(FocusedEditor.text == "да" && layouts.active == "ru" && layouts.dictionaryCalls == 1)
        precondition(control.undo() && FocusedEditor.text == "lf" && FocusedEditor.trailing == " " && layouts.active == "en")
        (control, layouts) = make(false)
        FocusedEditor.text = "lf"; precondition(control.toggleCurrentWord() && FocusedEditor.text == "да")
        (control, layouts) = make(true)
        FocusedEditor.text = "in"; control.handle(.typed); control.handle(.typed)
        FocusedEditor.trailing = " "; control.handle(.space)
        precondition(FocusedEditor.text == "in" && FocusedEditor.writes == 0 && layouts.dictionaryCalls == 1)
    }
    static func selectionCycles() {
        for automatic in [true, false] {
            let (control, layouts) = make(automatic)
            layouts.order = ["en", "pl", "uk", "ru"]
            layouts.previousID = "ru" // The previous layout wins, then the rest follow system order.
            control.configure(selected: Set(layouts.order), automatic: automatic, enabled: true)
            control.isLearnedExclusion = { _ in true }
            let original = "b? 🙂 b"
            FocusedEditor.text = original
            FocusedEditor.selected = true
            FocusedEditor.collapseAfterWrite = true
            for (expectedID, expected) in [("ru", "и, 🙂 и"), ("pl", original), ("uk", "і, 🙂 і"), ("en", original)] {
                precondition(control.toggleCurrentWord() && layouts.active == expectedID && FocusedEditor.text == expected)
                // A menu reorder, including swaps caused by source recency, must not change an open cycle.
                layouts.order = ["en", "uk", "ru", "pl"]
            }
            precondition(layouts.renderedFrom.allSatisfy { $0.0 == "en" && $0.1 == original })
            precondition(FocusedEditor.writes == 4 && layouts.dictionaryCalls == 0 && !control.canKeepForcedWord)
            precondition(control.undo() && layouts.active == "uk" && FocusedEditor.text == "і, 🙂 і")
            precondition(control.toggleCurrentWord() && layouts.active == "en" && FocusedEditor.text == original)
        }

        // Swift considers these spellings equal, but wrapping restores the original UTF-16.
        let (unicodeControl, unicodeLayouts) = make(true)
        unicodeControl.configure(selected: ["en", "de"], automatic: true, enabled: true)
        let decomposed = "a\u{301}"
        FocusedEditor.text = decomposed; FocusedEditor.selected = true
        precondition(unicodeControl.toggleCurrentWord() && unicodeLayouts.active == "de")
        precondition(FocusedEditor.text.utf16.elementsEqual("á".utf16))
        precondition(unicodeControl.toggleCurrentWord() && unicodeLayouts.active == "en")
        precondition(FocusedEditor.text.utf16.elementsEqual(decomposed.utf16) && FocusedEditor.writes == 2)

        // A fresh selection wins even when it overlaps the automatic correction's last receipt.
        var (control, layouts) = make(true)
        control.configure(selected: ["en", "ru", "uk"], automatic: true, enabled: true)
        strokes(control); FocusedEditor.trailing = " "; control.handle(.space)
        precondition(layouts.active == "ru" && FocusedEditor.text == "привет")
        FocusedEditor.trailing = ""; FocusedEditor.selected = true
        precondition(control.toggleCurrentWord() && layouts.active == "en" && FocusedEditor.text == "ghbdtn")
        precondition(control.toggleCurrentWord() && layouts.active == "uk" && FocusedEditor.text == "прівет")
        precondition(control.toggleCurrentWord() && layouts.active == "ru" && FocusedEditor.text == "привет")

        // Consecutive physical taps during one asynchronous edit all belong to the same span.
        (control, layouts) = make(true)
        control.configure(selected: ["en", "ru", "uk", "pl"], automatic: true, enabled: true)
        FocusedEditor.text = "b? 🙂 b"; FocusedEditor.selected = true
        FocusedEditor.collapseAfterWrite = true; FocusedEditor.delayReadback = true
        precondition(control.toggleCurrentWord() && layouts.active == "ru")
        control.handle(.manual); control.handle(.manual)
        FocusedEditor.delayReadback = false; FocusedEditor.finish?()
        // A tap between confirmation and the scheduled dequeue must follow the earlier two.
        control.handle(.manual); waitForRetry()
        precondition(layouts.active == "en" && layouts.selections == 4 && FocusedEditor.text == "b? 🙂 b")
        precondition(layouts.dictionaryCalls == 0)

        (control, layouts) = make(true)
        control.configure(selected: ["en", "ru", "uk"], automatic: true, enabled: true)
        FocusedEditor.text = "b? 🙂 b"; FocusedEditor.selected = true; FocusedEditor.delayReadback = true
        control.handle(.manual); control.handle(.manual); FocusedEditor.finish?()
        // If the selection is replaced while the queued tap is waiting, it cannot become a new cycle.
        FocusedEditor.text = "руддщ"; FocusedEditor.start += 1
        waitForRetry()
        precondition(layouts.active == "ru" && FocusedEditor.writes == 1 && FocusedEditor.text == "руддщ")
    }

    static func lastWordCycles() {
        // Polish and English share these keys. Even a step with unchanged text must advance.
        for (automatic, delimiter) in [(false, ""), (false, " "), (true, "\u{00a0}")] {
            let (control, layouts) = make(automatic)
            layouts.order = ["en", "uk", "pl", "ru"]
            layouts.previousID = "pl"
            control.configure(selected: Set(layouts.order), automatic: automatic, enabled: true)
            let original = FocusedEditor.text
            FocusedEditor.trailing = delimiter
            for (id, spelling) in [("pl", original), ("ru", "привет"), ("uk", "прівет"), ("en", original), ("pl", original)] {
                precondition(control.toggleCurrentWord() && layouts.active == id && FocusedEditor.text == spelling)
                precondition(FocusedEditor.trailing == delimiter && !FocusedEditor.selected)
                layouts.order = ["en", "ru", "pl", "uk"] // A live cycle keeps its original order.
            }
            precondition(FocusedEditor.writes == 3 && layouts.dictionaryCalls == 0)
        }

        // A Space delivered between gestures extends the same last-word cycle.
        let (manual, model) = make(false)
        model.order = ["en", "pl", "uk", "ru"]; model.previousID = "ru"
        manual.configure(selected: Set(model.order), automatic: false, enabled: true)
        precondition(manual.toggleCurrentWord() && model.active == "ru" && FocusedEditor.text == "привет")
        FocusedEditor.trailing = " "; manual.handle(.space)
        precondition(manual.toggleCurrentWord() && model.active == "pl" && FocusedEditor.text == "ghbdtn")
        precondition(manual.toggleCurrentWord() && model.active == "uk" && FocusedEditor.text == "прівет")
        precondition(FocusedEditor.trailing == " ")

        // A verified auto-correction can contain arbitrary override text. Restore both
        // exact spellings at their respective steps, even across other layouts.
        let (control, layouts) = make(true)
        layouts.order = ["en", "pl", "uk", "ru"]
        control.configure(selected: Set(layouts.order), automatic: true, enabled: true)
        control.overrideForWord = { $0 == "xyz" ? ("морж", "ru") : nil }
        FocusedEditor.text = "xyz"
        for _ in FocusedEditor.text { control.handle(.typed) }
        FocusedEditor.trailing = " "; control.handle(.space)
        precondition(layouts.active == "ru" && FocusedEditor.text == "морж")
        for id in ["en", "pl", "uk", "ru", "en"] {
            precondition(control.toggleCurrentWord() && layouts.active == id && FocusedEditor.trailing == " ")
            if id == "en" { precondition(FocusedEditor.text == "xyz") }
            if id == "ru" { precondition(FocusedEditor.text == "морж") }
        }
        precondition(layouts.dictionaryCalls == 0)
    }

    static func cycleAfterSameLayoutOverride() {
        for menuUndoFirst in [false, true] {
            let (control, layouts) = make(true)
            layouts.order = ["en", "pl", "uk", "ru"]
            layouts.previousID = "ru"
            control.configure(selected: Set(layouts.order), automatic: true, enabled: true)
            control.overrideForWord = { $0 == "xyz" ? ("dog", "en") : nil }
            FocusedEditor.text = "xyz"
            for _ in FocusedEditor.text { control.handle(.typed) }
            FocusedEditor.trailing = " "; control.handle(.space)
            precondition(FocusedEditor.text == "dog" && layouts.active == "en" && layouts.selections == 0)

            let restored = menuUndoFirst ? control.undo() : control.toggleCurrentWord()
            precondition(restored && FocusedEditor.text == "xyz" && layouts.selections == 0)
            precondition(control.toggleCurrentWord() && layouts.active == "ru" && FocusedEditor.text == "чня")
            if !menuUndoFirst {
                for (id, spelling) in [("pl", "xyz"), ("uk", "чня"), ("en", "dog")] {
                    precondition(control.toggleCurrentWord() && layouts.active == id && FocusedEditor.text == spelling)
                }
            }
            precondition(FocusedEditor.trailing == " " && layouts.dictionaryCalls == 0)
        }
    }

    static func modeTransitions() {
        let ids: Set<String> = ["en", "ru"]
        var (control, layouts) = make(true)
        strokes(control)
        control.handle(.space) // Host has not yet delivered the delimiter. A retry is pending.
        control.configure(selected: ids, automatic: false, enabled: true)
        let readsAfterFilter = FocusedEditor.editorReads
        FocusedEditor.trailing = " "
        waitForRetry()
        strokes(control)
        control.handle(.space)
        precondition(FocusedEditor.editorReads == readsAfterFilter && layouts.dictionaryCalls == 0)
        precondition(FocusedEditor.writes == 0 && layouts.active == "en")
        FocusedEditor.selected = true
        control.handle(.manual)
        precondition(FocusedEditor.writes == 1 && FocusedEditor.text == "привет" && layouts.dictionaryCalls == 0)

        (control, layouts) = make(true)
        FocusedEditor.selected = true
        FocusedEditor.delayWrite = true
        control.handle(.manual)
        control.handle(.manual) // A second gesture is waiting on the first.
        let readsBeforeDisable = FocusedEditor.editorReads
        control.configure(selected: ids, automatic: false, enabled: false)
        FocusedEditor.finish?()
        control.contextChanged()
        control.inputSourceChanged()
        for event: KeyboardAction in [.typed, .navigate, .space, .manual] { control.handle(event) }
        precondition(!control.undo() && !control.canUndo && control.currentForcedWordForExclusion() == nil)
        waitForRetry()
        precondition(FocusedEditor.editorReads == readsBeforeDisable && FocusedEditor.writes == 0 && layouts.selections == 1)

        (control, layouts) = make(true)
        strokes(control)
        control.handle(.space)
        let readsBeforeActivation = FocusedEditor.editorReads
        control.isCurrentApp = { false }  // Activation has not reached the app delegate.
        FocusedEditor.trailing = " "
        waitForRetry()
        precondition(FocusedEditor.editorReads == readsBeforeActivation && layouts.dictionaryCalls == 0)
    }

    static func editedAndOverriddenWords() {
        for skip in [true, false] {
            let (control, layouts) = make(true)
            control.skipAfterLeftArrow = skip
            strokes(control)
            control.handle(.leftArrow); control.handle(.rightArrow)
            FocusedEditor.trailing = " "; control.handle(.space)
            precondition(FocusedEditor.writes == (skip ? 0 : 1) && layouts.dictionaryCalls == (skip ? 0 : 1))
        }
        var (control, layouts) = make(true)
        control.skipAfterLeftArrow = false
        strokes(control); control.handle(.leftArrow)
        FocusedEditor.nextBoundary = false; FocusedEditor.trailing = " "; control.handle(.space)
        waitForRetry(); precondition(FocusedEditor.writes == 0)

        (control, layouts) = make(true)
        control.overrideForWord = { $0 == "xyz" ? ("морж", "ru") : nil }
        FocusedEditor.text = "¿xyz?"
        for _ in FocusedEditor.text { control.handle(.typed) }
        FocusedEditor.trailing = " "; control.handle(.space)
        precondition(FocusedEditor.text == "¿морж?" && layouts.active == "ru" && layouts.dictionaryCalls == 0)
        precondition(control.undo() && FocusedEditor.text == "¿xyz?" && layouts.active == "en")
        control.contextChanged()  // A fresh manual action, independent of the undo receipt.
        control.isLearnedExclusion = { $0 == "xyz" }
        precondition(control.toggleCurrentWord() && FocusedEditor.text == "¿чня?" && layouts.dictionaryCalls == 0)
        precondition(control.undo()); control.contextChanged()
        control.overrideForWord = { _ in ("морж", "unselected") }
        precondition(control.toggleCurrentWord() && FocusedEditor.text == "¿чня?")

        for automatic in [true, false] {
            (control, layouts) = make(automatic)
            layouts.active = "ru"
            FocusedEditor.text = "Пущкпу,"
            if automatic {
                for _ in FocusedEditor.text { control.handle(.typed) }
                FocusedEditor.trailing = " "; control.handle(.space)
            } else {
                precondition(control.toggleCurrentWord())
            }
            precondition(FocusedEditor.text == "George?" && layouts.active == "en")
            precondition(control.undo() && FocusedEditor.text == "Пущкпу," && layouts.active == "ru")
        }
        (control, layouts) = make(false)
        layouts.active = "ru"; FocusedEditor.text = "Пущкпу,"
        control.overrideForWord = { $0 == "Пущкпу" ? ("Georgie", "en") : nil }
        precondition(control.toggleCurrentWord() && FocusedEditor.text == "George?" && layouts.dictionaryCalls == 0)
        precondition(control.undo()); control.contextChanged()
        control.overrideForWord = { $0 == "Пущкпу," ? ("Georgie.", "en") : nil }
        precondition(control.toggleCurrentWord() && FocusedEditor.text == "George?")

        var learned: [String] = []
        (control, layouts) = make(false)
        control.overrideForWord = { $0 == "xyz" ? ("морж", "ru") : nil }
        control.onKeptManualWord = { learned.append($0) }
        FocusedEditor.text = "¿xyz?"; FocusedEditor.trailing = " "
        precondition(control.toggleCurrentWord() && FocusedEditor.text == "¿чня?")
        FocusedEditor.nextLetterKept = true; control.handle(.typed)
        precondition(learned == ["чня"])
        (control, layouts) = make(true)
        control.onKeptManualWord = { learned.append($0) }
        strokes(control); FocusedEditor.trailing = " "; control.handle(.space)
        FocusedEditor.nextLetterKept = true; control.handle(.typed)
        precondition(learned == ["чня"])
    }

    static func unchangedWordSwitchesOnlyTheInputSource() {
        for menuUndo in [false, true] {
            let (control, layouts) = make(true)
            layouts.order = ["en", "pl", "ru"]
            control.configure(selected: Set(layouts.order), automatic: true, enabled: true)
            var learned = [String]()
            control.onKeptManualWord = { learned.append($0) }
            FocusedEditor.text = "robisz!"
            // Any attempt to write text must fail this test, even for the undo.
            FocusedEditor.failWrite = true
            for _ in FocusedEditor.text { control.handle(.typed) }
            FocusedEditor.trailing = "\u{00a0}"
            control.handle(.space)
            precondition(layouts.active == "pl" && control.canUndo)
            precondition(menuUndo ? control.undo() : control.toggleCurrentWord())
            precondition(layouts.active == "en" && !control.canUndo)
            precondition(FocusedEditor.text == "robisz!" && FocusedEditor.trailing == "\u{00a0}" && FocusedEditor.writes == 0)
            precondition(learned.isEmpty)
            FocusedEditor.nextLetterKept = true; control.handle(.typed)
            precondition(learned == ["robisz"])
        }
    }

    static func learnedManualChoices() {
        for menuUndo in [false, true] {
            let (control, layouts) = make(true)
            var learned = [String]()
            control.onKeptManualWord = { learned.append($0) }
            strokes(control); FocusedEditor.trailing = " "; control.handle(.space)
            precondition(FocusedEditor.text == "привет" && layouts.active == "ru")
            precondition(menuUndo ? control.undo() : control.toggleCurrentWord())
            precondition(learned.isEmpty && layouts.active == "en")
            FocusedEditor.nextLetterKept = true; control.handle(.typed)
            precondition(learned == ["ghbdtn"])
        }

        // A different manually chosen destination can have the very same spelling.
        // Going around to the starting layout, or back to an automatic result,
        // supplies no reason to protect it.
        for (automatic, taps, expected): (Bool, Int, [String]) in [
            (false, 2, ["xyz"]), (false, 3, []), (true, 2, [])
        ] {
            let (control, layouts) = make(automatic)
            layouts.order = automatic ? ["en", "ru"] : ["en", "pl", "de"]
            control.configure(selected: Set(layouts.order), automatic: automatic, enabled: true)
            var learned = [String]()
            control.onKeptManualWord = { learned.append($0) }
            if automatic {
                strokes(control); FocusedEditor.trailing = " "; control.handle(.space)
            } else {
                FocusedEditor.text = "xyz"; FocusedEditor.trailing = " "
            }
            for _ in 0..<taps { precondition(control.toggleCurrentWord()) }
            FocusedEditor.nextLetterKept = true; control.handle(.typed)
            precondition(learned == expected)
        }

        for (enabled, kept) in [(true, true), (false, true), (true, false)] {
            let (control, _) = make(false)
            control.shouldLearnManualWords = { enabled }
            var learned = [String]()
            control.onKeptManualWord = { learned.append($0) }
            precondition(control.toggleCurrentWord())
            // The editor showed neither Space nor its new caret in isolation.
            control.handle(.supersededSpace)
            FocusedEditor.trailing = " "; FocusedEditor.nextLetterKept = kept
            control.handle(.typed)
            precondition(learned == (enabled && kept ? ["привет"] : []))
        }
    }

    static func main() {
        for (text, code, expected): (String, CGKeyCode, KeyboardAction) in [
            ("ł", 37, .typed), ("Ż", 6, .typed), ("¿", 44, .typed),
            ("´", 14, .navigate), ("ab", 37, .navigate), ("ł", 123, .navigate)
        ] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
            event.flags = .maskAlternate
            let units = Array(text.utf16)
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            precondition(KeyboardMonitor.optionAction(event, code: code) == expected)
        }
        unchangedWordSwitchesOnlyTheInputSource()
        composerClearedBetweenWords()
        learnedManualChoices()
        editedAndOverriddenWords()
        modeTransitions()
        selectionCycles()
        lastWordCycles()
        cycleAfterSameLayoutOverride()
        abbreviationPairs()
        singleCharacter()
        twoCharacters()
        var gesture = ModifierGesture()
        let right = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40)
        let left = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)
        precondition(!gesture.flagsChanged(code: 61, flags: right))
        precondition(gesture.flagsChanged(code: 61, flags: []))
        precondition(!gesture.flagsChanged(code: 58, flags: left))
        precondition(!gesture.flagsChanged(code: 58, flags: []))
        _ = gesture.flagsChanged(code: 61, flags: right)
        gesture.keyDown(12); gesture.keyUp(12)
        precondition(!gesture.flagsChanged(code: 61, flags: []))
        _ = gesture.flagsChanged(code: 61, flags: right.union(.maskShift))
        precondition(!gesture.flagsChanged(code: 61, flags: []))
        gesture.keyDown(12)
        _ = gesture.flagsChanged(code: 61, flags: right)
        gesture.keyUp(12)
        precondition(!gesture.flagsChanged(code: 61, flags: []))
        gesture.keyDown(12); gesture.keyDown(12); gesture.keyUp(12)
        _ = gesture.flagsChanged(code: 61, flags: right)
        precondition(gesture.flagsChanged(code: 61, flags: []))
        gesture.keyDown(3) // Prior key-up was never observed; HID confirms it is now up.
        _ = gesture.flagsChanged(code: 61, flags: right, isDown: { _ in false })
        precondition(gesture.flagsChanged(code: 61, flags: []))
        _ = gesture.flagsChanged(code: 58, flags: .maskAlternate)
        _ = gesture.flagsChanged(code: 61, flags: .maskAlternate)
        precondition(!gesture.flagsChanged(code: 61, flags: .maskAlternate))
        _ = gesture.flagsChanged(code: 58, flags: [])
        _ = gesture.changed(61, down: true, flags: .maskAlternate)
        _ = gesture.flagsChanged(code: 61, flags: right)
        precondition(gesture.changed(61, down: false, flags: []))
        precondition(!gesture.flagsChanged(code: 61, flags: []))

        var (control, layouts) = make(false)
        strokes(control); FocusedEditor.trailing = " "; control.handle(.space)
        precondition(FocusedEditor.writes == 0)
        control.handle(.manual)
        precondition(FocusedEditor.text == "привет" && layouts.active == "ru" && control.canUndo)
        control.inputSourceChanged() // Notification of our own switch.
        precondition(control.undo() && FocusedEditor.text == "ghbdtn" && layouts.active == "en" && !control.canUndo)
        precondition(control.toggleCurrentWord() && FocusedEditor.text == "привет" && layouts.active == "ru")
        control.handle(.manual)
        precondition(FocusedEditor.text == "ghbdtn" && layouts.active == "en")

        (control, layouts) = make(true)
        strokes(control); FocusedEditor.trailing = " "; control.handle(.space)
        precondition(FocusedEditor.writes == 1 && control.canUndo)
        control.handle(.manual)
        precondition(FocusedEditor.text == "ghbdtn" && !control.canUndo)
        control.handle(.typed)
        precondition(!control.undo())

        (control, layouts) = make(true)
        strokes(control); control.handle(.space); FocusedEditor.trailing = " "; waitForRetry()
        precondition(FocusedEditor.writes == 1)
        layouts.active = "en"; control.inputSourceChanged()
        precondition(!control.undo())

        (control, layouts) = make(true)
        strokes(control); control.handle(.space); control.handle(.typed); FocusedEditor.trailing = " "; waitForRetry()
        precondition(FocusedEditor.writes == 0)
        control.handle(.navigate); strokes(control); control.handle(.space)
        precondition(FocusedEditor.writes == 0)
        FocusedEditor.start = 12; FocusedEditor.caret = 12
        strokes(control); control.handle(.space)
        precondition(FocusedEditor.writes == 1)

        (control, layouts) = make(true)
        strokes(control); control.handle(.space)
        FocusedEditor.field = AXUIElementCreateApplication(1); FocusedEditor.trailing = " "; waitForRetry()
        precondition(FocusedEditor.writes == 0 && layouts.active == "en")
        (control, layouts) = make(true)
        FocusedEditor.caret = 42 // Earlier word of the same length is still visible.
        strokes(control); FocusedEditor.trailing = " "; control.handle(.space); waitForRetry()
        precondition(FocusedEditor.writes == 0 && layouts.active == "en")
        (control, layouts) = make(false)
        layouts.unavailable = "ru"; precondition(!control.toggleCurrentWord() && FocusedEditor.writes == 0)
        layouts.unavailable = nil; FocusedEditor.failWrite = true
        precondition(!control.toggleCurrentWord() && layouts.active == "en" && FocusedEditor.writes == 0)
        FocusedEditor.failWrite = false; precondition(control.toggleCurrentWord())
        FocusedEditor.text = "changed independently"
        precondition(!control.undo() && layouts.active == "ru" && FocusedEditor.writes == 1)

        (control, layouts) = make(false)
        FocusedEditor.selected = true
        precondition(control.toggleCurrentWord() && FocusedEditor.text == "привет")
        FocusedEditor.text = "руддщ"; FocusedEditor.start = 66 // Stale inverse, new word selected.
        precondition(control.toggleCurrentWord() && FocusedEditor.text == "hello" && layouts.active == "en")
        precondition(control.manualStatus == "Cycled the selected text" && FocusedEditor.writes == 2)
        FocusedEditor.text = "two words"
        precondition(!control.toggleCurrentWord() && control.manualStatus?.contains("mechanical") == true)

        (control, layouts) = make(false)
        layouts.active = "ru"; control.inputSourceChanged()
        FocusedEditor.text = "руддщ"
        precondition(control.toggleCurrentWord() && layouts.active == "en" && FocusedEditor.text == "hello")
        FocusedEditor.trailing = " "; control.handle(.space)
        precondition(control.undo() && FocusedEditor.text == "руддщ" && layouts.active == "ru" && FocusedEditor.trailing == " ")
        precondition(control.toggleCurrentWord() && FocusedEditor.text == "hello" && layouts.active == "en")

        (control, layouts) = make(false)
        SublimeBridge.isFrontmost = true
        var focused = SublimeFocus(); focused.caret = 6
        SublimeBridge.displayed = SublimeWord(focus: focused, text: "ghbdtn", trailing: "")
        precondition(control.toggleCurrentWord() && SublimeBridge.displayed?.text == "привет" && FocusedEditor.writes == 0)
        precondition(control.undo() && SublimeBridge.displayed?.text == "ghbdtn" && layouts.active == "en")
        precondition(control.toggleCurrentWord() && SublimeBridge.displayed?.text == "привет")

        (control, layouts) = make(true); SublimeBridge.isFrontmost = true
        SublimeBridge.displayed = SublimeWord(focus: SublimeFocus(), text: "", trailing: "")
        strokes(control)
        var completed = SublimeFocus(); completed.caret = 7; completed.anchor = 7; completed.revision += 7
        SublimeBridge.displayed = SublimeWord(focus: completed, text: "ghbdtn", trailing: " ")
        control.handle(.space)
        precondition(SublimeBridge.displayed?.text == "привет" && layouts.active == "ru" && FocusedEditor.writes == 0)
        var moved = SublimeBridge.displayed!; moved.focus.view += 1
        SublimeBridge.displayed = moved
        precondition(!control.undo() && control.manualStatus?.contains("changed") == true)

        (control, layouts) = make(false)
        SublimeBridge.isFrontmost = true
        precondition(!control.toggleCurrentWord() && control.manualStatus?.contains("Sublime") == true)
        precondition(FocusedEditor.writes == 0 && layouts.active == "en")

        let localEvent = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
        precondition(!KeyboardMonitor.isOwnKeyboardEvent(.keyDown, localEvent))
        localEvent.setIntegerValueField(.eventSourceUserData, value: FocusedEditor.ownEventTag)
        precondition(KeyboardMonitor.isOwnKeyboardEvent(.keyDown, localEvent))
        precondition(KeyboardMonitor.isOwnKeyboardEvent(.keyUp, localEvent))
        precondition(!KeyboardMonitor.isOwnKeyboardEvent(.leftMouseDown, localEvent))

        (control, layouts) = make(false)
        FocusedEditor.delayReadback = true
        precondition(control.toggleCurrentWord() && !control.canUndo && control.manualStatus?.contains("Waiting") == true)
        precondition(control.toggleCurrentWord() && FocusedEditor.writes == 1) // Single outstanding write.
        FocusedEditor.finish?()
        precondition(control.canUndo && control.manualStatus == "Cycled the last word")
        (control, layouts) = make(false)
        FocusedEditor.delayReadback = true; FocusedEditor.rejectReadback = true
        precondition(control.toggleCurrentWord() && layouts.active == "ru")
        FocusedEditor.finish?()
        precondition(!control.canUndo && layouts.active == "ru" && control.manualStatus == "Posted; editor did not acknowledge")
        (control, layouts) = make(false)
        FocusedEditor.delayWrite = true
        precondition(control.toggleCurrentWord())
        control.noteRealInput() // Tap ingress before the main queue handles a subsequent key.
        FocusedEditor.finish?()
        precondition(FocusedEditor.writes == 0 && !control.canUndo && layouts.active == "ru")
        (control, layouts) = make(false)
        FocusedEditor.delayReadback = true
        precondition(control.toggleCurrentWord())
        control.noteRealInput(); control.handle(.typed); FocusedEditor.finish?()
        precondition(FocusedEditor.writes == 1 && !control.canUndo && layouts.active == "ru")
        precondition(control.manualStatus?.contains("newer input") == true)

        (control, layouts) = make(true)
        control.isLearnedExclusion = { $0 == "ghbdtn" || $0 == "ghcr" }
        strokes(control); FocusedEditor.trailing = " "; control.handle(.space)
        precondition(FocusedEditor.writes == 0)
        precondition(control.toggleCurrentWord() && layouts.active == "ru" && FocusedEditor.text == "привет")
        precondition(control.undo()); control.contextChanged()
        FocusedEditor.trailing = ""; FocusedEditor.text = "ghcr"; FocusedEditor.selected = true
        precondition(control.toggleCurrentWord() && FocusedEditor.text == "прск" && control.canKeepForcedWord)
        precondition(control.currentForcedWordForExclusion() == "прск")
        var learned = [String]()
        control.onKeptManualWord = { learned.append($0) }
        control.handle(.typed) // A letter typed over an existing selection must never teach a word.
        precondition(learned.isEmpty && !control.canKeepForcedWord)

        (control, layouts) = make(false)
        FocusedEditor.selected = true; FocusedEditor.collapseAfterWrite = true
        control.onKeptManualWord = { learned.append($0) }
        precondition(control.toggleCurrentWord() && control.currentForcedWordForExclusion() == "привет")
        FocusedEditor.trailing = " "; control.handle(.space)
        precondition(learned.isEmpty)
        FocusedEditor.nextLetterKept = true; control.handle(.typed)
        precondition(learned == ["привет"] && !control.canUndo && !control.canKeepForcedWord)

        (control, layouts) = make(false)
        FocusedEditor.selected = true; FocusedEditor.text = "hotel"
        control.configure(selected: ["en", "de"], automatic: false, enabled: true)
        precondition(control.toggleCurrentWord() && layouts.active == "de" && FocusedEditor.writes == 0)
        precondition(control.canKeepForcedWord && control.currentForcedWordForExclusion() == "hotel")
        precondition(control.undo() && layouts.active == "en" && FocusedEditor.writes == 0)

        // Production sequence: click an empty field, type the first full word, press Space.
        (control, layouts) = make(true)
        FocusedEditor.text = ""; FocusedEditor.start = 0; FocusedEditor.caret = 0; FocusedEditor.freshBoundary = true
        control.noteRealInput(); control.handle(.pointer)
        for key in "ghbdtn" {
            FocusedEditor.text.append(key); FocusedEditor.caret += 1; FocusedEditor.freshBoundary = false
            control.noteRealInput(); control.handle(.typed)
        }
        FocusedEditor.trailing = " "; control.noteRealInput(); control.handle(.space)
        precondition(FocusedEditor.text == "привет" && FocusedEditor.writtenStarts == [0] && layouts.active == "ru")

        // Some web controls expose the caret and the delivered word but omit document length.
        (control, layouts) = make(true)
        FocusedEditor.text = ""; FocusedEditor.start = 0; FocusedEditor.caret = 0; FocusedEditor.nextBoundary = false
        control.handle(.pointer)
        for key in "ghbdtn" {
            FocusedEditor.text.append(key); FocusedEditor.caret += 1; control.handle(.typed)
        }
        FocusedEditor.trailing = " "; control.handle(.space)
        precondition(FocusedEditor.writtenStarts == [0] && layouts.active == "ru")

        // Arrow into a fresh whitespace boundary is eligible, an existing token is not.
        (control, layouts) = make(true)
        FocusedEditor.caret = 19; FocusedEditor.start = 19; FocusedEditor.freshBoundary = true
        control.handle(.navigate); FocusedEditor.freshBoundary = false; strokes(control)
        FocusedEditor.trailing = " "; control.handle(.space)
        precondition(FocusedEditor.writtenStarts == [19])
        (control, layouts) = make(true)
        FocusedEditor.caret = 8; control.handle(.navigate); strokes(control)
        FocusedEditor.trailing = " "; control.handle(.space); waitForRetry()
        precondition(FocusedEditor.writes == 0 && layouts.active == "en")

        // AX initially omits the caret, then reports three or four delivered letters.
        (control, layouts) = make(true)
        FocusedEditor.caretUnavailable = true; control.handle(.typed)
        FocusedEditor.caretUnavailable = false; FocusedEditor.caret = FocusedEditor.start + 3
        for _ in 0..<5 { control.handle(.typed) }
        FocusedEditor.trailing = " "; control.handle(.space)
        precondition(FocusedEditor.writes == 1)

        // Two taps while Space is still in transit must advance twice once it arrives.
        (control, layouts) = make(true)
        control.configure(selected: ["en", "ru", "uk"], automatic: true, enabled: true)
        strokes(control); control.handle(.space)
        control.handle(.manual); control.handle(.manual)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(30)) { FocusedEditor.trailing = " " }
        waitForRetry()
        precondition(FocusedEditor.writes == 2 && FocusedEditor.text == "прівет" && layouts.active == "uk"
                     && control.manualStatus == "Cycled the last word")

        (control, layouts) = make(true)
        control.configure(selected: ["en", "ru", "uk"], automatic: true, enabled: true)
        strokes(control); control.handle(.space)
        control.handle(.manual); control.handle(.manual)
        waitForRetry()
        precondition(FocusedEditor.writes == 0)
        precondition(control.toggleCurrentWord() && layouts.active == "ru" && FocusedEditor.writes == 1)

        // New typing cancels the stale pending word. The next complete word is still corrected.
        (control, layouts) = make(true)
        strokes(control); control.handle(.space)
        FocusedEditor.start = 20; FocusedEditor.caret = 22
        for _ in 0..<6 { control.noteRealInput(); control.handle(.typed) }
        FocusedEditor.trailing = " "; control.noteRealInput(); control.handle(.space); waitForRetry()
        precondition(FocusedEditor.writtenStarts == [20] && layouts.active == "ru")

        // Both runs have six keys; the host is still reporting the *previous* word and Space.
        for previousSpace in [KeyboardAction.space, .supersededSpace] {
            (control, layouts) = make(true)
            strokes(control); control.handle(previousSpace)
            FocusedEditor.caret = 8; strokes(control)
            FocusedEditor.trailing = " "; control.handle(.space); waitForRetry()
            precondition(FocusedEditor.writes == 0 && layouts.active == "en")
        }

        // A solo Option during readback reverses the outstanding action once it is confirmed.
        (control, layouts) = make(true)
        FocusedEditor.delayReadback = true; strokes(control); FocusedEditor.trailing = " "; control.handle(.space)
        control.handle(.manual); FocusedEditor.delayReadback = false; FocusedEditor.finish?(); waitForRetry()
        precondition(FocusedEditor.writes == 2 && FocusedEditor.text == "ghbdtn" && layouts.active == "en")
        (control, layouts) = make(true)
        FocusedEditor.delayReadback = true; strokes(control); FocusedEditor.trailing = " "; control.handle(.space)
        control.handle(.manual); control.noteRealInput(); control.handle(.navigate)
        FocusedEditor.delayReadback = false; FocusedEditor.finish?(); waitForRetry()
        precondition(FocusedEditor.writes == 1 && !control.canUndo && layouts.active == "ru")

        // Multiword selections may be converted/reversed but are never persisted as exclusions.
        (control, layouts) = make(false)
        FocusedEditor.text = "ghbdtn ghbdtn\n"; FocusedEditor.selected = true
        precondition(control.toggleCurrentWord() && control.canUndo && !control.canKeepForcedWord)
        precondition(control.currentForcedWordForExclusion() == nil && control.undo())
        print("Controller and right-Option gesture fixtures passed")
    }
}
