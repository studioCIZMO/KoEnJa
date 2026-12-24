import XCTest

extension XCUIApplication {
    /// Through the first run when it shows (the intro, then "주로 어떻게 입력하나요?"), choosing
    /// `preset` where the app is in Korean (else the first one stays chosen).
    func passFirstRun(preset: String = "한국어 + 영어") {
        let start = buttons.matching(NSPredicate(format: "label IN %@", ["시작하기", "Get started", "はじめる"])).firstMatch
        guard start.waitForExistence(timeout: 3) else { return }
        start.tap()
        let next = buttons.matching(NSPredicate(format: "label IN %@", ["다음", "Next", "次へ"])).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        if buttons[preset].exists { buttons[preset].tap() }
        next.tap()
    }

    /// The floating bar's tab: home, dictionary, practice or settings.
    func openTab(_ name: String) {
        let tab = buttons["tab.\(name)"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.tap()
    }
}
