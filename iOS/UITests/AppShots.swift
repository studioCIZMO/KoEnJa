import XCTest

/// The app's own screens, first run to settings, as PNGs to look at (docs/design/app-mockup.html):
/// `TEST_RUNNER_SHOTS=<folder> xcodebuild test -only-testing:REAUITests/AppShots`, in Korean.
/// `-firstRun` shows the intro and the guide again (`-AppleKeyboards "()"`: as if the keyboard were off), whatever the simulator
/// has set up. The two words it adds to the dictionary it deletes again.
final class AppShots: XCTestCase {
    func testScreens() throws {
        guard let folder = ProcessInfo.processInfo.environment["SHOTS"] else { throw XCTSkip("set TEST_RUNNER_SHOTS to take them") }
        func shot(_ name: String) {
            sleep(1)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
        }
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(ko)", "-firstRun", "-AppleKeyboards", "()"]
        app.launch()
        XCTAssertTrue(app.buttons["시작하기"].waitForExistence(timeout: 5))
        shot("1-intro")
        app.buttons["시작하기"].tap()
        XCTAssertTrue(app.buttons["다음"].waitForExistence(timeout: 5))
        app.buttons["한국어 > 일본어 > 영어"].tap()
        shot("2-setup")
        app.buttons["다음"].tap()
        XCTAssertTrue(app.buttons["openSettings"].waitForExistence(timeout: 5))
        shot("3-home-guide")
        app.staticTexts["조금 더 상세한 설정 방법"].tap()
        app.swipeUp()
        shot("3b-home-guide-detailed")
        app.swipeDown()
        app.buttons["closeGuide"].tap()
        XCTAssertTrue(app.buttons["allWords"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["openSettings"].exists)
        shot("4-home-empty")

        app.buttons["allWords"].tap() // 모두 보기 › opens 사전
        let field = app.textFields["wordField"]
        for (word, japanese) in [("깃허브", false), ("CIZMO", false), ("shinjuku", true)] {
            app.buttons["addWord"].tap()
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            if japanese { app.buttons["일본어"].tap() }
            field.tap()
            field.typeText(word)
            if japanese { shot("6-add-word") }
            app.buttons["confirmAddWord"].tap()
        }
        for word in ["깃허브", "CIZMO", "しんじゅく"] { XCTAssertTrue(app.staticTexts[word].waitForExistence(timeout: 5), word) }
        shot("5-dictionary")
        app.openTab("home")
        XCTAssertTrue(app.staticTexts["しんじゅく"].waitForExistence(timeout: 5))
        shot("4-home")

        app.openTab("practice")
        app.buttons["안녕하세요"].tap()
        XCTAssertTrue(app.staticTexts["dkssudgktpdy"].waitForExistence(timeout: 5))
        shot("7-practice")
        app.buttons["doneTyping"].tap()
        shot("7b-practice-no-keyboard")

        app.openTab("settings")
        shot("8-settings")
        for (row, title) in [("languages", "주 사용 언어"), ("input", "입력 옵션"), ("suggestions", "추천과 교정"), ("shape", "키보드 모양"),
                             ("feedback", "진동과 소리"), ("shortcuts", "텍스트 단축어"), ("typoHelp", "오타 도움"), ("slipLog", "오타 기록"),
                             ("guide", ""), ("about", "개인정보 · 라이선스")] {
            if row == "guide" { app.swipeUp(); shot("8b-settings-end") } // the last rows come out from under the bar
            app.buttons["settings.\(row)"].tap()
            XCTAssertTrue(row == "guide" ? app.buttons["openSettings"].waitForExistence(timeout: 5) : app.navigationBars[title].waitForExistence(timeout: 5), row)
            shot("9-settings-\(row)")
            app.navigationBars.buttons.firstMatch.tap()
        }

        // The words go again: several at once, then the last by itself.
        app.openTab("dictionary")
        app.buttons["선택"].tap()
        app.staticTexts["깃허브"].tap()
        app.staticTexts["CIZMO"].tap()
        shot("5b-dictionary-select")
        app.buttons["deleteSelected"].tap()
        XCTAssertFalse(app.staticTexts["깃허브"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["しんじゅく"].exists)
        app.buttons["완료"].tap()
        app.staticTexts["しんじゅく"].swipeLeft()
        app.buttons["삭제"].firstMatch.tap()
        XCTAssertFalse(app.staticTexts["しんじゅく"].waitForExistence(timeout: 2))
    }
}
