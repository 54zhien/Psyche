//
//  BotStoreTests.swift
//  PsycheTests - WP-5 Bot persistence, segment and filesystem routing checks
//
//  Every test gets its own SQLite file under a temp directory and talks to
//  that ChatStore directly; nothing here depends on the app's shared store.
//

import XCTest
@testable import Psyche

@MainActor
final class BotStoreTests: XCTestCase {

    private var root: URL!
    private var store: ChatStore!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BotStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = ChatStore(baseURL: root.appendingPathComponent("PsycheChat", isDirectory: true))
    }

    override func tearDown() async throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private func makeBot(
        id: String,
        name: String,
        isMain: Bool = false,
        pinnedAt: Date? = nil,
        updatedAt: Date = Date()
    ) -> BotProfile {
        BotProfile(
            id: id,
            name: name,
            isMain: isMain,
            pinnedAt: pinnedAt,
            createdAt: updatedAt.addingTimeInterval(-100),
            updatedAt: updatedAt
        )
    }

    // MARK: - Table + ordering + Main protection

    func testBotOrderingAndDeleteProtection() async {
        let now = Date()
        let main = makeBot(
            id: BotProfile.defaultMainId,
            name: "Psyche",
            isMain: true,
            updatedAt: now.addingTimeInterval(-100)
        )
        let pinned = makeBot(
            id: "bot-pinned",
            name: "Pinned",
            pinnedAt: now.addingTimeInterval(-50),
            updatedAt: now.addingTimeInterval(-10)
        )
        let regular = makeBot(
            id: "bot-regular",
            name: "Regular",
            updatedAt: now.addingTimeInterval(-1)
        )

        // Insert in the worst order; listBots re-sorts Main → Pinned → Updated.
        await store.upsertBot(regular)
        await store.upsertBot(pinned)
        await store.upsertBot(main)

        let bots = await store.listBots()
        XCTAssertEqual(bots.map(\.id), [BotProfile.defaultMainId, "bot-pinned", "bot-regular"])

        let loadedMain = await store.getBot(BotProfile.defaultMainId)
        XCTAssertEqual(loadedMain?.name, "Psyche")
        XCTAssertEqual(loadedMain?.isMain, true)

        // Main Bot is not deletable, even with deleteSessions.
        let mainSession = await store.createSession(
            modelId: "model",
            title: "Main chat",
            source: "bot",
            botId: main.id
        )
        await store.deleteBot(main.id, deleteSessions: true)
        let mainAfterDelete = await store.getBot(main.id)
        XCTAssertNotNil(mainAfterDelete)
        let mainSessionAfterDelete = await store.getSession(mainSession.id)
        XCTAssertNotNil(mainSessionAfterDelete)

        // Normal Bot with deleteSessions removes the profile and its session.
        let regularSession = await store.createSession(
            modelId: "model",
            title: "Regular chat",
            source: "bot",
            botId: regular.id
        )
        await store.deleteBot(regular.id, deleteSessions: true)
        let regularAfterDelete = await store.getBot(regular.id)
        XCTAssertNil(regularAfterDelete)
        let regularSessionAfterDelete = await store.getSession(regularSession.id)
        XCTAssertNil(regularSessionAfterDelete)

        // Remove-only keeps the session but unbinds it from the Bot.
        guard let pinnedSegment = await store.createBotSegment(
            botId: pinned.id,
            modelId: "model",
            title: "Pinned"
        ) else { return XCTFail("Failed to persist Bot segment") }
        await store.deleteBot(pinned.id, deleteSessions: false)
        let pinnedAfterDelete = await store.getBot(pinned.id)
        XCTAssertNil(pinnedAfterDelete)
        let keptSegment = await store.getSession(pinnedSegment.id)
        XCTAssertNotNil(keptSegment)
        XCTAssertNil(keptSegment?.botId)
    }

    // MARK: - /new-part segment creation

    func testCreateBotSegmentArchivesAndAdvances() async {
        let botId = "bot-segments"
        await store.upsertBot(makeBot(id: botId, name: "Segments"))

        guard let part1 = await store.createBotSegment(botId: botId, modelId: "model", title: "Segments") else { return XCTFail("Failed to persist Bot segment") }
        XCTAssertEqual(part1.effectiveSegmentIndex, 1)
        XCTAssertEqual(part1.botId, botId)
        XCTAssertFalse(part1.isArchivedBotSegment)

        let botAfterPart1 = await store.getBot(botId)
        XCTAssertEqual(botAfterPart1?.activeSessionId, part1.id)

        guard let part2 = await store.createBotSegment(botId: botId, modelId: "model", title: "Segments") else { return XCTFail("Failed to persist Bot segment") }
        XCTAssertEqual(part2.effectiveSegmentIndex, 2)
        XCTAssertEqual(part2.botId, botId)
        XCTAssertFalse(part2.isArchivedBotSegment)

        let botAfterPart2 = await store.getBot(botId)
        XCTAssertEqual(botAfterPart2?.activeSessionId, part2.id)

        let archivedPart1 = await store.getSession(part1.id)
        XCTAssertEqual(archivedPart1?.isArchivedBotSegment, true)
        let openPart2 = await store.getSession(part2.id)
        XCTAssertEqual(openPart2?.isArchivedBotSegment, false)

        let segments = await store.listBotSegments(botId: botId)
        XCTAssertEqual(segments.map(\.id), [part2.id, part1.id])
        XCTAssertEqual(segments.map(\.effectiveSegmentIndex), [2, 1])
    }

    // MARK: - Active session repair

    func testEnsureActiveSessionRepairsDanglingAndArchivedPointers() async {
        let botId = "bot-ensure"
        await store.upsertBot(makeBot(id: botId, name: "Ensure"))

        guard let part1 = await store.ensureActiveSession(
            forBot: botId,
            defaultModelId: "model",
            title: "Ensure"
        ) else { return XCTFail("Failed to persist Bot segment") }
        XCTAssertEqual(part1.effectiveSegmentIndex, 1)
        XCTAssertFalse(part1.isArchivedBotSegment)

        // Point at a session id that does not exist: the open Part 1 wins and
        // the Bot's pointer is repaired to it.
        await store.updateBotActiveSession(botId: botId, sessionId: "missing-session")
        guard let repairedDangling = await store.ensureActiveSession(
            forBot: botId,
            defaultModelId: "model",
            title: "Ensure"
        ) else { return XCTFail("Failed to persist Bot segment") }
        XCTAssertEqual(repairedDangling.id, part1.id)
        let botAfterDanglingRepair = await store.getBot(botId)
        XCTAssertEqual(botAfterDanglingRepair?.activeSessionId, part1.id)

        // Point at the now-archived Part 1: the open Part 2 wins.
        guard let part2 = await store.createBotSegment(botId: botId, modelId: "model", title: "Ensure") else { return XCTFail("Failed to persist Bot segment") }
        await store.updateBotActiveSession(botId: botId, sessionId: part1.id)
        guard let repairedArchived = await store.ensureActiveSession(
            forBot: botId,
            defaultModelId: "model",
            title: "Ensure"
        ) else { return XCTFail("Failed to persist Bot segment") }
        XCTAssertEqual(repairedArchived.id, part2.id)
        let botAfterArchivedRepair = await store.getBot(botId)
        XCTAssertEqual(botAfterArchivedRepair?.activeSessionId, part2.id)

        // No segments at all + dangling pointer: creates Part 1.
        let emptyBotId = "bot-ensure-empty"
        await store.upsertBot(makeBot(id: emptyBotId, name: "Empty"))
        await store.updateBotActiveSession(botId: emptyBotId, sessionId: "also-missing")
        guard let created = await store.ensureActiveSession(
            forBot: emptyBotId,
            defaultModelId: "model",
            title: "Empty"
        ) else { return XCTFail("Failed to persist Bot segment") }
        XCTAssertEqual(created.effectiveSegmentIndex, 1)
        XCTAssertFalse(created.isArchivedBotSegment)
        let emptyBot = await store.getBot(emptyBotId)
        XCTAssertEqual(emptyBot?.activeSessionId, created.id)
    }

    // MARK: - Bot directory id validation

    func testBotDirectoryLayoutRejectsUnsafeIds() {
        for invalid in ["", ".", "..", "a/b", "a\\b", "foo..bar"] {
            XCTAssertFalse(
                BotDirectoryLayout.isValidBotId(invalid),
                "bot id '\(invalid)' must be rejected"
            )
        }

        for valid in ["bot-1", "abc_123", UUID().uuidString] {
            XCTAssertTrue(
                BotDirectoryLayout.isValidBotId(valid),
                "bot id '\(valid)' must be accepted"
            )
        }
    }

    // MARK: - Filesystem routing

    func testPsycheFsRouterBotForwardAndReverseMappings() {
        let router = PsycheFsRouter.shared
        let botId = "bot-fs-\(UUID().uuidString.prefix(8))"
        let privateBotId = "bot-fs-private-\(UUID().uuidString.prefix(8))"
        defer {
            BotDirectoryLayout.removeDirectories(for: botId)
            BotDirectoryLayout.removeDirectories(for: privateBotId)
        }

        let sid = "sid-fs-\(UUID().uuidString)"
        router.registerBotBinding(sessionId: sid, botId: botId, isPrivate: false)

        // workspace / memory / browser are isolated per Bot.
        let workspaceGuest = "\(AIChatViewModel.psycheWorkspaceLinuxDir)/notes/today.md"
        let workspaceHost = router.hostURL(forGuest: workspaceGuest, sid: sid)
        let expectedWorkspace = BotDirectoryLayout.workspaceDir(for: botId)
            .appendingPathComponent("notes", isDirectory: true)
            .appendingPathComponent("today.md")
            .standardizedFileURL.path
        XCTAssertEqual(workspaceHost?.standardizedFileURL.path, expectedWorkspace)

        let memoryGuest = "\(AIChatViewModel.psycheMemoryLinuxDir)/BOT_MEMORY.md"
        let memoryHost = router.hostURL(forGuest: memoryGuest, sid: sid)
        let expectedMemory = BotDirectoryLayout.memoryDir(for: botId)
            .appendingPathComponent("BOT_MEMORY.md")
            .standardizedFileURL.path
        XCTAssertEqual(memoryHost?.standardizedFileURL.path, expectedMemory)

        let browserGuest = "\(AIChatViewModel.psycheBrowserLinuxDir)/shot.jpg"
        let browserHost = router.hostURL(forGuest: browserGuest, sid: sid)
        let expectedBrowser = BotDirectoryLayout.browserDir(for: botId)
            .appendingPathComponent("shot.jpg")
            .standardizedFileURL.path
        XCTAssertEqual(browserHost?.standardizedFileURL.path, expectedBrowser)

        // /var/psyche/shared is NOT redirected for a non-private Bot.
        let sharedGuest = "\(AIChatViewModel.psycheSharedLinuxDir)/scope.md"
        XCTAssertNil(router.hostURL(forGuest: sharedGuest, sid: sid))

        // Private Bot gets its own private_shared bucket.
        let privateSid = "sid-fs-private-\(UUID().uuidString)"
        router.registerBotBinding(sessionId: privateSid, botId: privateBotId, isPrivate: true)
        let privateHost = router.hostURL(forGuest: sharedGuest, sid: privateSid)
        let expectedPrivate = BotDirectoryLayout.privateSharedDir(for: privateBotId)
            .appendingPathComponent("scope.md")
            .standardizedFileURL.path
        XCTAssertEqual(privateHost?.standardizedFileURL.path, expectedPrivate)

        // No binding: the legacy per-session directories are untouched.
        let legacySid = "sid-legacy-\(UUID().uuidString)"
        let legacyGuest = "\(AIChatViewModel.psycheWorkspaceLinuxDir)/legacy.txt"
        let legacyHost = router.hostURL(forGuest: legacyGuest, sid: legacySid)
        let expectedLegacy = AIChatViewModel.psychePersistentBase
            .appendingPathComponent(legacySid, isDirectory: true)
            .appendingPathComponent("workspace", isDirectory: true)
            .appendingPathComponent("legacy.txt")
            .standardizedFileURL.path
        XCTAssertEqual(legacyHost?.standardizedFileURL.path, expectedLegacy)

        // Reverse: Bot host path → guest path (workspace + private_shared).
        XCTAssertEqual(router.guestPath(forHostPath: expectedWorkspace), workspaceGuest)
        XCTAssertEqual(router.guestPath(forHostPath: expectedPrivate), sharedGuest)

        // Reverse refuses a Bot directory whose id was never registered.
        let ghostHost = BotDirectoryLayout.botsRootURL
            .appendingPathComponent("ghost-\(UUID().uuidString.prefix(8))", isDirectory: true)
            .appendingPathComponent("workspace", isDirectory: true)
            .appendingPathComponent("x.txt")
            .path
        XCTAssertNil(router.guestPath(forHostPath: ghostHost))

        // Reverse for a legacy per-session path once its context exists.
        _ = router.context(for: legacySid)
        XCTAssertEqual(router.guestPath(forHostPath: expectedLegacy), legacyGuest)
    }

    // MARK: - Backup restore of Bot segments

    func testRestoreSessionPreservesBotSegmentFields() async {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var session = ChatSession(
            id: "restored-bot-seg",
            title: "Part 2",
            category: nil,
            modelId: "model",
            createdAt: t0,
            updatedAt: t0,
            source: "bot"
        )
        session.botId = "bot-1"
        session.segmentIndex = 2
        session.isArchivedSegment = false

        let inserted = await store.restoreSession(session, memoryEnabled: true, modelBinding: nil)
        XCTAssertEqual(inserted, .inserted)

        let loaded = await store.getSession(session.id)
        XCTAssertEqual(loaded?.source, "bot")
        XCTAssertEqual(loaded?.botId, "bot-1")
        XCTAssertEqual(loaded?.effectiveSegmentIndex, 2)
        XCTAssertEqual(loaded?.isArchivedBotSegment, false)

        // Newer backup copy marks the segment archived; LWW updates it.
        session.isArchivedSegment = true
        session.updatedAt = t0.addingTimeInterval(30)
        let updated = await store.restoreSession(session, memoryEnabled: true, modelBinding: nil)
        XCTAssertEqual(updated, .updated)

        let reloaded = await store.getSession(session.id)
        XCTAssertEqual(reloaded?.isArchivedBotSegment, true)
        XCTAssertEqual(reloaded?.effectiveSegmentIndex, 2)
    }
}
