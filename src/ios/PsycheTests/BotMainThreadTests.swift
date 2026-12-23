import XCTest
@testable import Psyche

final class BotMainThreadTests: XCTestCase {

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
