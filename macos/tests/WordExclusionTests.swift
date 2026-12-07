import Foundation

@main struct WordExclusionTests {
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Exclusions.txt")
        let list = WordExclusions(fileURL: url)
        precondition(!list.contains("GhCr") && !FileManager.default.fileExists(atPath: url.path))
        try list.add("Qzvx")
        try list.add("qzvx")
        try list.add("two words")
        let saved = try String(contentsOf: url, encoding: .utf8)
        precondition(saved == "Qzvx\n" && list.contains("QZVX"))
        try "Другой".write(to: url, atomically: true, encoding: .utf8)
        try list.add("NÉO")
        precondition(!list.contains("qzvx") && list.contains("другой") && list.contains("ne\u{301}o"))
        let reloaded = WordExclusions(fileURL: url)
        precondition(reloaded.contains("другой") && reloaded.contains("Néo"))
        try FileManager.default.removeItem(at: url)
        reloaded.reload()
        precondition(!reloaded.contains("Néo"))
        try list.save(previous: nil, word: "Other")
        try list.save(previous: "Other", word: "Otro")
        try list.add("YES")
        do {
            try list.save(previous: "Otro", word: "yes")
            preconditionFailure("Renaming over another entry must preserve both")
        } catch WordListError.duplicate {}
        precondition(list.entries == ["Otro", "YES"])
        try list.remove("OTRO")
        precondition(WordExclusions(fileURL: url).entries == ["YES"])
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        precondition(mode?.intValue == 0o600)

        let suite = "simba.override-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let overrides = WordOverrides(defaults: defaults)
        let rule = SettingsOverride(source: "abc", replacement: "hola", layoutID: "es")
        try overrides.save(previous: nil, rule: rule)
        precondition(overrides.match("abc")?.text == "hola" && overrides.match("ABC") == nil)
        precondition(WordOverrides(defaults: defaults).entries == [rule])
        let renamed = SettingsOverride(source: "abcd", replacement: "otro", layoutID: "es")
        try overrides.save(previous: "abc", rule: renamed)
        precondition(overrides.match("abc") == nil && overrides.match("abcd")?.layout == "es")
        do {
            try overrides.save(previous: nil, rule: renamed)
            preconditionFailure("A duplicate cannot replace an existing override")
        } catch WordListError.duplicate {}
        overrides.remove("abcd")
        precondition(WordOverrides(defaults: defaults).entries.isEmpty)
        print("Exclusion and override edits, upgrades, validation, lookup and persistence passed.")
    }
}
