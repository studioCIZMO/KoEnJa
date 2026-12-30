import Foundation

/// The corrections this person makes, learned from their own retyping: a word taken back and
/// retyped with one or two keys different, then committed (rlfk, ⌫⌫, la, Space → rlla) is a
/// pair wrong→right. From the second such correction the right form is the fix Space puts in and
/// the bar shows first, as a learned autocorrection (one could be a change of mind, cat → car; a
/// wrong learned fix is undone with ⌫ and then vetoed). Keys (2-set for Korean), not text, so the fix
/// follows the language. In the App Group ("personalFixes": lines wrong TAB right TAB count).
/// A fix taken back the moment it landed (⌫ right after) is vetoed: autocorrect() and the bar
/// stop offering that exact word→fix. Keyed by the applied text, so it covers a learned personal
/// fix and a built-in autocorrect alike. In the App Group ("vetoedFixes": lines wrong TAB fix).
enum PersonalFixes {
    // minCount 2 (was 3): a repeated typo becomes an autofix one retype sooner — the slip log showed
    // the same pairs retyped again and again before 3 ever hit. A wrong one the user undoes is vetoed
    // (and then suppressed), so learning sooner is safe. ponytail: raise back to 3 if it over-fixes.
    static let key = "personalFixes", minCount = 2, maxPairs = 500
    static let vetoKey = "vetoedFixes", maxVetoes = 300

    /// The lists as last parsed, by the saved string they came from: both were split again on
    /// every lookup (several a word, on the keyboard's main thread). The string is still read,
    /// so a change by the app or another keyboard process is seen.
    private static var parsed: (raw: String, list: [(wrong: String, right: String, count: Int)]) = ("", [])
    private static var parsedVetoes: (raw: String, set: Set<String>) = ("", [])

    static func load() -> [(wrong: String, right: String, count: Int)] {
        let raw = LanguagePreferences.defaults?.string(forKey: key) ?? ""
        if raw != parsed.raw {
            parsed = (raw, raw.split(separator: "\n").compactMap { line in
                let p = line.split(separator: "\t")
                return p.count == 3 ? Int(p[2]).map { (String(p[0]), String(p[1]), $0) } : nil
            })
        }
        return parsed.list
    }

    static func save(_ list: [(wrong: String, right: String, count: Int)]) {
        LanguagePreferences.defaults?.set(list.map { "\($0.wrong)\t\($0.right)\t\($0.count)" }.joined(separator: "\n"), forKey: key)
    }

    /// One more time `wrong` was retyped as `right`. Returns the pair's count.
    @discardableResult
    static func record(wrong: String, right: String) -> Int {
        var list = load()
        if let i = list.firstIndex(where: { $0.wrong == wrong }) {
            list[i] = (wrong, right, right == list[i].right ? list[i].count + 1 : 1)
        } else {
            list.append((wrong, right, 1))
            if list.count > maxPairs { list.removeFirst(list.count - maxPairs) }
        }
        save(list)
        return list.first { $0.wrong == wrong }?.count ?? 0
    }

    /// The keys to put in for `keys`, once the pair has been seen `minCount` times.
    static func fix(for keys: String) -> String? {
        load().first { $0.wrong == keys && $0.count >= minCount }?.right
    }

    static func remove(wrong: String) { save(load().filter { $0.wrong != wrong }) }

    static func loadVetoes() -> [String] {
        (LanguagePreferences.defaults?.string(forKey: vetoKey) ?? "").split(separator: "\n").map(String.init)
    }

    /// The person undid word→fix the instant it was applied: don't offer it again.
    /// ponytail: one veto suppresses the exact pair for good (record() does not clear it); to bring
    /// it back, clear the keyboard's data. Add app-side list management if it proves too sticky.
    static func veto(wrong: String, fix: String) {
        let k = "\(wrong)\t\(fix)"
        var list = loadVetoes().filter { $0 != k }
        list.append(k)
        if list.count > maxVetoes { list.removeFirst(list.count - maxVetoes) }
        LanguagePreferences.defaults?.set(list.joined(separator: "\n"), forKey: vetoKey)
    }

    static func isVetoed(wrong: String, fix: String) -> Bool {
        let raw = LanguagePreferences.defaults?.string(forKey: vetoKey) ?? ""
        if raw != parsedVetoes.raw { parsedVetoes = (raw, Set(raw.split(separator: "\n").map(String.init))) }
        return parsedVetoes.set.contains("\(wrong)\t\(fix)")
    }

    static func clearVetoes() { LanguagePreferences.defaults?.removeObject(forKey: vetoKey) }

    /// Whether going from the longest form typed to the committed one is a correction: both at
    /// least 3 keys, neither a prefix of the other (typing on, or an overshoot taken back), and
    /// at most two edits apart (a slip or two, not another word).
    static func isCorrection(longest: String, final: String) -> Bool {
        guard longest.count >= 3, final.count >= 3, longest != final,
              !final.hasPrefix(longest), !longest.hasPrefix(final) else { return false }
        return editDistance(longest, final) <= 2
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var prev = Array(0...b.count), cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...max(a.count, 1) where i <= a.count {
            cur[0] = i
            for j in 1...max(b.count, 1) where j <= b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }
}
