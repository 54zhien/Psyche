//
//  PureBotModeTests.swift
//  PsycheTests - Pure Bot Mode data-layer invariants (zero orphan sessions)
//

import XCTest
@testable import Psyche

@MainActor
final class PureBotModeTests: XCTestCase {

    private var root: URL!
    private var store: ChatStore!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureBotModeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = ChatStore(baseURL: root.appendingPathComponent("PsycheChat", isDirectory: true))
    }

    override func tearDown() async throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    func testLegacyMigrationIsRestrictedToWrittenSessions() async {
        let secondary = BotProfile(name: "Researcher")
        let savedSecondary = await store.upsertBot(secondary)
        XCTAssertTrue(savedSecondary)
        let imported = await store.createSession(modelId: "m", title: "Imported")
        let otherLegacy = await store.createSession(modelId: "m", title: "Other")
        let external = await store.createSession(modelId: "m", title: "External", source: "external")
        let candidate = BotProfile(id: BotProfile.defaultMainId, name: "Main", isMain: true)

        let none = await store.ensureLegacyMainBot(candidate, sessionIDs: [external.id])
        XCTAssertNil(none, "Unrelated unowned sessions must not create a Main Bot")
        let main = await store.ensureLegacyMainBot(candidate, sessionIDs: [imported.id])
        XCTAssertEqual(main?.created, true)
        let count = await store.adoptOrphanSessionsIntoMainBot(mainBotId: candidate.id, only: [imported.id, external.id])
        XCTAssertEqual(count, 1)
        let importedRow = await store.getSession(imported.id)
        let otherRow = await store.getSession(otherLegacy.id)
        let externalRow = await store.getSession(external.id)
        let secondaryRow = await store.getBot(secondary.id)
        XCTAssertEqual(importedRow?.botId, candidate.id)
        XCTAssertNil(otherRow?.botId)
        XCTAssertNil(externalRow?.botId)
        XCTAssertEqual(secondaryRow?.name, secondary.name)
    }

    func testAdoptOrphanSessionsIntoMainBotPreservesHistoryAndLeavesZeroOrphans() async {
        let mainBot = BotProfile(
            id: BotProfile.defaultMainId,
            name: "Psyche",
            roleSummary: "Main assistant",
            isMain: true
        )
        await store.upsertBot(mainBot)

        guard let mainSession = await store.ensureActiveSession(
            forBot: mainBot.id,
            defaultModelId: "test-model",
            title: "Psyche"
        ) else { return XCTFail("Failed to persist Bot segment") }
        let orphan1 = await store.createSession(modelId: "test-model", title: "Old Chat 1")
        let orphan2 = await store.createSession(modelId: "test-model", title: "Old Chat 2")
        let childSubAgent = await store.createSession(
            modelId: "test-model",
            title: "Helper",
            source: "sub-agent",
            parentSessionId: mainSession.id
        )

        let adoptedCount = await store.adoptOrphanSessionsIntoMainBot(mainBotId: mainBot.id)
        XCTAssertEqual(adoptedCount, 2)

        let allNonChild = await store.listSessions().filter { !$0.isChild }
        let remainingOrphans = allNonChild.filter { $0.botId == nil || $0.botId?.isEmpty == true }
        XCTAssertTrue(remainingOrphans.isEmpty, "Zero non-child orphan sessions should remain")

        let reloaded1 = await store.getSession(orphan1.id)
        let reloaded2 = await store.getSession(orphan2.id)
        let reloadedMain = await store.getSession(mainSession.id)
        let reloadedChild = await store.getSession(childSubAgent.id)

        XCTAssertEqual(reloaded1?.botId, mainBot.id)
        XCTAssertEqual(reloaded1?.isArchivedBotSegment, true)
        XCTAssertEqual(reloaded2?.botId, mainBot.id)
        XCTAssertEqual(reloaded2?.isArchivedBotSegment, true)
        XCTAssertEqual(reloadedMain?.botId, mainBot.id)
        XCTAssertEqual(reloadedMain?.isArchivedBotSegment, false)
        XCTAssertTrue(reloadedChild?.isChild == true, "Sub-agent child session stays untouched")
    }
}
