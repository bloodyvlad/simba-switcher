import Foundation

struct SettingsOverride: Codable, Hashable, Identifiable {
    let source: String
    let replacement: String
    let layoutID: String
    var id: String { source }
}

enum WordListError: LocalizedError {
    case invalidWord, duplicate, missing, unavailableLayout
    var errorDescription: String? {
        switch self {
        case .invalidWord: return L10n.text("Enter a single word of up to 96 characters in each word field.")
        case .duplicate: return L10n.text("This word is already in the list.")
        case .unavailableLayout: return L10n.text("Select an enabled keyboard layout.")
        case .missing: return L10n.text("This entry has changed. Reopen it to edit the current version.")
        }
    }
}

func isValidSwitchingWord(_ text: String) -> Bool {
    !text.isEmpty && text.count <= 96 && !text.unicodeScalars.contains {
        CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
    }
}

// Accessed on the main thread. Lookups use the in-memory index.
final class WordOverrides {
    private let defaults: UserDefaults
    private let preferenceKey = "wordOverrides"
    private var rules: [String: SettingsOverride] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let stored = defaults.dictionary(forKey: preferenceKey) as? [String: [String: String]] ?? [:]
        for (source, values) in stored {
            guard let replacement = values["replacement"], let layoutID = values["layoutID"],
                  isValidSwitchingWord(source), isValidSwitchingWord(replacement), !layoutID.isEmpty else { continue }
            rules[source] = SettingsOverride(source: source, replacement: replacement, layoutID: layoutID)
        }
    }

    var entries: [SettingsOverride] {
        rules.values.sorted { $0.source.localizedStandardCompare($1.source) == .orderedAscending }
    }

    func match(_ word: String) -> (text: String, layout: String)? {
        rules[word].map { ($0.replacement, $0.layoutID) }
    }

    func save(previous: String?, rule: SettingsOverride) throws {
        guard isValidSwitchingWord(rule.source), isValidSwitchingWord(rule.replacement), !rule.layoutID.isEmpty
        else { throw WordListError.invalidWord }
        if let previous, rules[previous] == nil { throw WordListError.missing }
        if previous != rule.source, rules[rule.source] != nil { throw WordListError.duplicate }
        if let previous { rules.removeValue(forKey: previous) }
        rules[rule.source] = rule
        persist()
    }

    func remove(_ source: String) {
        if rules.removeValue(forKey: source) != nil { persist() }
    }

    private func persist() {
        defaults.set(rules.mapValues { ["replacement": $0.replacement, "layoutID": $0.layoutID] }, forKey: preferenceKey)
    }
}
