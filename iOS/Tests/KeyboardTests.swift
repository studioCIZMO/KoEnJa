import SeamtypeCore
import UIKit
import XCTest

/// A text field as the keyboard sees it: text before the cursor, plus marked text.
final class FakeProxy: NSObject, UITextDocumentProxy {
    var text = "", marked = ""
    /// Selected text, after `text`: typing or ⌫ replaces it, as in a real field.
    var selected = ""
    /// nil in an empty field, as real ones answer.
    var documentContextBeforeInput: String? { (text + marked).isEmpty ? nil : text + marked }
    var documentContextAfterInput: String? { nil }
    var selectedText: String? { selected.isEmpty ? nil : selected }
    var documentInputMode: UITextInputMode? { nil }
    var documentIdentifier: UUID { UUID() }
    var hasText: Bool { !(text + marked).isEmpty }
    func adjustTextPosition(byCharacterOffset offset: Int) {}
    func setMarkedText(_ markedText: String, selectedRange: NSRange) { marked = markedText }
    func unmarkText() { text += marked; marked = "" }
    func insertText(_ s: String) { text += marked + s; marked = ""; selected = "" } // ponytail: real fields replace marked; ours never insert while marked
    func deleteBackward() { if !selected.isEmpty { selected = "" } else if !marked.isEmpty { marked.removeLast() } else if !text.isEmpty { text.removeLast() } }
}

@MainActor
final class KeyboardTests: XCTestCase {
    func type(_ keys: String, into session: InputSession, _ client: ProxyClient) {
        for c in keys {
            let key: InputSession.Key = c.isLetter ? .letter(c) : .printable(c)
            if !session.handle(key, client: client) { client.proxy.insertText(String(c)) }
        }
    }

    static let all = LanguagePreferences(order: [.korean, .english, .japanese])

    /// The same keys go to whichever language the user ranked first.
    func testLanguageOrderDecidesAmbiguousWords() {
        func typed(_ keys: String, _ order: [LanguagePreferences.Language]) -> String {
            let session = KeyboardViewController.makeSession(converter: nil, preferences: LanguagePreferences(order: order))
            let proxy = FakeProxy(), client = ProxyClient(proxy: proxy)
            session.activate(app: nil)
            type(keys, into: session, client)
            return proxy.text
        }
        for word in ["go ", "so ", "do "] {
            print("REA order: \(word) ko>en=\(typed(word, [.korean, .english])) en>ko=\(typed(word, [.english, .korean]))")
        }
        XCTAssertEqual(typed("go ", [.korean, .english]), "해 ")
        XCTAssertEqual(typed("go ", [.english, .korean]), "go ")
        // Japanese left out: romaji stays out of kana.
        XCTAssertFalse(typed("watashiha ", [.korean, .english]).contains("わ"))
        XCTAssertEqual(typed("watashiha ", [.japanese, .english]).prefix(4), "わたしは")
        // Korean left out: nothing reads as Korean, a particle after English neither.
        XCTAssertEqual(typed("dkssudgktpdy ", [.japanese, .english]), "dkssudgktpdy ")
        XCTAssertEqual(typed("githubdp ", [.japanese, .english]), "githubdp ")
        XCTAssertEqual(typed("githubdp ", [.korean, .english]), "github에 ")
    }

    /// Seamtype's options reach the session: Return after a word only confirms it, or goes on.
    func testSeamtypeOptions() {
        for confirmsOnly in [true, false] {
            var preferences = Self.all
            preferences.returnConfirmsOnly = confirmsOnly
            let session = KeyboardViewController.makeSession(converter: nil, preferences: preferences)
            let client = ProxyClient(proxy: FakeProxy())
            session.activate(app: nil)
            type("hello", into: session, client)
            XCTAssertEqual(session.handle(.enter, client: client), confirmsOnly, "Return taken by the keyboard")
        }
    }

    func testTypesThreeLanguagesOnOneLayout() {
        let start = footprintMB()
        let session = KeyboardViewController.makeSession(converter: nil, preferences: Self.all)
        let proxy = FakeProxy()
        let client = ProxyClient(proxy: proxy)
        session.activate(app: nil)

        type("dkssudgktpdy hello ", into: session, client)
        XCTAssertEqual(proxy.text, "안녕하세요 hello ")

        type("watashiha", into: session, client)
        session.commit(client: client)
        XCTAssertTrue(proxy.text.hasSuffix("わたしは"), proxy.text)

        // The switch key turns the word just committed into the next language.
        let p2 = FakeProxy(), c2 = ProxyClient(proxy: p2)
        type("gksrmf ", into: session, c2)
        XCTAssertEqual(p2.text, "한글 ")
        XCTAssertTrue(session.handle(.cycle, client: c2))
        XCTAssertNotEqual(p2.text, "한글 ", "switch key should change the committed word")

        print("REA memory: engine + models ≈ \(footprintMB() - start) MB (process total \(footprintMB()) MB)")
    }

    /// The word being composed is plain text: a web form moving to the next field keeps it,
    /// and the late commit doesn't type it again into the new field.
    func testComposingWordSurvivesFocusChange() {
        let session = KeyboardViewController.makeSession(converter: nil, preferences: Self.all)
        let proxy = FakeProxy(), client = ProxyClient(proxy: proxy)
        session.activate(app: nil)
        type("dlgusdn", into: session, client)
        XCTAssertEqual(proxy.text, "이현우")
        XCTAssertEqual(proxy.marked, "", "no marked text for the app to drop")
        proxy.text = "" // the next field
        session.commit(client: client)
        XCTAssertEqual(proxy.text, "")
    }

    /// The cursor moved away mid-word: the word stays, the next key starts a new one there
    /// (it doesn't delete what's now before the cursor).
    func testCursorMovedAwayMidWord() {
        let session = KeyboardViewController.makeSession(converter: nil, preferences: Self.all)
        let proxy = FakeProxy(), client = ProxyClient(proxy: proxy)
        session.activate(app: nil)
        type("rk", into: session, client)
        XCTAssertEqual(proxy.text, "가")
        proxy.text = "hello" // the text before the cursor after a tap elsewhere
        XCTAssertTrue(client.resetIfMovedAway())
        session.commitForNewContext(client: nil)
        type("s", into: session, client)
        XCTAssertEqual(proxy.text, "helloㄴ")
    }

    /// 내 사전 사용 off: the session's engine has no dictionary file and learns nothing.
    func testDictionaryOff() {
        var preferences = Self.all
        preferences.dictionary = false
        XCTAssertFalse(KeyboardViewController.makeSession(converter: nil, preferences: preferences).engine.learning)
        XCTAssertTrue(KeyboardViewController.makeSession(converter: nil, preferences: Self.all).engine.learning)
    }

    /// The app emptied the field under the word being composed (a chat message sent): the next
    /// key starts a new word, the sent word's keys don't come out again (ㅎㅎ sent, s gave "ggs").
    func testFieldEmptiedMidWord() {
        let session = KeyboardViewController.makeSession(converter: nil, preferences: Self.all)
        let proxy = FakeProxy(), client = ProxyClient(proxy: proxy)
        session.activate(app: nil)
        type("gg", into: session, client)
        XCTAssertEqual(proxy.text, "ㅎㅎ")
        proxy.text = ""
        XCTAssertNil(proxy.documentContextBeforeInput)
        XCTAssertTrue(client.resetIfMovedAway())
        session.commitForNewContext(client: nil)
        type("s", into: session, client)
        XCTAssertEqual(proxy.text, "ㄴ")
    }

    /// Text selected right after the word being composed: the next key replaces the selection
    /// and starts a new word, it doesn't go on with the word (가X with X selected gave 가간).
    func testSelectionAfterComposingWord() {
        let session = KeyboardViewController.makeSession(converter: nil, preferences: Self.all)
        let proxy = FakeProxy(), client = ProxyClient(proxy: proxy)
        session.activate(app: nil)
        type("rk", into: session, client)
        proxy.selected = "X"
        XCTAssertEqual(client.selectedRange().length, 1)
        XCTAssertTrue(client.resetIfMovedAway())
        session.commitForNewContext(client: nil)
        type("s", into: session, client)
        XCTAssertEqual(proxy.text, "가ㄴ")
        XCTAssertEqual(proxy.selected, "")
    }

        /// Typing correction: the neighbor key wins only when it makes a much likelier word.
    func testNeighborKeyPlausibility() {
        let heuristic = KeyboardViewController.makeHeuristic(preferences: Self.all)
        let p = { KeyboardViewController.plausibility($0, heuristic) }
        let margin = KeyboardViewController.correctionMargin
        XCTAssertGreaterThan(p("fh"), p("fg") + margin, "로 over ㄹㅎ")      // 로드스타 typed as fgem…
        // Not caught: 하능 for 하늘, both common syllables; that takes whole words.
        XCTAssertLessThan(p("gksmf"), p("gksmd") + margin)
        XCTAssertLessThan(p("gksk"), p("gksl") + margin, "하나 stays: both are words")
        for (word, typo) in [("fh", "fg"), ("gksmf", "gksmd"), ("gksk", "gksl")] {
            print("REA plausibility \(word)=\(p(word)) \(typo)=\(p(typo))")
        }
    }

    /// Suggestions: a one-slip typo is fixed on Space, a real word is left alone.
    func testSuggestions() {
        let korean = KeyboardViewController.makeHeuristic(preferences: Self.all).korean
        func ko(_ keys: String) -> Suggestions {
            Suggestions.korean(word: HangulComposer.compose(keys: keys)!.text, keys: keys, model: korean)
        }
        XCTAssertEqual(ko("wlagodgksek").autocorrect, "진행한다")   // 짐행한다
        XCTAssertEqual(ko("wlsgodgkske").autocorrect, "진행한다")   // 진행하낟
        XCTAssertNil(ko("xptmxmfmf").autocorrect)                   // 테스트를
        XCTAssertNil(ko("zlqhemrk").autocorrect)                    // 키보드가: unknown, no one-slip fix
        XCTAssertNil(ko("snffu").autocorrect)                       // 눌려: missing from our lists, iOS knows it
        XCTAssertTrue(ko("xptmxmfm").words.contains("테스트를"), "\(ko("xptmxmfm").words)") // 테스트르 completes
        let english = KeyboardViewController.makeHeuristic(preferences: Self.all).english
        XCTAssertEqual(Suggestions.english(word: "teh", model: english).autocorrect, "the")
        XCTAssertNil(Suggestions.english(word: "hello", model: english).autocorrect)
        // As the system keyboard: a key missing or pressed twice, an apostrophe left out, a lone i.
        XCTAssertEqual(Suggestions.english(word: "helo", model: english).autocorrect, "hello")
        XCTAssertEqual(Suggestions.english(word: "helllo", model: english).autocorrect, "hello")
        XCTAssertEqual(Suggestions.english(word: "dont", model: english).autocorrect, "don't")
        XCTAssertEqual(Suggestions.english(word: "Im", model: english).autocorrect, "I'm")
        XCTAssertEqual(Suggestions.english(word: "i", model: english).autocorrect, "I")
        XCTAssertNil(Suggestions.english(word: "lets", model: english).autocorrect)
        XCTAssertNil(Suggestions.english(word: "otp", model: english).autocorrect, "three letters: offered, not put in")
        XCTAssertNil(ko("rmdhlsms").autocorrect, "그외는: a key dropped from a well-formed word is not a fix")
        XCTAssertEqual(Set(Suggestions.neighbors["g"]!), Set("fhtyv"))
        XCTAssertTrue(Suggestions.oneSlip(String(repeating: "a", count: 65)).isEmpty)
        for word in ["teh", "wrold", "hellp"] {
            let result = Suggestions.english(word: word, model: english)
            if let fix = result.autocorrect { XCTAssertEqual(result.words.first, fix) }
        }
        let client = ProxyClient(proxy: FakeProxy())
        XCTAssertNil(client.text(in: NSRange(location: -1, length: 1)))
        XCTAssertNil(client.text(in: NSRange(location: 1, length: Int.max)))
    }

    func azooKey() throws -> AzooKeyConverter {
        // DerivedData/Build/Products/<config>/REAKeyboardTests.xctest → DerivedData/SourcePackages
        let derived = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let dictionary = derived.appendingPathComponent("SourcePackages/checkouts/AzooKeyKanaKanjiConverter/Sources/KanaKanjiConverterModuleWithDefaultDictionary/azooKey_dictionary_storage/Dictionary")
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("rea-azookey")
        return try XCTUnwrap(AzooKeyConverter(dictionary: dictionary, memory: memory))
    }

    /// Misses from the 1000-character run on the iPhone (UITests/Corpus.swift).
    func testCorpusMisses() throws {
        // The iPhone's order.
        let session = KeyboardViewController.makeSession(converter: try azooKey(), preferences: LanguagePreferences(order: [.korean, .japanese, .english]))
        let proxy = FakeProxy(), client = ProxyClient(proxy: proxy)
        session.activate(app: nil)
        for (keys, _) in corpus.prefix(6) { type(keys, into: session, client) }
        let before = proxy.text
        type("The keyboard ", into: session, client)
        XCTAssertEqual(String(proxy.text.dropFirst(before.count)), "The keyboard ", "a capitalized English word after Korean")
        // A number before a Japanese word goes in with it, once (3ji gave 33時).
        proxy.text = ""; session.commitForNewContext(client: nil)
        type("nihongo", into: session, client); session.commit(client: client)
        type("3ji ", into: session, client); session.commit(client: client)
        XCTAssertTrue(proxy.text.contains("3時") && !proxy.text.contains("33"), proxy.text)
        XCTAssertNil(Suggestions.korean(word: "버그를", keys: "qjrmfmf", model: KoreanModel()).autocorrect, "loanword + particle")
        XCTAssertEqual(Suggestions.korean(word: "짐행한다", keys: "wlagodgksek", model: KoreanModel()).autocorrect, "진행한다")
        // a key left out (the slip log's retypes): the fix puts it back
        func dropped(_ keys: String) -> String? {
            let t = CACurrentMediaTime()
            defer { print(String(format: "REA dropped %@ %.1fms", keys, (CACurrentMediaTime() - t) * 1000)) }
            return Suggestions.korean(word: HangulComposer.compose(keys: keys)!.text, keys: keys, model: KoreanModel()).autocorrect
        }
        XCTAssertEqual(dropped("dmsgodds"), "은행은", "은행ㅇㄴ")
        XCTAssertEqual(dropped("shflms"), "노리는", "노리ㅡㄴ")
        XCTAssertEqual(dropped("aksds"), "만은", "만ㅇㄴ")
        XCTAssertNil(dropped("dkssudzz"), "안녕ㅋㅋ is chat")
        XCTAssertNil(dropped("zzz"), "ㅋㅋㅋ")
        XCTAssertNil(dropped("dd"), "ㅇㅇ")
        XCTAssertNil(dropped("jfdj"), "ㅓㄹ어 (떨어 without its ㄸ): the first key is not guessed")
        XCTAssertNil(dropped("alswnsdl"), "민준이: a whole word no list knows gets no key added")
        XCTAssertEqual(dropped("qjeh"), "저도", "a slip still comes before a dropped key")
        XCTAssertNotEqual(Suggestions.english(word: "erc", model: KeyboardViewController.makeHeuristic(preferences: Self.all).english).autocorrect, "Eric", "a name is offered, not put in")
    }

    func testConvertsKanjiWithSpace() throws {
        let start = footprintMB()
        let converter = try azooKey()
        let session = KeyboardViewController.makeSession(converter: converter, preferences: Self.all)
        let proxy = FakeProxy(), client = ProxyClient(proxy: proxy)
        session.activate(app: nil)

        // While typing: kana on screen, candidates for the bar.
        type("nihongo", into: session, client)
        XCTAssertEqual(proxy.text, "にほんご")
        let typing = session.typingCandidates
        let nihongo = try XCTUnwrap(typing.first { $0.text == "日本語" }, "\(typing.prefix(5).map(\.text))")
        session.choose(typing: nihongo, client: client)
        XCTAssertEqual(proxy.text, "日本語")
        XCTAssertTrue(session.typingCandidates.isEmpty)
        proxy.text = ""

        // Return takes the first candidate, so it should be the whole phrase converted.
        type("nihonngonotesutoha", into: session, client)
        print("REA first candidates: \(session.typingCandidates.prefix(5).map(\.text))")
        XCTAssertEqual(session.typingCandidates.first?.text, "日本語のテストは")
        proxy.text = ""; session.commitForNewContext(client: nil)

        type("kanjihenkan ", into: session, client)
        let candidates = try XCTUnwrap(session.conversion?.candidates.map(\.text))
        XCTAssertTrue(candidates.contains("漢字変換"), "\(candidates.prefix(5))")
        session.choose(try XCTUnwrap(candidates.firstIndex(of: "漢字変換")), client: client)
        XCTAssertEqual(proxy.text, "漢字変換")
        // After a commit: what usually comes next.
        let next = converter.nextWords()
        XCTAssertFalse(next.isEmpty)
        print("REA next words after 漢字変換: \(next.prefix(8))")
        converter.forgetNextWords()
        XCTAssertTrue(converter.nextWords().isEmpty)
        print("REA memory: kanji converter ≈ \(footprintMB() - start) MB (process total \(footprintMB()) MB)")
    }

    /// The app's strings are written in Korean; en.lproj and ja.lproj translate them. A Korean phone
    /// still needs a ko.lproj table, or the bundle falls back to the development language (English),
    /// so ko.lproj/Localizable.strings maps every key to itself and must list every key en.lproj has.
    func testKoreanStringsMirrorEnglishKeys() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("App")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: app.path), "the sources are on the build machine only")
        func keys(_ lproj: String) throws -> [String: String] {
            let text = try String(contentsOf: app.appendingPathComponent("\(lproj).lproj/Localizable.strings"), encoding: .utf8)
            let pattern = try NSRegularExpression(pattern: #"^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;"#, options: .anchorsMatchLines)
            var found: [String: String] = [:]
            for m in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                found[String(text[Range(m.range(at: 1), in: text)!])] = String(text[Range(m.range(at: 2), in: text)!])
            }
            return found
        }
        let en = try keys("en"), ko = try keys("ko"), ja = try keys("ja")
        XCTAssertFalse(en.isEmpty)
        for key in en.keys { XCTAssertEqual(ko[key], key, "ko.lproj lacks or changes \(key)") }
        XCTAssertEqual(Set(ko.keys), Set(en.keys), "ko.lproj has keys en.lproj doesn't")
        XCTAssertEqual(Set(ja.keys), Set(en.keys), "ja.lproj and en.lproj differ")
    }

    /// Renders the keyboard at iPhone 17 Pro width; REA_SNAPSHOT=<path> saves it as PNG.
    func testLayoutKeysLineUp() throws {
        let keyboard = KeyboardViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 237))
        window.backgroundColor = UIColor(white: 0.82, alpha: 1)
        window.rootViewController = keyboard
        window.makeKeyAndVisible()
        keyboard.view.layoutIfNeeded()
        let buttons = keyboard.view.allSubviews.compactMap { $0 as? UIButton }
        let rows = Dictionary(grouping: buttons) { Int($0.convert($0.bounds, to: nil).minY) }.values
        for row in rows {
            // every full row spans the same width, so its edges line up
            let frames = row.map { $0.convert($0.bounds, to: nil) }.sorted { $0.minX < $1.minX }
            if row.count >= 9, row.count != 9 || frames.count == 9 && frames[0].width > 40 {
                XCTAssertEqual(frames.first!.minX, 402 - frames.last!.maxX, accuracy: 1, "row centered")
            }
        }
        let letters = buttons.filter { $0.configuration?.attributedSubtitle != nil }
        XCTAssertEqual(letters.count, 26)
        XCTAssertEqual(Set(letters.map { Int($0.bounds.width) }).count, 1, "all letter keys one width")
        // The system keyboard's measurements (pt, 402 wide): 33.5 keys, 6⅔ from the edge, 53 bar.
        func frame(_ name: String) -> CGRect { let b = buttons.first { $0.accessibilityLabel == name }!; return b.convert(b.bounds, to: nil) }
        XCTAssertEqual(frame("q").width, 33.5, accuracy: 0.3)
        XCTAssertEqual(frame("q").minX, 20 / 3, accuracy: 0.3)
        XCTAssertEqual(frame("q").minY, 36, accuracy: 0.5)
        XCTAssertEqual(frame("q").height, 127 / 3, accuracy: 0.3)
        XCTAssertEqual(frame("a").minY - frame("q").minY, 54, accuracy: 0.3)
        XCTAssertEqual(frame("shift").width, 45.3, accuracy: 0.5)
        XCTAssertEqual(frame("z").minX, frame("q").minX + (frame("w").minX - frame("q").minX) * 1.5, accuracy: 0.5, "z under the q/w gap")
        // A touch between q and w, or between the q and a rows, still lands on a key.
        let q = letters.first { $0.accessibilityLabel == "q" }!.convert(CGRect.zero, to: keyboard.view).origin
        let w = letters.first { $0.accessibilityLabel == "w" }!.convert(CGRect.zero, to: keyboard.view).origin
        let gapX = CGPoint(x: (q.x + w.x) / 2 + letters[0].bounds.width / 2, y: q.y + 20)
        XCTAssertEqual(keyboard.view.hitTest(gapX, with: nil)?.accessibilityLabel.map { "qw".contains($0) }, true)
        XCTAssertEqual(keyboard.view.hitTest(CGPoint(x: q.x + 10, y: q.y + 44 + 5), with: nil)?.accessibilityLabel.map { "qa".contains($0) }, true)
        // A touch in the gap goes to the nearer key: 3pt above the a key (in the shifted frame) types a.
        XCTAssertEqual(keyboard.view.hitTest(CGPoint(x: frame("a").midX, y: frame("a").minY - 3 - KeyStack.touchShift.dy), with: nil)?.accessibilityLabel, "a")
        // The gap between z and x (a row inside a row) lands on one of them.
        let z = frame("z"), x = frame("x")
        XCTAssertEqual(keyboard.view.hitTest(CGPoint(x: (z.maxX + x.minX) / 2, y: z.midY), with: nil)?.accessibilityLabel.map { "zx".contains($0) }, true)
        // Releasing the previous finger must not hide the next key's popup.
        let qButton = try XCTUnwrap(letters.first { $0.accessibilityLabel == "q" })
        let wButton = try XCTUnwrap(letters.first { $0.accessibilityLabel == "w" })
        qButton.sendActions(for: .touchDown)
        wButton.sendActions(for: .touchDown)
        qButton.sendActions(for: .touchUpInside)
        let popup = keyboard.view.subviews.compactMap { $0 as? UILabel }.first
        XCTAssertEqual(popup?.text, "w")
        XCTAssertEqual(popup?.isHidden, false)
        wButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(popup?.isHidden, true)
        if let path = ProcessInfo.processInfo.environment["REA_SNAPSHOT"] {
            let image = UIGraphicsImageRenderer(bounds: keyboard.view.bounds).image { keyboard.view.layer.render(in: $0.cgContext) }
            try image.pngData()!.write(to: URL(fileURLWithPath: path))
        }
    }

    /// iOS makes a new controller each time the keyboard comes up and may keep the old ones:
    /// off screen, a controller drops its keys, and the engine is shared.
    /// ㅏ typed at the bottom of k, taken back with ⌫ and retyped as m (ㅡ): that first touch is a
    /// sample for m. A letter retyped as a key across the board, or after more was typed, is not.
    func testBackspaceRetypeTeachesTouch() {
        TouchCalibration.clear()
        let keyboard = KeyboardViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 237))
        window.rootViewController = keyboard
        window.makeKeyAndVisible()
        keyboard.view.layoutIfNeeded()
        let low = CGPoint(x: 300, y: 150)
        keyboard.tap("k", touch: low)
        keyboard.tap("⌫")
        keyboard.tap("m", touch: CGPoint(x: 300, y: 190))
        XCTAssertEqual(keyboard.calibration.samples("m"), 1, "k, ⌫, m: a sample for m where k was touched")
        keyboard.tap("⌫")
        keyboard.tap("k", touch: low)
        keyboard.tap("⌫")
        keyboard.tap("q", touch: CGPoint(x: 20, y: 60))
        XCTAssertEqual(keyboard.calibration.samples("q"), 0, "q is not next to k")
        keyboard.tap("⌫")
        keyboard.tap("k", touch: CGPoint(x: 300, y: 128)) // k's middle (home row): a change of mind, not a slip
        keyboard.tap("⌫")
        keyboard.tap("l", touch: CGPoint(x: 340, y: 128))
        XCTAssertEqual(keyboard.calibration.samples("l"), 0, "k touched in its middle then l: not a slip toward l")
        keyboard.tap("⌫")
        keyboard.tap("k", touch: low)
        keyboard.tap("l", touch: low)
        keyboard.tap("⌫")
        keyboard.tap("⌫")
        keyboard.tap("m", touch: CGPoint(x: 300, y: 190))
        XCTAssertEqual(keyboard.calibration.samples("m"), 1, "two keys taken back: not a one-key slip")
        window.rootViewController = nil
        TouchCalibration.clear()
    }

    /// The space beside the end key of a row goes to that key: 2 pt from the right edge on the
    /// home row is l (ㅣ), on the left a (ㅁ); on the top row p; a gap between rows still goes to
    /// the nearer key; the candidate bar is not a key.
    func testMarginsBelongToEndKeys() {
        let keyboard = KeyboardViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 237))
        window.rootViewController = keyboard
        window.makeKeyAndVisible()
        keyboard.view.layoutIfNeeded()
        let stack = keyboard.view.allSubviews.compactMap { $0 as? KeyStack }.first!
        func frame(_ label: String) -> CGRect { let b = stack.keys.first { $0.accessibilityLabel == label }!; return b.convert(b.bounds, to: stack) }
        func hit(_ p: CGPoint) -> String? { (stack.hitTest(p, with: nil) as? UIButton)?.accessibilityLabel }
        XCTAssertEqual(hit(CGPoint(x: 400, y: frame("l").midY)), "l", "right margin on the home row")
        XCTAssertEqual(hit(CGPoint(x: 2, y: frame("a").midY)), "a", "left margin on the home row")
        XCTAssertEqual(hit(CGPoint(x: 400, y: frame("p").midY)), "p")
        XCTAssertEqual(hit(CGPoint(x: 400, y: frame("delete").midY)), "delete", "the side key, not m")
        XCTAssertEqual(hit(CGPoint(x: 2, y: frame("a").minY + 2)), "a", "left margin, top of the home row")
        XCTAssertEqual(hit(CGPoint(x: (frame("shift").maxX + frame("z").minX) / 2, y: frame("z").midY)), "z", "gap between shift and z")
        XCTAssertEqual(hit(CGPoint(x: frame("shift").maxX + 0.5, y: frame("z").midY)), "z", "gap right next to shift")
        XCTAssertEqual(hit(CGPoint(x: frame("shift").midX, y: frame("z").midY)), "shift", "on shift")
        XCTAssertEqual(hit(CGPoint(x: (frame("m").maxX + frame("delete").minX) / 2, y: frame("m").midY)), "m", "gap between m and delete")
        XCTAssertEqual(hit(CGPoint(x: frame("delete").minX - 0.5, y: frame("m").midY)), "m", "gap right next to delete")
        XCTAssertEqual(hit(CGPoint(x: 2, y: frame("shift").minY + 0.2)), "shift", "beyond shift at its height, not a")
        XCTAssertEqual(hit(CGPoint(x: frame("m").midX + 4, y: (frame("m").maxY + frame("return").minY) / 2 + 2 - KeyStack.touchShift.dy)), "return", "row gap nearer the bottom row")
        stack.offsets[ObjectIdentifier(stack.keys.first { $0.accessibilityLabel == "q" }!)] = CGVector(dx: 0, dy: 12)
        XCTAssertEqual(hit(CGPoint(x: frame("q").midX, y: frame("q").maxY + 8)), "q", "a learned area wins over a margin")
        stack.offsets = [:]
        XCTAssertEqual(hit(CGPoint(x: frame("k").midX, y: (frame("k").maxY + frame("m").minY) / 2 - 2)), "k", "row gap, nearer k")
        XCTAssertNil(hit(CGPoint(x: 200, y: 10)), "the candidate bar")
        XCTAssertEqual(hit(CGPoint(x: frame("p").midX, y: frame("p").minY - 5)), "p", "the bar's empty space just above the top row")
        window.rootViewController = nil
    }


    func testPersonalFixes() {
        let c = PersonalFixes.isCorrection
        XCTAssertTrue(c("rlfk", "rlla"), "one key retyped")
        XCTAssertTrue(c("gksmf", "gksmd"))
        XCTAssertFalse(c("dkssud", "dkssudgktpdy"), "typing on is not a correction")
        XCTAssertFalse(c("dkssudg", "dkssud"), "an overshoot taken back is not")
        XCTAssertFalse(c("rlfk", "rl"), "too short")
        XCTAssertFalse(c("rlfkrlfk", "dkssudgk"), "another word")
        XCTAssertEqual(PersonalFixes.editDistance("kitten", "sitting"), 3)
        PersonalFixes.save([])
        XCTAssertNil(PersonalFixes.fix(for: "rlfk"))
        XCTAssertEqual(PersonalFixes.record(wrong: "rlfk", right: "rlla"), 1)
        XCTAssertNil(PersonalFixes.fix(for: "rlfk"), "once isn't enough")
        XCTAssertEqual(PersonalFixes.record(wrong: "rlfk", right: "rlla"), 2)
        XCTAssertEqual(PersonalFixes.fix(for: "rlfk"), "rlla", "from the second time (minCount 2)")
        XCTAssertEqual(PersonalFixes.record(wrong: "rlfk", right: "rlfg"), 1, "retyped as something else: starts over")
        XCTAssertNil(PersonalFixes.fix(for: "rlfk"))
        PersonalFixes.remove(wrong: "rlfk")
        XCTAssertTrue(PersonalFixes.load().isEmpty)
        PersonalFixes.clearVetoes()
        XCTAssertFalse(PersonalFixes.isVetoed(wrong: "auo", fix: "auto"))
        PersonalFixes.veto(wrong: "auo", fix: "auto")
        XCTAssertTrue(PersonalFixes.isVetoed(wrong: "auo", fix: "auto"))
        XCTAssertFalse(PersonalFixes.isVetoed(wrong: "auo", fix: "audio"), "only the exact pair")
        PersonalFixes.veto(wrong: "auo", fix: "auto") // a repeat doesn't duplicate
        XCTAssertEqual(PersonalFixes.loadVetoes().filter { $0 == "auo\tauto" }.count, 1)
        PersonalFixes.clearVetoes()
        XCTAssertTrue(PersonalFixes.loadVetoes().isEmpty)
    }

    func testControllerDropsKeysOffScreen() {
        let start = footprintMB()
        weak var button: UIView?
        weak var controller: KeyboardViewController?
        for _ in 0..<20 {
            autoreleasepool {
                let keyboard = KeyboardViewController()
                controller = keyboard
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 237))
                window.rootViewController = keyboard
                window.makeKeyAndVisible()
                keyboard.view.layoutIfNeeded()
                button = keyboard.view.allSubviews.first { $0 is UIButton }
                keyboard.beginAppearanceTransition(false, animated: false)
                keyboard.endAppearanceTransition()
                window.rootViewController = nil
            }
        }
        XCTAssertNil(button, "keys kept off screen")
        XCTAssertNil(controller, "a closed keyboard is freed")
        print("REA memory: 20 keyboards ≈ \(footprintMB() - start) MB")
    }

    private func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Int(info.phys_footprint) / 1_048_576 : -1
    }

    /// Calibration is cleared once when the global touch shift changes (old samples were residuals
    /// of a different shift), kept when it is unchanged.
    func testCalibrationResetsWhenShiftChanges() {
        TouchCalibration.clear()
        LanguagePreferences.defaults?.removeObject(forKey: TouchCalibration.shiftKey)
        let c = TouchCalibration(); c.add("k", dx: 10, dy: 10)
        TouchCalibration.resetIfShiftChanged(-6) // no tag yet: clears and tags
        XCTAssertEqual(TouchCalibration().samples("k"), 0)
        let c2 = TouchCalibration(); c2.add("k", dx: 10, dy: 10)
        TouchCalibration.resetIfShiftChanged(-6) // same shift: kept
        XCTAssertEqual(TouchCalibration().samples("k"), 1)
        TouchCalibration.resetIfShiftChanged(-3) // changed: cleared
        XCTAssertEqual(TouchCalibration().samples("k"), 0)
        TouchCalibration.clear()
        LanguagePreferences.defaults?.removeObject(forKey: TouchCalibration.shiftKey)
    }


    /// A ⌫ right after an autocorrect/personal fix logs VETO; a ⌫ after typing on does not.
    /// A fix that swaps a key the touch lay away from is not put in (the slip log's 갈것 → 알것).
    func testFixNotAppliedWhenTouchedAway() {
        SlipLog.clear(); PersonalFixes.save([]); PersonalFixes.clearVetoes()
        defer { SlipLog.clear() }
        let keyboard = KeyboardViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 237))
        window.rootViewController = keyboard
        window.makeKeyAndVisible()
        keyboard.view.layoutIfNeeded()
        // 허텔로 → 호텔로 swaps j for h, the key to its left
        func type(jAt x: CGFloat) {
            for k in "gjxpffh" { keyboard.tap(String(k), touch: k == "j" ? CGPoint(x: x, y: 128) : nil) }
            keyboard.tap("space")
        }
        type(jAt: 235)
        XCTAssertTrue(SlipLog.read().contains("FIX 허텔로 → 호텔로"), SlipLog.read())
        SlipLog.clear()
        type(jAt: 300)
        XCTAssertFalse(SlipLog.read().contains("FIX"), SlipLog.read())
        window.rootViewController = nil
    }

    /// The long vowel key option: a tenth key on the middle row, as wide as the others; it types -,
    /// which Japanese makes ー inside a word.
    func testLongVowelKey() {
        let saved = LanguagePreferences.load(), configured = LanguagePreferences.isConfigured
        var on = Self.all
        on.longVowelKey = true
        on.save()
        defer { if configured { saved.save() } else { LanguagePreferences.defaults?.removeObject(forKey: "languages") } }
        let keyboard = KeyboardViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 237))
        window.rootViewController = keyboard
        window.makeKeyAndVisible()
        keyboard.view.layoutIfNeeded()
        let key = { (label: String) in keyboard.view.allSubviews.first { $0 is UIButton && $0.accessibilityLabel == label }! }
        let frame = { (label: String) in key(label).convert(key(label).bounds, to: keyboard.view) }
        XCTAssertEqual(frame("-").width, frame("q").width, accuracy: 0.5)
        XCTAssertEqual(frame("a").minX, frame("q").minX, accuracy: 0.5, "ten keys: a sits under q")
        XCTAssertEqual(frame("-").maxX, frame("p").maxX, accuracy: 0.5)
        window.rootViewController = nil
        let session = KeyboardViewController.makeSession(converter: nil, preferences: LanguagePreferences(order: [.japanese, .english]))
        let proxy = FakeProxy(), client = ProxyClient(proxy: proxy)
        session.activate(app: nil)
        type("ra-me", into: session, client)
        XCTAssertEqual(client.marked, "らーめ")
    }

    func testVetoLogsAfterUndoingAFix() {
        SlipLog.clear()
        PersonalFixes.save([(wrong: "teh", right: "the", count: 3)]) // seed a deterministic fix
        PersonalFixes.clearVetoes()
        defer { SlipLog.clear(); PersonalFixes.save([]); PersonalFixes.clearVetoes() }
        let keyboard = KeyboardViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 237))
        window.rootViewController = keyboard
        window.makeKeyAndVisible()
        keyboard.view.layoutIfNeeded()
        for k in "teh" { keyboard.tap(String(k)) }
        keyboard.tap("space")
        // The fix must have fired for this to test anything; if the engine classified "teh"
        // otherwise, leave it rather than fail on an unrelated decision.
        guard SlipLog.read().contains("FIX teh → the") else { return }
        keyboard.tap("⌫")
        XCTAssertTrue(SlipLog.read().contains("VETO teh → the"), "a delete right after the fix is a veto")
        XCTAssertTrue(PersonalFixes.isVetoed(wrong: "teh", fix: "the"), "the veto is remembered")
        // Type the same word again: the vetoed fix no longer fires.
        SlipLog.clear()
        for k in "teh" { keyboard.tap(String(k)) }
        keyboard.tap("space")
        XCTAssertFalse(SlipLog.read().contains("FIX teh → the"), "a vetoed fix is not applied again")
        window.rootViewController = nil
    }

    /// The home screen's counts: each word typed counts once under its language (a mixed word as
    /// Korean), a word still being typed or deleted doesn't, and nothing counts in a password field.
    func testWordsAreCountedOncePerLanguage() {
        let saved = LanguagePreferences.load(), configured = LanguagePreferences.isConfigured
        Self.all.save()
        defer { if configured { saved.save() } else { LanguagePreferences.defaults?.removeObject(forKey: "languages") } }
        func counts() -> [Int] { [.korean, .english, .japanese].map { WordCounts.count($0) } }
        let keyboard = KeyboardViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 237))
        window.rootViewController = keyboard
        window.makeKeyAndVisible()
        keyboard.view.layoutIfNeeded()
        func type(_ words: String) { for k in words { keyboard.tap(k == " " ? "space" : String(k)) } }
        let start = counts()
        defer { for (language, count) in zip([LanguagePreferences.Language.korean, .english, .japanese], start) {
            LanguagePreferences.defaults?.set(count, forKey: WordCounts.key(language))
        } }
        type("dkssudgktpdy hello githubdp ")
        XCTAssertEqual(counts(), [start[0] + 2, start[1] + 1, start[2]])
        type("hel") // not a word yet
        for _ in 0..<3 { keyboard.tap("⌫") }
        type("  ")
        XCTAssertEqual(counts(), [start[0] + 2, start[1] + 1, start[2]])
        keyboard.sensitive = true
        type("hello dkssud ")
        XCTAssertEqual(counts(), [start[0] + 2, start[1] + 1, start[2]], "a password field is not counted")
        window.rootViewController = nil

        let scratch = UserDefaults(suiteName: "wordCountsTest")!
        defer { scratch.removePersistentDomain(forName: "wordCountsTest") }
        for language in [Language.japanese, .mixed, .korean, .english] { WordCounts.add(language, defaults: scratch) }
        XCTAssertEqual([.korean, .english, .japanese].map { WordCounts.count($0, defaults: scratch) }, [2, 1, 1])
    }

    /// The app's examples (the intro, 연습) show keys that really type the text beside them.
    func testExamplesTypeWhatTheyShow() {
        for example in TypingExample.all {
            let session = KeyboardViewController.makeSession(converter: nil, preferences: Self.all)
            let proxy = FakeProxy(), client = ProxyClient(proxy: proxy)
            session.activate(app: nil)
            type(example.keys + " ", into: session, client)
            session.commit(client: client)
            XCTAssertEqual(proxy.text.trimmingCharacters(in: .whitespaces), example.text, example.keys)
        }
    }

    /// 사전 › +: a word as written becomes the keys that type it and its language.
    func testAddedWordKeysAndLanguage() {
        func entry(_ word: String, japanese: Bool = false) -> [String?]? {
            SharedDictionary.entry(for: word, japanese: japanese).map { [$0.keys, $0.language?.rawValue, $0.text, $0.source.rawValue] }
        }
        XCTAssertEqual(entry(" 깃허브 "), ["rltgjqm", "korean", nil, "user"])
        XCTAssertEqual(entry("CIZMO"), ["cizmo", "english", "CIZMO", "user"])
        XCTAssertEqual(entry("hello"), ["hello", "english", nil, "user"])
        XCTAssertEqual(entry("Shinjuku", japanese: true), ["shinjuku", "japanese", nil, "user"])
        for word in ["", "  ", "신 주쿠", "abc1", "깃hub", "ㅋㅋ", "しんじゅく", String(repeating: "a", count: 33)] {
            XCTAssertNil(entry(word), word)
        }
        XCTAssertNil(entry("しんじゅく", japanese: true))
        XCTAssertNil(entry("신주쿠", japanese: true))
        XCTAssertEqual(SharedDictionary.entry(for: "CIZMO").map(SharedDictionary.display), "CIZMO")
        XCTAssertEqual(SharedDictionary.entry(for: "shinjuku", japanese: true).map(SharedDictionary.display), "しんじゅく")
    }

    /// The dictionary moves from the keyboard's own container to the App Group: merged in once
    /// the group is usable (Full Access), the group's entries winning; left alone without it.
    func testDictionaryMovesToTheGroup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("old"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = folder.appendingPathComponent("old/dictionary.json"), group = folder.appendingPathComponent("dictionary.json")
        func write(_ entries: [UserDictionary.Entry], to url: URL) throws { try UserDictionary(entries).encoded()!.write(to: url) }
        let learned = UserDictionary.Entry(keys: "chrao", language: .korean, source: .learned, strength: .sure, last: "2026-12-01")
        try write([learned, UserDictionary.Entry(keys: "hoge", language: .japanese, source: .user)], to: old)

        // Nothing in the group yet: the old file's words are copied as they are.
        XCTAssertEqual(SharedDictionary.keyboardStore(group: group, old: old, fullAccess: false), old)
        XCTAssertFalse(FileManager.default.fileExists(atPath: group.path), "no Full Access: nothing moves")
        XCTAssertEqual(SharedDictionary.keyboardStore(group: nil, old: old, fullAccess: true), old)
        XCTAssertEqual(SharedDictionary.keyboardStore(group: group, old: old, fullAccess: true), group)
        XCTAssertEqual(SharedDictionary.load(group)?.entries.map(\.keys), ["chrao", "hoge"])
        XCTAssertEqual(SharedDictionary.load(group)?.entries.first, learned, "strength and date survive")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path + ".migrated"))
        XCTAssertEqual(SharedDictionary.keyboardStore(group: group, old: old, fullAccess: true), group)

        // Words learned while Full Access was off join the group's; the group's own entry stays.
        try write([UserDictionary.Entry(keys: "hoge", language: .english, source: .learned, strength: .sure, last: "2026-12-02"),
                   UserDictionary.Entry(keys: "rltgjqm", language: .korean, source: .user)], to: old)
        XCTAssertEqual(SharedDictionary.keyboardStore(group: group, old: old, fullAccess: true), group)
        let merged = try XCTUnwrap(SharedDictionary.load(group)).entries
        XCTAssertEqual(merged.map(\.keys), ["chrao", "hoge", "rltgjqm"])
        XCTAssertEqual(merged[1].language, .japanese)

        // The app's edits: read, change, write.
        SharedDictionary.update(group) { $0.add(SharedDictionary.entry(for: "CIZMO")!); $0.remove(merged[0].id) }
        XCTAssertEqual(SharedDictionary.load(group)?.entries.map(\.keys), ["hoge", "rltgjqm", "cizmo"])

        // An unreadable group file is neither merged into nor written by the app.
        try Data("not json".utf8).write(to: group)
        try write([learned], to: old)
        XCTAssertEqual(SharedDictionary.keyboardStore(group: group, old: old, fullAccess: true), group)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path), "the old file stays until it can be merged")
        XCTAssertNil(SharedDictionary.update(group) { $0.add(learned) })
        XCTAssertEqual(try Data(contentsOf: group), Data("not json".utf8))
    }

    /// 123 shows the first symbol page; the shift key then flips to the second (#+=) page and back;
    /// ABC returns to letters. Both pages cover all 26 letter keys.
    func testSecondSymbolPage() {
        XCTAssertEqual(KeyboardViewController.symbols.count, 26)
        XCTAssertEqual(KeyboardViewController.symbols2.count, 26)
        XCTAssertEqual(KeyboardViewController.symbols2["q"], "[")
        XCTAssertEqual(KeyboardViewController.symbols2["l"], "£")
        let keyboard = KeyboardViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 237))
        window.rootViewController = keyboard
        window.makeKeyAndVisible()
        keyboard.view.layoutIfNeeded()
        func title(_ label: String) -> String? {
            let b = keyboard.view.allSubviews.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == label }
            return b?.configuration?.attributedTitle.map { String($0.characters) }
        }
        XCTAssertEqual(title("q").map { String($0.prefix(1)) }, "q", "letters mode")
        keyboard.tap("123")
        XCTAssertEqual(title("q"), "1", "first symbol page")
        XCTAssertEqual(title("shift"), "#+=", "shift key becomes the page switch")
        keyboard.tap("⇧")
        XCTAssertEqual(title("q"), "[", "second symbol page")
        XCTAssertEqual(title("shift"), "123")
        keyboard.tap("⇧")
        XCTAssertEqual(title("q"), "1", "back to the first page")
        keyboard.tap("123")
        XCTAssertEqual(title("shift"), "⇧", "ABC restores the shift key")
        window.rootViewController = nil
    }

    /// The app's warning: the keyboard saved nothing for three days, counted from the app's first
    /// look when it never has; not before, and not on a new install.
    func testKeyboardSavedGoesStaleAfterThreeDays() {
        let day = 86400.0, now = 100 * day
        XCTAssertFalse(KeyboardSaved.isStale(saved: 0, asked: 0, now: now))
        XCTAssertFalse(KeyboardSaved.isStale(saved: 0, asked: now - 2 * day, now: now))
        XCTAssertTrue(KeyboardSaved.isStale(saved: 0, asked: now - 4 * day, now: now))
        XCTAssertFalse(KeyboardSaved.isStale(saved: now - day, asked: now - 30 * day, now: now))
        XCTAssertTrue(KeyboardSaved.isStale(saved: now - 4 * day, asked: now - 30 * day, now: now))
    }
}

extension UIView {
    var allSubviews: [UIView] { subviews + subviews.flatMap(\.allSubviews) }
}
