import XCTest

final class HomeInteractionTests: XCTestCase {
    #if HOME_FIXTURE
    @MainActor
    func testGroupedChatColumnsAndModelTiers() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-checkChatControls"]
        app.launch()
        let first = app.descendants(matching: .any).matching(identifier: "incoming.first").firstMatch
        let last = app.descendants(matching: .any).matching(identifier: "incoming.last").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(last.exists)
        XCTAssertEqual(first.frame.minX, last.frame.minX, accuracy: 1)
        XCTAssertEqual(first.frame.width, last.frame.width, accuracy: 1)
        let reply = app.descendants(matching: .any).matching(identifier: "outgoing.first").firstMatch
        let tail = app.descendants(matching: .any).matching(identifier: "outgoing.last").firstMatch
        XCTAssertTrue(reply.exists && tail.exists)
        XCTAssertEqual(reply.frame.maxX, tail.frame.maxX, accuracy: 1)

        let high = app.buttons["bot.thinking.high"]
        let medium = app.buttons["bot.thinking.medium"]
        let ultra = app.buttons["bot.thinking.ultra"]
        XCTAssertFalse(medium.exists || ultra.exists)
        high.tap()
        XCTAssertTrue(high.isSelected)
        app.buttons["change.model"].tap()
        XCTAssertTrue(ultra.waitForExistence(timeout: 4))
        XCTAssertTrue(medium.exists)
        ultra.tap()
        XCTAssertTrue(ultra.isSelected)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Grouped messages and model-specific thinking levels"
        image.lifetime = .keepAlways
        add(image)
    }
    #endif

    @MainActor
    func testSearchFollowsKeyboardAndSettingsOpensAfterDismissal() throws {
        let app = XCUIApplication()
        app.launch()
        let search = app.textFields["home.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        for id in ["home.settings", "home.create"] {
            let control = app.buttons[id]
            XCTAssertTrue(control.waitForExistence(timeout: 4))
            XCTAssertTrue(control.isHittable)
            XCTAssertEqual(control.frame.width, 44, accuracy: 1)
            XCTAssertEqual(control.frame.height, 44, accuracy: 1)
        }
        let restingWidth = search.frame.width
        let resting = search.frame.midY
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "Resting search and fades"
        before.lifetime = .keepAlways
        add(before)
        search.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Use the software keyboard")
        // UIKeyboard's accessibility frame can omit the suggestions row.
        // Measure the whole software keyboard using UIKit's end-frame
        // notification in the simulator host, independently of Auto Layout.
        #if HOME_FIXTURE
        let edge = app.staticTexts["keyboard.top"]
        XCTAssertTrue(edge.waitForExistence(timeout: 10))
        let keyboardTop = try XCTUnwrap(Double(edge.label))
        #else
        let keyboardTop = Double(keyboard.frame.minY)
        #endif
        let center = search.frame.midY
        let gap = CGFloat(keyboardTop) - center - 28
        print("Home geometry: resting=\(resting), raised=\(center), keyboard=\(keyboardTop), accessibility=\(keyboard.frame.minY), gap=\(gap)")
        XCTAssertLessThan(center, resting - 60)
        XCTAssertEqual(gap, 12, accuracy: 2, "Search must sit 12pt above the keyboard")
        let raised = XCTAttachment(screenshot: app.screenshot())
        raised.name = "Search above keyboard"
        raised.lifetime = .keepAlways
        add(raised)
        app.buttons["home.clear"].tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: keyboard)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 8), .completed)
        XCTAssertEqual(search.frame.midY, resting, accuracy: 2)
        XCTAssertEqual(search.frame.width, restingWidth, accuracy: 2)
        for attempt in 0..<3 {
            if attempt == 1 {
                search.tap()
                XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
            }
            app.buttons["home.settings"].tap()
            let close = app.buttons["settings.close"]
            XCTAssertTrue(close.waitForExistence(timeout: 4))
            let presented = XCTAttachment(screenshot: app.screenshot())
            presented.name = "Opened settings \(attempt + 1)"
            presented.lifetime = .keepAlways
            add(presented)
            close.tap()
            XCTAssertTrue(search.waitForExistence(timeout: 4))
        }
    }
}
