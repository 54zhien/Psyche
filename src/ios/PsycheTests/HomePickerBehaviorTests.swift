import XCTest
@testable import Psyche

final class HomePickerBehaviorTests: XCTestCase {
    func testNewBotUsesFirstAppearanceAndExistingBotKeepsItsAppearance() {
        XCTAssertEqual(BotEditorAppearanceDefaults.shape(for: nil), BotAvatarShape.allCases[0])
        XCTAssertEqual(BotEditorAppearanceDefaults.color(for: nil), BloubStyle.palette[0])
        let existing = BotProfile(name: "Existing", flatColor: "#123456", flatShape: .ghost)
        XCTAssertEqual(BotEditorAppearanceDefaults.shape(for: existing), .ghost)
        XCTAssertEqual(BotEditorAppearanceDefaults.color(for: existing), "#123456")
        XCTAssertNil(BotEditorAppearanceDefaults.savedColor(current: nil, draft: "#123456", edited: false))
        XCTAssertEqual(BotEditorAppearanceDefaults.savedColor(current: nil, draft: "#123456", edited: true), "#123456")
    }

    func testBackspaceRemovesChipOnlyForEmptyUnmarkedInput() {
        XCTAssertTrue(RoomPickerSelectionPolicy.removesSelection(text: "", hasMarkedText: false))
        XCTAssertFalse(RoomPickerSelectionPolicy.removesSelection(text: "a", hasMarkedText: false))
        XCTAssertFalse(RoomPickerSelectionPolicy.removesSelection(text: "", hasMarkedText: true))
        XCTAssertFalse(RoomPickerSelectionPolicy.removesSelection(text: "拼", hasMarkedText: true))
    }
}
