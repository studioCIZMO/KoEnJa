import SeamtypeCore
import Cocoa

/// What every input controller shares: settings, the decision engine and the kanji converter.
/// A change bumps `generation`; each controller then commits what it was composing and
/// continues with a fresh `InputSession` built from the new state, so nothing needs a restart.
@MainActor
final class Runtime {
    static let shared = Runtime()

    private(set) var settings: Settings
    private(set) var engine: DictionaryEngine
    /// KoEnJa: the engine's scorer, which `Settings.priority` tilts.
    private var heuristic: HeuristicEngine
    private(set) var converter: JapaneseConverter?
    /// Whether the engine has the Japanese model and the converter is made: Japanese is on in the
    /// Languages tab, or an app turns it on itself (`AppPolicies.turnsJapaneseOn`). Where it is on
    /// is each session's to pick, from its app's policy.
    private(set) var japaneseLoaded: Bool
    /// Converters a kanji reset threw away, which a replaced session must not save.
    let discardedConverters = DiscardedConverters()
    private(set) var generation = 0
    /// The controller of the text field in front, which a vim mode change is about.
    weak var active: InputController?
    /// KoEnJa: when a key last reached the input method; an automatic update waits for a quiet moment.
    var lastKey = Date.distantPast
    /// The latest vim mode change and the app vim runs in. Vim's FocusGained can arrive before
    /// macOS activates the terminal's controller (and FocusLost after), so a controller
    /// activated in that app catches up on it.
    private(set) var lastVim: (signal: VimSignal, app: String?)?

    private init() {
        AppPolicies.migrateSwitchKey()
        settings = Settings.load()
        Localization.language = settings.displayLanguage
        LatinLayout.active = settings.latinLayout
        KoreanLayout.active = settings.koreanLayout
        LatinLayout.activeRomaji = settings.japaneseLayout
        RomajiComposer.zSymbols = settings.zSymbols
        japaneseLoaded = Self.needsJapanese(settings)
        (engine, heuristic) = Self.makeEngine(japanese: japaneseLoaded)
        Self.tilt(heuristic, toward: settings.priority)
        converter = japaneseLoaded ? Self.makeConverter(settings) : nil
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: SettingsNotice.changed, object: nil, queue: .main) { note in
            let kanjiReset = note.object as? String == SettingsNotice.kanjiReset
            MainActor.assumeIsolated { Runtime.shared.reloadFromDisk(kanjiReset: kanjiReset) }
        }
        center.addObserver(forName: vimNotification, object: nil, queue: .main) { note in
            guard let signal = (note.object as? String).flatMap(VimSignal.init(rawValue:)) else { return }
            let app = note.userInfo?[VimSignal.appKey] as? String
            MainActor.assumeIsolated {
                Runtime.shared.lastVim = (signal, app)
                Runtime.shared.active?.vimChanged(to: signal, from: app)
            }
        }
    }

    /// Order of authority: the user's dictionary (words added, or corrected the same way twice;
    /// one correction only nudges), then mixed-word splitting
    /// (github에, x에, hello월드, githubで), then the heuristic.
    private static func needsJapanese(_ settings: Settings) -> Bool {
        settings.japanese || AppPolicies.load().turnsJapaneseOn
    }

    private static func makeEngine(japanese: Bool) -> (DictionaryEngine, HeuristicEngine) {
        let heuristic = HeuristicEngine(japanese: japanese ? JapaneseModel.shared : nil)
        let engine = DictionaryEngine(base: SplittingEngine(base: heuristic, english: heuristic.english,
                                                            japanese: heuristic.segmenter),
                                      english: heuristic.english, korean: heuristic.korean,
                                      japaneseParticles: heuristic.segmenter != nil,
                                      sharedURL: DictionaryEngine.myTypelessURL)
        // An open settings window shows a word learned while typing at once, not on its next activation.
        engine.saved = { SettingsNotice.postFromInputMethod() }
        return (engine, heuristic)
    }

    /// HeuristicEngine's own japaneseOffset, which the tilt adds to.
    private static let japaneseOffset = 0.5

    /// KoEnJa: the priority language goes first, then the rest as Korean, English, Japanese, each
    /// rank 0.3 behind (iOS's LanguagePreferences.rankStep, against the engine's 0.8 context bias).
    /// No priority leaves Araso's scores as they are.
    static func tilt(_ heuristic: HeuristicEngine, toward priority: String?) {
        let base = japaneseOffset
        guard let first = priority.flatMap(Language.init(rawValue:)) else {
            heuristic.koreanOffset = 0
            heuristic.japaneseOffset = base
            return
        }
        let order = [first] + [Language.korean, .english, .japanese].filter { $0 != first }
        func bonus(_ language: Language) -> Double { -Double(order.firstIndex(of: language)!) * 0.3 }
        heuristic.koreanOffset = bonus(.korean) - bonus(.english)
        heuristic.japaneseOffset = base + bonus(.japanese) - bonus(.english)
    }

    /// KoEnJa: the languages the priority key goes through, Japanese only when it is on.
    var priorities: [Language] {
        [.korean, .english, .japanese].filter { $0 == .english || ($0 == .korean ? settings.korean : settings.japanese) }
    }

    /// KoEnJa: the priority key: the next language goes first. Returns it.
    func nextPriority() -> Language {
        let list = priorities
        let now = settings.priority.flatMap(Language.init(rawValue:)).flatMap(list.firstIndex(of:)) ?? -1
        let next = list[(now + 1) % list.count]
        // Saved and applied to the scorer only: no new generation, so the word being typed, a
        // pause and vim's mode all stay (update() would replace every session).
        var new = Settings.load()
        new.priority = next.rawValue
        do { try new.save() } catch { NSLog("KoEnJa: could not save settings: %@", error.localizedDescription) }
        settings.priority = next.rawValue
        Self.tilt(heuristic, toward: settings.priority)
        SettingsNotice.postFromInputMethod()
        return next
    }

    /// macOS's Japanese engine unless the user chose AzooKey; AzooKey also where macOS's can't be loaded.
    private static func makeConverter(_ settings: Settings) -> JapaneseConverter? {
        if settings.japaneseEngine != "azooKey", let apple = AppleJapaneseConverter() { return apple }
        return AzooKeyConverter()
    }

    func makeSession() -> InputSession {
        let session = InputSession(engine: engine, policies: AppPolicies.load(),
                                   converter: converter,
                                   japaneseEnabled: settings.japanese, liveConversion: settings.liveConversion,
                                   returnConfirmsOnly: settings.returnConfirmsOnly, fixSlips: settings.fixSlips,
                                   koreanEnabled: settings.korean)
        session.replacements = textReplacements
        session.fullWidthDigits = settings.fullWidthDigits
        session.fullWidthSpace = settings.fullWidthSpace
        return session
    }

    /// The user's text replacements, read again whenever a text field becomes active, so an edit
    /// in System Settings applies without a restart.
    var textReplacements: [String: [String]] { TextReplacements.shared.entries }

    /// Saves a settings change and applies it. Starts from the file, not from memory: the
    /// settings window may have written it a moment ago.
    func update(_ change: (inout Settings) -> Void) {
        var new = Settings.load()
        change(&new)
        do { try new.save() } catch { NSLog("KoEnJa: could not save settings: %@", error.localizedDescription) }
        if new != settings { apply(new) }
        SettingsNotice.postFromInputMethod()
    }

    /// Saves a change to one app's behavior and applies it.
    func updatePolicy(for app: String, _ change: (inout AppPolicy) -> Void) {
        var policies = AppPolicies.load()
        var policy = policies.policy(for: app)
        change(&policy)
        policies.set(policy, for: app)
        do { try policies.save() } catch { NSLog("KoEnJa: could not save apps.json: %@", error.localizedDescription) }
        // Also loads or drops the Japanese model when this app was the only one to want it.
        apply(settings)
        SettingsNotice.postFromInputMethod()
    }

    /// Takes the app off the list: it follows the default again.
    func removePolicy(for app: String) {
        var policies = AppPolicies.load()
        policies.overrides[app] = nil
        do { try policies.save() } catch { NSLog("KoEnJa: could not save apps.json: %@", error.localizedDescription) }
        apply(settings)
        SettingsNotice.postFromInputMethod()
    }

    /// Forgets a dictionary word the input menu listed as one it changed.
    func forget(_ keys: String) {
        engine.forget(keys)
        SettingsNotice.postFromInputMethod()
    }

    func undoLastLearned() {
        guard let keys = engine.lastLearned else { return }
        engine.forget(keys)
        SettingsNotice.postFromInputMethod()
    }

    private func apply(_ new: Settings) {
        let japanese = Self.needsJapanese(new)
        if japanese != japaneseLoaded {
            (engine, heuristic) = Self.makeEngine(japanese: japanese)
            japaneseLoaded = japanese
        }
        Self.tilt(heuristic, toward: new.priority)
        if !japanese {
            // Nowhere uses Japanese any more: drop the converter and its dictionary, after saving
            // the kanji learned.
            converter?.save()
            converter = nil
        } else if converter == nil || new.japaneseEngine != settings.japaneseEngine {
            converter?.save()
            converter = Self.makeConverter(new)
        }
        settings = new
        Localization.language = new.displayLanguage
        LatinLayout.active = new.latinLayout
        KoreanLayout.active = new.koreanLayout
        LatinLayout.activeRomaji = new.japaneseLayout
        RomajiComposer.zSymbols = new.zSymbols
        engine.refreshShared() // KoEnJa: MyTypeless's words are keys in these layouts
        generation += 1
    }

    /// The settings window changed files: read them again.
    private func reloadFromDisk(kanjiReset: Bool) {
        if kanjiReset {
            // Drop the converter without saving, so its memory doesn't come back, and keep the
            // sessions still holding it from saving it.
            discardedConverters.insert(converter)
            converter = nil
            if japaneseLoaded { converter = Self.makeConverter(settings) }
        }
        engine.reload()
        apply(Settings.load())
        generation += 1
    }
}

/// Between the settings window (its own process) and the input method: each tells the other
/// it changed the files, under its own name, so neither hears its own.
enum SettingsNotice {
    /// From the settings window: the input method reads the files again.
    static let changed = Notification.Name("com.cizmo.inputmethod.KoEnJa.settingsChanged")
    /// From the input method (its input menu): an open settings window reads them again.
    static let changedByInputMethod = Notification.Name("com.cizmo.inputmethod.KoEnJa.settingsChangedByInputMethod")
    static let kanjiReset = "kanjiReset"

    static func post(kanjiReset: Bool = false) {
        DistributedNotificationCenter.default().postNotificationName(
            changed, object: kanjiReset ? Self.kanjiReset : nil, userInfo: nil, deliverImmediately: true)
    }

    static func postFromInputMethod() {
        DistributedNotificationCenter.default().postNotificationName(
            changedByInputMethod, object: nil, userInfo: nil, deliverImmediately: true)
    }
}
