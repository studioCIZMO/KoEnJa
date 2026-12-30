import AudioToolbox
import SeamtypeCore
import UIKit

/// One QWERTY layout for Korean (2-set), English and Japanese (romaji): SeamtypeCore decides
/// per word, the 한/あ/A key cycles a word that came out in the wrong language.
/// Japanese converts to kanji with Space (AzooKey); the bar above the keys shows the candidates.
final class KeyboardViewController: UIInputViewController {
    private lazy var client: ProxyClient = {
        let client = ProxyClient(proxy: textDocumentProxy)
        client.wordCommitted = { [unowned self] in countWord() }
        return client
    }()
    /// The engine is shared by every controller: iOS keeps old keyboard controllers alive (each
    /// coming up of the keyboard made a new one, +1-2 MB each on device), so a controller holds
    /// only its keys, and drops them when it goes off screen (azooKey keeps all but the controller
    /// static too). `preferences` is what the engine was built for; the app may have changed it.
    private static var preferences: LanguagePreferences?
    /// Full Access as the session was built for: it decides where the dictionary is (makeSession).
    private static var fullAccess: Bool?
    /// The app changed the dictionary while a keyboard is up (SharedDictionary.changed): read it again.
    private static let watchingDictionary: Void = CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), nil,
        { _, _, _, _, _ in DispatchQueue.main.async { KeyboardViewController.session?.engine.reload() } },
        SharedDictionary.changed.rawValue, nil, .deliverImmediately)
    private static var session: InputSession!
    private static var heuristic: HeuristicEngine!
    private var session: InputSession { Self.session }
    private var heuristic: HeuristicEngine { Self.heuristic }
    private var converter: JapaneseConverter? { Self.preferences?.japanese == true ? Self.converter : nil }
    private var keyStack: KeyStack?
    private weak var switchKey: UIButton?
    private var shifted = false
    /// 123 mode: the letter keys type digits and symbols.
    private var numbers = false
    /// Within 123 mode, the second symbol page (#+=) is showing.
    private var secondSymbols = false
    /// The word fix the keyboard just made (autocorrect, personal fix, or a text replacement): a ⌫
    /// as the very next key undoes it, logged VETO so the field data shows which fixes were unwanted.
    /// `suppress` marks the ones we stop offering when vetoed (not a text replacement the person set up).
    private var pendingCorrection: (word: String, fix: String, suppress: Bool)?
    private weak var numbersKey: UIButton?
    /// The shift key, which becomes the #+=/123 page switch while in 123 mode.
    private weak var shiftKey: UIButton?
    private var letterKeys: [(button: UIButton, letter: Character)] = []
    private let candidateRow = UIStackView()
    /// Key sizes, activated once the keys are in the view (they're relative to its width).
    private var keyConstraints: [NSLayoutConstraint] = []
    private var keyButtons: [UIButton] = []

    /// 2-set (두벌식) jamo on each QWERTY key: lower case, then shifted where it differs.
    static let jamo: [Character: (String, String?)] = [
        "q": ("ㅂ", "ㅃ"), "w": ("ㅈ", "ㅉ"), "e": ("ㄷ", "ㄸ"), "r": ("ㄱ", "ㄲ"), "t": ("ㅅ", "ㅆ"),
        "y": ("ㅛ", nil), "u": ("ㅕ", nil), "i": ("ㅑ", nil), "o": ("ㅐ", "ㅒ"), "p": ("ㅔ", "ㅖ"),
        "a": ("ㅁ", nil), "s": ("ㄴ", nil), "d": ("ㅇ", nil), "f": ("ㄹ", nil), "g": ("ㅎ", nil),
        "h": ("ㅗ", nil), "j": ("ㅓ", nil), "k": ("ㅏ", nil), "l": ("ㅣ", nil),
        "z": ("ㅋ", nil), "x": ("ㅌ", nil), "c": ("ㅊ", nil), "v": ("ㅍ", nil), "b": ("ㅠ", nil),
        "n": ("ㅜ", nil), "m": ("ㅡ", nil),
    ]

    /// Keys, like the system keyboard in light and dark (iOS 26: every key the same), and a
    /// function key while pressed (a character key shows its popup instead).
    /// Tinted by the app's color setting (KeyShape.colors), set as the keyboard comes up.
    static var keyColor = KeyShape().colors().key
    static var pressedKeyColor = KeyShape().colors().pressed
    /// The shape set in the app, read as the keyboard comes up.
    private var shape = KeyShape()

    /// Immutable syllable tables shared by every controller and splitter.
    private static let korean = KoreanModel.shared // the one the core's splitters use too (was a second instance)

    /// Same engine stack as Seamtype's macOS Runtime: learned corrections, then mixed words
    /// (github에, githubで), then the heuristic. The user's language order weights the heuristic.
    nonisolated static func makeHeuristic(preferences: LanguagePreferences) -> HeuristicEngine {
        let heuristic = HeuristicEngine(korean: korean, japanese: preferences.japanese ? JapaneseModel.shared : nil)
        heuristic.koreanOffset = preferences.koreanOffset
        heuristic.japaneseOffset += preferences.japaneseOffsetDelta
        return heuristic
    }

    /// Set when `warmUp` is through (for the cold-start test).
    static var warmed = false

    /// A fresh keyboard process pays for everything it touches first: the vocabulary, each model's
    /// lazy tables, the spell checker's lexicons. The slip log showed it on every launch, on the
    /// main thread with no host wait (SLOW bar ~130ms, then SLOW letter ~320ms xpc=0ms), in the
    /// middle of the first words typed. So the same paths run here once, off the main thread, on
    /// engines of their own (the shared models are immutable), before the first key.
    /// ponytail: not the kanji converter (one instance, main thread only): its first candidates
    /// still load its dictionary. Warm it on its own queue if Japanese starts slow.
    nonisolated static func warmUp(_ preferences: LanguagePreferences) {
        KoreanModel.warmUp()
        let heuristic = makeHeuristic(preferences: preferences)
        let engine = SplittingEngine(base: heuristic, english: heuristic.english, korean: heuristic.korean, japanese: heuristic.segmenter)
        for word in ["dkssudgktpdy", "rkatkgkqslek", "dlTdjdy", "githubdp", "information", "kaimonoshimasu"] {
            var keys = ""
            for c in word {
                keys.append(c)
                _ = engine.decide(keys, context: DecisionContext())
                _ = plausibility(keys, heuristic)
            }
        }
        // the spell checker's lexicons only if something will ask it (추천 단어, 자동 고침), and
        // Korean's only with Korean on
        guard preferences.suggestions || preferences.autocorrect else { return DispatchQueue.main.async { warmed = true } }
        let checker = UITextChecker()
        for (word, language) in [("안녕하", "ko_KR"), ("helo", "en_US")] where language != "ko_KR" || preferences.order.contains(.korean) {
            let range = NSRange(location: 0, length: (word as NSString).length)
            _ = checker.completions(forPartialWordRange: range, in: word, language: language)
            _ = checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language)
            _ = checker.guesses(forWordRange: range, in: word, language: language)
        }
        DispatchQueue.main.async { warmed = true }
    }

    /// `fullAccess`: the dictionary is the App Group's, which the app lists and edits
    /// (SharedDictionary); without it the extension can't write there and keeps its own.
    static func makeSession(converter: JapaneseConverter?, preferences: LanguagePreferences,
                            heuristic: HeuristicEngine? = nil, fullAccess: Bool = false) -> InputSession {
        let heuristic = heuristic ?? makeHeuristic(preferences: preferences)
        let japanese = heuristic.japanese
        let engine = DictionaryEngine(base: SplittingEngine(base: heuristic, english: heuristic.english,
                                                            korean: heuristic.korean, japanese: heuristic.segmenter),
                                      english: heuristic.english, korean: heuristic.korean,
                                      japaneseParticles: heuristic.segmenter != nil,
                                      storeURL: preferences.dictionary
                                          ? SharedDictionary.keyboardStore(old: DictionaryEngine.defaultStoreURL, fullAccess: fullAccess) : nil)
        engine.learning = preferences.dictionary
        // Kana while typing, candidates in the bar above, as on the system's Japanese keyboard
        // (live conversion off by default: it guessed whole phrases wrong, はなしま → 話魔).
        let session = InputSession(engine: engine, converter: converter, japaneseEnabled: japanese != nil,
                                   liveConversion: preferences.liveConversion,
                                   returnConfirmsOnly: preferences.returnConfirmsOnly,
                                   // Araso 0.7: without Korean in the order nothing reads as Korean
                                   // (it was only ranked far down before).
                                   koreanEnabled: preferences.order.contains(.korean))
        session.fullWidthDigits = preferences.fullWidthDigits
        session.fullWidthSpace = preferences.fullWidthSpace
        return session
    }

    private static var converter: JapaneseConverter?

    // MARK: - Layout

    /// Measured on the system keyboards (Korean, English, Japanese) on an iPhone 17 Pro, in a
    /// screen recording: 42⅓pt keys 6pt apart, 6⅔pt from the screen edge, 54pt from row to row,
    /// a 36pt candidate bar. The system's last row reaches 3⅔pt lower than iOS lets a third-party
    /// keyboard draw (it clips there), so our last row is that much shorter (`clipped`).
    /// Every key is a multiple of one key pitch (a tenth of the width inside the margins).
    private static let margin: CGFloat = 20 / 3, keyHeight: CGFloat = 127 / 3, barHeight: CGFloat = 36, clipped: CGFloat = 11 / 3
    /// On a full-width iPad keyboard, heights, margins and type are this much bigger (widths follow
    /// the screen already); 1 on iPhone and the iPad's floating (compact) keyboard.
    /// ponytail: one factor for every iPad size, per-model numbers if one looks off.
    private static var scale: CGFloat = 1
    private static func font(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size * scale) }
    private var currentScale: CGFloat {
        traitCollection.userInterfaceIdiom == .pad && traitCollection.horizontalSizeClass == .regular ? 1.3 : 1
    }

    /// What the letter keys type in 123 mode, like the system keyboard's first symbol page.
    static let symbols: [Character: Character] = Dictionary(uniqueKeysWithValues: zip(
        "qwertyuiopasdfghjklzxcvbnm", "1234567890-/:;()₩&@.,?!'\"~"))
    /// The second symbol page (#+=), reached from 123 by the key in the shift position, like the
    /// system keyboard: brackets and math up top, then more symbols; the punctuation row is the
    /// same as the first page.
    static let symbols2: [Character: Character] = Dictionary(uniqueKeysWithValues: zip(
        "qwertyuiopasdfghjklzxcvbnm", "[]{}#%^*+=" + "_\\|~<>$€£" + ".,?!'\"~"))
    /// The symbol a letter types now: the second page when it is showing, else the first.
    private func symbol(_ letter: Character) -> Character? { (secondSymbols ? Self.symbols2 : Self.symbols)[letter] }

    private static var keyCount = 0 // memory goes in the trace every 100 keys
    /// Keyboards alive in this process (in the trace on APPEAR): iOS should free closed ones.
    nonisolated(unsafe) private static var alive = 0
    nonisolated(unsafe) private var counted = false
    deinit { if counted { Self.alive -= 1 } }
    private static let bottomRow: Set = ["123", "🌐", "한あA", "space", ".", "return"]

    private func buildKeys() {
        let globe = needsInputModeSwitchKey
        let rows: [[(String, CGFloat)]] = [
            "qwertyuiop".map { (String($0), 1) },
            "asdfghjkl".map { (String($0), 1) } + (Self.preferences?.longVowelKey == true ? [("-", 1)] : []),
            "zxcvbnm".map { (String($0), 1) },
            [("123", 1.25)] + (globe ? [("🌐", 1.25)] : []) + [("한あA", 1.25), ("space", globe ? 3.25 : 4.5), (".", 1), ("return", 2)],
        ]
        let rowGap = shape.rowGap * Self.scale
        candidateRow.spacing = 4
        let candidates = UIScrollView()
        candidates.showsHorizontalScrollIndicator = false
        if #available(iOS 26, *) {
            // iOS 26 blurs scroll view edges next to bars; in a keyboard that blurred the whole bar.
            for edge in [candidates.topEdgeEffect, candidates.bottomEdgeEffect, candidates.leftEdgeEffect, candidates.rightEdgeEffect] {
                edge.isHidden = true
            }
        }
        candidates.addSubview(candidateRow)
        candidateRow.translatesAutoresizingMaskIntoConstraints = false

        #if NOTYPE
        // NoType (voice dictation) shares this keyboard: its mic and translate keys sit at the bar's end.
        let bar = UIStackView(arrangedSubviews: [candidates, VoiceBar(controller: self)])
        bar.spacing = 6
        #else
        let bar = candidates
        #endif
        // The third row's letters line up under the others; shift and delete take what's left.
        var views: [UIView] = [bar, makeRow(rows[0]), makeRow(rows[1])]
        let side = shape.sideKeys
        let thirdRow = UIStackView(arrangedSubviews: [makeKey("⇧", units: side), makeRow(rows[2]), makeKey("⌫", units: side)])
        thirdRow.distribution = .equalSpacing
        views += [thirdRow, makeRow(rows[3])]
        let stack = KeyStack(arrangedSubviews: views)
        stack.keys = keyButtons
        stack.reach = 12 * Self.scale
        stack.sensitive = sensitive
        keyStack = stack
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = rowGap
        stack.setCustomSpacing(0, after: bar)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate(keyConstraints + [
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -shape.bottom),
            bar.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -Self.margin * Self.scale * 2),
            bar.heightAnchor.constraint(equalToConstant: Self.barHeight * Self.scale),
            thirdRow.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -Self.margin * Self.scale * 2),
            candidateRow.leadingAnchor.constraint(equalTo: candidates.contentLayoutGuide.leadingAnchor),
            candidateRow.trailingAnchor.constraint(equalTo: candidates.contentLayoutGuide.trailingAnchor),
            candidateRow.topAnchor.constraint(equalTo: candidates.contentLayoutGuide.topAnchor),
            candidateRow.bottomAnchor.constraint(equalTo: candidates.contentLayoutGuide.bottomAnchor),
            candidateRow.heightAnchor.constraint(equalTo: candidates.frameLayoutGuide.heightAnchor),
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        KeyboardSaved.note()
        let current = LanguagePreferences.load()
        _ = Self.watchingDictionary
        if current != Self.preferences || hasFullAccess != Self.fullAccess {
            (Self.preferences, Self.fullAccess) = (current, hasFullAccess)
            Self.converter?.save()
            if current.japanese, Self.converter == nil { Self.converter = AzooKeyConverter() }
            Self.heuristic = Self.makeHeuristic(preferences: current)
            Self.session = Self.makeSession(converter: converter, preferences: current, heuristic: heuristic, fullAccess: hasFullAccess)
            applySensitive()
            DispatchQueue.global(qos: .userInitiated).async { Self.warmUp(current) }
        } else {
            // The app may have added or removed words since: without this they wouldn't apply,
            // and the next word learned here would write the old list back over them.
            session.engine.reload()
        }
        if keyStack == nil {
            Self.scale = currentScale
            shape = KeyShape.load()
            let colors = shape.colors()
            (Self.keyColor, Self.pressedKeyColor) = (colors.key, colors.pressed)
            view.backgroundColor = colors.background
            buildKeys()
        }
        Self.shortcuts = Dictionary(Shortcuts.load().map { ($0.keys, $0.phrase) }, uniquingKeysWith: { a, _ in a })
        TouchCalibration.resetIfShiftChanged(KeyStack.touchShift.dy) // old samples were residuals of a different shift
        calibration = TouchCalibration()
        checkSensitive()
        forgetTouches()
        if Self.lexicon == nil { requestSupplementaryLexicon { Self.lexicon = $0.entries } }
        switchKey?.configuration?.attributedTitle = Self.functionTitle(current.switchLabel)
        sound = KeyFeedback.sound
        haptics = KeyFeedback.haptics
        if !counted { counted = true; Self.alive += 1 }
        TraceLog.write("APPEAR \(TraceLog.footprint) alive=\(Self.alive) \(current.order.map(\.rawValue)) host=\(textDocumentProxy.documentContextBeforeInput ?? "nil")")
        // A word left composing when the last host went away without our disappear (the app was
        // killed) would carry into this field: "안녕하세요" then "The" came out 쏱.
        session.commitForNewContext(client: nil)
        session.activate(app: nil) // iOS doesn't tell a keyboard which app it's in
        // Apps can ask for a dark keyboard even in light mode (password fields, dark UIs).
        view.overrideUserInterfaceStyle = textDocumentProxy.keyboardAppearance == .dark ? .dark : .unspecified
    }

    private static func functionTitle(_ title: String, size: CGFloat = 16) -> AttributedString {
        AttributedString(title, attributes: .init([.font: font(size)]))
    }

    /// The system holds touches near the screen's left and right edges (for its edge gestures)
    /// before passing them on: q, a, p, l came late or were lost. Hamster turns it off the same way.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Their hold on touch ends too: space types on release, and came only with the next key.
        view.window?.gestureRecognizers?.forEach { $0.delaysTouchesBegan = false; $0.delaysTouchesEnded = false }
        if haptics, hasFullAccess { Self.haptic.prepare() }
    }

    /// No nearby keys or learning where what's typed is private (passwords, codes, cards); a
    /// new field can come with the keyboard still up.
    private func checkSensitive() {
        let type = textDocumentProxy.textContentType ?? nil
        let now = [.password, .newPassword, .oneTimeCode, .creditCardNumber].contains(type)
        let changed = now != sensitive
        sensitive = now
        applySensitive() // every time: the session and converter are shared by every keyboard instance
        guard changed else { return }
        forgetTouches()
        updateOffsets()
    }

    /// The engine and the kanji converter learn nothing from a sensitive field (also after the
    /// session is rebuilt), and KeyStack keeps its touches out of the slip log.
    private func applySensitive() {
        keyStack?.sensitive = sensitive
        // textDidChange and selectionDidChange can come before viewWillAppear has built the session
        // (1.0.8 crashed here on every launch); viewWillAppear applies this once it has.
        guard Self.session != nil else { return }
        session.engine.learning = !sensitive && Self.preferences?.dictionary != false
        (Self.converter as? AzooKeyConverter)?.learning = !sensitive
    }

    override func textDidChange(_ textInput: UITextInput?) {
        checkSensitive()
        TraceLog.write("textDidChange ctx=[\(textDocumentProxy.documentContextBeforeInput ?? "nil")] client.marked=[\(client.marked)]")
        documentChanged()
    }

    override func selectionDidChange(_ textInput: UITextInput?) { checkSensitive(); documentChanged() }

    /// The cursor moved away from the word being composed: it stays as typed, the next key
    /// starts a new word there (like azooKey, which ends the composition on a cursor jump).
    private func documentChanged() {
        guard Self.session != nil, client.resetIfMovedAway() else { return }
        session.commitForNewContext(client: nil)
        forgetTouches()
        lastInput = nil
        refreshCandidates()
    }

    #if NOTYPE
    /// NoType: a finished dictation goes in after the word being composed, which is committed first.
    func insertDictation(_ text: String) {
        session.commitForNewContext(client: client)
        textDocumentProxy.insertText(text)
        forgetTouches()
        lastInput = nil
        refreshCandidates()
    }
    #endif

    override func viewWillDisappear(_ animated: Bool) {
        repeating?.cancel()
        repeating = nil
        popup.isHidden = true
        session.commit(client: client)
        forgetTouches()
        converter?.save()
        refreshCandidates()
        TraceLog.write("DISAPPEAR \(TraceLog.footprint)")
        super.viewWillDisappear(animated)
    }

    /// Off screen: drop the keys (iOS may keep this controller); they're rebuilt if it comes back.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        dropKeys()
    }

    private func dropKeys() {
        view.subviews.forEach { $0.removeFromSuperview() }
        candidateRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        keyStack = nil
        keyButtons = []
        letterKeys = []
        keyConstraints = []
        (downAt, keysBefore, gestured, lastInput) = ([:], [:], [], nil)
        shifted = false
        numbers = false
        secondSymbols = false
    }

    private func makeRow(_ keys: [(String, CGFloat)]) -> UIStackView {
        let row = UIStackView(arrangedSubviews: keys.map { makeKey($0.0, units: $0.1) })
        row.spacing = shape.gap
        return row
    }

    private func makeKey(_ title: String, units: CGFloat) -> UIButton {
        let letter = title.count == 1 ? title.first! : nil
        let isCharacter = letter.map { !"⇧⌫".contains($0) } ?? false
        var config = UIButton.Configuration.filled()
        config.baseForegroundColor = .label
        config.background.cornerRadius = shape.radius
        config.contentInsets = .zero
        config.titleAlignment = .center
        let button = UIButton(configuration: config)
        button.configurationUpdateHandler = { button in
            button.configuration?.background.backgroundColor = button.isHighlighted && !isCharacter ? Self.pressedKeyColor : Self.keyColor
        }
        keyButtons.append(button)
        button.accessibilityLabel = ["⇧": "shift", "⌫": "delete", "🌐": "next keyboard", "한あA": "switch language"][title] ?? title
        keyConstraints += [
            // units of a pitch, minus one gap: a row of 10 units spans the width inside the margins
            button.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: units / 10,
                                          constant: (shape.gap - 2 * Self.margin * Self.scale) * units / 10 - shape.gap),
            button.heightAnchor.constraint(equalToConstant: (Self.keyHeight * shape.height - (Self.bottomRow.contains(title) ? Self.clipped : 0)) * Self.scale),
        ]
        if let letter, letter.isLetter {
            letterKeys.append((button, letter))
            // its swipe-up symbol in the corner (hidden in 123 mode and with swiping off)
            let hint = UILabel()
            hint.tag = Self.hintTag
            hint.text = Self.symbols[letter].map(String.init)
            hint.font = Self.font(9)
            hint.textColor = .secondaryLabel
            hint.isUserInteractionEnabled = false
            hint.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(hint)
            NSLayoutConstraint.activate([hint.topAnchor.constraint(equalTo: button.topAnchor, constant: 2),
                                         hint.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -3)])
            label(button, letter)
        } else {
            button.configuration?.attributedTitle = Self.functionTitle(title == "-" ? "ー" : title, size: isCharacter ? 22 : 16) // the long vowel key
        }
        if title == "한あA" { switchKey = button }
        if title == "⇧" { shiftKey = button }
        if title == "123" { numbersKey = button }
        if title == "space" { spaceKey = button }
        if title == "🌐" {
            button.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        } else {
            // On touch-down, in the order keys are pressed: on release, fast typing (the next key
            // down before this one is up) dropped and reordered keys (안되었다 came in as 안뇠다).
            // ponytail: no slide-off to cancel.
            button.addAction(UIAction { [unowned self, unowned button] _ in
                if let o = keyStack?.offset(of: button) { TraceLog.write(String(format: "TOUCH %@ %.1f %.1f lag=%.0fms", title, o.dx, o.dy,
                                                                                        (ProcessInfo.processInfo.systemUptime - (keyStack?.lastTouchTime ?? 0)) * 1000)) }
                feedback(title)
                let id = ObjectIdentifier(button)
                downAt[id] = keyStack?.lastTouch ?? .zero
                if title == "space" { cursorFrom = nil; return } // acts on release: dragged sideways, it moves the cursor
                // another key while a space is held: that space goes first, as pressed
                if let space = spaceKey, downAt[ObjectIdentifier(space)] != nil, gestured.insert(ObjectIdentifier(space)).inserted {
                    tap("space")
                    lastInput = nil
                }
                if isCharacter { showPopup(over: button) }
                let touch = letter?.isLetter == true && !numbers ? keyStack?.lastTouch : nil
                if letter?.isLetter == true { keysBefore[id] = session.keys }
                tap(title, touch: touch)
                lastInput = id
            }, for: .touchDown)
            button.addTarget(self, action: #selector(dragged(_:event:)), for: [.touchDragInside, .touchDragOutside])
            button.addAction(UIAction { [unowned self, unowned button] action in
                let id = ObjectIdentifier(button)
                if title == "space" {
                    if downAt[id] != nil, !gestured.contains(id) { tap("space"); lastInput = nil }
                    cursorFrom = nil
                }
                downAt[id] = nil
                gestured.remove(id)
                keysBefore[id] = nil
            }, for: [.touchUpInside, .touchUpOutside])
            button.addAction(UIAction { [unowned self, unowned button] _ in
                let id = ObjectIdentifier(button)
                (downAt[id], keysBefore[id]) = (nil, nil)
                gestured.remove(id)
                if title == "space" { cursorFrom = nil }
            }, for: .touchCancel)
            if isCharacter {
                button.addAction(UIAction { [unowned self, unowned button] _ in
                    if popupKey === button { popup.isHidden = true }
                }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
            }
            if title == "⌫" { repeatWhileHeld(button) }
        }
        return button
    }

    /// The pressed character, enlarged above the key, as on the system keyboard.
    private weak var popupKey: UIButton?
    private lazy var popup: UILabel = {
        let label = UILabel()
        label.textAlignment = .center
        label.layer.backgroundColor = Self.keyColor.resolvedColor(with: traitCollection).cgColor
        label.layer.cornerRadius = 8
        label.layer.shadowOpacity = 0.3
        label.layer.shadowRadius = 1
        label.layer.shadowOffset = CGSize(width: 0, height: 1)
        label.isHidden = true
        view.addSubview(label)
        return label
    }()

    private func showPopup(over key: UIButton) {
        popupKey = key
        popup.font = Self.font(32)
        let frame = key.convert(key.bounds, to: view)
        let width = frame.width + 16
        popup.text = key.configuration?.attributedTitle.map { String($0.characters) }
        popup.layer.backgroundColor = Self.keyColor.resolvedColor(with: view.traitCollection).cgColor
        popup.frame = CGRect(x: min(max(frame.midX - width / 2, 2), view.bounds.width - width - 2),
                             y: max(frame.minY - 52 * Self.scale, 0), width: width, height: 48 * Self.scale)
        if popup.superview == nil { view.addSubview(popup) }
        popup.isHidden = false
    }

    /// The system keyboard's click sounds (as azooKey found them: 1104 letters, 1155 delete, 1156
    /// other keys) and a light tap, on touch-down. Sound follows the silent switch; haptics need
    /// Full Access. Both can be turned off in the app.
    // ponytail: .medium at full intensity — testers found .light/0.7 weaker than other keyboards;
    // dial the style/intensity here if it's now too strong.
    private static let haptic = UIImpactFeedbackGenerator(style: .medium)
    private var sound = true, haptics = true

    private func feedback(_ title: String) {
        if sound {
            let id: SystemSoundID = title == "⌫" ? 1155 : title.count == 1 && title != "⇧" || title == "space" ? 1104 : 1156
            // played off the main thread: azooKey found it sometimes came out very loud otherwise
            Task.detached { AudioServicesPlaySystemSound(id) }
        }
        if haptics, hasFullAccess {
            Self.haptic.impactOccurred(intensity: 1.0)
            Self.haptic.prepare() // ready for the next key: an unprepared tap comes late
        }
    }

    /// Delete repeats while held: after 0.4s, every 0.1s (azooKey's timing).
    private var repeating: Task<Void, Never>?

    private func repeatWhileHeld(_ button: UIButton) {
        button.addAction(UIAction { [unowned self] _ in
            repeating?.cancel()
            repeating = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 400_000_000)
                while !Task.isCancelled {
                    guard self != nil else { return }
                    self?.feedback("⌫")
                    self?.lastInput = nil
                    self?.tap("⌫")
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
        }, for: .touchDown)
        button.addAction(UIAction { [unowned self] _ in repeating?.cancel(); repeating = nil }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }

    // MARK: - Swipes

    private static let hintTag = 77
    /// A swipe up this far (pt) types the letter's symbol; space dragged this far sideways starts
    /// moving the cursor, one character per `cursorStep` (Android's values).
    private static let swipeUp: CGFloat = 18, cursorStart: CGFloat = 14, cursorStep: CGFloat = 9
    private weak var spaceKey: UIButton?
    /// Per key held: where it went down (KeyStack's coordinates), the word's keys before its
    /// letter (for a swipe up to replace it), and whether it became a gesture (no tap on release).
    private var downAt: [ObjectIdentifier: CGPoint] = [:]
    private var keysBefore: [ObjectIdentifier: String] = [:]
    private var gestured: Set<ObjectIdentifier> = []
    /// The key that typed last (nil: a repeat delete, a space): a swipe up replaces only its own letter.
    private var lastInput: ObjectIdentifier?
    private var cursorFrom: CGFloat?

    /// A finger moving on a key: up from a letter types its symbol once; sideways on space moves
    /// the cursor. Anything else stays the key pressed.
    @objc private func dragged(_ button: UIButton, event: UIEvent) {
        let id = ObjectIdentifier(button)
        guard let keyStack, let start = downAt[id], let point = event.touches(for: button)?.first?.location(in: keyStack) else { return }
        if button === spaceKey {
            if cursorFrom == nil {
                guard abs(point.x - start.x) >= Self.cursorStart else { return }
                gestured.insert(id) // no space on release
                cursorFrom = start.x
                lastInput = nil
                if !session.keys.isEmpty || session.conversion != nil {
                    session.commit(client: client) // the word goes in as it is
                    forgetTouches()
                    refreshCandidates()
                }
            }
            let from = cursorFrom ?? start.x
            let steps = Int((point.x - from) / Self.cursorStep)
            if steps != 0 {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: steps)
                cursorFrom = from + CGFloat(steps) * Self.cursorStep
            }
            return
        }
        guard Self.preferences?.swipeSymbols != false, !numbers, !gestured.contains(id), start.y - point.y > Self.swipeUp,
              let letter = letterKeys.first(where: { $0.button === button })?.letter else { return }
        gestured.insert(id)
        // only while its letter is the last thing typed (no other finger, no repeat delete since)
        guard lastInput == id, let before = keysBefore[id], let symbol = Self.symbols[letter] else { return }
        replaceLastKey(before: before, symbol: symbol)
        if popupKey === button { popup.text = String(symbol) }
    }

    /// A letter swiped up becomes `symbol`: Delete takes it back; where Delete took more (a kana:
    /// か for its a), the keys before it are typed again first.
    private func replaceLastKey(before: String, symbol: Character) {
        (lastLetter, deletedLetter) = (nil, nil) // the letter became a symbol: no retype to learn from
        send(.delete)
        let now = session.keys
        if before.hasPrefix(now) { for c in before.dropFirst(now.count) { send(c.isLetter ? .letter(c) : .printable(c)) } }
        send(.printable(symbol))
    }

    /// English letter with its 2-set jamo below, both the same size and weight: "q / ㅂ", shifted
    /// "Q / ㅃ"; in 123 mode the symbol. 17 pt twice is what a 42 pt key holds.
    private func label(_ button: UIButton, _ letter: Character) {
        button.viewWithTag(Self.hintTag)?.isHidden = numbers || Self.preferences?.swipeSymbols == false
        if numbers {
            button.configuration?.attributedTitle = Self.functionTitle(String(symbol(letter)!), size: 22)
            button.configuration?.attributedSubtitle = nil
            return
        }
        let jamo = Self.jamo[letter].map { shifted ? ($0.1 ?? $0.0) : $0.0 } ?? ""
        let font = UIFont.systemFont(ofSize: 17 * Self.scale, weight: .semibold)
        button.configuration?.attributedTitle = AttributedString(shifted ? letter.uppercased() : String(letter), attributes: .init([.font: font]))
        button.configuration?.attributedSubtitle = AttributedString(jamo, attributes: .init([.font: font]))
        button.configuration?.titlePadding = 0
    }

    /// Relabel the letter keys and the shift key after the symbol mode or page changed. In 123 mode
    /// the shift key is the page switch: #+= on the first page, 123 on the second; a letter otherwise.
    private func updateSymbolKeys() {
        letterKeys.forEach { label($0.button, $0.letter) }
        shiftKey?.configuration?.attributedTitle = Self.functionTitle(numbers ? (secondSymbols ? "123" : "#+=") : "⇧", size: 16)
    }

    // MARK: - Keys

    func tap(_ title: String, touch: CGPoint? = nil) {
        // Field timing: the whole key path (touch correction, autocorrect, compose, host writes),
        // logged to the slip log when it stalls on the main thread — only the key kind, never the
        // character, like the rest of the log. Covers every exit, the Japanese-return one included.
        (ProxyClient.xpcTime, ProxyClient.xpcCalls) = (0, 0)
        let startedAt = CACurrentMediaTime()
        defer {
            let ms = (CACurrentMediaTime() - startedAt) * 1000
            if ms >= Self.slowKeyMs, !sensitive {
                let kind = title == "⌫" ? "del" : title == "space" ? "space" : title == "return" ? "return"
                    : (title.count == 1 && (title.first?.isLetter ?? false)) ? "letter" : "key"
                logSlow(String(format: "SLOW %@ %.0fms xpc=%.0fms/%d", kind, ms, ProxyClient.xpcTime * 1000, ProxyClient.xpcCalls), since: &Self.lastSlowKeyAt)
            }
        }
        // A new tap: the last fix is no longer "just made" (a delete catches it below before this).
        let correctionBefore = pendingCorrection
        pendingCorrection = nil
        let key: InputSession.Key
        switch title {
        case "⇧":
            if numbers { secondSymbols.toggle() } // in 123 mode the shift key switches symbol pages
            else { shifted.toggle() }
            updateSymbolKeys()
            return
        case "123":
            numbers.toggle()
            secondSymbols = false // 123 always opens the first page
            if shifted { shifted = false }
            numbersKey?.configuration?.attributedTitle = Self.functionTitle(numbers ? "ABC" : "123")
            updateSymbolKeys()
            return
        case "⌫":
            // Only a veto if the fix is still the text right before the cursor (not a ⌫ after the
            // cursor was moved away): the field data stays clean and we don't suppress a live fix.
            if let c = correctionBefore, !sensitive, justCorrected(c.fix) {
                if c.suppress { PersonalFixes.veto(wrong: c.word, fix: c.fix) }
                SlipLog.write("VETO \(c.word) → \(c.fix)")
            }
            key = .delete
        case "한あA": key = .cycle // always a switch key, unlike Esc (AppPolicy.standardSwitchKeys)
        case "space":
            autocorrect()
            key = .printable(" ")
        case "return":
            // Japanese being typed: return takes the first candidate (highlighted), like the
            // system keyboard; the kana alone stays a tap on that candidate away.
            if let first = session.typingCandidates.first {
                TraceLog.write("KEY return → \(first.text)")
                session.choose(typing: first, client: client)
                refreshCandidates()
                return
            }
            key = .enter
        case _ where numbers && title.count == 1 && symbol(title.first!) != nil:
            let symbol = symbol(title.first!)!
            if Self.wordEnds.contains(String(symbol)) { autocorrect() }
            key = .printable(symbol)
        default:
            if Self.wordEnds.contains(title) { autocorrect() } // as Space does: "dont." is "don't."
            let letter = Character(title).isLetter ? corrected(Character(title)) : Character(title)
            let c = Character(shifted ? letter.uppercased() : String(letter))
            key = c.isLetter ? .letter(c) : .printable(c)
            // one-shot shift, inline so it doesn't clear a correction this same tap just made (VETO)
            if shifted { shifted = false; letterKeys.forEach { label($0.button, $0.letter) } }
        }
        let before = session.keys
        send(key, touch: touch)
        learnFromBackspace(key, touch: touch, keysBefore: before)
    }

    /// The letter last typed, where it was touched and the keys before it; after ⌫ took it back,
    /// the same for the letter it may be retyped as.
    private var lastLetter: (letter: Character, touch: CGPoint, keysBefore: String)?
    private var deletedLetter: (letter: Character, touch: CGPoint, keysBefore: String)?

    /// A letter taken back with ⌫ and retyped as a neighbor key (ㅏ, ⌫, ㅣ) is a fix like a picked
    /// nearby-key suggestion: they meant the neighbor where they first touched, a sample for it,
    /// when that touch lay at least a quarter of the way toward the neighbor (a change of mind,
    /// cat → car, touches t in the middle). Most people fix typos this way and never touch the bar.
    private func learnFromBackspace(_ key: InputSession.Key, touch: CGPoint?, keysBefore: String) {
        defer { if case .delete = key {} else { deletedLetter = nil } }
        switch key {
        case .letter(let c):
            let typed = Character(c.lowercased())
            if let d = deletedLetter, d.letter != typed, d.keysBefore == keysBefore,
               let center = keyCenter(typed), let wrong = keyCenter(d.letter),
               case let (vx, vy) = (center.x - wrong.x, center.y - wrong.y), hypot(vx, vy) < Self.neighborReach * Self.scale {
                let toward = ((d.touch.x - wrong.x) * vx + (d.touch.y - wrong.y) * vy) / (vx * vx + vy * vy)
                let learned = adaptToTouch && toward >= 0.25
                if learned {
                    calibration.add(typed, dx: d.touch.x - center.x, dy: d.touch.y - center.y)
                    updateOffsets()
                }
                TraceLog.write("LEARN-BS \(d.letter)→\(typed) \(d.touch.x - center.x) \(d.touch.y - center.y) toward=\(toward)")
                if !sensitive { SlipLog.write(String(format: "SLIP %@→%@ %.0f %.0f toward=%.2f%@", String(d.letter), String(typed),
                                                     d.touch.x - wrong.x, d.touch.y - wrong.y, toward, learned ? " learned" : "")) }
            }
            lastLetter = touch.map { (typed, $0, keysBefore) }
        case .delete:
            // ⌫ took back exactly the last letter: a retype of it may follow
            deletedLetter = lastLetter.flatMap { $0.keysBefore == session.keys ? $0 : nil }
            lastLetter = nil
        default:
            lastLetter = nil
        }
    }

    /// How far apart (centers, pt at scale 1) two keys can be and still be a slip of the thumb:
    /// one key pitch sideways or one row down with half a pitch sideways (k→m, l→m), not across.
    static let neighborReach: CGFloat = 60

    /// A key that took longer than this on the main thread gets a SLOW line in the slip log, to
    /// find where real-device lag comes from. ponytail: drop the SLOW logging once it's pinned.
    private static let slowKeyMs = 30.0, slowBarMs = 60.0
    /// At most one SLOW line a second, so the log stays readable and 비우기 isn't instantly re-flooded
    /// while typing; a repro of a few seconds still leaves several lines spanning the range. Key and
    /// bar keep separate clocks: a bar line (nested in a slow space's autocorrect) must not throttle
    /// away that key's line, which carries the total + xpc breakdown we actually want.
    private static var lastSlowKeyAt = 0.0, lastSlowBarAt = 0.0
    private static let slowGap = 1.0
    private func logSlow(_ line: @autoclosure () -> String, since last: inout Double) {
        let now = CACurrentMediaTime()
        guard now - last >= Self.slowGap else { return }
        last = now
        SlipLog.write(line())
    }

    /// A key to the session (or the app), the touches following the session's keys.
    private func send(_ key: InputSession.Key, touch: CGPoint? = nil) {
        let before = touchKeys
        Self.keyCount += 1
        TraceLog.write("KEY \(key)" + (Self.keyCount % 100 == 0 ? " #\(Self.keyCount) \(TraceLog.footprint)" : ""))
        (converter as? AzooKeyConverter)?.forgetNextWords() // a commit by this key brings new ones
        if !session.handle(key, client: client) {
            TraceLog.write("  passToApp")
            passToApp(key)
        }
        if let trace = session.lastTrace { TraceLog.write("  decided \(trace.decision.language) [\(trace.keys)] \(trace.decision.explanation)") }
        switch key {
        case .letter(let c), .printable(let c): follow(before: before, typed: c, touch: touch)
        default: follow(before: before, typed: nil, touch: nil)
        }
        scheduleCandidates()
    }

    /// The bar waits for a pause in typing: building it (kanji conversion, the spell checker, up
    /// to 30 buttons) took up to 0.5s a key in Japanese and held up the next touch. The marked
    /// text still changes on each key. HeliBoard waits 100ms the same way.
    /// ponytail: a fixed delay; move the conversion off the main thread if pauses still stutter.
    private var pendingCandidates: DispatchWorkItem?
    private static let candidateDelay = 0.08

    private func scheduleCandidates() {
        pendingCandidates?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flushCandidates() }
        pendingCandidates = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.candidateDelay, execute: work)
    }

    /// The bar for the keys typed so far, now (Space autocorrects from it).
    private func flushCandidates() {
        guard let work = pendingCandidates else { return }
        work.cancel()
        pendingCandidates = nil
        let start = CACurrentMediaTime()
        refreshCandidates()
        let ms = (CACurrentMediaTime() - start) * 1000
        TraceLog.write(String(format: "  bar %.1fms %d", ms, candidateRow.arrangedSubviews.count))
        if ms >= Self.slowBarMs, !sensitive { logSlow(String(format: "SLOW bar %.0fms %d", ms, candidateRow.arrangedSubviews.count), since: &Self.lastSlowBarAt) }
    }

    /// What the app would do with a key the session didn't take.
    private func passToApp(_ key: InputSession.Key) {
        switch key {
        case .letter(let c), .printable(let c): ProxyClient.timed { textDocumentProxy.insertText(String(c)) }
        case .delete: ProxyClient.timed { textDocumentProxy.deleteBackward() }
        case .enter: ProxyClient.timed { textDocumentProxy.insertText("\n") }
        default: break
        }
    }

    // MARK: - Typing correction

    /// Keys after a word that correct it, as the system keyboard does.
    private static let wordEnds: Set<String> = [".", ",", "?", "!"]

    /// The fix is still right before the cursor (perhaps with the space or punctuation that triggered
    /// it), so this ⌫ is undoing it — not a delete somewhere the cursor was later moved to.
    private func justCorrected(_ fix: String) -> Bool {
        var ctx = textDocumentProxy.documentContextBeforeInput ?? ""
        if let last = ctx.last, last == " " || Self.wordEnds.contains(String(last)) { ctx.removeLast() }
        return ctx.hasSuffix(fix)
    }

    /// The user's lexicon (Settings › General › Keyboard › Text Replacement, and contacts' names),
    /// asked for once a launch.
    private static var lexicon: [UILexiconEntry]?

    /// The word being typed, fixed before Space or punctuation: a text replacement shortcut first
    /// (omw → On my way!), then the typo fix, never for a name in the lexicon.
    private func autocorrect() {
        // A bar still waiting for its pause isn't built for a word that is about to go in (it
        // was: conversion, spell checker and up to 30 buttons, then thrown away): only the
        // fix is looked up, below.
        let unbuilt = pendingCandidates != nil
        pendingCandidates?.cancel()
        pendingCandidates = nil
        let word = client.marked
        guard !word.isEmpty, !sensitive else { return } // a password is what it is
        // A word straight after . / @ : (README.md, a URL, an address) isn't one to correct.
        let attached = textDocumentProxy.documentContextBeforeInput?.dropLast(word.count).last
            .map { $0.isPunctuation || $0.isSymbol } ?? false
        guard !attached else { return }
        // Taken back and retyped with a key or two different: this person's correction, remembered.
        if personalFixable, PersonalFixes.isCorrection(longest: retypedFrom, final: session.keys) {
            let n = PersonalFixes.record(wrong: retypedFrom, right: session.keys)
            SlipLog.write("RETYPE \(retypedFrom) → \(session.keys) ×\(n)")
        }
        let entry = Self.lexicon?.first { $0.userInput.caseInsensitiveCompare(word) == .orderedSame }
        if let entry, entry.documentText != entry.userInput {
            TraceLog.write("REPLACE \(word) → \(entry.documentText)")
            if !sensitive { SlipLog.write("PICK \(word) → \(entry.documentText)") }
            if replaceWord(with: entry.documentText) { pendingCorrection = (word, entry.documentText, false) }
            return
        }
        guard entry == nil else { return }
        guard Self.preferences?.autocorrect != false else { return }
        // Kana with romaji left over (てh) goes in as English: its typo fix too.
        let leftover = session.lastTrace?.decision.language == .japanese && word.contains(where: \.isASCII)
        // With the bar's suggestions off, the fix is looked up only here, on Space.
        // (not for a word shown as kana: its bar would have held kanji candidates and no fix)
        let kana = word.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
        let current = unbuilt || Self.preferences?.suggestions == false ? (kana ? nil : wordSuggestions()?.suggestions) : suggestions
        let personal = personalFix()
        if let fix = personal ?? current?.autocorrect ?? (leftover ? Suggestions.english(word: session.keys, model: heuristic.english).autocorrect : nil),
           !PersonalFixes.isVetoed(wrong: word, fix: fix), personal != nil || !touchedAway(current?.keys[fix] ?? fix) {
            TraceLog.write("AUTOCORRECT \(word) → \(fix)")
            // with how far the swapped key's touch lay toward the key put in, where one key was swapped:
            // field data on whether the touch tells a wanted fix from an unwanted one (VETO)
            let lean = Self.swapped(session.keys, current?.keys[fix] ?? fix).flatMap { toward($0.0, $0.1, session.keys) }
            if !sensitive { SlipLog.write("FIX \(word) → \(fix)" + (lean.map { String(format: " toward=%.2f", $0) } ?? "")) }
            if replaceWord(with: fix) { pendingCorrection = (word, fix, true) }
        }
    }

    /// A fix that swaps one key for another the touch lay away from (past the typed key's middle,
    /// on its far side) is offered, not put in. The slip log (12/23–30): fixes at 0.30 or more
    /// toward the new key were all kept; of those under -0.15 none was wanted (갈것 → 알것 twice,
    /// 첫번째라 → 첫번째가, mbc → nbc).
    /// ponytail: one fixed line from 20 fixes; move it as the log's FIX/VETO pairs say.
    private func touchedAway(_ fixKeys: String) -> Bool {
        Self.swapped(session.keys, fixKeys).flatMap { toward($0.0, $0.1, session.keys) }.map { $0 < -0.15 } ?? false
    }

    /// A touch near the edge of a letter key, mid-word: the neighbor wins when it makes the word
    /// much more likely (fgem → fhem, 로드). Mozc and azooKey also correct by touch position.
    /// ponytail: one key at a time, a fixed band and margin; tune them with traces.
    private func corrected(_ letter: Character) -> Character {
        // A password or a one-time code goes in as pressed: nothing to guess a likelier word from.
        guard !sensitive, Self.preferences?.touchCorrection != false, !numbers, !session.keys.isEmpty, let keyStack, let point = keyStack.lastTouch,
              letterKeys.contains(where: { $0.letter == letter }) else { return letter }
        let neighbor = letterKeys.filter { $0.letter != letter }
            .map { (letter: $0.letter, distance: keyStack.distance(point, $0.button)) }
            .min { $0.distance < $1.distance }
        guard let neighbor, neighbor.distance < shape.gap / 2 + Self.correctionShift else { return letter }
        let keys = session.keys
        let shift: (Character) -> String = { [shifted] in shifted ? $0.uppercased() : String($0) }
        let typedScore = Self.plausibility(keys + shift(letter), heuristic)
        let neighborScore = Self.plausibility(keys + shift(neighbor.letter), heuristic)
        TraceLog.write("NEAR-EDGE \(letter)/\(neighbor.letter) \(typedScore) \(neighborScore)")
        let taken = neighborScore > typedScore + Self.correctionMargin
        if taken { SlipLog.write(String(format: "EDGE %@→%@ %.1fpt after %@", String(letter), String(neighbor.letter), neighbor.distance, keys)) }
        return taken ? neighbor.letter : letter
    }

    /// How far into a key the neighbor can take it (points past the gap's middle), and how much
    /// more likely (log-probability per key) the neighbor's word must be. The system keyboard,
    /// measured on an iPhone 17 Pro simulator (UITests/HitAreas), moves its boundaries 2–8 pt by
    /// what is likely next; this was a quarter key (about 12 pt), which took keys not touched.
    static let correctionShift: CGFloat = 6, correctionMargin = 1.0

    /// How likely the keys are as a word in any enabled language (average log-probability per key).
    nonisolated static func plausibility(_ keys: String, _ heuristic: HeuristicEngine) -> Double {
        [heuristic.english.averageLogProbability(keys.lowercased()),
         heuristic.korean.score(keys: keys, partial: true)?.averageLogProbability,
         heuristic.japanese?.score(keys: keys, partial: true)?.averageLogProbability]
            .compactMap { $0 }.max() ?? -.infinity
    }

    // MARK: - Nearby keys and touch learning

    /// Where each key of the word being typed was touched (KeyStack's coordinates), for nearby-key
    /// suggestions and touch learning; nil for a key not touched (the engine's, a candidate's).
    private var touches: [CGPoint?] = []
    /// The keys `touches` are for (the session's keys when they were last matched).
    private var touchKeys = ""
    private(set) var calibration = TouchCalibration()
    var sensitive = false

    /// A word went in (ProxyClient.wordCommitted, once per word): counted by its language for the
    /// app's home screen. Only the count, and not in a password field.
    private func countWord() {
        guard !sensitive, let language = session.lastTrace?.decision.language else { return }
        WordCounts.add(language)
    }
    private static var shortcuts: [String: String] = [:]
    /// How far toward a neighbor key (0 the typed key's center, 1 the neighbor's) a touch must lie
    /// for the neighbor's word to be offered when the typed word is fine (Android's value).
    private static let near: CGFloat = 0.33

    private var nearbyKeys: Bool { Self.preferences?.nearbyKeys != false && !sensitive }
    private var adaptToTouch: Bool { Self.preferences?.adaptToTouch != false && !sensitive }

    /// Matches `touches` to the session's keys after a key: a letter added keeps them and adds its
    /// touch; the engine keeping only the end (a Japanese prefix committed) keeps the end's;
    /// anything else keeps the touches of the keys still in front and knows no others.
    private func follow(before: String, typed: Character?, touch: CGPoint?) {
        let after = session.keys
        let withKey = typed.map { before + String($0) } ?? before
        if after.isEmpty {
            touches = []
            retypedFrom = ""
        } else if typed != nil, after == withKey {
            touches.append(touch)
        } else if typed != nil, withKey.hasSuffix(after) {
            touches = Array((touches + [touch]).suffix(after.count))
            retypedFrom = "" // a prefix committed (Japanese): a new word from here
        } else {
            let same = before.commonPrefix(with: after).count
            touches = Array(touches.prefix(same)) + Array(repeating: nil, count: max(after.count - same, 0))
            // the first ⌫ in a word keeps what it was (for PersonalFixes); the engine replacing or
            // committing the word starts over
            if before.hasPrefix(after), typed == nil { if retypedFrom.isEmpty { retypedFrom = before } } else { retypedFrom = "" }
        }
        touchKeys = after
    }

    /// The word ended (committed, replaced, the cursor moved): its touches go with it.
    private func forgetTouches() { touches = []; touchKeys = ""; lastLetter = nil; deletedLetter = nil; retypedFrom = "" }

    /// The word's keys just before the first ⌫ in it (`follow`), to see on commit whether it was
    /// taken back and retyped differently (PersonalFixes); empty while nothing was taken back.
    private var retypedFrom = ""

    /// Korean and English words only: Japanese is kana and kanji from the converter, not keys.
    private var personalFixable: Bool {
        guard let language = session.lastTrace?.decision.language, language != .japanese, !sensitive else { return false }
        // a name from the contacts (the lexicon) is what Space keeps
        return !(Self.lexicon?.contains { $0.userInput.caseInsensitiveCompare(client.marked) == .orderedSame } ?? false)
    }

    /// The personal fix for the word being typed, as text: Korean keys composed, others as keys.
    private func personalFix() -> String? {
        guard Self.preferences?.autocorrect != false, personalFixable, let fix = PersonalFixes.fix(for: session.keys) else { return nil }
        let text = session.lastTrace?.decision.language == .korean ? HangulComposer.compose(keys: fix)?.text ?? fix : fix
        return PersonalFixes.isVetoed(wrong: client.marked, fix: text) ? nil : text
    }

    private func keyCenter(_ letter: Character) -> CGPoint? {
        guard let keyStack, let key = letterKeys.first(where: { $0.letter == letter })?.button else { return nil }
        let frame = key.convert(key.bounds, to: keyStack)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// How far (0 at key t's center, 1 at n's) the touch for the key at `i` lay toward n.
    private func toward(_ i: Int, _ n: Character, _ keys: String) -> CGFloat? {
        let chars = Array(keys)
        guard i < touches.count, i < chars.count, let p = touches[i],
              let t = keyCenter(Character(chars[i].lowercased())), let c = keyCenter(Character(n.lowercased())) else { return nil }
        let (vx, vy) = (c.x - t.x, c.y - t.y)
        return ((p.x - t.x) * vx + (p.y - t.y) * vy) / (vx * vx + vy * vy)
    }

    /// The key a fix swapped (its index and new key), if it swapped exactly one.
    private static func swapped(_ typed: String, _ fix: String) -> (Int, Character)? {
        let (a, b) = (Array(typed), Array(fix))
        guard a.count == b.count else { return nil }
        let diff = a.indices.filter { a[$0] != b[$0] }
        return diff.count == 1 ? (diff[0], b[diff[0]]) : nil
    }

    /// A picked fix that swapped one key: that key was meant where it was touched.
    private func learn(_ typed: String, _ fixKeys: String?, _ touchesThen: [CGPoint?]) {
        guard adaptToTouch, nearbyKeys, let fixKeys, let (i, n) = Self.swapped(typed, fixKeys),
              i < touchesThen.count, let p = touchesThen[i] else { return }
        let key = Character(n.lowercased())
        guard let c = keyCenter(key) else { return }
        calibration.add(key, dx: p.x - c.x, dy: p.y - c.y)
        TraceLog.write("LEARN \(key) \(p.x - c.x) \(p.y - c.y)")
        SlipLog.write(String(format: "LEARN %@ %.0f %.0f", String(key), p.x - c.x, p.y - c.y))
        updateOffsets()
    }

    /// The learned touch areas, for KeyStack (none where learning is off).
    private func updateOffsets() {
        guard let keyStack else { return }
        keyStack.offsets = [:]
        guard adaptToTouch else { return }
        for (button, letter) in letterKeys {
            if let o = calibration.offset(letter, size: button.bounds.size) { keyStack.offsets[ObjectIdentifier(button)] = o }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The iPad keyboard went floating or docked while up: keys at the other size.
        if keyStack != nil, currentScale != Self.scale {
            dropKeys()
            Self.scale = currentScale
            buildKeys()
            return
        }
        updateOffsets()
    }

    // MARK: - Candidates

    /// Kanji candidates: while typing Japanese (tap one to pick it), after Space (the selected
    /// one highlighted; Space moves on), and after a commit what usually comes next (東京 → で).
    private func refreshCandidates() {
        pendingCandidates?.cancel()
        pendingCandidates = nil
        entries = []
        let conversion = session.conversion
        let candidates = conversion?.candidates ?? Array(session.typingCandidates.prefix(30))
        for (index, candidate) in candidates.enumerated() {
            addCandidate(candidate.text, selected: index == (conversion?.selected ?? 0)) { [unowned self] in
                if conversion != nil {
                    session.choose(index, client: client)
                } else {
                    session.choose(typing: candidate, client: client)
                }
            }
        }
        // a text shortcut typed (brb): its phrase first, put in with a space when picked
        if let phrase = Self.shortcuts[session.keys.lowercased()] {
            entries.insert((phrase, false, { [unowned self] in
                replaceWord(with: phrase)
                textDocumentProxy.insertText(" ")
            }), at: 0)
        }
        suggestions = Suggestions()
        if candidates.isEmpty, Self.preferences?.suggestions != false, let (typed, found) = wordSuggestions() {
            suggestions = found
            let personal = personalFix()
            if let fix = personal { // what this person retyped it as before, first
                suggestions.autocorrect = fix
                if !suggestions.words.contains(fix) { suggestions.words.insert(fix, at: 0) }
            }
            // a fix they undid the instant it landed isn't pre-selected again, nor one for a key
            // touched on its far side
            if let a = suggestions.autocorrect, PersonalFixes.isVetoed(wrong: client.marked, fix: a)
                || (a != personal && touchedAway(suggestions.keys[a] ?? a)) { suggestions.autocorrect = nil }
            let keys = session.keys
            if found.autocorrect == nil, nearbyKeys, let language = session.lastTrace?.decision.language {
                // a fine word, but a touch near a neighbor key: what that key would have made
                let near: (Int, Character) -> Bool = { [unowned self] i, n in (toward(i, n, keys) ?? 0) >= Self.near }
                let nearby: Suggestions = switch language {
                case .korean: .nearby(keys: keys, korean: heuristic.korean, english: nil, near: near)
                case .english: .nearby(keys: keys, korean: nil, english: heuristic.english, near: near)
                default: Suggestions()
                }
                suggestions.words += nearby.words.filter { !suggestions.words.contains($0) && $0 != typed }
                suggestions.keys.merge(nearby.keys) { a, _ in a }
            }
            if !suggestions.words.isEmpty {
                // The word as typed, then the fix Space puts in, then the others by how close the
                // touch was to the key they swap in; a tap puts the word in with a space.
                addCandidate("“\(typed)”", selected: false) { [unowned self] in
                    replaceWord(with: typed)
                    textDocumentProxy.insertText(" ")
                }
                let auto = suggestions.autocorrect
                let keysOf = suggestions.keys
                let closeness = { [unowned self] (word: String) -> CGFloat in
                    Self.swapped(keys, keysOf[word] ?? word).flatMap { toward($0.0, $0.1, keys) } ?? -1
                }
                let others = suggestions.words.filter { $0 != auto }.enumerated()
                    .sorted { (closeness($0.element), -$0.offset) > (closeness($1.element), -$1.offset) }.map(\.element)
                let touchesNow = touches
                for suggestion in (auto.map { [$0] } ?? []) + others {
                    addCandidate(suggestion, selected: suggestion == auto) { [unowned self] in
                        learn(keys, keysOf[suggestion] ?? suggestion, touchesNow)
                        replaceWord(with: suggestion)
                        textDocumentProxy.insertText(" ")
                    }
                }
            }
        }
        if candidates.isEmpty, session.keys.isEmpty, Self.preferences?.nextWords != false,
           let azooKey = converter as? AzooKeyConverter {
            // ponytail: one step; azooKey chains predictions (learning each pick with the last).
            for word in azooKey.nextWords().prefix(30) {
                addCandidate(word, selected: false) { [unowned self] in
                    textDocumentProxy.insertText(word)
                    azooKey.forgetNextWords()
                }
            }
        }
        showEntries()
    }

    /** The bar's buttons: (text, selected, what a tap does), and what they show now. */
    private var entries: [(text: String, selected: Bool, action: () -> Void)] = []
    private var shown: [String] = []
    private var actions: [() -> Void] = []

    /// Rebuilds the bar's buttons only when what they show changed (most keys leave it as is:
    /// up to 30 buttons with their text and layout were made again after every key).
    private func showEntries() {
        actions = entries.map(\.action)
        let now = entries.map { ($0.selected ? "1" : "0") + $0.text }
        guard now != shown || candidateRow.arrangedSubviews.count != now.count else { return }
        shown = now
        candidateRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, entry) in entries.enumerated() { addButton(entry.text, selected: entry.selected, index: index) }
        (candidateRow.superview as? UIScrollView)?.contentOffset = .zero
    }

    private var suggestions = Suggestions()

    /// Fixes and completions for the word being typed, in the language decided (the preview may
    /// still show another: てh for teh), with the word as typed in that language.
    private func wordSuggestions() -> (typed: String, suggestions: Suggestions)? {
        let word = client.marked
        guard !word.isEmpty, !sensitive, let trace = session.lastTrace, trace.keys == session.keys else { return nil }
        switch trace.decision.language {
        case .korean:
            let typed = HangulComposer.compose(keys: session.keys)?.text ?? word
            return (typed, .korean(word: typed, keys: session.keys, model: heuristic.korean))
        case .english:
            return (session.keys, .english(word: session.keys, model: heuristic.english,
                                           complete: Self.preferences?.suggestions != false,
                                           correct: Self.preferences?.autocorrect != false))
        default: return nil
        }
    }

    /// Finish the session, replacing only the differing end of the displayed word.
    @discardableResult
    private func replaceWord(with text: String) -> Bool {
        guard !client.marked.isEmpty,
              textDocumentProxy.documentContextBeforeInput?.hasSuffix(client.marked) == true else { return false }
        forgetTouches()
        session.commit(client: nil) // finish without replacing the displayed word with a new decision
        session.commit(client: nil) // and close the 한あA window on the word as typed
        client.insertText(text, replacing: nil)
        return true
    }

    private func addCandidate(_ text: String, selected: Bool, action: @escaping () -> Void) {
        entries.append((text, selected, action))
    }

    private func addButton(_ text: String, selected: Bool, index: Int) {
        var config = selected ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
        config.attributedTitle = AttributedString(text, attributes: .init([.font: Self.font(20)]))
        config.baseForegroundColor = selected ? .systemBackground : .label
        config.baseBackgroundColor = .label
        let button = UIButton(configuration: config)
        button.addAction(UIAction { [unowned self] _ in
            guard pendingCandidates == nil else { return flushCandidates() }
            actions[index]()
            lastInput = nil
            follow(before: touchKeys, typed: nil, touch: nil) // a candidate may have committed the word, or kept some of it
            refreshCandidates()
        }, for: .touchUpInside)
        candidateRow.addArrangedSubview(button)
    }
}

/// The keys with no dead space: a touch in a gap between keys goes to the nearest key, as on
/// the system keyboard (the gaps are a fifth of the keyboard's area; touches there were lost).
final class KeyStack: UIStackView {
    var keys: [UIButton] = []
    /// How far from a key a touch in a gap still goes to it (bigger with the iPad's spacing).
    var reach: CGFloat = 12
    /// Learned touch areas: each key's shift (TouchCalibration).
    var offsets: [ObjectIdentifier: CGVector] = [:]
    /// A password or one-time-code field: nothing about its keys goes in the slip log.
    var sensitive = false
    /// Where the latest touch went down, for typing correction.
    private(set) var lastTouch: CGPoint?
    /// When the latest touch happened (system uptime), to trace how long it waited for us.
    private(set) var lastTouchTime: TimeInterval?

    /// Where touches are counted from, relative to where they land. Kept at zero: replaying the
    /// user's own 6-day slip log (20 corrected misses) through this hit-test, no vertical shift
    /// (−2…−12) corrects a single one — the misses are the finger landing inside an adjacent key
    /// (mostly a horizontal neighbour; the few vertical ones split both ways), which only per-key
    /// TouchCalibration can move. The apparent 8pt-low bias was in the successful hits, not the
    /// misses, so a global lift only shifts the row boundary with no win and makes the few
    /// under-reached lower-row taps (t aimed at f) slightly worse.
    /// ponytail: per-key TouchCalibration carries it; no global shift until a miss log shows a
    /// consistent boundary error (then record candidate distances and undo, not just the pair).
    static let touchShift = CGVector(dx: 0, dy: 0)

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        // On a key or in a gap between keys (a row), not the candidate bar: the key nearest the
        // shifted point.
        guard let hit, let bar = arrangedSubviews.first else { return hit }
        // The bar's buttons are the bar's. Its empty space just above the top row is that row's (a
        // touch a little high on p typed nothing), like a gap; the rest of the bar is no key.
        let inBar = hit.isDescendant(of: bar)
        if inBar {
            // not while the bar scrolls (kanji candidates): a swipe starting in a gap is the bar's
            let scroll = (hit as? UIScrollView) ?? (hit.superview as? UIScrollView)
            if hit is UIControl || scroll.map({ $0.contentSize.width > $0.bounds.width }) == true
                || !keys.contains(where: { distance(point, $0) < reach }) { return hit }
        }
        guard inBar || hit is UIButton || hit is UIStackView else { return hit }
        let shifted = CGPoint(x: point.x + Self.touchShift.dx, y: point.y + Self.touchShift.dy)
        lastTouch = shifted
        lastTouchTime = event?.timestamp
        // a key whose learned area holds the touch wins first, then the nearest
        func area(_ key: UIButton) -> CGFloat {
            guard let o = offsets[ObjectIdentifier(key)] else { return distance(shifted, key) }
            return distance(CGPoint(x: shifted.x - o.dx, y: shifted.y - o.dy), key) - 0.001
        }
        // a touch on a key (its learned area counted) is that key; then an end letter's margin; then the nearest
        let onKey = keys.filter { area($0) <= 0 }.min { area($0) < area($1) } // a learned area over a neighbour's wins
        guard let nearest = onKey ?? endLetterOwning(shifted) ?? keys.min(by: { area($0) < area($1) }).flatMap({ area($0) < reach ? $0 : nil })
        else { return hit }
        if nearest !== hit {
            TraceLog.write("NEAR \(nearest.accessibilityLabel ?? "") (was \((hit as? UIButton)?.accessibilityLabel ?? "gap"))")
            if !sensitive { SlipLog.write("NEAR \(nearest.accessibilityLabel ?? "") (was \((hit as? UIButton)?.accessibilityLabel ?? "gap"))") }
        }
        return nearest
    }

    /// The letter at the end of its row owns the space beside it: the half-key margins beside a (ㅁ)
    /// and l (ㅣ) to the keyboard's edge, as on the system keyboard (UITests/HitAreas edges; they were
    /// dead past `reach`, and ㅣ and ㅏ are typed at the right edge with the thumb), and the gaps
    /// between shift and z and between m and delete, which went to the side key when nearer. Only at
    /// the row's own height (plus half the gap to the rows beside it); a touch on, or beyond, a side
    /// key (shift, delete, the bottom row) at that key's height stays the side key's. With the rows
    /// bending or the iPad's spacing, the row whose end key is nearest.
    func endLetterOwning(_ point: CGPoint) -> UIButton? {
        func frame(_ key: UIView) -> CGRect { key.convert(key.bounds, to: self) }
        func isLetter(_ key: UIButton) -> Bool { key.accessibilityLabel.map { $0.count == 1 && $0.first!.isLetter } ?? false }
        func band(_ f: CGRect) -> ClosedRange<CGFloat> {
            // half of the gap to the nearest row above and below (the keyboard's edges: `reach`)
            let frames = keys.map(frame)
            let above = frames.filter { $0.maxY <= f.minY + 1 && abs($0.midY - f.midY) > 1 }.map { f.minY - $0.maxY }.min() ?? reach * 2
            let below = frames.filter { $0.minY >= f.maxY - 1 && abs($0.midY - f.midY) > 1 }.map { $0.minY - f.maxY }.min() ?? reach * 2
            return (f.minY - above / 2)...(f.maxY + below / 2)
        }
        let sides = keys.filter { !isLetter($0) }.map(frame)
        var best: UIButton?, bestDy = CGFloat.infinity
        for key in keys where isLetter(key) {
            let f = frame(key)
            guard band(f).contains(point.y) else { continue }
            let letters = keys.filter { isLetter($0) && abs(frame($0).midY - f.midY) < 1 }
            let left = point.x < f.minX && !letters.contains { frame($0).minX < f.minX }
            let right = point.x > f.maxX && !letters.contains { frame($0).maxX > f.maxX }
            guard left || right else { continue }
            let blocked = sides.contains { b in
                band(b).contains(point.y) && (left ? b.minX < f.minX && point.x < b.maxX : b.maxX > f.maxX && point.x > b.minX)
            }
            if blocked { continue }
            let dy = abs(point.y - f.midY)
            if dy < bestDy { best = key; bestDy = dy }
        }
        return best
    }

    /// Where the touch was from the key's center, for calibrating `touchShift`.
    func offset(of key: UIView) -> CGVector? {
        guard let lastTouch else { return nil }
        let frame = key.convert(key.bounds, to: self)
        return CGVector(dx: lastTouch.x - Self.touchShift.dx - frame.midX, dy: lastTouch.y - Self.touchShift.dy - frame.midY)
    }

    func distance(_ point: CGPoint, _ key: UIView) -> CGFloat {
        let frame = key.convert(key.bounds, to: self)
        return hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
    }
}
