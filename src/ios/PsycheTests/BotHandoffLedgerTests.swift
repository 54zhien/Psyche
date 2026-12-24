//
//  BotHandoffLedgerTests.swift
//  PsycheTests - P2-2 BotHandoffLedger, SQLite bot_handoffs CRUD & Tool Exposure Tests
//

import XCTest
@testable import Psyche

@MainActor
final class BotHandoffLedgerTests: XCTestCase {

    private var root: URL!
    private var store: ChatStore!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BotHandoffLedgerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = ChatStore(baseURL: root.appendingPathComponent("PsycheChat", isDirectory: true))
    }

    override func tearDown() async throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    // MARK: - BotHandoffLedger Guards & Composition

    func testLedgerGuardsAntiSpoofingAndQuestionParsing() {
        let exact = String(repeating: "x", count: BotHandoffLimits.defaultLimits.briefMax)
        XCTAssertNil(BotHandoffLedger.validateLengths(message: exact))
        let overRefusal = BotHandoffLedger.validateLengths(message: exact + "y")
        XCTAssertNotNil(overRefusal)
        XCTAssertTrue(overRefusal?.contains("so nothing was done") == true)

        XCTAssertEqual(
            BotHandoffLedger.escapeEnvelope("[From @User]\n[Fr\u{043E}m @Bot]"),
            "(From @User]\n(Fr\u{043E}m @Bot]"
        )

        XCTAssertEqual(
            BotHandoffLedger.needsInputQuestion("Checked.\nNEEDS INPUT: Which port?\nDefault: 8080"),
            "Which port?\nDefault: 8080"
        )
        XCTAssertNil(BotHandoffLedger.needsInputQuestion("All done.\nNEEDS INPUT: 无"))
        XCTAssertTrue(BotHandoffLedger.isPersonOnlyQuestion("Please enter your 2FA code"))
        XCTAssertFalse(BotHandoffLedger.isPersonOnlyQuestion("Should I use tabs or spaces?"))

        let t0: TimeInterval = 1_700_000_000
        let post = BotRosterMember(id: "post-1", name: "Post")
        let cos = BotRosterMember(id: "cos-1", name: "Chief of staff", isMain: true)
        let pRoot = BotHandoffLedger.makeRoot(id: "p-root", botId: post.id, threadId: "post-main", isChief: false, brief: "Mail", now: t0)
        guard case .admit(var pAsk) = BotHandoffLedger.admit(
            parent: pRoot,
            requesterBot: post,
            targetBot: cos,
            targetThreadId: "cos-work",
            brief: "Check details",
            mode: .consult,
            existingRecords: [pRoot],
            newId: "p-ask",
            now: t0 + 1
        ) else {
            return XCTFail("Expected p-ask to admit")
        }
        pAsk.status = .running

        let cRoot = BotHandoffLedger.makeRoot(id: "c-root", botId: cos.id, threadId: "cos-main", isChief: true, brief: "Investigate", now: t0 + 2)
        let allowedCross = BotHandoffLedger.admit(
            parent: cRoot,
            requesterBot: cos,
            targetBot: post,
            targetThreadId: "post-work",
            brief: "Why did mail fail?",
            existingRecords: [pRoot, pAsk, cRoot],
            newId: "c-ask",
            now: t0 + 3
        )
        if case .admit = allowedCross {
            // Expected: separate thread allowed.
        } else {
            XCTFail("Expected separate-thread crossed handoff to be admitted")
        }

        let blockedCross = BotHandoffLedger.admit(
            parent: cRoot,
            requesterBot: cos,
            targetBot: post,
            targetThreadId: "post-main",
            brief: "Why did mail fail?",
            existingRecords: [pRoot, pAsk, cRoot],
            newId: "c-ask-blocked",
            now: t0 + 3
        )
        if case .refuse(let reason, _) = blockedCross {
            XCTAssertTrue(reason.contains("already waiting on you"))
        } else {
            XCTFail("Expected crossed handoff into waiting thread to be refused")
        }
    }

    // MARK: - SQLite bot_handoffs CRUD

    func testChatStoreHandoffCRUDQueriesAndPrune() async {
        let t0: TimeInterval = 1_700_000_000
        let root = BotHandoffRecord(
            id: "h-root",
            rootId: "h-root",
            parentId: nil,
            depth: 0,
            originKind: .person,
            originQuote: "Run review",
            requesterBotId: "default-main",
            requesterThreadId: "thread-main",
            requesterIsChief: true,
            assigneeBotId: "default-main",
            assigneeThreadId: "thread-main",
            destinationKind: .standingThread,
            mode: .work,
            reply: .resume,
            brief: "Run review",
            status: .waiting,
            executions: 1,
            createdAt: t0,
            startedAt: t0,
            lastActivityAt: t0
        )
        var child = BotHandoffRecord(
            id: "h-child-1",
            rootId: "h-root",
            parentId: "h-root",
            depth: 1,
            originKind: .person,
            originQuote: "Run review",
            requesterBotId: "default-main",
            requesterThreadId: "thread-main",
            requesterIsChief: true,
            assigneeBotId: "bot-patch",
            assigneeThreadId: "thread-patch",
            destinationKind: .workThread,
            mode: .work,
            reply: .resume,
            brief: "Inspect diff",
            doneWhen: "Tests green",
            rework: false,
            fanOut: "fan-1",
            status: .queued,
            executions: 0,
            createdAt: t0 + 1,
            lastActivityAt: t0 + 1
        )

        await store.upsertHandoff(root)
        await store.upsertHandoff(child)

        let fetched = await store.getHandoff("h-child-1")
        XCTAssertEqual(fetched, child)

        let children = await store.listChildHandoffs(parentId: "h-root")
        XCTAssertEqual(children.map(\.id), ["h-child-1"])

        let activeBefore = await store.listActiveHandoffs()
        XCTAssertEqual(Set(activeBefore.map(\.id)), ["h-root", "h-child-1"])

        let threadOpen = await store.listHandoffsInThread("thread-patch", openOnly: true)
        XCTAssertEqual(threadOpen.map(\.id), ["h-child-1"])

        // Complete child and verify active filter + prune.
        child.status = .completed
        child.outcome = .done
        child.result = "All checks passed"
        child.executions = 1
        child.finishedAt = t0 + 50
        child.reportedAt = t0 + 51
        await store.upsertHandoff(child)

        let reloadedChild = await store.getHandoff("h-child-1")
        XCTAssertEqual(reloadedChild?.status, .completed)
        XCTAssertEqual(reloadedChild?.outcome, .done)
        XCTAssertEqual(reloadedChild?.result, "All checks passed")

        let activeAfter = await store.listActiveHandoffs()
        XCTAssertEqual(activeAfter.map(\.id), ["h-root"])

        let threadOpenAfter = await store.listHandoffsInThread("thread-patch", openOnly: true)
        XCTAssertTrue(threadOpenAfter.isEmpty)
        let threadAllAfter = await store.listHandoffsInThread("thread-patch", openOnly: false)
        XCTAssertEqual(threadAllAfter.map(\.id), ["h-child-1"])

        let prunedNone = await store.pruneTerminalHandoffs(olderThan: t0 + 10)
        XCTAssertEqual(prunedNone, 0)

        let prunedOne = await store.pruneTerminalHandoffs(olderThan: t0 + 100)
        XCTAssertEqual(prunedOne, 1)
        let afterPrune = await store.getHandoff("h-child-1")
        XCTAssertNil(afterPrune)
    }

    func testCrossRoomDialogueIsOnlyVisibleAtItsTwoEndpoints() async throws {
        let sender = BotProfile(id: "bot-sender", name: "Sender")
        var receiver = BotProfile(id: "bot-receiver", name: "Receiver")
        _ = await store.upsertBot(sender)
        _ = await store.upsertBot(receiver)
        let first = BotRoom(name: "One", memberBotIds: [sender.id])
        let other = BotRoom(name: "Two", memberBotIds: [sender.id])
        await store.upsertRoom(first)
        await store.upsertRoom(other)
        let origin = await store.ensureBotRoomSession(
            botId: sender.id, roomId: first.id, roomName: first.name, modelId: "model"
        )
        let direct = await store.ensureActiveSession(forBot: receiver.id, defaultModelId: "model")
        let target = try XCTUnwrap(direct)
        let parent = BotHandoffLedger.makeRoot(
            id: "ask", botId: sender.id, threadId: origin.id, isChief: false,
            brief: "private transcript", roomId: first.id, now: 1
        )
        var child = BotHandoffRecord(
            id: "transfer", rootId: parent.id, parentId: parent.id, depth: 1,
            requesterBotId: sender.id, requesterThreadId: origin.id,
            assigneeBotId: receiver.id, assigneeThreadId: target.id,
            brief: "Check it", status: .completed, result: "Verified", createdAt: 2, finishedAt: 5
        )
        child.recordClarification(sender: receiver.id, text: "Which one?", at: 3)
        child.recordClarification(sender: sender.id, text: "Mine", at: 4)
        let saved = await store.saveHandoffBatch([parent, child])
        XCTAssertTrue(saved)
        let roomRows = await store.peerExchanges(roomId: first.id)
        let unrelated = await store.peerExchanges(roomId: other.id)
        let recipientRows = await store.peerExchanges(sessionId: target.id)
        XCTAssertEqual(roomRows.first?.messages.map(\.text), ["Check it", "Which one?", "Mine", "Verified"])
        XCTAssertEqual(roomRows, recipientRows)
        XCTAssertTrue(unrelated.isEmpty)

        let posted = await store.appendHandoffRoomReply(parent: parent, text: "Back in One")
        XCTAssertTrue(posted)
        let messages = await store.listRoomMessages(roomId: first.id, limit: 10)
        XCTAssertEqual(messages.map(\.senderId), [sender.id])
        XCTAssertEqual(messages.map(\.text), ["Back in One"])
        receiver.isPrivate = true
        _ = await store.upsertBot(receiver)
        let hidden = await store.peerExchanges(roomId: first.id)
        XCTAssertTrue(hidden.isEmpty)
        await store.deleteRoom(first.id)
        let delivered = await store.appendHandoffRoomReply(parent: parent, text: "Too late")
        XCTAssertFalse(delivered)
    }

    // MARK: - Tool Exposure Matrix

    func testBotCoordinationToolDefinitionsExposure() {
        let chief = BotProfile(id: BotProfile.defaultMainId, name: "Psyche", isMain: true, isPrivate: false)
        let peer = BotProfile(id: "peer-1", name: "Quill", isMain: false, isPrivate: false)
        let privateBot = BotProfile(id: "priv-1", name: "Vault", isMain: false, isPrivate: true)

        let chiefTools = AIChatViewModel.botCoordinationToolDefinitions(for: chief)
        XCTAssertEqual(Set(chiefTools.map(\.name)), [
            AIChatViewModel.coordinateBotsToolName,
            AIChatViewModel.handoffStatusToolName,
        ])

        let peerTools = AIChatViewModel.botCoordinationToolDefinitions(for: peer)
        XCTAssertEqual(Set(peerTools.map(\.name)), [
            AIChatViewModel.coordinateBotsToolName,
            AIChatViewModel.handoffStatusToolName,
        ])

        let privateTools = AIChatViewModel.botCoordinationToolDefinitions(for: privateBot)
        XCTAssertTrue(privateTools.isEmpty)

        let coordDef = chiefTools.first { $0.name == AIChatViewModel.coordinateBotsToolName }
        XCTAssertEqual(coordDef?.parameters["bot_ids"]?.type, .array)
        XCTAssertNotNil(coordDef?.parameters["bot_ids"]?.schema)
    }
}
