//
//  BotThreadToolsTests.swift
//  PsycheTests - WP-6D Bot side-thread persistence & guard tests
//
//  1:1 port of OpenMausBot/server/self-threads.e2e.test.ts guard rules +
//  ChatStore parallel side-thread CRUD and Main-thread protection.
//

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

    // MARK: - Parallel Side Threads Preserve Main Thread

    func testCreateBotSideThreadIsParallelAndPreservesMainActiveSession() async {
        let bot = makeBot()
        await store.upsertBot(bot)

        let mainSession = await store.ensureActiveSession(
            forBot: bot.id,
            defaultModelId: "model",
            title: bot.name
        )
        XCTAssertFalse(mainSession.isArchivedBotSegment)

        let userSide = await store.createBotSideThread(
            botId: bot.id,
            modelId: "model",
            title: "Ledger A",
            openedByBot: false
        )
        XCTAssertEqual(userSide.botId, bot.id)
        XCTAssertEqual(userSide.source, "bot-side")
        XCTAssertFalse(userSide.isArchivedBotSegment)
        XCTAssertEqual(userSide.effectiveSegmentIndex, 2)

        let botSelfSide = await store.createBotSideThread(
            botId: bot.id,
            modelId: "model",
            title: "Ledger B",
            openedByBot: true
        )
        XCTAssertEqual(botSelfSide.source, "bot-self-thread")
        XCTAssertFalse(botSelfSide.isArchivedBotSegment)
        XCTAssertEqual(botSelfSide.effectiveSegmentIndex, 3)

        // Main thread remains open and bots.active_session_id stays pointed at Main.
        let reloadedMain = await store.getSession(mainSession.id)
        XCTAssertEqual(reloadedMain?.isArchivedBotSegment, false)
        let reloadedBot = await store.getBot(bot.id)
        XCTAssertEqual(reloadedBot?.activeSessionId, mainSession.id)

        let allOpen = await store.listBotThreads(botId: bot.id, includeArchived: false)
        XCTAssertEqual(Set(allOpen.map(\.id)), [mainSession.id, userSide.id, botSelfSide.id])
    }

    // MARK: - Archive Side Thread & Protect Main Thread

    func testArchiveBotThreadRefusesMainThreadAndSucceedsOnSideThread() async {
        let bot = makeBot()
        await store.upsertBot(bot)

        let mainSession = await store.ensureActiveSession(
            forBot: bot.id,
            defaultModelId: "model",
            title: bot.name
        )
        let sideSession = await store.createBotSideThread(
            botId: bot.id,
            modelId: "model",
            title: "Side task",
            openedByBot: true
        )

        // Closing Main must be refused.
        let mainArchived = await store.archiveBotThread(sessionId: mainSession.id, botId: bot.id)
        XCTAssertFalse(mainArchived)
        let mainAfterRefusal = await store.getSession(mainSession.id)
        XCTAssertEqual(mainAfterRefusal?.isArchivedBotSegment, false)

        // Closing Side Thread succeeds and filters out of open threads.
        let sideArchived = await store.archiveBotThread(sessionId: sideSession.id, botId: bot.id)
        XCTAssertTrue(sideArchived)
        let sideAfterArchive = await store.getSession(sideSession.id)
        XCTAssertEqual(sideAfterArchive?.isArchivedBotSegment, true)

        let openOnly = await store.listBotThreads(botId: bot.id, includeArchived: false)
        XCTAssertEqual(openOnly.map(\.id), [mainSession.id])

        let withArchived = await store.listBotThreads(botId: bot.id, includeArchived: true)
        XCTAssertEqual(Set(withArchived.map(\.id)), [mainSession.id, sideSession.id])
    }

    // MARK: - Self-Thread Anti-Recursion Guard (self-threads.e2e.test.ts)

    func testBotThreadGuardMatchesOpenMausBotRules() {
        XCTAssertNil(
            BotThreadGuard.startThreadDenial(isBotSession: true, isHelper: false, sessionSource: "bot")
        )
        XCTAssertNil(
            BotThreadGuard.startThreadDenial(isBotSession: true, isHelper: false, sessionSource: "bot-side")
        )
        XCTAssertEqual(
            BotThreadGuard.startThreadDenial(isBotSession: false, isHelper: false, sessionSource: nil),
            "start_thread is only available in a Bot conversation."
        )
        XCTAssertEqual(
            BotThreadGuard.startThreadDenial(isBotSession: true, isHelper: true, sessionSource: "bot"),
            BotThreadGuard.selfThreadOnlyPersonError
        )
        XCTAssertEqual(
            BotThreadGuard.startThreadDenial(isBotSession: true, isHelper: false, sessionSource: "bot-self-thread"),
            BotThreadGuard.selfThreadOnlyPersonError
        )
        XCTAssertEqual(
            BotThreadGuard.startThreadDenial(isBotSession: true, isHelper: false, sessionSource: "scheduled"),
            BotThreadGuard.selfThreadOnlyPersonError
        )
        XCTAssertEqual(
            BotThreadGuard.startThreadDenial(isBotSession: true, isHelper: false, sessionSource: "shortcut"),
            BotThreadGuard.selfThreadOnlyPersonError
        )

        XCTAssertEqual(
            BotThreadGuard.closeThreadDenial(targetThreadId: "main-1", mainThreadId: "main-1"),
            BotThreadGuard.mainThreadProtectedError
        )
        XCTAssertNil(
            BotThreadGuard.closeThreadDenial(targetThreadId: "side-1", mainThreadId: "main-1")
        )
    }

    // MARK: - MainThread Ignores Bot-Opened Side Threads

    func testMainThreadIgnoresBotOpenedSideThreadWhileUserMainIsOpen() {
        let botOpenedEarly = BotThreadCandidate(
            threadId: "bot-side-early",
            createdAt: 1,
            openedByBot: true
        )
        let userMain = BotThreadCandidate(
            threadId: "user-main",
            createdAt: 2,
            openedByBot: false
        )
        let userSide = BotThreadCandidate(
            threadId: "user-side",
            createdAt: 3,
            openedByBot: false
        )

        XCTAssertEqual(
            BotMainThread.mainThread([userSide, userMain, botOpenedEarly]),
            "user-main"
        )
    }
}
