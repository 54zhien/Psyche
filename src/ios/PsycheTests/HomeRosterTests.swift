import XCTest
@testable import Psyche

final class HomeRosterTests: XCTestCase {
    private let earlier = Date(timeIntervalSince1970: 5)
    private let later = Date(timeIntervalSince1970: 10)

    private func roster(pinned: Bool = true, search: String? = nil,
                        filter: HomeFilterKind? = nil) -> HomeRoster {
        let main = BotProfile(id: "primary", name: "Psyche", isMain: true)
        let bot = BotProfile(id: "same", name: "Editor", roleSummary: "校对", pinnedAt: pinned ? earlier : nil,
                             activeSessionId: "active", updatedAt: later)
        let room = BotRoom(id: "same", name: "Team", topic: "校对",
                           pinnedAt: pinned ? later : nil, updatedAt: earlier)
        let snapshot = HomeStatusSnapshot(activeSessionIds: ["active"], rooms: [room], bots: [bot, main])
        return HomeRoster(bots: [bot, main], rooms: [room], snapshot: snapshot, filter: filter,
                          search: search, timestamp: { $0.updatedAt })
    }

    @MainActor
    func testRoomFailureSurvivesOtherMemberAndFreshnessWindowUntilResolved() {
        var room = BotRoom(id: "r", name: "Group", memberBotIds: ["a", "b"])
        room.deliveries = [RoomDelivery(messageId: "original", botId: "a", roomId: "r",
            state: .failed, note: "timeout", createdAt: earlier)]
        room.recordActivity(BotRoomActivityEntry(botId: "b", activity: .idle))
        func errors(_ value: BotRoom) -> [HomeInboxItem] {
            HomeInboxResolver.items(bots: [], sessions: [], rooms: [value], pendingApprovals: [],
                pendingAsks: [], persistedErrors: []).filter { $0.kind == .error }
        }
        XCTAssertEqual(HomeStatusSnapshot(rooms: [room]).status(for: room), .failed)
        XCTAssertEqual(errors(room).map(\.detail), ["timeout"])
        room.deliveries = []
        XCTAssertEqual(HomeStatusSnapshot(rooms: [room]).status(for: room), .idle)
        XCTAssertTrue(errors(room).isEmpty)
    }

    func testPinAndUnpinKeepIdentityAndMixedOrdering() {
        let stars = roster()
        XCTAssertEqual(stars.stars.map(\.id), ["bot:primary", "room:same", "bot:same"])
        XCTAssertTrue(stars.rows.isEmpty)
        let unpinned = roster(pinned: false)
        XCTAssertEqual(unpinned.stars.map(\.id), ["bot:primary"])
        XCTAssertEqual(unpinned.rows.map(\.id), ["bot:same", "room:same"])
    }

    func testFilterAffectsOnlyUnstarredRows() {
        let working = roster(pinned: false, filter: .working)
        XCTAssertEqual(working.stars.map(\.id), ["bot:primary"])
        XCTAssertEqual(working.rows.map(\.id), ["bot:same"])
        XCTAssertEqual(roster(pinned: false, filter: .idle).rows.map(\.id), ["room:same"])
        XCTAssertTrue(roster(pinned: false, filter: .failed).rows.isEmpty)
    }

    func testScheduledStatusIsAvailableBeforeOpeningTheFilter() {
        let bot = BotProfile(id: "active", name: "Editor", activeSessionId: "s")
        let room = BotRoom(id: "room", name: "Reports")
        let scheduled = HomeStatusSnapshot(routineBotIDs: [bot.id], routineRoomIDs: [room.id], bots: [bot])
        XCTAssertEqual(scheduled.status(for: bot), .scheduled)
        XCTAssertEqual(scheduled.status(for: room), .scheduled)
        let error = HomeStatusSnapshot(failedSessionIds: ["s"], routineBotIDs: [bot.id], bots: [bot])
        XCTAssertEqual(error.status(for: bot), .failed)
        let pending = HomeStatusSnapshot(activeSessionIds: ["s"], userAskSessionIds: ["s"], bots: [bot])
        XCTAssertEqual(pending.status(for: bot), .needsReply)
    }

    func testSearchAndActivityFilterNeverDuplicatePinnedItems() {
        let search = roster(search: "校对")
        XCTAssertTrue(search.stars.isEmpty)
        XCTAssertEqual(search.rows.map(\.id), ["bot:same", "room:same"])
        XCTAssertEqual(roster(filter: .working).stars.map(\.id), roster().stars.map(\.id))
        XCTAssertEqual(roster(search: "校对", filter: .failed).rows.map(\.id), ["bot:same", "room:same"])
        XCTAssertEqual(roster(search: "editor", filter: .working).rows.map(\.id), ["bot:same"])
        XCTAssertTrue(roster(search: "unknown").isEmpty)
    }
}
