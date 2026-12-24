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

    func testHistoryNavigationWaitsForLoadAndResolvesEachRequest() {
        let first = UUID(), second = UUID()
        let rows = [(first, Set(["a", "continuation"])), (second, Set(["b"]))]
        XCTAssertEqual(HistoryMessageResolution.resolve("b", rows: [], loaded: false), .waiting)
        XCTAssertEqual(HistoryMessageResolution.resolve("deleted", rows: rows, loaded: true), .missing)
        XCTAssertEqual(HistoryMessageResolution.resolve("continuation", rows: rows, loaded: true), .found(first))
        XCTAssertEqual(HistoryMessageResolution.resolve("b", rows: rows, loaded: true), .found(second))
        XCTAssertEqual(HistoryMessageResolution.resolve("a", rows: rows, loaded: true), .found(first))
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
