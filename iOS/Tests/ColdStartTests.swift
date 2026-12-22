import SeamtypeCore
import UIKit
import XCTest

/// What a fresh keyboard process pays on its first keys (the slip log's SLOW lines): the real
/// controller, each key followed by the pause that lets the bar run.
@MainActor
final class ColdStartTests: XCTestCase {
    func testColdStartTiming() {
        let keyboard = KeyboardViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 237))
        window.rootViewController = keyboard
        var t = CACurrentMediaTime()
        window.makeKeyAndVisible()
        keyboard.view.layoutIfNeeded()
        print(String(format: "REA cold appear %.1fms", (CACurrentMediaTime() - t) * 1000))
        t = CACurrentMediaTime()
        while !KeyboardViewController.warmed, CACurrentMediaTime() - t < 60 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        print(String(format: "REA cold warmed %.1fms", (CACurrentMediaTime() - t) * 1000))
        for (i, c) in "dkssudgktpdy rkatkgkqslek dkssudgktpdy ".enumerated() {
            let title = c == " " ? "space" : String(c)
            t = CACurrentMediaTime()
            if c.isUppercase { keyboard.tap("⇧") }
            keyboard.tap(title.lowercased(), touch: CGPoint(x: 200, y: 128))
            let key = (CACurrentMediaTime() - t) * 1000
            t = CACurrentMediaTime()
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            let after = (CACurrentMediaTime() - t) * 1000 - 120
            print(String(format: "REA cold #%d %@ key=%.1fms after=%.1fms", i, title, key, after))
            // unwarmed (simulator, debug) the first bar took 2–5 s; key times vary too much here to assert
            XCTAssertLessThan(after, 1000, "bar after key \(i)")
        }
    }
}
