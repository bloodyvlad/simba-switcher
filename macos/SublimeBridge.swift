import AppKit
import Carbon
import Darwin

struct SublimeFocus: Codable, Equatable {
    let pid: Int32
    let instance: String
    let window, view, revision, anchor, caret: Int
    let freshBoundary: Bool?
}

struct SublimeWord: Codable, Equatable {
    let focus: SublimeFocus
    let start: Int
    let text, trailing: String
    let nextIsBoundary: Bool?
    var hasSelection: Bool { focus.anchor != focus.caret }
}

enum SublimeBridge {
    private static let bundleID = "com.sublimetext.4"
    // One replace request can carry two strings, each hex-escaped in JSON.
    private static let maxFrame = 12 * StrokeSelection.maxUTF16 + 8192
    static var isFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID
            && FocusedEditor.keyboardApplication()?.bundleIdentifier == bundleID
    }

    static func focus() -> SublimeFocus? { request("focus") }
    static func word(allowSelection: Bool = true) -> SublimeWord? { request(allowSelection ? "word" : "caretWord") }
    static func stillMatches(_ saved: SublimeWord) -> Bool {
        if !saved.hasSelection && saved.text.contains(" ") {
            return request("matches", expected: saved) ?? false
        }
        return word(allowSelection: saved.hasSelection) == saved
    }
    static func keptThroughNextLetter(_ saved: SublimeWord, afterNewSpace: Bool) -> Bool {
        if !afterNewSpace { return request("kept", expected: saved) ?? false }
        let old = saved.focus
        guard !saved.hasSelection, saved.trailing.isEmpty, old.caret < Int.max, old.revision < Int.max else { return false }
        // The installed package checks the expected intervening revision and
        // verifies the complete word + space + new letter in the same view.
        let focus = SublimeFocus(pid: old.pid, instance: old.instance, window: old.window, view: old.view,
                                 revision: old.revision + 1, anchor: old.caret + 1, caret: old.caret + 1, freshBoundary: nil)
        let afterSpace = SublimeWord(focus: focus, start: saved.start, text: saved.text, trailing: " ", nextIsBoundary: nil)
        return request("kept", expected: afterSpace) ?? false
    }
    static func replace(_ saved: SublimeWord, with text: String) -> SublimeWord? {
        let limit = saved.hasSelection ? StrokeSelection.maxUTF16 : 96
        guard (1...limit).contains(text.utf16.count), (1...limit).contains(saved.text.utf16.count) else { return nil }
        return request("replace", expected: saved, replacement: text)
    }

    private struct Query: Encodable {
        let op: String
        let pid: Int32
        let deadline: Double
        let expected: SublimeWord?
        let replacement: String?
    }
    private struct Reply<T: Decodable>: Decodable { let result: T? }

    private static func request<T: Decodable>(_ op: String, expected: SublimeWord? = nil,
                                              replacement: String? = nil) -> T? {
        guard !IsSecureEventInputEnabled(), let app = FocusedEditor.keyboardApplication(),
              app.bundleIdentifier == bundleID, let bundle = app.bundleURL else { return nil }
        let pid = app.processIdentifier
        let directory = "/tmp/otc-switcher-\(geteuid())"
        var status = stat()
        guard lstat(directory, &status) == 0, status.st_uid == geteuid(),
              status.st_mode & S_IFMT == S_IFDIR, status.st_mode & 0o077 == 0 else { return nil }
        let path = directory + "/st4-\(pid).sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var enabled: Int32 = 1
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled))) == 0
        else { return nil }
        // One deadline for connecting, sending and receiving, even on partial IO.
        let end = DispatchTime.now().uptimeNanoseconds + 180_000_000
        let editDeadline = Date().timeIntervalSince1970 + 0.11
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let chars = path.utf8CString
        guard chars.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            chars.withUnsafeBytes { target.copyBytes(from: $0) }
        }
        let connected = withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connected != 0 {
            guard errno == EINPROGRESS, ready(fd, Int16(POLLOUT), end) else { return nil }
            var error: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else { return nil }
        }
        guard trustedPeer(fd, editorPID: pid, bundle: bundle),
              Date().timeIntervalSince1970 < editDeadline else { return nil }
        let query = Query(op: op, pid: pid, deadline: editDeadline,
                          expected: expected, replacement: replacement)
        guard var data = try? JSONEncoder().encode(query), data.count < maxFrame else { return nil }
        data.append(10)
        let sent = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count, ready(fd, Int16(POLLOUT), end) {
                let count = Darwin.send(fd, base.advanced(by: offset), raw.count - offset, 0)
                if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return offset == raw.count
        }
        guard sent else { return nil }
        var reply = Data(), buffer = [UInt8](repeating: 0, count: 16384)
        while reply.count < maxFrame, ready(fd, Int16(POLLIN), end) {
            let n = recv(fd, &buffer, min(buffer.count, maxFrame - reply.count), 0)
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n > 0 else { return nil }
            reply.append(contentsOf: buffer.prefix(n))
            if let newline = buffer.prefix(n).firstIndex(of: 10) {
                guard newline == n - 1, FocusedEditor.keyboardApplication()?.processIdentifier == pid else { return nil }
                return (try? JSONDecoder().decode(Reply<T>.self, from: reply))?.result
            }
        }
        return nil
    }

    private static func ready(_ fd: Int32, _ events: Int16, _ end: UInt64) -> Bool {
        var item = pollfd(fd: fd, events: events, revents: 0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < end else { return false }
            let timeout = Int32((end - now + 999_999) / 1_000_000)
            let count = poll(&item, 1, timeout)
            if count < 0 && errno == EINTR { continue }
            return count == 1 && item.revents & events != 0
        }
    }

    private static func trustedPeer(_ fd: Int32, editorPID: Int32, bundle: URL) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0, peer: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peer, &size) == 0, peer > 0 else { return false }
        var info = proc_bsdinfo(), path = [CChar](repeating: 0, count: 4096)
        guard proc_pidinfo(peer, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size,
              info.pbi_ppid == UInt32(editorPID), proc_pidpath(peer, &path, UInt32(path.count)) > 0 else { return false }
        let executable = URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
        let directory = bundle.appendingPathComponent("Contents/MacOS").resolvingSymlinksInPath()
        return executable.deletingLastPathComponent().path == directory.path
            && executable.lastPathComponent.hasPrefix("plugin_host-")
    }
}
