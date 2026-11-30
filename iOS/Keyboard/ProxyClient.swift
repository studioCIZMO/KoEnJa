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
/// A range that doesn't end at the cursor (the user moved it after a word went in, then ⌫ on
/// the guesses listed for it) is left alone: deleting from the cursor would take other text.
/// ponytail: left alone, not reached; move the cursor with adjustTextPosition if the session
/// ever needs one.
@MainActor
final class ProxyClient: TextClient {
    let proxy: UITextDocumentProxy
    /// The word being composed, already in the document before the cursor.
    private(set) var marked = ""

    init(proxy: UITextDocumentProxy) { self.proxy = proxy }

    /// Committed text before the cursor.
    private var committed: String {
        let before = proxy.documentContextBeforeInput ?? ""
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
        guard deleteBack(range) else { return }
        setMarkedText(text)
    }

    func insertText(_ text: String, replacing range: NSRange?) {
        TraceLog.write("insert [\(text)] replacing \(range.map { "\($0)" } ?? "nil") \(context)")
        defer { TraceLog.write("  after \(context)") }
        if let range {
            guard deleteBack(range) else { return }
            proxy.insertText(text)
        } else {
            replaceMarked(with: text) // the word turns into the committed text
        }
    }

    /// The proxy's text before the cursor ends where a selection starts; its length matters to
    /// the session, which leaves words alone (cycle, fixes) while text is selected.
    func selectedRange() -> NSRange {
        NSRange(location: (committed as NSString).length + (marked as NSString).length,
                length: ((proxy.selectedText ?? "") as NSString).length)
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
        let before = proxy.documentContextBeforeInput
        guard proxy.selectedText?.isEmpty == false || (before.map { !$0.hasSuffix(marked) } ?? false) else { return false }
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
        guard !marked.isEmpty else {
            if !text.isEmpty { proxy.insertText(text) }
            return
        }
        if let before = proxy.documentContextBeforeInput, !before.hasSuffix(marked) {
            TraceLog.write("  stale marked [\(marked)] \(context)")
            if typingOn, !text.isEmpty { proxy.insertText(text) }
            return
        }
        let same = zip(marked, text).prefix { $0 == $1 }.count
        for _ in 0..<(marked.count - same) { proxy.deleteBackward() }
        let rest = String(text.dropFirst(same))
        if !rest.isEmpty { proxy.insertText(rest) }
    }

    /// deleteBackward removes one character (grapheme) at a time.
    /// Deletes `range`, which must end at the cursor with nothing selected (false: it doesn't, and
    /// nothing is touched; deleteBackward would take the selection first), the word being composed
    /// included (3じ before 3時): measured before the word goes, which shortens the text it's
    /// measured in (3ji gave 33時).
    private func deleteBack(_ range: NSRange) -> Bool {
        guard NSMaxRange(range) == ((proxy.documentContextBeforeInput ?? "") as NSString).length,
              (proxy.selectedText ?? "").isEmpty else {
            TraceLog.write("  deleteBack \(range) NOT AT CURSOR \(context)")
            return false
        }
        let text = text(in: range)
        let word = marked.count
        replaceMarked(with: "")
        guard let text else { TraceLog.write("  deleteBack \(range) NO TEXT \(context)"); return true }
        TraceLog.write("  deleteBack \(text.count) [\(text)]")
        for _ in 0..<max(text.count - word, 0) { proxy.deleteBackward() }
        return true
    }
}
