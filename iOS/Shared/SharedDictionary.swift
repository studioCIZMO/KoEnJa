import Foundation
import SeamtypeCore

/// How many words the keyboard has put in, per language, for the app's home screen: counts in the
/// App Group defaults ("wordsKorean", "wordsJapanese", "wordsEnglish"), never what was typed, and
/// nothing from a password field.
enum WordCounts {
    static func key(_ language: LanguagePreferences.Language) -> String { "words" + language.rawValue.capitalized }

    /// The engine's language of a word that went in: a mixed word (github에) counts as Korean.
    static func add(_ language: Language, defaults: UserDefaults? = LanguagePreferences.defaults) {
        let key = key(language == .japanese ? .japanese : language == .english ? .english : .korean)
        defaults?.set((defaults?.integer(forKey: key) ?? 0) + 1, forKey: key)
    }

    static func count(_ language: LanguagePreferences.Language, defaults: UserDefaults? = LanguagePreferences.defaults) -> Int {
        defaults?.integer(forKey: key(language)) ?? 0
    }
}

/// The engine's user dictionary (dictionary.json) in the App Group, so the app can list and edit
/// what the keyboard learned. Before 1.0.21 it was in the keyboard's own container
/// (Application Support/Araso), where the app can't read it.
enum SharedDictionary {
    static let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.cizmo.koenja")?
        .appendingPathComponent("dictionary.json")

    /// Where the keyboard keeps its dictionary: the group's file with Full Access (without it the
    /// extension can't write there), else `old`, its own container's. A dictionary found at `old`
    /// while the group is usable (from before the move, or learned while Full Access was off) is
    /// merged into the group's, whose entries win, and renamed `dictionary.json.migrated`.
    static func keyboardStore(group: URL? = url, old: URL?, fullAccess: Bool) -> URL? {
        guard fullAccess, let group else { return old }
        guard let old, let data = try? Data(contentsOf: old) else { return group }
        guard let found = UserDictionary.decode(data) else { return group } // unreadable: left where it is
        var merged = UserDictionary()
        if let data = try? Data(contentsOf: group) {
            guard let saved = UserDictionary.decode(data) else { return group } // the engine sets it aside
            merged = saved
        }
        let ids = Set(merged.entries.map(\.id))
        for entry in found.entries where !ids.contains(entry.id) { merged.add(entry) }
        guard let out = merged.encoded(), (try? out.write(to: group, options: .atomic)) != nil else { return old }
        let done = old.appendingPathExtension("migrated")
        try? FileManager.default.removeItem(at: done)
        try? FileManager.default.moveItem(at: old, to: done)
        return group
    }

    /// The app's view of the file: empty when there is none, nil when it can't be read (then it
    /// isn't written either).
    static func load(_ url: URL? = url) -> UserDictionary? {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return UserDictionary() }
        return (try? Data(contentsOf: url)).flatMap(UserDictionary.decode)
    }

    /// The app changed the file: a keyboard that is up (in the app's own fields) reads it again
    /// at once, so the next word it learns isn't written over the change from its older copy.
    static let changed = CFNotificationName("com.cizmo.koenja.dictionary.changed" as CFString)

    /// Reads the file again, changes it and writes it back (the keyboard may have learned a word
    /// since the app last read it), then tells the keyboard (`changed`). Nil when the file can't
    /// be read or written: nothing changed.
    /// ponytail: no lock between the two processes; a word learned in the same instant is lost.
    @discardableResult
    static func update(_ url: URL? = url, _ change: (inout UserDictionary) -> Void) -> UserDictionary? {
        guard let url, var dictionary = load(url) else { return nil }
        change(&dictionary)
        guard let data = dictionary.encoded(), (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), changed, nil, nil, true)
        return dictionary
    }

    /// A word to add as the user wrote it: Hangul by its 2-set keys (깃허브 → rltgjqm), Latin letters
    /// as English in lower case (the word as written kept for the list). Japanese is typed as its
    /// romaji keys (`japanese`), since kana and kanji don't say which keys made them. Nil for
    /// anything else (spaces, digits, mixed scripts).
    static func entry(for word: String, japanese: Bool = false) -> UserDictionary.Entry? {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let letters = !word.isEmpty && word.count <= 32 && word.allSatisfy { $0.isASCII && $0.isLetter }
        if japanese {
            return letters ? UserDictionary.Entry(keys: word.lowercased(), language: .japanese, source: .user) : nil
        }
        if let keys = DubeolsikLayout.keys(for: word) { return UserDictionary.Entry(keys: keys, language: .korean, source: .user) }
        guard letters else { return nil }
        let keys = word.lowercased()
        return UserDictionary.Entry(keys: keys, language: .english, text: keys == word ? nil : word, source: .user)
    }

    /// The word as the list shows it.
    static func display(_ entry: UserDictionary.Entry) -> String {
        entry.text ?? entry.language.map { UserDictionary.reading(entry.keys, as: $0) } ?? entry.keys
    }
}
