import XCTest
@testable import Psyche

final class BotMainThreadTests: XCTestCase {

    func testFirstRunAccessRequiresAnExplicitChoiceForNewInstallations() {
        XCTAssertTrue(BotFirstRunAccess.shouldRequest(existingBots: 0, existingSessions: 0, hasLegacySoul: false))
        XCTAssertFalse(BotFirstRunAccess.shouldRequest(existingBots: 1, existingSessions: 0, hasLegacySoul: false))
        XCTAssertFalse(BotFirstRunAccess.shouldRequest(existingBots: 0, existingSessions: 1, hasLegacySoul: false))
        XCTAssertFalse(BotFirstRunAccess.shouldRequest(existingBots: 0, existingSessions: 0, hasLegacySoul: true))
        XCTAssertEqual(BotFirstRunAccess.ask.approvalMode, .ask)
        XCTAssertEqual(BotFirstRunAccess.full.approvalMode, .full)
        XCTAssertEqual(BotProfile(id: "existing", name: "Existing", approvalMode: .full).approvalMode, .full)
    }

    func testDefaultBotIntroAndRefusal() {
        let mainIntro = BotMainThread.defaultBotIntroText(name: "Psyche", isMain: true)
        XCTAssertTrue(mainIntro.contains("Hey! I'm Psyche, your Main Bot in Psyche."))
        XCTAssertTrue(mainIntro.contains("chat with me continuously in this thread"))

        let regularIntro = BotMainThread.defaultBotIntroText(name: "Kiwi", isMain: false)
        XCTAssertEqual(
            regularIntro,
            "Hi! I'm Kiwi, your personal Bot in Psyche. Everything we do here stays in my own workspace and memory."
        )

        XCTAssertEqual(
            BotMainThread.defaultBotRefusal(name: "Psyche"),
            "Psyche is the permanent Main Bot and cannot be deleted."
        )
    }
}
