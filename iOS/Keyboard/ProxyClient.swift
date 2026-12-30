import SeamtypeCore
import UIKit

/// SeamtypeCore's `TextClient` on top of iOS's `UITextDocumentProxy`.
///
/// The word being composed goes in as ordinary text, not marked text: web forms drop marked
/// text when the focus moves to the next field (a name typed in Safari vanished), and the
/// keyboard only hears about it afterwards. Each change deletes the end of the word that
/// differs and types the new end, like the system's Korean keyboard does.
///
/// A keyboard extension can't address the document by absolute position, so ranges are
/// measured in the text before the cursor that the proxy shares (UTF-16, like NSString).
/// InputSession only ever replaces ranges that end at the cursor (the digits before a phrase,
/// the word committed just before), and those are deleted back from the cursor.
/// ponytail: a range that doesn't end at the cursor is treated as if it did; move the cursor
/// with adjustTextPosition if the session ever starts using one.
@MainActor
final class ProxyClient: TextClient {
    let proxy: UITextDocumentProxy
    /// The word being composed, already in the document before the cursor.
    private(set) var marked = ""

    /// The word being composed turned into committed text: once per word typed (not for a word
    /// already in the document that is switched or fixed afterwards, nor for symbols alone).
    var wordCommitted: (() -> Void)?

    init(proxy: UITextDocumentProxy) { self.proxy = proxy }

    /// Field diagnostics (1.0.17): time spent waiting on the host app over XPC (context reads,
    /// inserts, deletes) and how many such calls, per key. The controller resets these before a
    /// key and logs a SLOW line when the key stalls, to tell host round-trips from engine compute.
    /// ponytail: remove once the lag source is pinned.
    static var xpcTime: Double = 0
    static var xpcCalls = 0
    /// Times one host round-trip into the per-key totals (also used by the controller's own
    /// passToApp, so a key the session passes straight through is counted the same way).
    @inline(__always) static func timed<T>(_ body: () -> T) -> T {
        let t = CACurrentMediaTime()
        defer { xpcTime += CACurrentMediaTime() - t; xpcCalls += 1 }
        return body()
    }
    @inline(__always) private func xpc<T>(_ body: () -> T) -> T { Self.timed(body) }
    private func contextBefore() -> String? { xpc { proxy.documentContextBeforeInput } }
    private func selected() -> String? { xpc { proxy.selectedText } }
    private func insert(_ text: String) { xpc { proxy.insertText(text) } }
    private func deleteOne() { xpc { proxy.deleteBackward() } }

    /// Committed text before the cursor.
    private var committed: String {
        let before = contextBefore() ?? ""
        return !marked.isEmpty && before.hasSuffix(marked) ? String(before.dropLast(marked.count)) : before
    }

    /// The proxy's view of the text before the cursor, for the trace.
    private var context: String { "ctx=[\(proxy.documentContextBeforeInput ?? "nil")] marked=[\(marked)]" }

    func setMarkedText(_ text: String) {
        TraceLog.write("setMarked [\(text)] \(context)")
        replaceMarked(with: text, typingOn: true)
        marked = text
    }

    func setMarkedText(_ text: String, replacing range: NSRange) {
        TraceLog.write("setMarked [\(text)] replacing \(range) \(context)")
        deleteBack(range)
        setMarkedText(text)
    }

    func insertText(_ text: String, replacing range: NSRange?) {
        TraceLog.write("insert [\(text)] replacing \(range.map { "\($0)" } ?? "nil") \(context)")
        defer { TraceLog.write("  after \(context)") }
        if !marked.isEmpty, text.contains(where: \.isLetter) { wordCommitted?() }
        if let range {
            deleteBack(range)
            insert(text)
        } else {
            replaceMarked(with: text) // the word turns into the committed text
        }
    }

    /// The proxy's text before the cursor ends where a selection starts; its length matters to
    /// the session, which leaves words alone (cycle, fixes) while text is selected.
    func selectedRange() -> NSRange {
        NSRange(location: (committed as NSString).length + (marked as NSString).length,
                length: ((selected() ?? "") as NSString).length)
    }

    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location: NSNotFound, length: 0)
            : NSRange(location: (committed as NSString).length, length: (marked as NSString).length)
    }

    func text(in range: NSRange) -> String? {
        let all = (committed + marked) as NSString
        guard range.location >= 0, range.location <= all.length,
              range.length >= 0, range.length <= all.length - range.location else { return nil }
        return all.substring(with: range)
    }

    /// The text before the cursor no longer ends with the word being composed. No text there at
    /// all (nil: an emptied field, as after a chat app sends the message) is the word gone too;
    /// taking nil for "unknown" kept the sent word's keys, and the next key typed them again
    /// (ㅎㅎ sent, then s gave "ggs").
    private var wordGone: Bool { !(contextBefore() ?? "").hasSuffix(marked) }

    /// After the app says the text or selection changed: whether the word being composed is
    /// no longer right before the cursor (the user moved it, an undo, autofill). Then it's
    /// forgotten as typed, so the session can start afresh without deleting anything.
    /// Text selected (even right after the word) counts too: the next key replaces the selection,
    /// as the system keyboard does, instead of going on with the word and deleting the selection
    /// along with its end (가 composing, X after it selected, s gave 가간).
    /// ponytail: a suffix check, not azooKey's log of expected edits; the cursor moved to
    /// right after the same text again isn't noticed.
    func resetIfMovedAway() -> Bool {
        guard !marked.isEmpty else { return false }
        guard selected()?.isEmpty == false || wordGone else { return false }
        TraceLog.write("moved away from [\(marked)] \(context)")
        marked = ""
        return true
    }

    /// Turns the word on screen into `text`, touching only the end that differs (거 → 건: one
    /// delete, one insert). If the text before the cursor no longer ends with the word (the
    /// cursor moved, another field), the word is left alone; `text` is still typed if the user
    /// is typing on, but not for a commit (the keyboard closing after the focus moved).
    private func replaceMarked(with text: String, typingOn: Bool = false) {
        defer { marked = "" }
        // The word goes in as it stands (most commits): nothing to delete or insert, so the host
        // isn't asked whether it is still there.
        if !typingOn, text == marked { return }
        guard !marked.isEmpty else {
            if !text.isEmpty { insert(text) }
            return
        }
        if wordGone {
            TraceLog.write("  stale marked [\(marked)] \(context)")
            if typingOn, !text.isEmpty { insert(text) }
            return
        }
        let same = zip(marked, text).prefix { $0 == $1 }.count
        for _ in 0..<(marked.count - same) { deleteOne() }
        let rest = String(text.dropFirst(same))
        if !rest.isEmpty { insert(rest) }
    }

    /// deleteBackward removes one character (grapheme) at a time.
    /// Deletes `range`, which ends at the cursor, the word being composed included (3じ before 3時):
    /// measured before the word goes, which shortens the text it's measured in (3ji gave 33時).
    private func deleteBack(_ range: NSRange) {
        let text = text(in: range)
        let word = marked.count
        replaceMarked(with: "")
        guard let text else { return TraceLog.write("  deleteBack \(range) NO TEXT \(context)") }
        TraceLog.write("  deleteBack \(text.count) [\(text)]")
        for _ in 0..<max(text.count - word, 0) { deleteOne() }
    }
}
