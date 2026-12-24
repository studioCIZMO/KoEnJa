import XCTest

/// Types on the 한영일 keyboard the way a person does, by tapping the screen where the keys are,
/// then reads the field. The keyboard must be the one up (on a simulator: in AppleKeyboards,
/// switched to once). Keys of another app's keyboard aren't in the accessibility tree, so the
/// positions are the layout's (KeyboardViewController), measured on an iPhone 17 Pro screen.
final class TypingTests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-focusTry"]
        app.launch()
        app.passFirstRun(preset: "한국어 > 일본어 > 영어")
        XCTAssertTrue(app.textFields["tryField"].waitForExistence(timeout: 5)) // -focusTry opens 연습
        // Japanese among the languages (an earlier setup may have left it out; 연습 shows its
        // example only when it is on): 설정 › 주 사용 언어.
        if !app.buttons["ありがとう"].exists {
            app.buttons["doneTyping"].tap() // the keyboard goes, the tab bar is back
            app.openTab("settings")
            app.buttons["settings.languages"].tap()
            let addJapanese = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] '일본어' OR label CONTAINS '日本語' OR label CONTAINS[c] 'Japanese'"))
                .matching(NSPredicate(format: "label CONTAINS '추가' OR label CONTAINS[c] 'add' OR label CONTAINS '追加'")).firstMatch
            if addJapanese.waitForExistence(timeout: 3) { addJapanese.tap() }
            app.openTab("practice")
            app.textFields["tryField"].tap()
        }
        sleep(2) // the keyboard comes up
        // System keyboards show their keys to accessibility, 한영일 (another app's) doesn't.
        for _ in 0..<4 where app.keyboards.firstMatch.exists {
            let next = app.buttons.matching(NSPredicate(format: "label IN %@", ["다음 키보드", "次のキーボード", "Next keyboard"])).firstMatch
            // iPadOS: the globe shares the bottom-left key with emoji
            (next.exists ? next : app.keyboards.buttons["emoji"]).tap()
            sleep(2)
        }
        XCTAssertFalse(app.keyboards.firstMatch.exists, "한영일 isn't up")
        sleep(2) // taps right after it comes up were lost
        Self.measure(app.windows.firstMatch.frame.size)
    }

    // Layout, in points, on an iPhone 17 Pro: rows start 598⅓ and are 54 apart; a pitch is a tenth
    // of the width inside 6⅔ margins; the bottom row is 123, 한あA, space, ., return (1.25, 1.25, 4.5, 1, 2).
    // On an iPad (KeyboardViewController.scale) heights and margins are 1.3×, rows start 280 above
    // the screen's bottom, and the globe key (1.25) follows 123, taking space down to 3.25.
    static var width = 402.0, top = 598.0 + 1 / 3, scale = 1.0
    static var margin: Double { 20.0 / 3 * scale }
    static var pitch: Double { (width - 2 * margin + 6) / 10 }

    /// Docked, portrait keyboards only (what the screenshots use); a floating one isn't covered.
    static func measure(_ screen: CGSize) {
        (width, top, scale) = screen.width > 600 ? (screen.width, screen.height - 280, 1.3) : (402, 598 + 1 / 3, 1)
    }

    static func center(_ key: String) -> CGPoint {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"], row = 54 * scale, half = 127.0 / 6 * scale
        for (r, letters) in rows.enumerated() {
            if key.count == 1, let i = letters.firstIndex(of: Character(key.lowercased())) {
                let left = margin + [0, 0.5, 1.5][r] * pitch + Double(letters.distance(from: letters.startIndex, to: i)) * pitch
                return CGPoint(x: left + (pitch - 6) / 2, y: top + Double(r) * row + half)
            }
        }
        let side = (1.3 * pitch - 6) / 2
        switch key {
        case "⇧": return CGPoint(x: margin + side, y: top + 2 * row + half)
        case "⌫": return CGPoint(x: width - margin - side, y: top + 2 * row + half)
        default:
            let globe = scale > 1
            let bottom: [(String, Double)] = [("123", 1.25)] + (globe ? [("🌐", 1.25)] : []) +
                [("한あA", 1.25), ("space", globe ? 3.25 : 4.5), (".", 1), ("return", 2)]
            var left = margin
            for (name, units) in bottom {
                if name == key { return CGPoint(x: left + (units * pitch - 6) / 2, y: top + 3 * row + (127.0 - 11) / 6 * scale) }
                left += units * pitch
            }
            fatalError("no key \(key)")
        }
    }

    func tap(_ key: String) {
        let p = Self.center(key)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y)).tap()
    }

    /// Letters as keys; " " is space, "⏎" return, "⌫" delete, "⇧" shift, "※" the 한あA key.
    func type(_ keys: String) {
        var numbers = false
        for c in keys {
            // Digits and symbols are on the letter keys in 123 mode, which stays until 123 again.
            if let key = Self.symbolKeys[c] {
                if !numbers { tap("123"); numbers = true }
                tap(String(key))
                continue
            }
            if numbers, c.isLetter { tap("123"); numbers = false }
            switch c {
            case " ": tap("space")
            case "⏎": tap("return")
            case "※": tap("한あA")
            case _ where c.isUppercase: tap("⇧"); tap(c.lowercased())
            default: tap(String(c))
            }
        }
        if numbers { tap("123") }
    }

    static let symbolKeys = Dictionary(uniqueKeysWithValues: zip("1234567890-/:;()₩&@,?!'\"~", "qwertyuiopasdfghjklxcvbnm"))

    /// The field's text (an empty field reports its placeholder).
    var text: String {
        let field = app.textFields["tryField"]
        let value = field.value as? String ?? ""
        return value == field.placeholderValue ? "" : value
    }

    /// Types `keys` and checks what they added to the field.
    func check(_ keys: String, _ expected: String, _ note: String, file: StaticString = #filePath, line: UInt = #line) {
        let before = text
        type(keys)
        sleep(1)
        let after = text
        let added = after.hasPrefix(before) ? String(after.dropFirst(before.count)) : "(changed) " + after
        print("TYPING \(note): \(keys) → [\(added)]")
        XCTAssertEqual(added, expected, note, file: file, line: line)
    }

    func testKoreanEnglishJapanese() {
        check("dkssudgktpdy ", "안녕하세요 ", "Korean")
        check("hello world ", "hello world ", "English")
        check("githubdp ", "github에 ", "English + Korean particle")
        check("nihongo⏎", "日本語", "Japanese, return takes the first candidate")
    }

    func testAutocorrect() {
        check("wlagodgksek ", "진행한다 ", "Korean typo 짐행한다")
        check("snffu ", "눌려 ", "Korean word missing from our lists")
        check("teh ", "the ", "English typo")
        check("hellp ", "hello ", "English: p for o, one slip")
        check("dkssudgktpdu ", "안녕하세요 ", "Korean: ㅕ for ㅛ, one slip")
    }

    func testEditingKeys() {
        check("hello⌫⌫ ", "hel ", "delete")
        check("⇧hi ", "Hi ", "one-shot shift")
        // go: English (a dictionary word); the switch key turns it into 해 or ご (learned order).
        let before = text
        type("go ※")
        sleep(1)
        print("TYPING switch key: go ※ → [\(text.dropFirst(before.count))]")
        XCTAssertTrue(["해 ", "ご "].contains(String(text.dropFirst(before.count))), "switch key")
    }

    func testMixedSentences() {
        check("dhsmf meetingdptj designdmf reviewgoTek ", "오늘 meeting에서 design을 review했다 ", "Korean + English")
        check("sksms Swiftfh appdmf aksemsek ", "나는 Swift로 app을 만든다 ", "Korean + capitalized English")
        check("toukyouniikimasu⏎", "東京に行きます", "Japanese sentence")
        check("kinou email wo okutta⏎", "昨日email を送った", "Japanese + English, spaces typed")
        check("kinouemailwookutta⏎", "昨日emailを送った", "Japanese + English, no spaces")
    }

    /// Sentences of all kinds (UITests/Corpus.swift): reports, chat, code, URLs, Japanese
    /// with English. Each goes after the last; a miss doesn't stop the run.
    func testCorpus() { typeAll(corpus) }

    /// App Store screenshots: a sentence, then a word left in the bar (its candidates showing).
    func testScreenshotKorean() { shot("1-ko", "dhsmf meetingdptj designdmf reviewgoTek ", "go") }
    func testScreenshotJapanese() { shot("2-ja", "kyouhaiitenkidesune⏎", "kaiginoshiryou") }
    func testScreenshotEnglish() { shot("3-en", "See you at the meeting tomorrow. ", "dhsmf meetingdms ", "Thank") }
    func testScreenshotFix() { shot("4-fix", "dhsmf ", "dkssudgktpdu") }
    func testScreenshotSwitch() { shot("5-switch", "sksms ", "go ※") }

    func shot(_ name: String, _ keys: String...) {
        // The field keeps the last run's text; a word still being composed takes more than one ⌫ a letter.
        for _ in 0..<5 where !text.isEmpty { type(String(repeating: "⌫", count: text.count + 4)) }
        keys.forEach(type)
        sleep(2)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func typeAll(_ corpus: [(String, String)]) {
        var misses = 0, chars = 0
        for (keys, expected) in corpus {
            let before = text
            type(keys)
            sleep(1)
            let added = String(text.dropFirst(before.count))
            chars += expected.count
            if added != expected { misses += 1; print("TYPING MISS: \(keys) → [\(added)] expected [\(expected)]") }
            else { print("TYPING ok: [\(added)]") }
        }
        print("TYPING corpus: \(corpus.count - misses)/\(corpus.count) sentences, \(chars) characters, field \(text.count)")
        XCTAssertEqual(misses, 0)
    }
}
