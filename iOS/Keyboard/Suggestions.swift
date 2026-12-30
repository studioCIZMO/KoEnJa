import SeamtypeCore
import UIKit

/// Korean and English suggestions for the bar, like the system keyboard's: corrections for a
/// typo, else completions. A typo with a fix found by one slip (a neighbor key, two keys swapped,
/// in English also a key too many or missing) is corrected on Space and punctuation, as are
/// English's dropped apostrophes (dont, im) and a lone i; that fix comes first.
/// Korean: iOS's spell checker has no Korean (it only completes), so a typo is a word missing
/// from SeamtypeCore's word lists, and fixes come from re-typing its keys with one slip.
/// English: UITextChecker's guesses and completions.
/// ponytail: one slip per word, no learning of words the user keeps; add a user dictionary
/// when names get "corrected".
@MainActor
struct Suggestions: Equatable {
    var words: [String] = []
    var autocorrect: String?
    /// Each word's keys (a Korean word's 2-set keys), to tell which key a pick swapped.
    var keys: [String: String] = [:]

    private static let checker = UITextChecker()

    /// Keys next to each key on QWERTY (same row and the rows above and below).
    static let neighbors: [Character: String] = {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map(Array.init)
        let offset: [Double] = [0, 0.5, 1.5] // each row's left edge, in keys
        var map: [Character: String] = [:]
        for (r, row) in rows.enumerated() {
            for (i, key) in row.enumerated() {
                let x = Double(i) + offset[r]
                map[key] = String(rows.indices.flatMap { r2 in
                    rows[r2].enumerated().filter { j, other in
                        other != key && abs(r2 - r) <= 1 && abs(Double(j) + offset[r2] - x) <= (r2 == r ? 1 : 0.5)
                    }.map(\.element)
                })
            }
        }
        return map
    }()

    /// The keys with one slip: each key swapped for a neighbor, two keys in the wrong order, or a
    /// key too many (pressed twice, or brushed on the way); `missing`: also each letter left out.
    static func oneSlip(_ keys: String, missing: Bool = false) -> [String] {
        // Avoid quadratic work for long tokens (URLs, identifiers, or a missing space).
        guard keys.count <= 64 else { return [] }
        let chars = Array(keys)
        var out: [String] = []
        for i in chars.indices {
            let lower = Character(chars[i].lowercased())
            for n in neighbors[lower] ?? "" {
                var c = chars
                c[i] = chars[i].isUppercase ? Character(n.uppercased()) : n
                out.append(String(c))
            }
            if i + 1 < chars.count, chars[i] != chars[i + 1] {
                var c = chars
                c.swapAt(i, i + 1)
                out.append(String(c))
            }
            if chars.count > 1 {
                var c = chars
                c.remove(at: i)
                out.append(String(c))
            }
        }
        return missing ? out + oneMissing(keys) : out
    }

    /// The keys with each letter put in at each place: one key left out (a touch that didn't land).
    static func oneMissing(_ keys: String, letters: String = "abcdefghijklmnopqrstuvwxyz", from: Int = 0) -> [String] {
        guard keys.count <= 64 else { return [] }
        let chars = Array(keys)
        var out: [String] = []
        for i in from...max(from, chars.count) {
            for letter in letters {
                var c = chars
                c.insert(letter, at: i)
                out.append(String(c))
            }
        }
        return out
    }

    static func korean(word: String, keys: String, model: KoreanModel) -> Suggestions {
        // iOS's lexicon knows words our lists miss (눌려 was "fixed" to 물려, 버그를 to 버스를):
        // a word it can complete, or completes to itself, is a word, not a typo.
        let range = NSRange(location: 0, length: (word as NSString).length)
        let known = checker.completions(forPartialWordRange: range, in: word, language: "ko_KR") ?? []
        let completions = Array(known.filter { $0 != word }.prefix(2))
        guard word.count >= 2, !model.isVocabularyWord(word), known.isEmpty,
              let composed = HangulComposer.compose(keys: keys) else { return Suggestions(words: completions) }
        // Stray jamo past a consonant just typed (은행ㅇㄴ): a key was dropped, no swap explains it;
        // the fix is then a syllable shorter. Jamo alone (ㅋㅋ, ㅇㅇ) is chat, not a typo.
        let broken = composed.isBroken
        guard !broken || !composed.syllables.isEmpty else { return Suggestions(words: completions) }
        // Fixes ranked: a word seen in real text first, then by how common its syllables are.
        var keysOf: [String: String] = [:]
        func ranked(_ candidates: [String]) -> [String] {
            var found: [String: String] = [:]
            for k in candidates { if let w = HangulComposer.compose(keys: k)?.text, found[w] == nil { found[w] = k } }
            let words = found.keys
                .filter { $0.count >= 2 && $0.count == word.count - (broken ? 1 : 0) && model.isVocabularyWord($0) }
                .sorted { a, b in
                    let (ka, kb) = (model.isKnownWord(a), model.isKnownWord(b))
                    if ka != kb { return ka }
                    let (sa, sb) = (syllableScore(a, model), syllableScore(b, model))
                    return sa != sb ? sa > sb : a < b
                }
            keysOf.merge(found) { a, _ in a }
            return words
        }
        // One slip first; only when none makes a word, a key left out: the slip log's retypes were
        // as often a dropped key as a wrong one. Only for a word with jamo left over (은행ㅇㄴ → 은행은,
        // 노리ㅡㄴ → 노리는), which no one means, and not its first key (ㅓㄹ어 could be 걸어, 떨어, 널어).
        var fixes = broken ? [] : ranked(oneSlip(keys))
        if fixes.isEmpty, !composed.strayJamo.isEmpty {
            fixes = ranked(oneMissing(keys, letters: "abcdefghijklmnopqrstuvwxyzQWERTOP", from: 1))
        }
        // A fix that only drops a key from a well-formed word is offered, not put in: the slip log's
        // were all words written without their space (그외는 → 그이는, 보낸것 → 보낸거, 되남 → 되나).
        let fix = fixes.first.flatMap { (keysOf[$0]?.count ?? 0) >= keys.count ? $0 : nil }
        return Suggestions(words: Array(fixes.prefix(2)), autocorrect: fix, keys: keysOf)
    }

    /// Words one neighbor key away from a word that is itself fine, where `near` says the touch at
    /// that key lay close to the neighbor (Kej's nearby-key suggestions): offered, never put in.
    static func nearby(keys: String, korean: KoreanModel?, english: EnglishModel?, near: (Int, Character) -> Bool) -> Suggestions {
        guard (2...32).contains(keys.count) else { return Suggestions() }
        let chars = Array(keys)
        var words: [String] = [], keysOf: [String: String] = [:]
        for i in chars.indices {
            for n in neighbors[Character(chars[i].lowercased())] ?? "" where near(i, n) {
                var c = chars
                c[i] = chars[i].isUppercase ? Character(n.uppercased()) : n
                let k = String(c)
                let word: String?
                if let korean {
                    word = HangulComposer.compose(keys: k).map(\.text).flatMap { korean.isVocabularyWord($0) ? $0 : nil }
                } else {
                    word = english?.isCommonWord(k) == true ? k : nil
                }
                if let word, keysOf[word] == nil { keysOf[word] = k; words.append(word) }
            }
        }
        return Suggestions(words: Array(words.prefix(3)), keys: keysOf)
    }

    private static func syllableScore(_ word: String, _ model: KoreanModel) -> Double {
        word.reduce(0) { $0 + model.syllableLogProbability($1) }
    }

    /// The system keyboard's fixes that aren't spelling: an apostrophe left out, a lone i.
    /// Words that are also words without it (well, its, wont, ill, lets, wed, id) are left alone.
    static let apostrophes: [String: String] = [
        "i": "I", "im": "I'm", "ive": "I've",
        "dont": "don't", "doesnt": "doesn't", "didnt": "didn't", "isnt": "isn't", "arent": "aren't",
        "wasnt": "wasn't", "werent": "weren't", "cant": "can't", "couldnt": "couldn't",
        "shouldnt": "shouldn't", "wouldnt": "wouldn't", "havent": "haven't", "hasnt": "hasn't",
        "hadnt": "hadn't", "youre": "you're", "youve": "you've", "youll": "you'll", "theyre": "they're",
        "theyve": "they've", "thats": "that's", "whats": "what's", "theres": "there's",
        "shes": "she's", "hes": "he's", "itll": "it'll", "weve": "we've",
        // the three-letter slips everyone makes; other words that short are left alone (below)
        "teh": "the", "hte": "the", "adn": "and",
    ]

    /// `complete`: offer completions of a correct word; `correct`: look for the autocorrect fix.
    static func english(word: String, model: EnglishModel, complete: Bool = true, correct: Bool = true) -> Suggestions {
        if let fix = apostrophes[word.lowercased()], word != fix {
            // Capitalized as typed (Dont → Don't); I stays I.
            let cased = word.first?.isUppercase == true ? fix.prefix(1).uppercased() + fix.dropFirst() : fix
            return Suggestions(words: [cased], autocorrect: cased)
        }
        let range = NSRange(location: 0, length: (word as NSString).length)
        let typo = word.count >= 2 && !model.isKnownWord(word.lowercased())
            && checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: "en_US").location != NSNotFound
        guard typo else { return Suggestions(words: complete ? completions(word, language: "en_US") : []) }
        let guesses = (checker.guesses(forWordRange: range, in: word, language: "en_US") ?? [])
            .filter { !$0.contains(" ") && !$0.contains("-") }
        guard correct else { return Suggestions(words: Array(guesses.prefix(2))) }
        // Only a guess one slip away is trusted for autocorrect; others are just offered.
        let slips = Set(oneSlip(word.lowercased(), missing: true))
        // Among those the most common word (SCOWL's level; teh is the, not tech), then one that
        // keeps every key typed (helo is hello, not help), then the spell checker's order.
        let typed = word.lowercased()
        // A name is offered, not put in: erc became Eric twice and was taken back both times.
        let named = word.first?.isUppercase == true
        // Three letters or fewer are offered, not put in: in the slip log six of seven such fixes
        // were taken back at once (otp → top, mbc → nbc, dt → dot; こl → kohl from "kol").
        let fix = word.count < 4 ? nil : guesses.enumerated().filter { slips.contains($0.element.lowercased()) && (named || $0.element.first?.isUppercase != true) }.min { a, b in
            func rank(_ g: String) -> (Int, Int) {
                (model.level(g.lowercased()) ?? 99, isSubsequence(typed, of: g.lowercased()) ? 0 : 1)
            }
            let (ra, rb) = (rank(a.element), rank(b.element))
            return ra != rb ? ra < rb : a.offset < b.offset
        }?.element
        let words = fix.map { fix in [fix] + guesses.filter { $0 != fix } } ?? guesses
        return Suggestions(words: Array(words.prefix(2)), autocorrect: fix)
    }

    nonisolated private static func isSubsequence(_ short: String, of long: String) -> Bool {
        var rest = Substring(long)
        for c in short {
            guard let i = rest.firstIndex(of: c) else { return false }
            rest = rest[rest.index(after: i)...]
        }
        return true
    }

    private static func completions(_ word: String, language: String) -> [String] {
        let range = NSRange(location: 0, length: (word as NSString).length)
        return (checker.completions(forPartialWordRange: range, in: word, language: language) ?? [])
            .filter { $0 != word }.prefix(2).map { $0 }
    }
}
