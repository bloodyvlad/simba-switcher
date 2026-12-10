import AppKit
import ApplicationServices

private extension SublimeFocus {
    func sameEditor(as other: Self) -> Bool {
        pid == other.pid && instance == other.instance && window == other.window && view == other.view
    }
}

private enum CorrectionWord {
    case accessibility(EditorWord)
    case sublime(SublimeWord)

    enum WriteResult {
        case confirmed(CorrectionWord)
        case failed(reason: String, writeIssued: Bool)
    }

    static func manual() -> Self? {
        if SublimeBridge.isFrontmost { return SublimeBridge.word().map(Self.sublime) }
        return FocusedEditor.manualWord().map(Self.accessibility)
    }

    var text: String {
        switch self { case .accessibility(let word): return word.text; case .sublime(let word): return word.text }
    }

    var trailing: String {
        switch self { case .accessibility(let word): return word.trailing; case .sublime(let word): return word.trailing }
    }

    var hasSelection: Bool {
        switch self { case .accessibility(let word): return word.hasSelection; case .sublime(let word): return word.hasSelection }
    }

    private var start: Int {
        switch self { case .accessibility(let word): return word.start; case .sublime(let word): return word.start }
    }

    func follows(_ previous: TypingAnchor) -> Bool {
        guard let boundary = followingBoundary else { return false }
        return previous.sameOwner(as: boundary.owner) && previous.caret == start
    }

    func prepending(_ prefix: String) -> Self? {
        guard !hasSelection, prefix.utf16.count + text.utf16.count <= 96 else { return nil }
        switch self {
        case .accessibility(let word):
            return FocusedEditor.prepending(prefix, to: word).map(Self.accessibility)
        case .sublime(let word):
            guard word.start >= prefix.unicodeScalars.count else { return nil }
            let span = SublimeWord(focus: word.focus, start: word.start - prefix.unicodeScalars.count,
                                   text: prefix + word.text, trailing: word.trailing, nextIsBoundary: word.nextIsBoundary)
            return SublimeBridge.stillMatches(span) ? .sublime(span) : nil
        }
    }

    var followingBoundary: (owner: TypingAnchor, minimumStart: Int)? {
        guard !hasSelection, trailing == " " || trailing == "\u{00a0}" else { return nil }
        switch self {
        case .accessibility(let word):
            let length = word.text.utf16.count
            guard word.start >= 0, word.start < Int.max - length else { return nil }
            let caret = word.start + length + 1
            return (.accessibility(word.field, caret: caret, fresh: false), caret)
        case .sublime(let word): return (.sublime(word.focus), word.focus.caret)
        }
    }

    func stillMatches() -> Bool {
        switch self {
        case .accessibility(let word): return FocusedEditor.stillMatches(word)
        case .sublime(let word): return SublimeBridge.stillMatches(word)
        }
    }

    func currentCycleSpan() -> Self? {
        switch self {
        case .accessibility(let word): return FocusedEditor.currentCycleSpan(word).map(Self.accessibility)
        case .sublime: return stillMatches() ? self : nil
        }
    }

    func stillFocused() -> Bool {
        switch self {
        case .accessibility(let word): return FocusedEditor.focusIdentity().map { CFEqual($0, word.field) } ?? false
        case .sublime(let word):
            guard SublimeBridge.isFrontmost, let focus = SublimeBridge.focus() else { return false }
            return focus.sameEditor(as: word.focus)
        }
    }

    func replace(with text: String, isCurrent: @escaping () -> Bool, completion: @escaping (WriteResult) -> Void) {
        switch self {
        case .accessibility(let word):
            FocusedEditor.replace(word, with: text, isCurrent: isCurrent) { result in
                switch result {
                case .success(let updated): completion(.confirmed(.accessibility(updated)))
                case .failure(let error): completion(.failed(reason: error.description, writeIssued: error.writeIssued))
                }
            }
        case .sublime(let word):
            guard isCurrent() else { completion(.failed(reason: "Input changed before the edit", writeIssued: false)); return }
            if let updated = SublimeBridge.replace(word, with: text) {
                completion(.confirmed(.sublime(updated)))
            } else {
                // A lost IPC reply does not prove Sublime rejected the write.
                completion(.failed(reason: "Sublime did not confirm the replacement", writeIssued: true))
            }
        }
    }

    func afterSingleSpace() -> Self? {
        switch self {
        case .accessibility(let word): return FocusedEditor.afterSingleSpace(word).map(Self.accessibility)
        case .sublime(let old):
            guard !old.hasSelection, let new = SublimeBridge.word(allowSelection: false), !new.hasSelection,
                  new.focus.sameEditor(as: old.focus), old.focus.revision < Int.max, old.focus.caret < Int.max,
                  new.focus.revision == old.focus.revision + 1, new.focus.caret == old.focus.caret + 1,
                  new.start == old.start, new.text == old.text, new.trailing == old.trailing + " " else { return nil }
            return .sublime(new)
        }
    }

    func keptThroughNextLetter(afterNewSpace: Bool) -> Bool {
        switch self {
        case .accessibility(let word): return FocusedEditor.keptThroughNextLetter(word, afterNewSpace: afterNewSpace)
        case .sublime(let word): return SublimeBridge.keptThroughNextLetter(word, afterNewSpace: afterNewSpace)
        }
    }
}

private enum TypingAnchor {
    case accessibility(AXUIElement, caret: Int?, fresh: Bool)
    case sublime(SublimeFocus)

    var caret: Int? {
        switch self {
        case .accessibility(_, let caret, _): return caret
        case .sublime(let focus): return focus.anchor == focus.caret ? focus.caret : nil
        }
    }
    var fresh: Bool {
        switch self {
        case .accessibility(_, _, let fresh): return fresh
        case .sublime(let focus): return focus.freshBoundary == true
        }
    }

    static func current(checkBoundary: Bool = false) -> Self? {
        if SublimeBridge.isFrontmost { return SublimeBridge.focus().map(Self.sublime) }
        guard let field = FocusedEditor.focusIdentity() else { return nil }
        if checkBoundary, let caret = FocusedEditor.freshInsertionOffset(in: field) {
            return .accessibility(field, caret: caret, fresh: true)
        }
        return .accessibility(field, caret: FocusedEditor.insertionOffset(in: field), fresh: false)
    }

    func sameOwner(as other: Self) -> Bool {
        switch (self, other) {
        case (.accessibility(let a, _, _), .accessibility(let b, _, _)): return CFEqual(a, b)
        case (.sublime(let a), .sublime(let b)): return a.sameEditor(as: b)
        default: return false
        }
    }

    func refreshedCaret() -> Self? {
        guard let observed = Self.current(), sameOwner(as: observed), observed.caret != nil else { return nil }
        return observed
    }

    func documentWasShortened(past previous: Self) -> Bool {
        guard case let .accessibility(field, caret?, _) = self,
              let oldCaret = previous.caret, caret < oldCaret, sameOwner(as: previous),
              let length = FocusedEditor.documentLength(field) else { return false }
        return caret >= 0 && caret <= length && length < oldCaret
    }

    func completedWord(count: Int, later: Self?, navigated: Bool, destination: Self?, minimumStart: Int, afterArrowEdit: Bool) -> CorrectionWord? {
        let word: CorrectionWord, start: Int, nextBoundary: Bool
        switch self {
        case .accessibility(let owner, _, _):
            guard let snapshot = FocusedEditor.word(allowTrailingSpace: true, expectedFocus: owner) else { return nil }
            word = .accessibility(snapshot); start = snapshot.start; nextBoundary = snapshot.nextIsBoundary
        case .sublime(let owner):
            guard let snapshot = SublimeBridge.word(allowSelection: false), !snapshot.hasSelection,
                  snapshot.focus.sameEditor(as: owner) else { return nil }
            word = .sublime(snapshot); start = snapshot.start; nextBoundary = snapshot.nextIsBoundary == true
        }
        guard word.trailing == " " || word.trailing == "\u{00a0}", word.text.count == count,
              !afterArrowEdit || nextBoundary else { return nil }
        // Replayable layout keys are single UTF-16 units. The host may already
        // have delivered several keys when our main-loop observation runs.
        let length = word.text.utf16.count
        guard start >= minimumStart, start < Int.max - length else { return nil }
        let typedRange = start...(start + length)
        let origin = destination.flatMap { sameOwner(as: $0) ? $0 : nil }
        let freshStart = origin?.fresh == true && origin?.caret == start
        let laterCaret = later.flatMap { sameOwner(as: $0) ? $0.caret : nil }
        guard freshStart || caret.map(typedRange.contains) == true || laterCaret.map(typedRange.contains) == true else { return nil }
        if navigated && !freshStart {
            // An arrow into existing text reserves that token for the user.
            guard nextBoundary else { return nil }
            if let origin, !origin.fresh, origin.caret.map(typedRange.contains) == true { return nil }
        }
        return word
    }
}

/// The last reversible edit and a short-lived ambiguous abbreviation stay in
/// memory only. Nothing in this controller persists text.
final class CorrectionController {
    private enum ChangeResult: Equatable {
        case changed, pending, confirmedAfterInput, stale, layoutUnavailable
        case failed(String)
    }
    private struct LayoutCycle {
        let original: String
        // The original keyboard is first. Rotating this ring does not change its traversal.
        let order: [InputLayout]
        let fromSelection: Bool
        var automaticResult: (layout: String, text: String)?
        var status: String { fromSelection ? "Cycled the selected text" : "Cycled the last word" }
    }

    private enum EditOrigin { case automatic, manual, rejectedAutomatic }

    private struct Receipt {
        var displayed: CorrectionWord
        let displayedLayout: String
        let restoreText: String
        let restoreLayout: String
        let isUndo: Bool
        let origin: EditOrigin
        let cycle: LayoutCycle?
        var awaitingSpace = false
        var spaceVerified: Bool { displayed.trailing == " " || displayed.trailing == "\u{00a0}" }

        func currentWord() -> CorrectionWord? {
            if awaitingSpace { return displayed.afterSingleSpace() }
            if cycle?.fromSelection == true && !spaceVerified { return displayed.currentCycleSpan() }
            return displayed.stillMatches() ? displayed : nil
        }

        var learnable: Bool {
            guard Self.isToken(displayed.text), Self.isToken(restoreText) else { return false }
            switch origin {
            case .automatic: return false
            case .rejectedAutomatic: return true
            case .manual:
                guard isUndo, let cycle else { return false }
                if let automatic = cycle.automaticResult {
                    return displayedLayout != automatic.layout || displayed.text != automatic.text
                }
                return displayedLayout != cycle.order.first?.id
            }
        }
        private static func isToken(_ text: String) -> Bool {
            !text.isEmpty && text.utf16.count <= 96 && !text.unicodeScalars.contains {
                CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
            }
        }
    }
    private struct SpaceCandidate {
        let version: UInt64, stamp: UInt64
        let owner: TypingAnchor, source: InputLayout, count: Int
        let minimumStart: Int
        var later: TypingAnchor?
        let navigated: Bool, destination: TypingAnchor?, afterArrowEdit: Bool
        var manual = false
    }

    private let layouts: NativeLayouts
    private var selected = Set<String>()
    private var automatic = false
    private var enabled = false
    private var receipt: Receipt?
    private var generation: UInt64 = 0
    private var inputStamp: UInt64 = 0
    private var writeInFlight = false
    private enum PendingAction { case toggle, undo }
    private var pendingActions: [PendingAction] = []
    private var observedLayout: String?
    private var anchor: TypingAnchor?
    private var laterAnchor: TypingAnchor?
    private var typedCount = 0
    private var navigated = false
    private var afterLeftArrow = false
    private var destination: TypingAnchor?
    // The next token cannot begin inside the previous one, even while AX
    // still shows that earlier word and its delimiter after rapid typing.
    private var previousBoundary: (owner: TypingAnchor, minimumStart: Int)?
    private var pendingSpace: SpaceCandidate?
    private struct AmbiguousAbbreviation {
        let original: String, source: String
        let boundary: TypingAnchor
        var connector: String?
    }
    private var ambiguous: AmbiguousAbbreviation?
    private static let conjunctions: Set<String> = [
        "&", "и", "і", "й", "та", "чи", "или", "або", "and", "or", "und", "oder", "et", "ou",
        "i", "lub", "oraz", "e", "o", "y", "u", "en", "of", "og", "och", "ve", "ya", "και", "ή"
    ]
    private(set) var manualStatus: String?
    var onKeptManualWord: ((String) -> Void)?
    var isLearnedExclusion: ((String) -> Bool)?
    var overrideForWord: (String) -> (text: String, layout: String)? = { _ in nil }
    var skipAfterLeftArrow = true
    var shouldLearnManualWords: () -> Bool = { true }
    var isCurrentApp: () -> Bool = { true }
    private var hasActiveEditor: Bool { enabled && isCurrentApp() }

    init(layouts: NativeLayouts) { self.layouts = layouts }

    var canUndo: Bool { enabled && receipt?.isUndo == true }
    var canKeepForcedWord: Bool {
        guard enabled, !writeInFlight, let old = receipt else { return false }
        return old.learnable
    }

    /// Called from the explicit keep action, never while populating a menu.
    func currentForcedWordForExclusion() -> String? {
        guard hasActiveEditor, canKeepForcedWord, let old = receipt,
              layouts.current()?.id == old.displayedLayout else { return nil }
        let word = old.awaitingSpace ? old.displayed.afterSingleSpace() : old.displayed
        guard let word, word.stillMatches() else { return nil }
        let core = WordPunctuation(word.text).core
        return core.isEmpty ? nil : String(core)
    }

    /// Called synchronously at event ingress. All AX work stays off the tap.
    func noteRealInput() { inputStamp &+= 1 }

    func configure(selected: Set<String>, automatic: Bool, enabled: Bool, focusChanged: Bool = false) {
        guard focusChanged || selected != self.selected || automatic != self.automatic || enabled != self.enabled else { return }
        self.selected = selected
        self.automatic = automatic
        self.enabled = enabled
        contextChanged()
    }

    func contextChanged() {
        ambiguous = nil
        generation &+= 1
        receipt = nil
        anchor = nil
        laterAnchor = nil
        typedCount = 0
        navigated = false
        afterLeftArrow = false
        destination = nil
        previousBoundary = nil
        pendingSpace = nil
        pendingActions.removeAll()
        observedLayout = nil
        guard hasActiveEditor else { return }
        layouts.observeCurrent()
        observedLayout = layouts.current()?.id
        guard automatic else { return }
        if !SublimeBridge.isFrontmost { FocusedEditor.prepareFrontmostApplication() }
        if let initial = TypingAnchor.current(checkBoundary: true), initial.fresh {
            destination = initial
        }
    }

    func inputSourceChanged() {
        // TIS also notifies for our own switch. That change was already recorded.
        guard hasActiveEditor else { return }
        layouts.observeCurrent()
        if layouts.current()?.id != observedLayout { contextChanged() }
    }

    func handle(_ event: KeyboardAction) {
        if event != .typed && event != .space { ambiguous = nil }
        if event == .manual { toggleCurrentWord(); return }
        guard enabled else { return }
        generation &+= 1
        pendingActions.removeAll()
        pendingSpace = nil
        let previous = receipt
        receipt = nil
        switch event {
        case .typed:
            if let old = previous, old.learnable, old.spaceVerified || old.awaitingSpace, shouldLearnManualWords() {
                learnIfKept(old, version: generation, stamp: inputStamp, attempt: 0)
            }
            guard automatic else { return }
            // A two-key word has no third key at which to recover a lagging caret.
            // Keep the third sample only when the first two showed no movement.
            if anchor?.caret == nil || typedCount == 1 || (typedCount == 2 && laterAnchor?.caret == anchor?.caret) {
                if let observed = TypingAnchor.current(checkBoundary: navigated && typedCount == 0) {
                    if let old = anchor, !old.sameOwner(as: observed) {
                        typedCount = 0; anchor = nil; laterAnchor = nil; destination = nil
                    }
                    // A chat can clear its composer without changing focus. If its old
                    // caret no longer fits in the document, this is a new typing run.
                    if let old = previousBoundary, observed.documentWasShortened(past: old.owner) {
                        previousBoundary = nil; ambiguous = nil; destination = nil
                        anchor = nil; laterAnchor = nil
                    }
                    if observed.fresh && typedCount == 0 { destination = observed }
                    if anchor?.caret == nil { anchor = observed } else { laterAnchor = observed }
                }
            }
            typedCount = min(97, typedCount + 1)
            if typedCount == 1, anchor?.caret == nil, let owner = anchor ?? (destination?.fresh == true ? destination : nil) {
                let version = generation, stamp = inputStamp
                // There may be no second key before Space. Sample the same
                // field after the editor has had one turn to deliver the glyph.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == version, self.inputStamp == stamp, self.hasActiveEditor,
                          let observed = owner.refreshedCaret() else { return }
                    self.laterAnchor = observed
                }
            }
        case .space, .supersededSpace:
            let count = typedCount, later = laterAnchor, moved = navigated, prior = destination
            if count == 0 || count > 96 { ambiguous = nil }
            // A solitary key with no identifiable field cannot authorize a
            // lookup in whichever editor happens to be focused when Space lands.
            let owner = anchor ?? later ?? (count == 1 && prior?.fresh != true ? nil : prior)
            let arrowEdit = afterLeftArrow
            afterLeftArrow = false
            let shouldCheck = automatic && (1...96).contains(count) && !(arrowEdit && skipAfterLeftArrow)
            var minimumStart = 0
            if let owner {
                if let old = previousBoundary, owner.sameOwner(as: old.owner) { minimumStart = old.minimumStart }
                if count > 0, let caret = owner.caret ?? later?.caret, caret >= 0, caret < Int.max {
                    if caret + 1 > minimumStart {
                        previousBoundary = (owner: owner, minimumStart: caret + 1)
                    }
                }
            }
            typedCount = 0; anchor = nil; laterAnchor = nil; navigated = false; destination = nil
            if var old = previous, !old.awaitingSpace, old.displayed.trailing.isEmpty,
               event == .space || (old.learnable && shouldLearnManualWords()) {
                // The next event verifies the word, Space and caret together.
                // Hosts can deliver Space and the next letter in the same frame.
                old.awaitingSpace = true; receipt = old
                return
            }
            guard event == .space, shouldCheck, let owner, let source = layouts.current(), selected.contains(source.id) else { return }
            pendingSpace = SpaceCandidate(version: generation, stamp: inputStamp, owner: owner, source: source,
                                          count: count, minimumStart: minimumStart, later: later, navigated: moved, destination: prior, afterArrowEdit: arrowEdit)
            checkSpace(generation, attempt: 0)
        case .leftArrow where typedCount > 0, .rightArrow where afterLeftArrow:
            // Retain the original field, caret range and physical count. If the
            // option allows checking, Space must still confirm this entire word.
            afterLeftArrow = true
        case .boundary, .navigate, .pointer, .unsettledNavigation, .leftArrow, .rightArrow:
            afterLeftArrow = false
            typedCount = 0; anchor = nil; laterAnchor = nil
            previousBoundary = nil
            navigated = event == .navigate || event == .unsettledNavigation || event == .leftArrow || event == .rightArrow
            destination = automatic && (event == .pointer || event == .navigate) ? TypingAnchor.current(checkBoundary: true) : nil
        case .manual: break
        }
    }

    private func learnIfKept(_ old: Receipt, version: UInt64, stamp: UInt64, attempt: Int) {
        guard generation == version, inputStamp == stamp, hasActiveEditor, shouldLearnManualWords(),
              layouts.current()?.id == old.displayedLayout else { return }
        if old.displayed.keptThroughNextLetter(afterNewSpace: old.awaitingSpace) {
            let core = WordPunctuation(old.displayed.text).core
            if !core.isEmpty { onKeptManualWord?(String(core)) }
        } else if attempt < 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(attempt == 0 ? 12 : 24)) { [weak self] in
                self?.learnIfKept(old, version: version, stamp: stamp, attempt: attempt + 1)
            }
        }
    }

    private func checkSpace(_ version: UInt64, attempt: Int) {
        guard var pending = pendingSpace, version == pending.version, version == generation,
              pending.stamp == inputStamp, hasActiveEditor, automatic, layouts.current()?.id == pending.source.id else { return }
        if !writeInFlight, let word = pending.owner.completedWord(count: pending.count, later: pending.later, navigated: pending.navigated,
                                                                 destination: pending.destination, minimumStart: pending.minimumStart,
                                                                 afterArrowEdit: pending.afterArrowEdit) {
            pendingSpace = nil
            previousBoundary = word.followingBoundary
            if !correct(word, source: pending.source, manual: pending.manual) { pendingActions.removeAll() }
            return
        }
        // Immediate first attempt. Poll a lagging host without delaying a ready
        // editor. A later physical key permanently invalidates this candidate.
        let waits = [6, 12, 24, 48]
        guard attempt < waits.count else {
            pendingSpace = nil
            pendingActions.removeAll()
            if pending.manual { manualStatus = "The editor did not confirm this word and Space" }
            return
        }
        if pending.count == 1, pending.later == nil, attempt < 2, let observed = pending.owner.refreshedCaret(),
           observed.caret != pending.owner.caret {
            pending.later = observed
            pendingSpace = pending
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(waits[attempt])) { [weak self] in
            self?.checkSpace(version, attempt: attempt + 1)
        }
    }

    @discardableResult func toggleCurrentWord() -> Bool {
        ambiguous = nil
        manualStatus = nil
        guard hasActiveEditor else { manualStatus = "Correction is disabled here"; return false }
        if writeInFlight || !pendingActions.isEmpty { return waitingForConfirmation(.toggle) }
        if var pending = pendingSpace, pending.version == generation, pending.stamp == inputStamp,
           CorrectionWord.manual()?.hasSelection != true {
            if pending.manual { return waitingForConfirmation(.toggle) }
            pending.manual = true
            pendingSpace = pending
            manualStatus = "Waiting for the editor to deliver Space"
            return true
        }
        generation &+= 1
        pendingSpace = nil
        typedCount = 0; anchor = nil; laterAnchor = nil
        if let old = receipt {
            let result = act(.toggle, on: old)
            if result != .stale { return result == .changed || result == .pending || result == .confirmedAfterInput }
            receipt = nil
            // No write was attempted. Honor the new selection on this tap.
        }
        guard let source = layouts.current(), selected.contains(source.id) else {
            manualStatus = "Current input source is outside the selected layouts"; return false
        }
        guard let word = CorrectionWord.manual() else {
            manualStatus = SublimeBridge.isFrontmost ? "Sublime did not expose an editable word or selection"
                : "Accessibility did not expose an editable word or selection"
            return false
        }
        return correct(word, source: source, manual: true)
    }

    @discardableResult func undo() -> Bool {
        manualStatus = nil
        guard hasActiveEditor else { manualStatus = "Correction is disabled here"; return false }
        if writeInFlight || !pendingActions.isEmpty { return waitingForConfirmation(.undo) }
        guard let old = receipt, old.isUndo else { manualStatus = "No current correction to undo"; return false }
        generation &+= 1
        let message = "Restored the original word"
        return report(reverse(old, success: message), success: message)
    }

    private func waitingForConfirmation(_ action: PendingAction) -> Bool {
        pendingActions.append(action)
        manualStatus = "Waiting for the editor to confirm the previous change"
        return true
    }

    private func correct(_ word: CorrectionWord, source: InputLayout, manual: Bool) -> Bool {
        let prior = ambiguous
        ambiguous = nil
        if manual {
            let order = word.hasSelection ? layouts.selectionCycle(from: source, selected: selected)
                : layouts.lastWordCycle(from: source, selected: selected)
            guard order.count >= 2 else { manualStatus = "Choose at least two available layouts"; return false }
            let cycle = LayoutCycle(original: word.text, order: order, fromSelection: word.hasSelection)
            return report(advance(word, from: source.id, cycle: cycle, success: cycle.status), success: cycle.status)
        }
        let edges = WordPunctuation(word.text)
        let core = String(edges.core)
        if isLearnedExclusion?(word.text) == true || (edges.hasEdges && !core.isEmpty && isLearnedExclusion?(core) == true) {
            return false
        }

        let replacement: (text: String, layout: String)?
        if let exact = overrideForWord(word.text) {
            replacement = exact
        } else if edges.hasEdges, !core.isEmpty, let override = overrideForWord(core) {
            replacement = layouts.wrappingOverride(override.text, in: edges, from: source, to: override.layout,
                                                   selected: selected, manual: false).map { ($0, override.layout) }
        } else {
            if let result = checkAbbreviation(word, core: core, source: source, prior: prior) {
                return result
            }
            replacement = layouts.decide(word: word.text, source: source, selected: selected,
                                         manual: false, isExcluded: isLearnedExclusion).map { ($0.text, $0.layout.id) }
        }
        guard let replacement, selected.contains(replacement.layout), (1...96).contains(replacement.text.utf16.count),
              !replacement.text.contains(where: { $0.isWhitespace }),
              replacement.layout != source.id || !replacement.text.utf16.elementsEqual(word.text.utf16) else { return false }
        let result = change(word, from: source.id, to: replacement.layout, text: replacement.text,
                            undoable: true, origin: .automatic, manualSuccess: nil)
        return result == .changed || result == .pending
    }

    // A conflicting reading never starts a speculative edit. Only another
    // verified abbreviation on the same layout can confirm it, across at
    // most one conjunction, with both endpoints still in the same field.
    private func checkAbbreviation(_ word: CorrectionWord, core: String, source: InputLayout,
                                   prior: AmbiguousAbbreviation?) -> Bool? {
        guard let boundary = word.followingBoundary?.owner else { return nil }
        let previous = prior.flatMap { $0.source == source.id && word.follows($0.boundary) ? $0 : nil }
        if let previous, previous.connector == nil, Self.conjunctions.contains(word.text) {
            ambiguous = AmbiguousAbbreviation(original: previous.original, source: source.id,
                                               boundary: boundary, connector: word.text)
            return false
        }
        guard core.first?.isUppercase == true, core.count >= 2, core.allSatisfy(\.isUppercase),
              let candidate = layouts.abbreviationCandidate(word: word.text, source: source, selected: selected)
        else { return nil }
        if candidate.ambiguous {
            guard core == word.text, core.utf16.count <= 16 else { return false }
            ambiguous = AmbiguousAbbreviation(original: core, source: source.id, boundary: boundary)
            let version = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self, self.ambiguityVersion == version else { return }
                self.ambiguous = nil
            }
            ambiguityVersion = version
            return false
        }
        guard let previous, isLearnedExclusion?(previous.original) != true,
              overrideForWord(previous.original) == nil,
              let first = layouts.abbreviationCandidate(word: previous.original, source: source, selected: selected),
              first.ambiguous, first.layout == candidate.layout, first.layout != source,
              let joined = word.prepending(previous.original + " " + (previous.connector.map { $0 + " " } ?? "")) else {
            return nil
        }
        let middle = joined.text.dropFirst(previous.original.count).dropLast(word.text.count)
        let text = first.text + middle + candidate.text
        guard text.utf16.count <= 96 else { return nil }
        let result = change(joined, from: source.id, to: candidate.layout.id, text: text,
                            undoable: true, origin: .automatic, manualSuccess: nil)
        return result == .changed || result == .pending
    }
    private var ambiguityVersion: UInt64 = 0

    private func advance(_ word: CorrectionWord, from id: String, cycle: LayoutCycle, success: String,
                         rejectingAutomatic: Bool = false) -> ChangeResult {
        guard let index = cycle.order.firstIndex(where: { $0.id == id }) else { return .layoutUnavailable }
        let target = cycle.order[(index + 1) % cycle.order.count]
        let text: String
        if let saved = cycle.automaticResult, target.id == saved.layout {
            text = saved.text
        } else if !cycle.fromSelection && target == cycle.order.first {
            text = cycle.original
        } else if let rendered = layouts.convertSelection(word: cycle.original, in: cycle.order, to: target) {
            text = rendered
        } else {
            return .failed("The text could not be converted mechanically")
        }
        return change(word, from: id, to: target.id, text: text, undoable: !rejectingAutomatic,
                      origin: rejectingAutomatic ? .rejectedAutomatic : .manual,
                      manualSuccess: success, cycle: cycle)
    }

    // Keep both exact spellings of an automatic correction, including overrides.
    // For all other layouts, reinterpret the keys from the user's original word.
    private func cycleForAutomaticEdit(_ old: Receipt) -> LayoutCycle? {
        guard let active = layouts.current(), active.id == old.displayedLayout else { return nil }
        let order = layouts.lastWordCycle(from: active, selected: selected, previous: old.restoreLayout)
        let originalLayout = old.isUndo ? old.restoreLayout : old.displayedLayout
        guard order.count >= 2, old.displayedLayout == old.restoreLayout || order[1].id == old.restoreLayout,
              let origin = order.firstIndex(where: { $0.id == originalLayout }) else { return nil }
        return LayoutCycle(original: old.isUndo ? old.restoreText : old.displayed.text,
                           order: Array(order[origin...]) + order[..<origin], fromSelection: false,
                           automaticResult: old.isUndo ? (old.displayedLayout, old.displayed.text) : (old.restoreLayout, old.restoreText))
    }

    // A queued gesture applies only to the same confirmed span. A fresh gesture
    // can start another word or selection when the old span has gone stale.
    private func act(_ action: PendingAction, on old: Receipt) -> ChangeResult {
        if action == .undo || (old.cycle == nil && !old.displayed.hasSelection && old.displayed.text.contains(where: \.isWhitespace)) {
            let message = "Restored the original word"
            let result = reverse(old, success: message)
            _ = report(result, success: message)
            return result
        }
        guard let word = old.currentWord(), let cycle = old.cycle ?? cycleForAutomaticEdit(old) else { return .stale }
        let restoringAutomatic = old.cycle == nil && old.isUndo
        let message = restoringAutomatic ? "Restored the original word" : cycle.status
        let result: ChangeResult
        if restoringAutomatic, old.displayedLayout == old.restoreLayout {
            // An override can correct a spelling without changing input sources.
            result = change(word, from: old.displayedLayout, to: old.restoreLayout, text: old.restoreText,
                            undoable: false, origin: .rejectedAutomatic, manualSuccess: message, cycle: cycle)
        } else {
            result = advance(word, from: old.displayedLayout, cycle: cycle, success: message, rejectingAutomatic: restoringAutomatic)
        }
        _ = report(result, success: message)
        return result
    }

    private func resumePendingActions() {
        guard !pendingActions.isEmpty else { return }
        let version = generation, stamp = inputStamp
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == version, self.inputStamp == stamp, self.hasActiveEditor,
                  !self.pendingActions.isEmpty, let current = self.receipt else { return }
            let action = self.pendingActions.removeFirst()
            if action == .undo && !current.isUndo { self.resumePendingActions(); return }
            self.generation &+= 1
            let result = self.act(action, on: current)
            if result != .changed && result != .pending {
                self.pendingActions.removeAll()
                if result == .stale { self.receipt = nil }
            }
        }
    }

    private func report(_ result: ChangeResult, success: String) -> Bool {
        switch result {
        case .changed: manualStatus = success
        case .confirmedAfterInput: manualStatus = "Edit confirmed; newer input cleared Undo"
        case .pending: manualStatus = "Waiting for the editor to confirm the replacement"
        case .stale: manualStatus = "The word, selection, focus, or layout changed"
        case .layoutUnavailable: manualStatus = "The requested input source could not be selected"
        case .failed(let reason): manualStatus = reason
        }
        return result == .changed || result == .pending || result == .confirmedAfterInput
    }

    private func reverse(_ old: Receipt, success: String) -> ChangeResult {
        receipt = nil
        guard let candidate = old.currentWord() else { return .stale }
        return change(candidate, from: old.displayedLayout, to: old.restoreLayout, text: old.restoreText,
                      undoable: !old.isUndo, origin: old.origin == .automatic ? .rejectedAutomatic : .manual, manualSuccess: success,
                      cycle: old.cycle)
    }

    private func change(_ word: CorrectionWord, from: String, to: String, text: String,
                        undoable: Bool, origin: EditOrigin, manualSuccess: String?, cycle: LayoutCycle? = nil) -> ChangeResult {
        if writeInFlight { return .pending }
        guard hasActiveEditor, selected.contains(from), selected.contains(to) else { return .layoutUnavailable }
        guard layouts.current()?.id == from, word.stillMatches() else { return .stale }
        let version = generation, stamp = inputStamp
        if from != to {
            guard layouts.select(to) else { return .layoutUnavailable }
        }
        observedLayout = to
        if word.text.utf16.elementsEqual(text.utf16) {
            // An already-correct spelling needs only a system input-source change.
            // Leave the text, selection, trailing spaces and editor undo stack untouched.
            guard generation == version, inputStamp == stamp, hasActiveEditor, word.stillMatches() else {
                if generation == version, inputStamp == stamp, from != to, layouts.current()?.id == to,
                   word.stillFocused(), layouts.select(from) { observedLayout = from }
                return .failed("Selection changed during layout switching")
            }
            if let boundary = word.followingBoundary { previousBoundary = boundary }
            receipt = Receipt(displayed: word, displayedLayout: to, restoreText: word.text,
                              restoreLayout: from, isUndo: undoable, origin: origin, cycle: cycle)
            resumePendingActions()
            return .changed
        }
        let isCurrent = { [weak self] in
            guard let self else { return false }
            return self.generation == version && self.inputStamp == stamp && self.hasActiveEditor && self.layouts.current()?.id == to
        }
        var result = ChangeResult.pending
        writeInFlight = true
        word.replace(with: text, isCurrent: isCurrent) { [weak self] outcome in
            guard let self else { return }
            self.writeInFlight = false
            switch outcome {
            case .confirmed(let updated):
                if isCurrent() {
                    // Track the confirmed position of its preserved delimiter.
                    if let boundary = updated.followingBoundary { self.previousBoundary = boundary }
                    self.receipt = Receipt(displayed: updated, displayedLayout: to, restoreText: word.text,
                                           restoreLayout: from, isUndo: undoable, origin: origin, cycle: cycle)
                    result = .changed
                } else { result = .confirmedAfterInput }
            case .failed(let reason, let issued):
                // Do not move the user's input source after a possibly successful
                // write or after new input. Only pre-write failure can roll back.
                if !issued, from != to, isCurrent(), word.stillFocused(), self.layouts.select(from) {
                    self.observedLayout = from
                }
                result = .failed(reason)
            }
            if let message = manualSuccess { _ = self.report(result, success: message) }
            else if !self.pendingActions.isEmpty { _ = self.report(result, success: "Earlier correction confirmed") }
            if result == .changed { self.resumePendingActions() }
            else { self.pendingActions.removeAll() }
        }
        return result
    }
}
