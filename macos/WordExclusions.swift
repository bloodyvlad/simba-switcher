import Foundation
import Darwin

/// The original UTF-8 exclusion list stays readable across upgrades.
final class WordExclusions {
    let fileURL: URL
    private var words: [String: String] = [:]
    private let lock = NSLock()
    private var lastRead: Date?

    init(fileURL: URL) {
        self.fileURL = fileURL
        reload()
    }

    private func key(_ spelling: String) -> String {
        spelling.precomposedStringWithCanonicalMapping.lowercased()
    }

    func contains(_ text: String) -> Bool {
        lock.withLock { words[key(text)] != nil }
    }

    var entries: [String] {
        lock.withLock { Array(words.values) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func index(_ lines: [String]) {
        var fresh: [String: String] = [:]
        for line in lines where isValidSwitchingWord(line) { fresh[key(line)] = line }
        lock.withLock { words = fresh }
    }

    // The app serializes disk operations on its word queue.
    func reload() {
        do {
            let modified = try FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate] as? Date
            if let modified, modified == lastRead { return }
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            index(contents.split(whereSeparator: \.isNewline).map(String.init))
            lastRead = modified
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            index([])
            lastRead = nil
        } catch {
            // Retain the last readable list during an incomplete external edit.
        }
    }

    // A stable lock file also protects independent writers during an atomic rename.
    private func edit(_ change: (inout [String]) throws -> Void) throws {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(fileURL.appendingPathExtension("lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let contents: String
        do { contents = try String(contentsOf: fileURL, encoding: .utf8) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            contents = ""
        }
        let before = contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var lines = before
        if lines.last == "" { lines.removeLast() }
        let original = lines
        try change(&lines)
        if lines != original {
            let temp = dir.appendingPathComponent("." + UUID().uuidString)
            defer { try? fm.removeItem(at: temp) }
            let data = Data((lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n").utf8)
            guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: temp)
            guard rename(temp.path, fileURL.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        index(lines)
        lastRead = nil
    }

    func add(_ word: String) throws {
        guard isValidSwitchingWord(word) else { return }
        try edit { lines in
            if !lines.contains(where: { key($0) == key(word) }) { lines.append(word) }
        }
    }

    func save(previous: String?, word: String) throws {
        guard isValidSwitchingWord(word) else { throw WordListError.invalidWord }
        try edit { lines in
            let source = previous.map(key)
            if let source, !lines.contains(where: { key($0) == source }) { throw WordListError.missing }
            if source != key(word), lines.contains(where: { key($0) == key(word) }) { throw WordListError.duplicate }
            if let source { lines.removeAll { key($0) == source } }
            lines.append(word)
        }
    }

    func remove(_ word: String) throws {
        try edit { lines in lines.removeAll { key($0) == key(word) } }
    }
}
