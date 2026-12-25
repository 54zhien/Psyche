import XCTest

final class HomeInteractionTests: XCTestCase {
    #if HOME_FIXTURE
    @MainActor
    func testPendingAccessKeepsTheUnsentDraft() {
        let app = XCUIApplication()
        app.launchArguments = ["-checkSendFocus", "-pendingAccess"]
        app.launch()
        let field = app.textFields["chat.draft"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Pending")
        app.buttons["chat.submit"].tap()
        let draft = app.staticTexts["chat.pendingAccessDraft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.label, "Pending")
        XCTAssertEqual(field.value as? String, "Pending")
    }

    @MainActor
    func testHistoryOpensTheMatchedMessage() throws {
        let app = XCUIApplication()
        app.launch()
        let search = app.textFields["home.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("Alpha")
        let history = app.buttons["home.history.message"]
        XCTAssertTrue(history.waitForExistence(timeout: 6))
        history.tap()
        let opened = app.staticTexts["home.history.opened"]
        XCTAssertTrue(opened.waitForExistence(timeout: 4))
        XCTAssertEqual(opened.label, "message")
    }

    @MainActor
    func testConsecutiveSendsKeepKeyboardFocus() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-checkSendFocus"]
        app.launch()
        let field = app.textFields["chat.draft"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 6))
        // No second tap on the editor. A send must leave it ready for typing.
        for text in ["Hello", "Again"] {
            field.typeText(text)
            app.buttons["chat.submit"].tap()
            XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 4))
            XCTAssertTrue(keyboard.exists)
        }
    }

    @MainActor
    func testLateSendRowAppearsWithoutReplayingTheOldDraft() {
        let app = XCUIApplication()
        app.launchArguments = ["-checkSendFocus", "-sendMotion", "-lateRow"]
        app.launch()
        let send = app.buttons["chat.submit"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        send.tap()
        XCTAssertTrue(waitForState("fixture.sentMotion", label: "landed", in: app))
        XCTAssertTrue(app.staticTexts["PsycheMotion"].exists)
    }

    @MainActor
    func testTextAndAttachmentMoveTogetherThenLeaveNoOverlay() {
        let app = XCUIApplication()
        app.launchArguments = ["-checkSendFocus", "-sendMotion"]
        app.launch()
        let send = app.buttons["chat.submit"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        send.tap()
        XCTAssertTrue(waitForState("fixture.sentMotion", label: "landed", in: app))
        let trace = app.staticTexts["fixture.sentMotion"].value as? String ?? ""
        print("Motion samples (ms/textX/photoWidth/bubblePercent) \(trace)")
        XCTAssertTrue(app.staticTexts["PsycheMotion"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Text and attachment at rest"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testOneMentionFitsAndFirstEmptyReturnExpandsAboveControls() {
        let app = XCUIApplication()
        app.launchArguments = ["-checkComposer"]
        app.launch()
        let state = "fixture.composer.state"
        XCTAssertTrue(waitForState(state, label: "0|0|64", in: app))
        app.buttons["fixture.composer.mention"].tap()
        XCTAssertTrue(waitForState(state, label: "0|1|64", in: app))
        captureCard("Single mention at normal height", in: app)
        let field = app.textViews.firstMatch
        field.typeText("7")
        XCTAssertTrue(waitForState(state, label: "0|2|64", in: app))
        app.buttons["fixture.composer.clear"].tap()
        XCTAssertTrue(waitForState(state, label: "0|0|64", in: app))
        field.tap()
        field.typeText("\n")
        func reportsExpanded(length: Int) -> Bool {
            app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@",
                                                  state, "1|\(length)|")).firstMatch.waitForExistence(timeout: 8)
        }
        XCTAssertTrue(reportsExpanded(length: 0))
        let plus = app.buttons["fixture.composer.plus"]
        XCTAssertLessThan(field.frame.maxY, plus.frame.minY)
        XCTAssertLessThan(field.frame.minX, plus.frame.midX)
        let mic = app.images["fixture.composer.mic"]
        XCTAssertTrue(mic.exists)
        XCTAssertLessThanOrEqual(mic.frame.maxX, field.frame.maxX + 1)
        field.typeText("One\nTwo")
        XCTAssertTrue(reportsExpanded(length: 7))
        captureCard("Expanded multiline composer", in: app)
    }

    @MainActor
    func testDarkPortraitsAndRoomSpeakerHandoff() {
        let app = XCUIApplication()
        app.launchArguments = ["-checkDarkPortraits"]
        app.launch()
        let status = app.descendants(matching: .any).matching(identifier: "room.reply.status").firstMatch
        let next = app.buttons["fixture.next"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForState("fixture.speaker", label: "Onyx", in: app))
        captureCard("Dark thinking portraits", in: app)
        for name in ["Wave", "Sky"] {
            next.tap()
            XCTAssertTrue(waitForState("fixture.speaker", label: name, in: app))
            XCTAssertTrue(status.exists)
        }
        captureCard("Last room speaker", in: app)
        next.tap()
        XCTAssertTrue(waitForState("fixture.speaker", label: "Done", in: app))
        XCTAssertTrue(status.waitForNonExistence(timeout: 5))
        captureCard("Room round finished", in: app)
        next.tap()
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForState("fixture.speaker", label: "Onyx", in: app))
    }

    @MainActor
    func testFilePathCapsulesStaySeparatedAndNavigate() {
        let app = XCUIApplication()
        app.launchArguments = ["-checkFilePaths"]
        app.launch()
        let root = app.buttons["files.path.0"]
        let parent = app.buttons["files.path.1"]
        let current = app.descendants(matching: .any).matching(identifier: "files.path.current").firstMatch
        XCTAssertTrue(parent.waitForExistence(timeout: 10))
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(parent.frame.minX - root.frame.maxX, 8)
        XCTAssertGreaterThanOrEqual(current.frame.minX - parent.frame.maxX, 8)
        captureCard("Floating file path", in: app)
        parent.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                      "files.path.current", "var")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(parent.exists)
        captureCard("Parent file path", in: app)
        app.buttons["files.path.back"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                      "files.path.current", "/")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["files.path.back"].exists)
        app.buttons["fixture.folder.workspace"].tap()
        let last = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                       "files.path.current", "documents")).firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertTrue(last.isHittable)
        XCTAssertLessThanOrEqual(last.frame.maxX, app.frame.maxX)
        captureCard("Deep file path", in: app)
    }

    @MainActor
    func testFilterAndSearchChangeRosterAcrossDockHost() throws {
        let app = XCUIApplication()
        app.launch()
        let filter = app.buttons["home.filter"]
        let alpha = app.buttons["home.bot.a"]
        let beta = app.buttons["home.bot.b"]
        let star = app.buttons["home.star.p"]
        let history = app.buttons["home.history.message"]
        let search = app.textFields["home.search"]
        func menuChoice(_ name: String, _ title: String) -> XCUIElement {
            filter.tap()
            let choice = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier == %@ OR label == %@", "home.filter." + name, title)
            ).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            return choice
        }
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }

        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        XCTAssertTrue(alpha.exists && beta.exists && star.exists)
        menuChoice("working", "In progress").tap()
        XCTAssertTrue(alpha.exists && star.exists)
        XCTAssertFalse(beta.exists)
        XCTAssertEqual(filter.value as? String, "In progress")
        let selected = menuChoice("working", "In progress")
        capture("Reopened filter with selection")
        selected.tap()
        XCTAssertTrue(beta.waitForExistence(timeout: 4))
        menuChoice("failed", "Needs attention").tap()
        let empty = app.staticTexts["home.filter.empty"]
        XCTAssertTrue(empty.waitForExistence(timeout: 4))
        XCTAssertTrue(star.exists)
        XCTAssertFalse(alpha.exists || beta.exists)

        search.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        search.typeText("Alpha")
        XCTAssertEqual(search.value as? String, "Alpha")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertTrue(history.waitForExistence(timeout: 6))
        XCTAssertTrue(alpha.exists)
        XCTAssertFalse(beta.exists || star.exists || empty.exists)
        XCTAssertLessThan(alpha.frame.maxY, history.frame.minY)
        capture("Matching bot followed by highlighted message")
        search.typeText("x")
        XCTAssertTrue(app.staticTexts["home.search.empty"].waitForExistence(timeout: 5))
        XCTAssertFalse(history.exists || alpha.exists)
        app.buttons["home.clear"].tap()
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        XCTAssertTrue(star.exists)
        menuChoice("failed", "Needs attention").tap()
        XCTAssertTrue(alpha.waitForExistence(timeout: 5) && beta.exists)
    }

    @MainActor
    func testMemberStripAndRemovalOfDefaultResponder() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-checkRoomSettings"]
        app.launch()
        let a = app.buttons["room.membership.a"]
        let b = app.buttons["room.membership.b"]
        let save = app.buttons["room.save"]
        XCTAssertTrue(a.waitForExistence(timeout: 10))
        XCTAssertTrue(a.isSelected && b.isSelected)
        XCTAssertFalse(app.buttons["room.membership.p"].exists)
        XCTAssertLessThan(a.frame.maxX, b.frame.minX)
        XCTAssertEqual(a.frame.minY, b.frame.minY, accuracy: 1)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Group settings and member checks"
        shot.lifetime = .keepAlways
        add(shot)
        let add = app.buttons["room.members.add"]
        XCTAssertTrue(add.exists)
        a.tap()
        XCTAssertTrue(a.waitForNonExistence(timeout: 3))
        b.tap()
        XCTAssertTrue(b.waitForNonExistence(timeout: 3))
        XCTAssertFalse(save.isEnabled)
        add.tap()
        let candidate = app.buttons["room.candidate.b"]
        XCTAssertTrue(candidate.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["room.candidate.p"].exists)
        candidate.tap()
        app.buttons["room.members.confirm"].tap()
        XCTAssertTrue(b.waitForExistence(timeout: 4))
        XCTAssertFalse(a.exists)
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let saved = app.staticTexts["room.savedMembers"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertEqual(saved.label, "b")
        XCTAssertTrue(app.staticTexts["room.automatic"].exists)
    }

    @MainActor
    func testNewRoomPickerAndPeerTranscript() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-checkGroupControls"]
        app.launch()
        let search = app.textFields["room.search"]
        let create = app.buttons["room.create"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(create.exists || app.buttons["room.member.p"].exists)
        search.typeText("Alp")
        XCTAssertFalse(app.buttons["room.member.b"].exists)
        app.buttons["room.member.a"].tap()
        XCTAssertFalse(create.exists)
        app.buttons["room.remove.a"].tap()
        app.buttons["room.member.a"].tap()
        app.buttons["room.member.b"].tap()
        XCTAssertTrue(create.waitForExistence(timeout: 3))
        search.tap()
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertFalse(app.buttons["room.remove.b"].exists)
        XCTAssertTrue(app.buttons["room.remove.a"].exists)
        XCTAssertFalse(create.exists)
        app.buttons["room.member.b"].tap()
        XCTAssertTrue(create.waitForExistence(timeout: 3))
        let picker = XCTAttachment(screenshot: app.screenshot())
        picker.name = "Selected Bot capsules"
        picker.lifetime = .keepAlways
        add(picker)
        create.tap()
        XCTAssertTrue(app.staticTexts["Alpha、Beta"].waitForExistence(timeout: 4))
        app.buttons["peer.summary.demo"].tap()
        XCTAssertTrue(app.staticTexts["Read only"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.textFields.firstMatch.exists)
        let messages = XCTAttachment(screenshot: app.screenshot())
        messages.name = "Read-only peer transcript"
        messages.lifetime = .keepAlways
        add(messages)
    }

    @MainActor
    func testLongPressMemberInsertsEditableMention() {
        let app = XCUIApplication()
        app.launchArguments = ["-checkChatControls"]
        app.launch()
        let status = app.descendants(matching: .any).matching(identifier: "room.reply.status").firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        status.press(forDuration: 0.6)
        let member = app.descendants(matching: .any).matching(identifier: "room.reply.b").firstMatch
        XCTAssertTrue(member.waitForExistence(timeout: 4))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Expanded room speakers"
        shot.lifetime = .keepAlways
        add(shot)
        status.tap()
        let avatar = app.buttons["@Alpha"]
        XCTAssertTrue(avatar.waitForExistence(timeout: 10))
        avatar.press(forDuration: 0.6)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("123")
        // UIKit commits edits before SwiftUI publishes the draft label to VoiceOver.
        XCTAssertTrue(waitForState("room.mentionDraft", label: "a|@Alpha 123", in: app))
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
        XCTAssertTrue(waitForState("room.mentionDraft", label: "a|@Alpha", in: app))
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(waitForState("room.mentionDraft", label: "|", in: app))
    }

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
        XCTAssertEqual(reply.frame.minY - last.frame.maxY, 24, accuracy: 1)

        let high = app.buttons["bot.thinking.high"]
        let medium = app.buttons["bot.thinking.medium"]
        let ultra = app.buttons["bot.thinking.ultra"]
        XCTAssertFalse(medium.exists || ultra.exists)
        let rail = app.descendants(matching: .any).matching(identifier: "bot.thinking.slider").firstMatch
        XCTAssertTrue(rail.exists)
        rail.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: rail.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5)))
        XCTAssertTrue(app.buttons["bot.thinking.xhigh"].isSelected)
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

    #if HOME_FIXTURE
    // On a loaded simulator the accessibility snapshot itself can take
    // several seconds. Query the final state rather than retaining an element
    // whose transient label was captured before the animation settled.
    @MainActor
    private func waitForState(_ id: String, label: String, in app: XCUIApplication) -> Bool {
        app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@", id, label))
            .firstMatch.waitForExistence(timeout: 15)
    }

    @MainActor
    func testRoomJumpAnimatesAndHidesItsButton() {
        let app = XCUIApplication()
        app.launchArguments = ["-checkConversationScroll"]
        app.launch()
        let table = app.tables.firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 10))
        table.swipeDown()
        table.swipeDown()
        let jump = app.buttons["chat.jumpToLatest"]
        XCTAssertTrue(jump.waitForExistence(timeout: 5))
        XCTAssertTrue(jump.isHittable)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Jump button above the composer"
        shot.lifetime = .keepAlways
        add(shot)
        jump.tap()
        XCTAssertTrue(waitForState("fixture.motion", label: "moving", in: app))
        // A fading UIKit button remains mounted after it becomes hidden.
        // Check the actual control state and final offset reported by the host.
        XCTAssertTrue(waitForState("fixture.jump", label: "hidden at bottom", in: app))
        if jump.exists { XCTAssertFalse(jump.isHittable) }
        table.swipeDown()
        XCTAssertTrue(jump.waitForExistence(timeout: 5))
        XCTAssertTrue(jump.isHittable)
    }

    @MainActor
    func testRoomJumpYieldsToANewDrag() {
        let app = XCUIApplication()
        app.launchArguments = ["-checkConversationScroll", "-interruptConversationJump"]
        app.launch()
        let table = app.tables.firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 10))
        table.swipeDown()
        table.swipeDown()
        let jump = app.buttons["chat.jumpToLatest"]
        XCTAssertTrue(jump.waitForExistence(timeout: 5))
        jump.tap()
        XCTAssertTrue(waitForState("fixture.interruption", label: "held", in: app))
        XCTAssertTrue(jump.isHittable)
    }
    #endif
}

#if HOME_FIXTURE
extension HomeInteractionTests {
    @MainActor
    func testHomeFirstRowStartsBelowBarWithAndWithoutStars() {
        let app = XCUIApplication()
        app.launch()
        let star = app.buttons["home.star.p"]
        let create = app.buttons["home.create"]
        XCTAssertTrue(star.waitForExistence(timeout: 12))
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(star.frame.minY, create.frame.maxY - 2)
        captureCard("Starred home", in: app)
        app.terminate()
        // A newer group can otherwise be the first row instead of a Bot.
        app.launchArguments = ["-noStars", "-botsOnly"]
        app.launch()
        let first = app.buttons["home.bot.a"]
        XCTAssertTrue(first.waitForExistence(timeout: 12))
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertFalse(star.exists)
        XCTAssertFalse(app.staticTexts["Project"].exists)
        let top = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.bot."))
            .allElementsBoundByIndex.map { $0.frame.minY }.min() ?? .infinity
        XCTAssertGreaterThanOrEqual(top, create.frame.maxY - 2)
        XCTAssertLessThanOrEqual(top, create.frame.maxY + 12)
        captureCard("Unstarred home", in: app)
    }

    @MainActor
    func testFreshHomeOffersCreationWithoutASeedBot() {
        let app = XCUIApplication()
        app.launchArguments = ["-freshHome", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Create your first Bot"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.staticTexts["Alpha"].exists)
        captureCard("First launch", in: app)
        app.buttons["Create a Bot"].tap()
        XCTAssertTrue(app.staticTexts["New Bot editor opened"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testGroupStartersAllowChoosingAnyMemberAndKeepDraft() {
        let app = XCUIApplication()
        app.launchArguments = ["-checkRoomStarters", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let member = app.buttons["room.start.member"]
        XCTAssertTrue(member.waitForExistence(timeout: 12))
        captureCard("Group starters", in: app)
        member.tap()
        let beta = app.buttons["Beta"]
        XCTAssertTrue(beta.waitForExistence(timeout: 5))
        beta.tap()
        let draft = app.staticTexts["room.starter.draft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertTrue(draft.label.contains("@Beta"))
        app.buttons["room.start.introduction"].tap()
        XCTAssertTrue(draft.label.contains("@Beta") && draft.label.contains("@everyone"))
        app.buttons["room.start.introduction"].tap()
        XCTAssertEqual(draft.label.components(separatedBy: "@everyone").count, 2)
    }

    @MainActor
    func testTokenSheetShowsTotalsWithoutRawLog() {
        let app = XCUIApplication()
        app.launchArguments = ["-checkTokenSheet", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Input (incl. cache)"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["120"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "cache_r=")).firstMatch.exists)
        captureCard("Token usage", in: app)
    }

    @MainActor
    private func launchIntelligentUI(off: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [off ? "-checkIntelligentUIOff" : "-checkIntelligentUI",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    @MainActor
    private func selectIntelligentUI(_ kind: String, in app: XCUIApplication) {
        let button = app.buttons["fixture.ui.select." + kind]
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        button.tap()
    }

    /// Scroll only when the requested control is below the visible card area.
    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication,
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), file: file, line: line)
        let scroll = app.scrollViews["fixture.ui.scroll"]
        for _ in 0..<5 {
            if element.isHittable { return }
            if element.frame.midY < scroll.frame.minY { scroll.swipeDown() }
            else { scroll.swipeUp() }
        }
        XCTAssertTrue(element.isHittable, file: file, line: line)
    }

    @MainActor
    private func captureCard(_ name: String, in app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Intelligent UI - " + name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testIntelligentComparisonSortFilterAndOriginal() {
        let app = launchIntelligentUI()
        let first = app.buttons["psyche-ui-comparison-item-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 12))
        first.tap()
        XCTAssertTrue(app.staticTexts["A simple plan"].waitForExistence(timeout: 5))
        let copy = app.buttons["psyche-ui-comparison-copy-0"]
        reveal(copy, in: app)
        copy.tap()
        XCTAssertEqual(copy.label, "Copied")

        let filter = app.switches["psyche-ui-comparison-filter"]
        reveal(filter, in: app)
        filter.tap()
        XCTAssertFalse(app.buttons["psyche-ui-comparison-item-2"].exists)
        let sort = app.buttons["psyche-ui-comparison-sort"]
        sort.tap()
        let highest = app.buttons["Highest first"]
        XCTAssertTrue(highest.waitForExistence(timeout: 5))
        highest.tap()
        let second = app.buttons["psyche-ui-comparison-item-1"]
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertLessThan(second.frame.minY, first.frame.minY)
        captureCard("Compare", in: app)

        let original = app.buttons["psyche-ui-original"]
        reveal(original, in: app)
        original.tap()
        let raw = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "psyche-ui")).firstMatch
        XCTAssertTrue(raw.waitForExistence(timeout: 5))
        original.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
    }

    @MainActor
    func testIntelligentChartChangesStyleAndSelectsNegativeValue() {
        let app = launchIntelligentUI()
        selectIntelligentUI("chart", in: app)
        let style = app.segmentedControls["psyche-ui-chart-style"]
        XCTAssertTrue(style.waitForExistence(timeout: 10))
        style.buttons["Line"].tap()
        let january = app.buttons["psyche-ui-chart-item-0"]
        reveal(january, in: app)
        january.tap()
        let selected = app.staticTexts["psyche-ui-chart-selected"]
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertTrue(selected.label.contains("-4"))
        captureCard("Chart", in: app)
        let reset = app.buttons["psyche-ui-chart-reset"]
        reveal(reset, in: app)
        reset.tap()
        XCTAssertFalse(selected.exists)
    }

    @MainActor
    func testIntelligentChecklistTracksAndResetsProgress() {
        let app = launchIntelligentUI()
        selectIntelligentUI("checklist", in: app)
        let item = app.buttons["psyche-ui-checklist-item-0"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.tap()
        XCTAssertEqual(item.value as? String, "Completed")
        captureCard("Checklist", in: app)
        let reset = app.buttons["psyche-ui-checklist-reset"]
        reveal(reset, in: app)
        reset.tap()
        XCTAssertEqual(item.value as? String, "Not completed")
    }

    @MainActor
    func testIntelligentCalculatorUpdatesResult() {
        let app = launchIntelligentUI()
        selectIntelligentUI("calculator", in: app)
        let result = app.staticTexts["psyche-ui-calculator-result"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        XCTAssertTrue(result.label.contains("6"))
        let plus = app.buttons["psyche-ui-calculator-plus-0"]
        reveal(plus, in: app)
        plus.tap()
        XCTAssertTrue(result.label.contains("9"))
        captureCard("Calculator", in: app)
        let minus = app.buttons["psyche-ui-calculator-minus-0"]
        minus.tap()
        XCTAssertTrue(result.label.contains("6"))
    }

    @MainActor
    func testIntelligentKnowledgeExpandsAndChecksQuiz() {
        let app = launchIntelligentUI()
        selectIntelligentUI("knowledge", in: app)
        let step = app.buttons["psyche-ui-knowledge-step-0"]
        XCTAssertTrue(step.waitForExistence(timeout: 10))
        step.tap()
        XCTAssertTrue(app.staticTexts["Read the question"].waitForExistence(timeout: 5))
        let wrong = app.buttons["psyche-ui-knowledge-answer-1"]
        reveal(wrong, in: app)
        wrong.tap()
        XCTAssertTrue(app.staticTexts["Try again"].waitForExistence(timeout: 5))
        let correct = app.buttons["psyche-ui-knowledge-answer-0"]
        correct.tap()
        XCTAssertTrue(app.staticTexts["Correct"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Read the question first."].waitForExistence(timeout: 5))
        captureCard("Knowledge", in: app)
    }

    @MainActor
    func testIntelligentInvalidAndDisabledKeepOriginalText() {
        let app = launchIntelligentUI()
        selectIntelligentUI("invalid", in: app)
        let fallback = app.staticTexts["fixture.ui.fallback"]
        XCTAssertTrue(fallback.waitForExistence(timeout: 10))
        XCTAssertTrue(fallback.label.contains("Invalid chart"))
        XCTAssertFalse(app.buttons["psyche-ui-chart-reset"].exists)
        app.terminate()

        let disabled = launchIntelligentUI(off: true)
        let disabledFallback = disabled.staticTexts["fixture.ui.fallback"]
        XCTAssertTrue(disabledFallback.waitForExistence(timeout: 10))
        XCTAssertTrue(disabledFallback.label.contains("Plan comparison"))
        XCTAssertFalse(disabled.buttons["psyche-ui-comparison-reset"].exists)
    }

    @MainActor
    func testPlainMarkdownChecklistCanBeMadeInteractive() {
        let app = launchIntelligentUI()
        selectIntelligentUI("plain", in: app)
        let convert = app.buttons["psyche-ui-markdown-checklist"]
        reveal(convert, in: app)
        convert.tap()
        let item = app.buttons["psyche-ui-checklist-item-0"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.tap()
        XCTAssertEqual(item.value as? String, "Completed")
        reveal(convert, in: app)
        convert.tap()
        XCTAssertFalse(item.exists)
    }
}
#endif
