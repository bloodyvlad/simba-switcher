import Carbon
import Combine
import CryptoKit
import Foundation

struct DictionaryEntry: Decodable, Identifiable {
    let id: String
    let source: String
    let url: URL?
    let homepage: URL?
    let license: String
    let sha256: String
    let size: Int
    let format: String
    // A supplement has its own lifecycle and index, but no keyboard of its own.
    var supplementFor: String?
    var language: String { supplementFor ?? id }
    var removalName: String { supplementFor == nil ? name : "\(name) · \(source)" }

    var isLocalOnly: Bool { url == nil }

    static func local(_ id: String) -> DictionaryEntry {
        DictionaryEntry(id: id, source: "", url: nil, homepage: nil, license: "",
                        sha256: "", size: 0, format: "words")
    }

    var name: String {
        let tag = language == "pt" ? "pt-BR" : language
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return locale.localizedString(forIdentifier: tag) ?? language
    }

    static func load(from url: URL) throws -> [DictionaryEntry] {
        let entries = try JSONDecoder().decode([DictionaryEntry].self, from: Data(contentsOf: url))
        guard !entries.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        var seen = Set<String>()
        for entry in entries {
            guard seen.insert(entry.id).inserted, !entry.id.isEmpty,
                  entry.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-") }),
                  (1...134_217_728).contains(entry.size),
                  ["words", "words_gzip", "hunspell", "vesum", "frequency", "frequency_gzip", "lexc"].contains(entry.format),
                  entry.sha256.count == 64, entry.sha256.allSatisfy(\.isHexDigit),
                  entry.url?.scheme == "https", entry.homepage?.scheme == "https" else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        let primary = Set(entries.filter { $0.supplementFor == nil }.map(\.id))
        guard entries.allSatisfy({ primary.contains($0.language) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return entries
    }

    // Include keyboard languages without a verified remote source, even if
    // the corresponding Apple layout has not yet been enabled on this Mac.
    static func includingLocalLanguages(_ entries: [DictionaryEntry]) -> [DictionaryEntry] {
        var ids = Set(entries.map(\.id))
        var catalog = entries
        let sources = TISCreateInputSourceList(nil, true).takeRetainedValue() as! [TISInputSource]
        for source in sources {
            guard let rawType = TISGetInputSourceProperty(source, kTISPropertyInputSourceType),
                  Unmanaged<CFString>.fromOpaque(rawType).takeUnretainedValue() as String == kTISTypeKeyboardLayout as String,
                  let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages),
                  let languages = Unmanaged<CFArray>.fromOpaque(raw).takeUnretainedValue() as? [String],
                  let primary = languages.first, !primary.isEmpty else { continue }
            let id = primary.replacingOccurrences(of: "_", with: "-")
            guard id.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-") }),
                  ids.insert(id).inserted else { continue }
            catalog.append(.local(id))
        }
        return catalog.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

enum DictionaryStatus: Equatable {
    case downloading(Double), preparing, ready(Int), failed(String)
}

// The immutable Rust handle can move from the indexing queue to the main thread.
// The last owner closes it after it is removed from the active dictionary map.
final class LocalDictionary {
    private let handle: UnsafeMutableRawPointer
    let count: Int
    let hasAbbreviationIndex: Bool

    init?(_ file: URL) {
        guard let opened = simba_open_dictionary(file.path) else { return nil }
        handle = opened
        count = Int(simba_dictionary_count(handle))
        hasAbbreviationIndex = simba_dictionary_has_abbreviation_index(handle)
    }

    func contains(_ word: String) -> Bool {
        word.withCString { simba_dictionary_contains(handle, $0) }
    }

    func containsAbbreviation(_ word: String) -> Bool {
        hasAbbreviationIndex && word.withCString { simba_dictionary_contains_abbreviation(handle, $0) }
    }

    deinit { simba_close_dictionary(handle) }
}

// URLSession delivers byte counts even for chunked responses without a
// Content-Length. The catalog records the exact file size before indexing.
private final class DictionaryTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let size: Int
    let progress: (Double) -> Void
    let completion: (URL?, URLResponse?) -> Void

    init(size: Int, progress: @escaping (Double) -> Void, completion: @escaping (URL?, URLResponse?) -> Void) {
        self.size = size
        self.progress = progress
        self.completion = completion
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesWritten <= size else { downloadTask.cancel(); return }
        progress(Double(totalBytesWritten) / Double(size))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        completion(location, downloadTask.response)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error != nil { completion(nil, task.response) }
    }
}

final class DictionaryStore: ObservableObject {
    static let shared: DictionaryStore = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("OTC Switcher/Dictionaries", isDirectory: true)
        let entries = Bundle.main.url(forResource: "Dictionaries", withExtension: "json")
            .flatMap { try? DictionaryEntry.load(from: $0) } ?? []
        return DictionaryStore(catalog: DictionaryEntry.includingLocalLanguages(entries), directory: directory)
    }()

    private final class Job {
        var download: URLSessionDownloadTask?
        var indexing: Operation?
        func cancel() {
            download?.cancel()
            indexing?.cancel()
        }
    }

    let catalog: [DictionaryEntry]
    private let packIDs: Set<String>
    private let languages: Set<String>
    private let supplements: [String: [String]]
    private let directory: URL
    private let session: URLSession
    private let worker: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.otcsoft.switcher.dictionary-index"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    @Published private(set) var states: [String: DictionaryStatus] = [:]
    private(set) var upgradeErrors: [String: String] = [:]
    private var jobs: [String: Job] = [:]
    private var loaded: [String: LocalDictionary] = [:]

    init(catalog: [DictionaryEntry], directory: URL,
         session: URLSession = URLSession(configuration: .ephemeral)) {
        self.catalog = catalog
        self.directory = directory
        self.session = session
        languages = Set(catalog.map(\.language))
        packIDs = Set(catalog.map(\.id))
        supplements = Dictionary(grouping: catalog.filter { $0.supplementFor != nil }, by: \.language)
            .mapValues { $0.map(\.id) }
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        // An interrupted install can leave only staging files. Don't touch
        // recent jobs in another process or unrelated files in this folder.
        for name in existing where name.hasPrefix(".install-") || name.hasPrefix(".index-") {
            let file = directory.appendingPathComponent(name)
            guard let dash = name.firstIndex(of: "-"), UUID(uuidString: String(name[name.index(after: dash)...])) != nil,
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true, let date = values.contentModificationDate,
                  date.timeIntervalSinceNow < -86400 else { continue }
            try? FileManager.default.removeItem(at: file)
        }
        for entry in catalog {
            let file = destination(entry)
            guard existing.contains(file.lastPathComponent) else { continue }
            let job = Job()
            jobs[entry.id] = job
            states[entry.id] = .preparing
            worker.addOperation { [weak self] in
                let index = LocalDictionary(file)
                DispatchQueue.main.async {
                    guard let self, self.jobs[entry.id] === job else { return }
                    self.jobs[entry.id] = nil
                    self.loaded[entry.id] = index
                    self.states[entry.id] = index.map { .ready($0.count) } ??
                        .failed(L10n.text(entry.isLocalOnly ? "The saved dictionary is damaged. Import it again." : "The saved dictionary is damaged. Download it again."))
                }
            }
        }
    }

    func supports(_ id: String) -> Bool { languages.contains(id) }
    func isReady(_ id: String) -> Bool { loaded[id] != nil }
    func canCancel(_ id: String) -> Bool {
        jobs[id]?.download != nil || jobs[id]?.indexing != nil
    }
    func contains(_ word: String, language: String) -> Bool {
        loaded[language]?.contains(word) == true
    }

    func supplementContains(_ word: String, language: String) -> Bool {
        supplements[language]?.contains { loaded[$0]?.contains(word) == true } == true
    }

    func containsAbbreviation(_ word: String, language: String) -> Bool {
        loaded[language]?.containsAbbreviation(word) == true
    }

    func needsAbbreviationUpdate(_ language: String) -> Bool {
        loaded[language]?.hasAbbreviationIndex == false
    }

    // Older indexes contain only normalized words. Rebuild from the original
    // source on explicit request, without disabling the old index in the meantime.
    private func canBegin(_ id: String, replacingLegacy: Bool) -> Bool {
        jobs[id] == nil && packIDs.contains(id)
            && (replacingLegacy ? needsAbbreviationUpdate(id) : loaded[id] == nil)
    }

    private func failed(_ id: String, _ key: String) {
        if let current = loaded[id] {
            upgradeErrors[id] = L10n.text(key)
            states[id] = .ready(current.count)
        } else {
            states[id] = .failed(L10n.text(key))
        }
    }

    private func destination(_ entry: DictionaryEntry) -> URL {
        directory.appendingPathComponent(entry.id + ".fst")
    }

    func install(_ entry: DictionaryEntry, replacingLegacy: Bool = false) {
        let id = entry.id
        guard let remote = entry.url, canBegin(id, replacingLegacy: replacingLegacy) else { return }
        upgradeErrors[id] = nil
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            failed(id, "Could not save this dictionary.")
            return
        }
        let job = Job()
        jobs[id] = job
        states[id] = .downloading(0)
        let staging = directory.appendingPathComponent(".install-" + UUID().uuidString)
        let task = session.downloadTask(with: remote)
        job.download = task
        task.delegate = DictionaryTransfer(size: entry.size, progress: { [weak self, weak job] fraction in
            DispatchQueue.main.async {
                guard let self, let job, self.jobs[id] === job, job.download != nil else { return }
                if case .downloading(let old) = self.states[id], fraction - old >= 0.01 {
                    self.states[id] = .downloading(fraction)
                }
            }
        }) { [weak self, weak job] url, response in
            guard let self, let job else { return }
            let failure: String?
            if (response as? HTTPURLResponse)?.statusCode != 200 || response?.url?.scheme != "https" {
                failure = "Download failed. Check your connection and try again."
            } else if let url, (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == entry.size {
                do {
                    try FileManager.default.moveItem(at: url, to: staging)
                    failure = nil
                } catch { failure = "Could not save this dictionary." }
            } else { failure = "The downloaded dictionary could not be verified." }
            DispatchQueue.main.async {
                guard self.jobs[id] === job else {
                    try? FileManager.default.removeItem(at: staging)
                    return
                }
                job.download = nil
                if let failure {
                    self.jobs[id] = nil
                    self.failed(id, failure)
                    return
                }
                self.prepare(entry, job: job, file: staging)
            }
        }
        task.resume()
    }

    func importFile(_ file: URL, for entry: DictionaryEntry, replacingLegacy: Bool = false) {
        guard entry.isLocalOnly, canBegin(entry.id, replacingLegacy: replacingLegacy) else { return }
        upgradeErrors[entry.id] = nil
        let job = Job()
        jobs[entry.id] = job
        let format = file.pathExtension.lowercased() == "dic" ? "hunspell" : "words"
        prepare(entry, job: job, file: file, format: format)
    }

    private func prepare(_ entry: DictionaryEntry, job: Job, file: URL, format: String? = nil) {
        let output = directory.appendingPathComponent(".index-" + UUID().uuidString)
        let work = BlockOperation()
        job.indexing = work
        states[entry.id] = .preparing
        work.addExecutionBlock { [weak self, weak job] in
            guard let self, let job else { return }
            let scoped = entry.isLocalOnly && file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            do {
                try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            } catch {
                DispatchQueue.main.async {
                    guard self.jobs[entry.id] === job else { return }
                    self.jobs[entry.id] = nil
                    self.failed(entry.id, "Could not save this dictionary.")
                }
                return
            }
            let valid = entry.isLocalOnly || (try? Data(contentsOf: file, options: .mappedIfSafe)).map {
                SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() == entry.sha256
            } ?? false
            var index: LocalDictionary?
            if valid, simba_build_dictionary(format ?? entry.format, file.path, output.path) > 0 {
                index = LocalDictionary(output)
            }
            let prepared = index
            DispatchQueue.main.async {
                defer { try? FileManager.default.removeItem(at: output) }
                guard self.jobs[entry.id] === job else { return }
                self.jobs[entry.id] = nil
                guard valid else {
                    self.failed(entry.id, "The downloaded dictionary could not be verified.")
                    return
                }
                guard let prepared else {
                    self.failed(entry.id, "Could not prepare this dictionary.")
                    return
                }
                // Both files live on the same volume. A cancelled or interrupted
                // import can never expose a partially written index to the reader.
                guard rename(output.path, self.destination(entry).path) == 0 else {
                    self.failed(entry.id, "Could not save this dictionary.")
                    return
                }
                self.loaded[entry.id] = prepared
                self.states[entry.id] = .ready(prepared.count)
            }
        }
        if !entry.isLocalOnly {
            work.completionBlock = { try? FileManager.default.removeItem(at: file) }
        }
        worker.addOperation(work)
    }

    func cancel(_ entry: DictionaryEntry) {
        guard let job = jobs.removeValue(forKey: entry.id) else { return }
        job.cancel()
        states[entry.id] = loaded[entry.id].map { .ready($0.count) }
    }

    func remove(_ entry: DictionaryEntry) {
        cancel(entry)
        let file = destination(entry)
        do {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            loaded[entry.id] = nil
            upgradeErrors[entry.id] = nil
            states[entry.id] = nil
        } catch { states[entry.id] = .failed(error.localizedDescription) }
    }
}
