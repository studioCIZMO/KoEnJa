import XCTest

/// 오타 기록 › 비우기 › 오타 기록만 비우기 empties the log on screen. The file itself is checked from outside (the
/// runner can't see the App Group): seed slips.log in the simulator's group container first.
final class SlipLogClear: XCTestCase {
    func testClearEmptiesTheLog() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(ko)"]
        app.launch()
        let preset = app.buttons["한국어 + 영어"] // the first-run sheet
        if preset.waitForExistence(timeout: 3) { preset.tap() }
        let link = app.buttons["오타 기록"]
        for _ in 0..<12 where !(link.exists && link.isHittable) { app.swipeUp() }
        link.tap()
        let empty = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "아직 기록이 없습니다")).firstMatch
        guard !empty.waitForExistence(timeout: 3) else { throw XCTSkip("seed slips.log first") }
        app.buttons["비우기"].tap()
        app.buttons["오타 기록만 비우기"].tap()
        XCTAssertTrue(empty.waitForExistence(timeout: 5), "the log is still shown after 비우기")
    }
}
