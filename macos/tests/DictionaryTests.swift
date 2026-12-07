import Foundation
import CryptoKit

// Exercise URLSession and the real Rust importer without contacting a provider.
private final class Source: URLProtocol {
    static let payload = Data("локація\nлокаціях\nлокаціями\nм'ясо\n".utf8)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        if url.lastPathComponent == "stalled" { return }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Length": String(Self.payload.count)])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.payload)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct DictionaryTests {
    static func wait(_ condition: () -> Bool, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(condition(), "Timed out at line \(line)")
    }

    static func main() throws {
        let manifest = URL(fileURLWithPath: "macos/Resources/Dictionaries.json")
        let packs = try DictionaryEntry.load(from: manifest)
        let ids = Set(packs.map(\.id))
        precondition(Set(["de", "en", "es", "fr", "it", "pl", "pt", "ru", "uk"]).isSubset(of: ids))
        let catalog = DictionaryEntry.includingLocalLanguages(packs)
        precondition(catalog.count == Set(catalog.map(\.id)).count)
        let unique = "SimbaDictionaryTests-" + UUID().uuidString
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(unique)
        defer { try? FileManager.default.removeItem(at: base) }
        let directory = base.appendingPathComponent("Dictionaries")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Source.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        func remote(_ path: String, invalid: Bool = false) -> DictionaryEntry {
            let hash = SHA256.hash(data: Source.payload).map { String(format: "%02x", $0) }.joined()
            return DictionaryEntry(id: "uk", source: "Fixture", url: URL(string: "https://test.invalid/" + path),
                                   homepage: nil, license: "Test", sha256: invalid ? String(repeating: "0", count: 64) : hash,
                                   size: Source.payload.count, format: "words")
        }
        let uk = remote("words"), it = DictionaryEntry.local("it")
        let entries = [uk, it, DictionaryEntry.local("en"), DictionaryEntry.local("ru")]
        let store = DictionaryStore(catalog: entries, directory: directory, session: session)
        store.install(remote("stalled"))
        precondition(store.states["uk"] == .downloading(0))
        store.cancel(uk)
        precondition(store.states["uk"] == nil)
        store.install(remote("wronghash", invalid: true))
        wait { if case .failed = store.states["uk"] { return true }; return false }
        precondition(!store.isReady("uk"))
        store.install(uk)
        wait { store.states["uk"] == .ready(4) }
        precondition(store.contains("Локаціях", language: "uk"))
        precondition(store.contains("м’ясо", language: "uk"))
        let file = base.appendingPathComponent("import.dic")
        try Data([0xff]).write(to: file)
        store.importFile(file, for: it)
        wait { if case .failed = store.states["it"] { return true }; return false }
        let words = "2\nbuongiorno/S\ncittà\n"
        try words.write(to: file, atomically: true, encoding: .utf8)
        store.importFile(file, for: it)
        store.cancel(it)
        store.importFile(file, for: it)
        wait { store.states["it"] == .ready(2) }
        let restored = DictionaryStore(catalog: entries, directory: directory)
        wait { restored.isReady("uk") && restored.isReady("it") }
        precondition(restored.contains("citta\u{300}", language: "it"))
        precondition(otc_lexical_evidence("हिन्दी") & (1 << 9) != 0)
        precondition(otc_lexical_evidence("می\u{200c}روم") & (1 << 9) != 0)
        precondition(otc_lexical_evidence("a_b") & (1 << 9) == 0)
        let defaults = UserDefaults(suiteName: unique)!
        defer { defaults.removePersistentDomain(forName: unique) }
        let layouts = NativeLayouts(includeDisabledForTesting: true, defaults: defaults, dictionaries: restored)
        func apple(_ name: String) -> InputLayout {
            layouts.installed.first { $0.id == "com.apple.keylayout." + name }!
        }
        let us = apple("US"), italian = apple("Italian"), ukrainian = apple("Ukrainian"), russian = apple("RussianWin")
        let pair: Set<String> = [us.id, italian.id]
        let result = layouts.decide(word: "buongiorno!", source: us, selected: pair, manual: false)
        precondition(result?.layout == italian && result?.text == "buongiorno!")
        for form in ["локація", "локаціях", "локаціями"] {
            precondition(layouts.dictionaryAttests(form, language: "uk", as: .source))
            precondition(layouts.decide(word: form, source: ukrainian, selected: [russian.id, ukrainian.id], manual: false) == nil)
        }
        restored.remove(it)
        precondition(!restored.isReady("it") && restored.states["it"] == nil)
        precondition(layouts.decide(word: "buongiorno!", source: us, selected: pair, manual: false) == nil)
        let original = try String(contentsOf: file, encoding: .utf8)
        precondition(original == words)
        try Data("broken index".utf8).write(to: directory.appendingPathComponent("uk.fst"), options: .atomic)
        let damaged = DictionaryStore(catalog: entries, directory: directory)
        wait { if case .failed = damaged.states["uk"] { return true }; return false }
        precondition(!damaged.isReady("uk"))
        print("Verified \(packs.count) catalog entries, download, cancellation, checksum, retry, import, offline reload, decisions, removal and corruption.")
    }
}
