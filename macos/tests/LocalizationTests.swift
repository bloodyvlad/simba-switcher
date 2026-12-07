import Foundation

@main
struct LocalizationTests {
    static func main() throws {
        let app = Bundle(path: CommandLine.arguments[1])!
        let expected = Set(["en", "uk", "ru", "pl", "it", "fr", "pt-BR", "de", "es"])
        precondition(expected.isSubset(of: Set(app.localizations)), "Missing bundled app language")

        func catalog(_ language: String) throws -> [String: String] {
            let path = app.resourceURL!.appendingPathComponent("\(language).lproj/Localizable.strings")
            let data = try Data(contentsOf: path)
            return try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: String]
        }

        let english = try catalog("en")
        let formats = try NSRegularExpression(pattern: #"%(?:\d+\$)?(?:@|d|%)"#)
        func placeholders(_ string: String) -> [String] {
            let value = string as NSString
            return formats.matches(in: string, range: NSRange(location: 0, length: value.length))
                .map { value.substring(with: $0.range) }.sorted()
        }
        for language in expected {
            let localized = try catalog(language)
            precondition(localized.keys == english.keys, "Incomplete \(language) catalog")
            for (key, value) in localized {
                precondition(!value.isEmpty && placeholders(value) == placeholders(english[key]!),
                             "Invalid \(language) translation for \(key)")
            }
            let preferred = Bundle.preferredLocalizations(from: app.localizations, forPreferences: [language])
            precondition(preferred.first == language, "Bundle could not resolve \(language)")
        }
        print("Verified \(english.count) strings and format arguments in \(expected.count) bundled app languages.")
    }
}
