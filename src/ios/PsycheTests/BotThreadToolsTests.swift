import XCTest
@testable import Psyche

@MainActor
final class BotThreadToolsTests: XCTestCase {

    private var root: URL!
    private var store: ChatStore!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BotThreadToolsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = ChatStore(baseURL: root.appendingPathComponent("PsycheChat", isDirectory: true))
    }

    override func tearDown() async throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private func makeBot(id: String = "bot-books", name: String = "Books") -> BotProfile {
        BotProfile(
            id: id,
            name: name,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    func testRolloverAndRepairAffectOnlyMainConversation() async {
        let bot = makeBot()
        _ = await store.upsertBot(bot)
        let room = await store.createSession(modelId: "m", source: "room", botId: bot.id, segmentIndex: 99)
        let other = await store.createSession(modelId: "m", source: "legacy", botId: bot.id, segmentIndex: 50)
        await store.updateBotActiveSession(botId: bot.id, sessionId: room.id)
        guard let first = await store.ensureActiveSession(forBot: bot.id, defaultModelId: "m"),
              let next = await store.createBotSegment(botId: bot.id, modelId: "m") else {
            return XCTFail("Failed to create main segments")
        }
        XCTAssertEqual(first.source, "bot")
        XCTAssertEqual(first.segmentIndex, 1)
        XCTAssertEqual(next.segmentIndex, 2)
        let segments = await store.listBotSegments(botId: bot.id)
        XCTAssertEqual(segments.filter { $0.isArchivedBotSegment }.map { $0.id }, [first.id])
        XCTAssertTrue(segments.contains { $0.id == other.id })
        XCTAssertTrue(segments.contains { $0.id == room.id })
    }

    func testRemoteSessionPreservesBotAndCannotBeAdoptedByMain() async {
        var remote = ChatSession(id: "remote", title: nil, category: nil, modelId: "m",
                                 createdAt: Date(), updatedAt: Date())
        remote.botId = "other"
        remote.source = "bot"
        remote.segmentIndex = 4
        remote.isArchivedSegment = true
        await store.mergeRemoteSession(remote, fromDeviceId: "peer")
        var legacy = remote
        legacy.updatedAt = remote.updatedAt.addingTimeInterval(30)
        legacy.botId = nil
        legacy.source = nil
        legacy.segmentIndex = nil
        legacy.isArchivedSegment = nil
        await store.mergeRemoteSession(legacy, fromDeviceId: "peer")
        _ = await store.adoptOrphanSessionsIntoMainBot()
        let merged = await store.getSession(remote.id)
        XCTAssertEqual(merged?.botId, "other")
        XCTAssertEqual(merged?.source, "bot")
        XCTAssertEqual(merged?.segmentIndex, 4)
        XCTAssertEqual(merged?.isArchivedSegment, true)
    }
}
