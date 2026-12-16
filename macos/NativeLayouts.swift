import AppKit
import Carbon

struct InputLayout: Hashable {
    let id: String
    let name: String
    let language: String
}

private let languageBits: [String: UInt32] = ["en": 1, "es": 2, "de": 4, "uk": 8, "ru": 16, "pl": 32, "fr": 64, "pt": 128]

private func sourceString(_ source: TISInputSource, _ key: CFString) -> String? {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
    return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
}

/// The native text editor supplies displayed text, so only invert unambiguous
/// strokes on the main typing rows. Accent keys may either print a letter
/// directly or compose it with a second keystroke.
private struct KeyTable {
    var output = [Character?](repeating: nil, count: 512)
    var reverse: [Character: [Int]] = [:]
    private var optionReverse: [Character: [Int]] = [:]
    private var combinations: [Int: [Int: Character]] = [:]
    private var combinationReverse: [Character: [[Int]]] = [:]
    private(set) var accentOptionKeys = Set<Int>()

    init?(_ source: TISInputSource, keyboardType: UInt32, language: String) {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard CFDataGetLength(data) >= MemoryLayout<UCKeyboardLayout>.size,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        let accents: String
        switch language {
        case "pl": accents = "ąćęłńóśźż"
        case "fr": accents = "àâæçéèêëîïôœùûüÿ"
        case "pt": accents = "áàâãçéêíóôõúü"
        case "es": accents = "áéíñóúü"
        case "de": accents = "äöüß"
        default: accents = ""
        }
        let accentLetters = Set(accents + accents.uppercased())
        let flags = [0, shiftKey, optionKey, shiftKey | optionKey]
        func translate(_ stroke: Int, state: inout UInt32) -> String? {
            var units = [UniChar](repeating: 0, count: 8)
            var length = 0
            let status = UCKeyTranslate(layout, UInt16(stroke % 128), UInt16(kUCKeyActionDown),
                UInt32(flags[stroke / 128] >> 8), keyboardType, 0, &state, units.count, &length, &units)
            guard status == noErr else { return nil }
            return String(decoding: units.prefix(length), as: UTF16.self).precomposedStringWithCanonicalMapping
        }
        // The main typing rows, including grave (50), excluding Return (36).
        var deadKeys: [Int: UInt32] = [:]
        for code in Array(0...47) + [50] where code != 36 {
            for layer in flags.indices {
                let stroke = code + layer * 128
                var state: UInt32 = 0
                guard let value = translate(stroke, state: &state) else { continue }
                if state != 0 {
                    if layer < 2, !accents.isEmpty { deadKeys[stroke] = state }
                    continue
                }
                guard value.count == 1, let character = value.first,
                      !character.isWhitespace, !character.isNewline else { continue }
                output[stroke] = character
                if layer < 2 { reverse[character, default: []].append(stroke) }
                else { optionReverse[character, default: []].append(stroke) }
            }
        }
        for (deadStroke, initial) in deadKeys {
            for stroke in 0..<256 where output[stroke]?.isLetter == true {
                var state = initial
                guard let value = translate(stroke, state: &state),
                      value.count == 1, let letter = value.first, accentLetters.contains(letter) else { continue }
                combinations[deadStroke, default: [:]][stroke] = letter
                combinationReverse[letter, default: []].append([deadStroke, stroke])
            }
        }
        for (letter, keys) in optionReverse where accentLetters.contains(letter)
            && reverse[letter] == nil && combinationReverse[letter] == nil {
            accentOptionKeys.formUnion(keys)
        }
    }

    private func possibilities(_ character: Character, optionKeys: Set<Int>) -> [Int] {
        var keys = reverse[character] ?? []
        if !optionKeys.isEmpty, let modified = optionReverse[character] {
            keys.append(contentsOf: modified.filter(optionKeys.contains))
        }
        return keys
    }

    private func strokes(for letter: Character, optionKeys: Set<Int>) -> [Int]? {
        let keys = possibilities(letter, optionKeys: optionKeys)
        if keys.count == 1 { return keys }
        if keys.isEmpty, let pairs = combinationReverse[letter], pairs.count == 1 { return pairs[0] }
        return nil
    }

    func strokes(_ text: String) -> [Int]? {
        var result: [Int] = []
        for letter in text {
            guard let keys = strokes(for: letter, optionKeys: []) else { return nil }
            result.append(contentsOf: keys)
        }
        return result
    }

    func render(_ strokes: [Int]) -> String? {
        var text = ""
        var index = 0
        while index < strokes.count {
            let key = strokes[index]
            index += 1
            if let ch = output[key] { text.append(ch) }
            else if index < strokes.count, let ch = combinations[key]?[strokes[index]] {
                index += 1
                text.append(ch)
            } else { return nil }
        }
        return text
    }

    func hasLetterKey(_ letter: Character) -> Bool {
        reverse[letter] != nil || combinationReverse[letter] != nil
            || optionReverse[letter]?.contains(where: accentOptionKeys.contains) == true
    }

    func mapped(_ character: Character, to target: KeyTable, optionKeys: Set<Int>) -> Character? {
        let possibilities = possibilities(character, optionKeys: optionKeys)
        guard let first = possibilities.first, let converted = target.output[first],
              possibilities.allSatisfy({ target.output[$0] == converted }) else { return nil }
        return converted
    }

    func convert(_ text: String, to target: KeyTable, optionKeys: Set<Int>, keepUnknown: Bool,
                 selectedLetters: [Character: Character] = [:]) -> String? {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            index = text.index(after: index)
            if let letter = selectedLetters[character] {
                result.append(letter)
            } else if let keys = strokes(for: character, optionKeys: optionKeys),
                      keys.count == 1, let pairs = target.combinations[keys[0]],
                      index < text.endIndex, selectedLetters[text[index]] == nil,
                      let next = strokes(for: text[index], optionKeys: optionKeys), next.count == 1,
                      let letter = pairs[next[0]] {
                result.append(letter)
                index = text.index(after: index)
            } else if let letter = mapped(character, to: target, optionKeys: optionKeys) {
                result.append(letter)
            } else if let keys = combinationReverse[character], keys.count == 1,
                      reverse[character] == nil, let converted = target.render(keys[0]) {
                result += converted
            } else if keepUnknown {
                result.append(character)
            } else { return nil }
        }
        return result
    }
}

/// Used on the main thread, as required by Text Input Source Services and AppKit.
final class NativeLayouts {
    var onSourceSelected: ((String?, String) -> Void)?
    private(set) var installed: [InputLayout] = []
    private(set) var inSystemOrder: [InputLayout] = []
    private var orderPositions: [String: Int] = [:]
    private let readOrder: ([InputLayout]) -> [String]
    private var sources: [String: TISInputSource] = [:]
    private var tables: [String: KeyTable] = [:]
    private let dictionaries: DictionaryStore
    private let sourceForms: [String: LocalDictionary]
    private let includeDisabled: Bool
    private let defaults: UserDefaults
    private var recent: [String]
    private static let historyKey = "recentInputSourceIDs"

    init(includeDisabledForTesting: Bool = false, defaults: UserDefaults = .standard,
         dictionaries: DictionaryStore = .shared,
         formsDirectory: URL? = Bundle.main.resourceURL,
         readOrder: @escaping ([InputLayout]) -> [String] = SystemInputOrder.read(installed:)) {
        self.dictionaries = dictionaries
        // Verify each immutable index once, before the keyboard listener runs.
        // Keep this separate from removable packs and their readiness state.
        var forms: [String: LocalDictionary] = [:]
        if let formsDirectory {
            for language in ["ru", "uk"] {
                forms[language] = LocalDictionary(formsDirectory.appendingPathComponent(language + ".fst"))
            }
        }
        sourceForms = forms
        includeDisabled = includeDisabledForTesting
        self.defaults = defaults
        self.readOrder = readOrder
        recent = defaults.stringArray(forKey: Self.historyKey) ?? []
        refresh()
        if !includeDisabled {
            // Layouts may also have changed while the switcher was closed.
            let system = appleHistory()
            let restored = Array((system + recent.filter { !system.contains($0) && sources[$0] != nil }).prefix(32))
            if recent != restored {
                recent = restored
                defaults.set(restored, forKey: Self.historyKey)
            }
            observeCurrent()
        }
        _ = otc_lexical_evidence("hello")  // Warm static word packs before typing.
    }

    func refresh() {
        let entries = TISCreateInputSourceList(nil, includeDisabled).takeRetainedValue() as! [TISInputSource]
        let keyboardType = UInt32(LMGetKbdType())
        var available: [InputLayout] = []
        sources.removeAll()
        tables.removeAll()
        for source in entries {
            guard sourceString(source, kTISPropertyInputSourceType) == (kTISTypeKeyboardLayout as String),
                  let id = sourceString(source, kTISPropertyInputSourceID),
                  let name = sourceString(source, kTISPropertyLocalizedName),
                  let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages)
            else { continue }
            // Some layouts advertise dozens of secondary languages. Only the
            // primary language describes the selected mapping (US starts with en).
            let languages = Unmanaged<CFArray>.fromOpaque(pointer).takeUnretainedValue() as? [String]
            guard let primary = languages?.first, !primary.isEmpty else { continue }
            let tag = primary.replacingOccurrences(of: "_", with: "-")
            let base = String(tag.prefix { $0 != "-" }).lowercased()
            let language = dictionaries.supports(tag) ? tag : base
            guard languageBits[language] != nil || dictionaries.supports(language),
                  let table = KeyTable(source, keyboardType: keyboardType, language: language)
            else { continue }
            sources[id] = source
            tables[id] = table
            available.append(InputLayout(id: id, name: name, language: language))
        }
        installed = available.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        refreshOrder()
    }

    func refreshOrder() {
        let entries = readOrder(installed).enumerated()
        orderPositions = Dictionary(grouping: entries, by: \.element).compactMapValues { matches in
            matches.count == 1 ? matches[0].offset : nil
        }
        inSystemOrder = installed.sorted {
            (orderPositions[$0.id] ?? Int.max, $0.name, $0.id) < (orderPositions[$1.id] ?? Int.max, $1.name, $1.id)
        }
    }

    private func closest(_ choices: [InputLayout], to source: InputLayout) -> InputLayout? {
        for id in recent {
            if let choice = choices.first(where: { $0.id == id }) { return choice }
        }
        func rank(_ choice: InputLayout) -> (Int, Int, String) {
            guard let position = orderPositions[choice.id] else { return (Int.max, Int.max, choice.id) }
            guard let start = orderPositions[source.id] else { return (0, position, choice.id) }
            // For equally distant rows, the one after the current source wins.
            return (abs(position - start), -position, choice.id)
        }
        return choices.min { rank($0) < rank($1) }
    }

    func current() -> InputLayout? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = sourceString(source, kTISPropertyInputSourceID) else { return nil }
        return installed.first { $0.id == id }
    }

    // HIToolbox's history preference is optional and undocumented. Accept it
    // only when its first entry matches the live source. Resolve Apple's raw
    // layout names through its own localized resource to distinguish variants.
    private func appleHistory() -> [String] {
        guard let rows = CFPreferencesCopyAppValue("AppleInputSourceHistory" as CFString,
            "com.apple.HIToolbox" as CFString) as? [[String: Any]],
              let head = rows.first, let active = current(),
              let bundle = Bundle(path: "/System/Library/Keyboard Layouts/AppleKeyboardLayouts.bundle")
        else { return [] }
        func canonicalID(_ row: [String: Any]) -> String? {
            guard row["InputSourceKind"] as? String == "Keyboard Layout",
                  let raw = row["KeyboardLayout Name"] as? String else { return nil }
            let name = bundle.localizedString(forKey: raw, value: "<missing>", table: "InfoPlist")
            let matches = installed.filter { $0.id.hasPrefix("com.apple.keylayout.") && $0.name == name }
            return matches.count == 1 ? matches.first?.id : nil
        }
        guard canonicalID(head) == active.id else { return [] }
        return rows.prefix(32).compactMap(canonicalID)
    }

    func observeCurrent() {
        if let layout = current() { observe(layout) }
    }

    func observe(_ layout: InputLayout) {
        guard sources[layout.id] != nil, recent.first != layout.id else { return }
        recent.removeAll { $0 == layout.id }
        recent.insert(layout.id, at: 0)
        recent = Array(recent.prefix(32))
        defaults.set(recent, forKey: Self.historyKey)
    }

    /// Snapshot the enabled selection in macOS list order, starting at its original layout.
    func selectionCycle(from source: InputLayout, selected: Set<String>) -> [InputLayout] {
        let order = inSystemOrder.filter { selected.contains($0.id) }
        guard (2...5).contains(selected.count), order.count == selected.count,
              let start = order.firstIndex(of: source) else { return [] }
        return Array(order[start...]) + order[..<start]
    }

    /// Start with the previous enabled layout, then continue around the system list.
    /// The caller keeps this snapshot while selecting each destination updates history.
    func lastWordCycle(from source: InputLayout, selected: Set<String>, previous: String? = nil) -> [InputLayout] {
        let order = selectionCycle(from: source, selected: selected)
        let destinations = order.dropFirst()
        func eligible(_ id: String) -> Bool { id != source.id && selected.contains(id) }
        // A verified auto-correction knows the exact layout to restore first.
        let first = previous.flatMap { eligible($0) ? $0 : nil } ?? recent.first(where: eligible)
        guard let first, let start = destinations.firstIndex(where: { $0.id == first }) else { return order }
        return [source] + destinations[start...] + destinations[..<start]
    }

    private func accentOptions(_ from: InputLayout, _ to: InputLayout) -> Set<Int> {
        (tables[from.id]?.accentOptionKeys ?? []).union(tables[to.id]?.accentOptionKeys ?? [])
    }

    private func selectionOrigin(for text: String, in cycle: [InputLayout]) -> InputLayout? {
        guard let active = cycle.first, let activeKeys = tables[active.id] else { return nil }
        // A selection may predate the last layout switch. Preserve the active
        // reading for mixed text or punctuation, but do not interpret an entirely
        // different alphabet through a table that cannot produce any of its letters.
        var letters = Set<Character>()
        for letter in text where letter.isLetter {
            if activeKeys.hasLetterKey(letter) { return active }
            letters.insert(letter)
        }
        guard !letters.isEmpty else { return active }
        var origin = active
        var bestCount = 0
        for candidate in cycle.dropFirst() {
            guard let keys = tables[candidate.id] else { continue }
            let count = letters.reduce(0) { $0 + (keys.hasLetterKey($1) ? 1 : 0) }
            if count > bestCount {
                origin = candidate
                bestCount = count
                if count == letters.count { break }
            }
        }
        // The snapshot's fixed layout order resolves equal coverage for the entire cycle.
        return origin
    }

    /// An explicit selection asks to reinterpret its actual strokes even if
    /// both spellings are unknown, both are valid, or the casing is unusual.
    func convertSelection(word: String, in cycle: [InputLayout], to target: InputLayout) -> String? {
        guard cycle.contains(target), (1...StrokeSelection.maxUTF16).contains(word.utf16.count),
              let source = selectionOrigin(for: word, in: cycle),
              let from = tables[source.id], let to = tables[target.id] else { return nil }
        let options = accentOptions(source, target)
        let legacyID = "com.apple.keylayout.Ukrainian"
        guard let russian = cycle.first(where: { $0.language == "ru" }), let ru = tables[russian.id],
              ru.output[Int(kVK_ANSI_S)] == "ы", ru.output[Int(kVK_ANSI_B)] == "и",
              cycle.contains(where: { $0.id == legacyID }), target.id == legacyID || target == russian,
              word.contains(where: { "ыиіЫИІ".contains($0) }) else {
            if source == target { return word }
            guard let text = from.convert(word, to: to, optionKeys: options, keepUnknown: true),
                  text.utf16.count <= StrokeSelection.maxUTF16 else { return nil }
            return text
        }

        // Read the physical outputs, including Shift, from the two selected tables.
        // Other keys still use the original layout, including punctuation in a mixed selection.
        guard let legacy = tables[legacyID] else { return nil }
        func physicalLetters(from origin: KeyTable) -> [Character: Character] {
            var letters: [Character: Character] = [:]
            for key in [kVK_ANSI_S, kVK_ANSI_B] {
                for stroke in [Int(key), Int(key) + 128] {
                    if let original = origin.output[stroke], let converted = to.output[stroke] {
                        letters[original] = converted
                    }
                }
            }
            return letters
        }
        let russianKeys = physicalLetters(from: ru)
        let ukrainianKeys = physicalLetters(from: legacy)
        let preferRussian = source.id != legacyID
        var origins: [String: Bool] = [:]
        var text = ""
        var remainder = word[...]
        while let first = remainder.first {
            let run = remainder.prefix { $0.isLetter == first.isLetter }
            var letters: [Character: Character] = [:]
            if first.isLetter, run.contains(where: { "ыиіЫИІ".contains($0) }) {
                let spelling = run.lowercased()
                let russianOrigin: Bool
                if let cached = origins[spelling] { russianOrigin = cached }
                else {
                    russianOrigin = selectionUsesRussianKeys(spelling, preferRussian: preferRussian)
                    origins[spelling] = russianOrigin
                }
                letters = russianOrigin ? russianKeys : ukrainianKeys
            }
            if source == target {
                for character in run { text.append(letters[character] ?? character) }
            } else {
                guard let piece = from.convert(String(run), to: to, optionKeys: options, keepUnknown: true,
                                               selectedLetters: letters) else { return nil }
                text += piece
            }
            remainder = remainder[run.endIndex...]
        }
        return text.utf16.count <= StrokeSelection.maxUTF16 ? text : nil
    }

    private func selectionUsesRussianKeys(_ spelling: String, preferRussian: Bool) -> Bool {
        let russianOnly = spelling.contains(where: { "ыёэъ".contains($0) })
        let ukrainianOnly = spelling.contains(where: { "іїєґ".contains($0) })
        if russianOnly != ukrainianOnly { return russianOnly }
        // A single shared letter, a mixed-script token, or an unknown spelling still
        // has a physical reading. Only consult dictionaries to distinguish whole words.
        guard !russianOnly, spelling.count > 1, spelling.count <= 96,
              spelling.allSatisfy({ "абвгдежзийклмнопрстуфхцчшщьюя".contains($0) }) else { return preferRussian }
        let evidence = spelling.withCString { otc_lexical_evidence($0) }
        func attests(_ language: String) -> Bool {
            let bit = languageBits[language, default: 0]
            return evidence & bit != 0 || dictionaryAttests(spelling, language: language, as: .source)
        }
        if attests(preferRussian ? "ru" : "uk") { return preferRussian }
        return attests(preferRussian ? "uk" : "ru") ? !preferRussian : preferRussian
    }

    func select(_ id: String) -> Bool {
        guard !includeDisabled, let source = sources[id] else { return false }
        let previous = current()
        if let previous { observe(previous) }
        if previous?.id == id { return true }
        guard TISSelectInputSource(source) == noErr, let active = current(), active.id == id else { return false }
        observe(active)
        onSourceSelected?(previous?.id, active.id)
        return true
    }

    /// An inner-word override supplies the entire new stem. Only its
    /// surrounding characters are reinterpreted. An exact override already
    /// supplies all punctuation and never enters this path.
    func wrappingOverride(_ replacement: String, in edges: WordPunctuation, from source: InputLayout,
                          to targetID: String, selected: Set<String>, manual: Bool) -> String? {
        guard selected.contains(targetID), let target = installed.first(where: { $0.id == targetID }),
              let to = tables[targetID] else { return nil }
        var origin = source
        if manual, tables[source.id]?.strokes(String(edges.core)) == nil {
            let alternatives = installed.filter { selected.contains($0.id) && tables[$0.id]?.strokes(String(edges.core)) != nil }
            if let inferred = closest(alternatives, to: source) { origin = inferred }
        }
        guard let from = tables[origin.id] else { return nil }
        let options = accentOptions(origin, target)
        let sides = edges.edgeReadings { from.mapped($0, to: to, optionKeys: options) }
        return (sides.leading.last?.punctuation ?? "") + replacement + (sides.trailing.last?.punctuation ?? "")
    }

    // Keep case-sensitive evidence separate from the ordinary spellings.
    // The controller may wait for a second abbreviation before acting on a
    // real source/target conflict. A regular word or a shared term always wins.
    func abbreviationCandidate(word: String, source: InputLayout, selected: Set<String>)
        -> (layout: InputLayout, text: String, ambiguous: Bool)? {
        guard (2...5).contains(selected.count), selected.contains(source.id),
              (2...96).contains(word.count), !word.utf8.contains(0),
              languageBits[source.language] != nil || dictionaries.isReady(source.language),
              let from = tables[source.id] else { return nil }
        let edges = WordPunctuation(word)
        let stem = String(edges.core)
        let flags = stem.withCString { otc_lexical_evidence($0) }
        guard flags & (1 << 11) != 0, flags & ((1 << 12) | (1 << 13)) == 0,
              flags & languageBits[source.language, default: 0] == 0,
              !dictionaryAttests(stem, language: source.language, as: .source) else { return nil }

        let strokes = from.strokes(stem)
        var matches: [InputLayout: String] = [:]
        var shared = Set<InputLayout>()
        for choice in installed where choice != source && selected.contains(choice.id) {
            guard let to = tables[choice.id] else { continue }
            let options = accentOptions(source, choice)
            let mapped = options.isEmpty ? strokes.flatMap(to.render)
                : from.convert(stem, to: to, optionKeys: options, keepUnknown: false)
            guard let mapped, mapped != stem, mapped.count == stem.count else { continue }
            if mapped.withCString({ otc_lexical_evidence($0) }) & (1 << 12) != 0 {
                shared.insert(choice)
            } else if !dictionaries.containsAbbreviation(mapped, language: choice.language) {
                continue
            }
            matches[choice] = mapped
        }
        // Never pick an unrelated spelling merely because its layout was used
        // recently. Recency ranks keyboards producing the same verified term.
        let candidates = shared.isEmpty ? Array(matches.keys) : Array(shared)
        guard Set(candidates.compactMap { matches[$0] }).count == 1,
              let target = shared.first(where: { $0.language == "en" }) ?? closest(candidates, to: source),
              let replacement = matches[target],
              let text = wrappingOverride(replacement, in: edges, from: source, to: target.id,
                                          selected: selected, manual: false) else { return nil }
        return (target, text, dictionaries.containsAbbreviation(stem, language: source.language))
    }

    /// Automatic and unselected manual fixes require positive target evidence.
    func decide(word: String, source: InputLayout, selected: Set<String>, manual: Bool,
                isExcluded: ((String) -> Bool)? = nil) -> (layout: InputLayout, text: String)? {
        guard (2...5).contains(selected.count), selected.contains(source.id),
              (1...96).contains(word.count), !word.utf8.contains(0), tables[source.id] != nil,
              languageBits[source.language] != nil || dictionaries.isReady(source.language) else { return nil }
        let sourceBit = languageBits[source.language, default: 0]

        let edges = WordPunctuation(word)
        var sourceChecks: [String: Bool] = [:]
        func keepsSource(_ spelling: String) -> Bool {
            if let saved = sourceChecks[spelling] { return saved }
            let flags = spelling.withCString { otc_lexical_evidence($0) }
            let keep = flags & ((1 << 8) | sourceBit) != 0 || isExcluded?(spelling) == true
                || dictionaryAttests(spelling, language: source.language, as: .source)
            sourceChecks[spelling] = keep
            return keep
        }
        // A valid or protected source spelling keeps its sentence punctuation.
        // Symbol keys at either end may also be punctuation in the *target*
        // layout (US +ma;ana_ gives Spanish ¿mañana?). Check their source
        // protection below, once the translated word boundaries are known.
        let visibleCore = String(edges.core)
        if isExcluded?(word) == true || (edges.hasEdges && isExcluded?(visibleCore) == true) { return nil }
        let visibleFlags = visibleCore.withCString { otc_lexical_evidence($0) }
        if visibleFlags & (1 << 13) != 0 { return nil }
        if visibleFlags & (1 << 11) != 0 {
            guard let match = abbreviationCandidate(word: word, source: source, selected: selected),
                  !match.ambiguous else { return nil }
            return (match.layout, match.text)
        }
        if !visibleCore.isEmpty {
            if visibleCore.allSatisfy({ $0.isLetter }) {
                if keepsSource(visibleCore) { return nil }
            } else {
                let flags = visibleFlags
                if flags & sourceBit != 0 || dictionaryAttests(visibleCore, language: source.language, as: .source) { return nil }
                sourceChecks[visibleCore] = flags & (1 << 8) != 0
            }
        }
        if word.contains("::") || word.hasPrefix("--") { return nil }

        let choices = installed.filter { selected.contains($0.id) }
        // On French AZERTY, the physical 2 and 9 keys produce é and ç.
        // Only reconsider digits in an otherwise unrecognized spelling. A
        // versioned word such as test2, a protected identifier, and numbers
        // standing alone still keep their original text.
        let numberKeys: [Character]
        if visibleFlags & (1 << 10) != 0 {
            let letters = String(visibleCore.filter(\.isLetter))
            numberKeys = letters.count >= 2 && !keepsSource(letters) ? Array(visibleCore.filter(\.isNumber)) : []
        } else { numberKeys = [] }
        let sameSpelling: [InputLayout]
        if !manual, visibleFlags & (1 << 9) != 0, !keepsSource(visibleCore) {
            // A correctly spelled word can be entered on another keyboard, even
            // when the individual letters occupy different keys on that layout.
            sameSpelling = choices.filter { choice in
                guard choice.language != source.language else { return false }
                let bit = languageBits[choice.language, default: 0]
                return visibleFlags & bit != 0 || dictionaryAttests(visibleCore, language: choice.language, as: .target)
            }
        } else { sameSpelling = [] }
        let visibleTarget = closest(sameSpelling, to: source)
        let shortWord = visibleCore.count <= 2
        if !shortWord, let visibleTarget { return (visibleTarget, word) }

        let origins = manual ? choices : [source]
        let readings = origins.map { ($0, tables[$0.id]?.strokes(visibleCore)) }
        var matches: [InputLayout: Set<String>] = [:]
        var sharedProducts = Set<InputLayout>()
        var fewestLiterals = Int.max
        for choice in choices {
            guard let to = tables[choice.id] else { continue }
            let bit = languageBits[choice.language, default: 0]
            for (origin, strokes) in readings where origin != choice {
                guard let from = tables[origin.id] else { continue }
                let options = accentOptions(origin, choice)
                let converted = options.isEmpty ? strokes.flatMap(to.render)
                    : from.convert(visibleCore, to: to, optionKeys: options, keepUnknown: false)
                guard let converted else { continue }
                let sides = edges.edgeReadings { from.mapped($0, to: to, optionKeys: options) }
                for (li, left) in sides.leading.enumerated() {
                    for (ri, right) in sides.trailing.enumerated() {
                        let literals = li + ri
                        guard literals <= fewestLiterals else { break }
                        // A long run of ambiguously letter-producing delimiters
                        // must not multiply spell-checker calls in the typing path.
                        // Keep the physical, literal and single-sided readings.
                        if sides.leading.count * sides.trailing.count > 16,
                           li > 0 && li < sides.leading.count - 1 && ri > 0 && ri < sides.trailing.count - 1 { continue }
                        let inside = left.adjoining + converted + right.adjoining
                        let rendered = WordPunctuation(inside)
                        guard !rendered.core.isEmpty else { continue }
                        let text = left.punctuation + inside + right.punctuation
                        guard text != word else { continue }
                        let original = word.dropFirst(left.punctuation.count + rendered.leading.count)
                            .dropLast(right.punctuation.count + rendered.trailing.count)
                        let stem = String(rendered.core)
                        if keepsSource(String(original)) {
                            guard !numberKeys.isEmpty, original == visibleCore, stem == converted,
                                  numberKeys.allSatisfy({ key in
                                      guard let letter = from.mapped(key, to: to, optionKeys: []) else { return false }
                                      return letter.isLetter && !letter.isASCII
                                  }) else { continue }
                        }
                        // Two typed letters do not justify erasing one of them
                        // just because the remaining initial is a word (цю → w.).
                        if !manual, stem.count == 1, visibleCore.count > 1,
                           visibleCore.allSatisfy(\.isLetter), converted.contains(where: { !$0.isLetter }) { continue }
                        let flags = stem.withCString { otc_lexical_evidence($0) }
                        if visibleTarget != nil {
                            // A short spelling like Polish "oj" or "z" can also
                            // be the keys for a common whole word (що or я).
                            // Keep that physical shortcut only with bundled word
                            // evidence for every letter, from a different layout.
                            guard !sameSpelling.contains(choice), flags & bit != 0,
                                  converted.allSatisfy(\.isLetter), stem == converted else { continue }
                        }
                        let product = flags & (1 << 13) != 0
                        guard flags & (1 << 9) != 0,
                              product || flags & bit != 0 || dictionaryAttests(stem, language: choice.language, as: .target) else { continue }
                        if literals < fewestLiterals {
                            matches.removeAll(keepingCapacity: true)
                            sharedProducts.removeAll(keepingCapacity: true)
                            fewestLiterals = literals
                        }
                        if product { sharedProducts.insert(choice) }
                        matches[choice, default: []].insert(text)
                    }
                }
            }
        }
        let preferred = sharedProducts.first { $0.language == "en" }
        guard let layout = preferred ?? closest(Array(matches.keys), to: source),
              let readings = matches[layout], readings.count == 1, let text = readings.first else {
            return visibleTarget.map { ($0, word) }
        }
        return (layout, text)
    }

    enum SpellingUse { case source, target }

    func dictionaryAttests(_ word: String, language: String, as use: SpellingUse) -> Bool {
        // For the original layouts, single-letter words are verified by the
        // case-aware core vocabulary. Downloaded lists often include initials.
        guard word.count > 1 || languageBits[language] == nil else { return false }
        if !dictionaries.contains(word, language: language) {
            // A broad spelling table may veto an automatic change, but must
            // never select another layout or validate a replacement itself.
            if use == .source, sourceForms[language]?.contains(word) == true { return true }
            // Broad spelling lists include other languages, notably Ukrainian
            // forms such as будемо. Extra packs cannot veto a strong Ukrainian
            // reading or turn initials and foreign terms into Russian words.
            guard language == "ru", word.count >= 4,
                  dictionaries.supplementContains(word, language: language),
                  word.lowercased().allSatisfy({ ("а"..."я").contains($0) || $0 == "ё" }) else { return false }
            let flags = word.withCString { otc_lexical_evidence($0) }
            if flags & languageBits["uk", default: 0] != 0 && flags & languageBits["ru", default: 0] == 0 {
                return false
            }
        }
        if use == .target, languageBits[language] != nil, word.count > 2 {
            return word.lowercased().contains { "aeiouyäöüáéíóúàâæèêëîïôœùûÿãõąęаеєиіїоуюяыэё".contains($0) }
        }
        return true
    }
}
