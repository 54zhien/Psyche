import XCTest

final class HomeInteractionTests: XCTestCase {
    @MainActor
    func testSearchFollowsKeyboardAndSettingsOpensAfterDismissal() throws {
        let app = XCUIApplication()
        app.launch()
        let search = app.textFields["home.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        let resting = search.frame.midY
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "Resting search and fades"
        before.lifetime = .keepAlways
        add(before)
        search.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Use the software keyboard")
        let follows = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            search.frame.midY < resting - 60 && abs(keyboard.frame.minY - search.frame.midY - 28 - 12) < 3
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [follows], timeout: 4), .completed)
        let raised = XCTAttachment(screenshot: app.screenshot())
        raised.name = "Search above keyboard"
        raised.lifetime = .keepAlways
        add(raised)
        app.buttons["home.clear"].tap()
        let returns = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(search.frame.midY - resting) < 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [returns], timeout: 4), .completed)
        for attempt in 0..<2 {
            if attempt == 1 {
                search.tap()
                XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
            }
            app.buttons["home.settings"].tap()
            let close = app.buttons["settings.close"]
            XCTAssertTrue(close.waitForExistence(timeout: 4))
            close.tap()
            XCTAssertTrue(search.waitForExistence(timeout: 4))
        }
    }
}
