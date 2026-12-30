import Foundation

/// What the keyboard corrected, one line per event, in the App Group (slips.log), in every build:
/// which keys were taken back and retyped as which (SLIP k→l dx dy toward learned), what the
/// bar replaced (PICK, FIX) and whether a fix was undone right after (VETO), what the touch model
/// moved (NEAR, EDGE, LEARN), and (1.0.17) a key that stalled on the main thread (SLOW kind ms
/// xpc=ms/n), to find real-device lag. The app shows it
/// under 오타 기록 with a share button, so a tester can send it without a debug build. No
/// keystrokes as such: only the words a correction touched, never in a password field.
/// Capped: past 256 KB the oldest half goes.
enum SlipLog {
    static let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.cizmo.koenja")?
        .appendingPathComponent("slips.log")
    static let cap = 256 * 1024
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    /// The file work (open, lock, append, trim) is off the caller's thread: it ran on the
    /// keyboard's main thread between keys, even from hit-testing. In order, one at a time.
    private static let queue = DispatchQueue(label: "com.cizmo.koenja.sliplog", qos: .utility)

    static func write(_ line: @autoclosure () -> String) {
        guard let url, let data = "\(stamp.string(from: Date())) \(line())\n".data(using: .utf8) else { return }
        queue.async { append(data, to: url) }
    }

    /// Waits for the lines written so far (the app reading the log, tests).
    static func flush() { queue.sync {} }

    private static func append(_ data: Data, to url: URL) {
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() } // also releases the lock
            flock(handle.fileDescriptor, LOCK_EX) // serialize append/trim with the app's clear()
            let end = try handle.seekToEnd()
            try handle.write(contentsOf: data)
            if !excluded { excludeFromBackup(url) } // a log left by 1.0.7 never had the attribute
            // Trim in place on the same inode (not an atomic replace), so clear()'s lock on that
            // inode holds and a clear racing in can't be undone by writing the old tail back.
            if end + UInt64(data.count) > cap, let all = try? Data(contentsOf: url) {
                var tail = all.suffix(all.count / 2)
                if let newline = tail.firstIndex(of: UInt8(ascii: "\n")) { tail = tail.suffix(from: newline + 1) }
                try handle.seek(toOffset: 0)
                try handle.write(contentsOf: Data(tail))
                try handle.truncate(atOffset: UInt64(tail.count))
            }
        } catch {
            try? data.write(to: url) // no file yet (or unwritable: then nothing is logged)
            excludeFromBackup(url)
        }
    }

    /// Set once this process has excluded the file; a failure is retried on the next write.
    private static var excluded = false

    /// On this device only, as the app says: not in iCloud or computer backups.
    private static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = url
        excluded = (try? file.setResourceValues(values)) != nil
    }

    static func read() -> String { flush(); return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" }

    /// Empties the log. Truncates the file in place under the same advisory lock write() takes, so a
    /// clear can't race an append or a trim-rewrite and resurrect the tail; the inode (and its backup
    /// exclusion) stays. Falls back to removeItem only if the file can't be opened for writing.
    static func clear() {
        flush()
        guard let url else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            flock(handle.fileDescriptor, LOCK_EX)
            try? handle.truncate(atOffset: 0)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// "k→l: 12" lines from the SLIP events, most frequent first: which keys get mistyped for which.
    static func summary(_ text: String) -> [(pair: String, count: Int)] {
        var counts: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            let p = line.split(separator: " ")
            if p.count > 3, p[2] == "SLIP" { counts[String(p[3]), default: 0] += 1 }
        }
        return counts.map { (pair: $0.key, count: $0.value) }.sorted { $0.count > $1.count || ($0.count == $1.count && $0.pair < $1.pair) }
    }
}
