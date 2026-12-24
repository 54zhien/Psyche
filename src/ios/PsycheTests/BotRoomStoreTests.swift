//
//  BotRoomStoreTests.swift
//  PsycheTests - P2-4 SQLite Rooms CRUD, Private Bot Exclusion & Tool Exposure Tests
//

import XCTest
@testable import Psyche

@MainActor
final class BotRoomStoreTests: XCTestCase {

    private var root: URL!
    private var store: ChatStore!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BotRoomStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = ChatStore(baseURL: root.appendingPathComponent("PsycheChat", isDirectory: true))
    }

    override func tearDown() async throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    // MARK: - SQLite Room & Member CRUD

    private func insertMembers(_ ids: [String]) async {
        for id in ids {
            let saved = await store.upsertBot(BotProfile(id: id, name: id))
            XCTAssertTrue(saved)
        }
    }

    func testMissingSecondFileRollsBackCopiesAndRetainsDraft() async throws {
        let roomID = UUID().uuidString
        let file = root.appendingPathComponent("first.txt")
        try Data("first".utf8).write(to: file)
        defer { BotRoomAttachmentStorage.removeRoomDirectory(forRoomId: roomID) }
        let drafts = [file, root.appendingPathComponent("second.txt")].map {
            InputAttachment(id: UUID(), fileName: $0.lastPathComponent, cacheURL: $0, kind: .document, loadState: .ready)
        }
        do {
            _ = try await RoomDraftAttachmentImporter.persist(drafts, roomId: roomID)
            XCTFail("A partial selection must not be submitted")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("second.txt"))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let folder = BotRoomAttachmentStorage.directory(forRoomId: roomID)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [], [])
    }

    func testRoomDeletionRejectsStaleWritesAndRemovesWorker() async {
        await insertMembers(["a", "b"])
        let room = BotRoom(name: "Research", memberBotIds: ["a", "b"])
        await store.upsertRoom(room)
        let session = await store.ensureBotRoomSession(botId: "b", roomId: room.id, roomName: room.name, modelId: "test")
        let deleted = await store.deleteRoom(room.id)
        XCTAssertTrue(deleted)
        let recreated = await store.upsertRoom(room)
        let late = await store.appendRoomMessage(BotRoomMessage(roomId: room.id, senderKind: .bot,
            senderId: "b", senderName: "B", text: "late"))
        let worker = await store.getSession(session.id)
        XCTAssertFalse(recreated)
        XCTAssertFalse(late)
        XCTAssertNil(worker)
    }

    func testDeliveryAndMessageCommitTogetherAndCanBeResumedOnlyOnce() async throws {
        await insertMembers(["a", "b"])
        let room = BotRoom(name: "Group", memberBotIds: ["a", "b"])
        await store.upsertRoom(room)
        let m = BotRoomMessage(roomId: room.id, senderKind: .person, senderId: "user", senderName: "U", text: "Hi")
        store.exec("CREATE TEMP TRIGGER refuse_insert BEFORE INSERT ON bot_room_messages BEGIN SELECT RAISE(ABORT, 'test'); END")
        let refused = await store.appendRoomMessage(m, pending: ["a", "b"])
        let empty = await store.getRoom(room.id)
        XCTAssertFalse(refused)
        XCTAssertEqual(empty?.deliveries.count, 0)
        store.exec("DROP TRIGGER refuse_insert")
        let accepted = await store.appendRoomMessage(m, pending: ["a", "b"])
        XCTAssertTrue(accepted)
        let claimed = await store.claimRoomDelivery(messageId: m.id, botId: "a")
        XCTAssertTrue(claimed)
        await store.recoverRoomDeliveries()
        let recovered = await store.getRoom(room.id)
        let work = try XCTUnwrap(recovered?.deliveries)
        XCTAssertEqual(work.first { $0.botId == "a" }?.state, .interrupted)
        XCTAssertEqual(work.first { $0.botId == "b" }?.state, .unstarted)
        let item = try XCTUnwrap(work.first { $0.botId == "a" })
        let original = await store.retryRoomDelivery(item)
        let duplicate = await store.retryRoomDelivery(item)
        XCTAssertEqual(original?.id, m.id)
        XCTAssertNil(duplicate)
        var reduced = room
        reduced.memberBotIds = ["a"]
        await store.upsertRoom(reduced)
        let late = await store.appendRoomMessage(BotRoomMessage(roomId: room.id, senderKind: .bot,
            senderId: "b", senderName: "B", text: "late"))
        XCTAssertFalse(late)
        let snapshot = await store.getRoom(room.id)
        XCTAssertEqual(snapshot?.deliveries.map(\.botId), ["a"])
    }

    func testRestoreIsIdempotentAndNeverExecutesHistoricalMessages() async {
        await insertMembers(["a", "b"])
        let room = BotRoom(name: "Archive", memberBotIds: ["b", "a"], pinnedAt: Date())
        let m = BotRoomMessage(roomId: room.id, senderKind: .bot, senderId: "past", senderName: "Former", text: "Hi")
        for _ in 0..<2 {
            let restored = await store.restoreRoom(room, messages: [m])
            XCTAssertTrue(restored)
        }
        let result = await store.roomArchive(roomId: room.id)
        XCTAssertEqual(result?.room.memberBotIds, ["b", "a"])
        XCTAssertEqual(result?.messages.map(\.id), [m.id])
        XCTAssertEqual(result?.room.deliveries.count, 0)
    }

    func testRoomWriteRollsBackWhenAMemberDisappearsOrBecomesPrivate() async {
        await insertMembers(["first", "second", "gone-private"])
        let original = BotRoom(name: "Original", memberBotIds: ["first", "second"])
        let created = await store.upsertRoom(original)
        XCTAssertTrue(created)

        let madePrivate = await store.upsertBot(BotProfile(id: "gone-private", name: "Private", isPrivate: true))
        XCTAssertTrue(madePrivate)
        var changed = original
        changed.name = "Partial update"
        changed.memberBotIds = ["second", "gone-private"]
        let saved = await store.upsertRoom(changed)
        XCTAssertFalse(saved)
        let restored = await store.getRoom(original.id)
        XCTAssertEqual(restored?.name, original.name)
        XCTAssertEqual(restored?.memberBotIds, original.memberBotIds)

        let stale = BotRoom(name: "Partial insert", memberBotIds: ["second", "missing"])
        let inserted = await store.upsertRoom(stale)
        XCTAssertFalse(inserted)
        let failedRoom = await store.getRoom(stale.id)
        XCTAssertNil(failedRoom)
    }

    func testRoomWriteRollsBackSQLiteErrorAndAllowsRetry() async {
        await insertMembers(["first", "second"])
        store.exec("""
            CREATE TEMP TRIGGER reject_member BEFORE INSERT ON bot_room_members
            WHEN NEW.bot_id = 'second' BEGIN SELECT RAISE(ABORT, 'test failure'); END
            """)
        let room = BotRoom(name: "Retry", memberBotIds: ["first", "second"])
        let failed = await store.upsertRoom(room)
        XCTAssertFalse(failed)
        let missing = await store.getRoom(room.id)
        XCTAssertNil(missing)

        store.exec("DROP TRIGGER reject_member")
        let retried = await store.upsertRoom(room)
        XCTAssertTrue(retried)
        let saved = await store.getRoom(room.id)
        XCTAssertEqual(saved?.memberBotIds, room.memberBotIds)
    }

    func testSameBotsCanBelongToTwoIndependentRooms() async {
        let memberIds = ["bot-a", "bot-b"]
        await insertMembers(memberIds)
        let first = BotRoom(name: "First", memberBotIds: memberIds)
        let second = BotRoom(name: "Second", memberBotIds: memberIds)
        await store.upsertRoom(first)
        await store.upsertRoom(second)
        let rooms = await store.listRooms()
        XCTAssertEqual(rooms.count, 2)
        XCTAssertTrue(rooms.allSatisfy { $0.memberBotIds == memberIds })
        await store.deleteRoom(first.id)
        let survivingRoom = await store.getRoom(second.id)
        XCTAssertEqual(survivingRoom?.memberBotIds, memberIds)
    }

    func testHomeHistoryUsesVisibleTextAcrossBothChatTypes() async throws {
        let bot = BotProfile(id: "a", name: "Editor")
        _ = await store.upsertBot(bot)
        let created = await store.createBotSegment(botId: bot.id, modelId: "test")
        let session = try XCTUnwrap(created)
        let now = Date()
        let prompt = BotPeerPromptKind.assignment.marker + "日本"
        await store.appendMessages([
            RawMessage(id: "m1", sessionId: session.id, role: .user,
                       parts: [.text("日本 100% https://example.org/a")], createdAt: now),
            RawMessage(id: "m2", sessionId: session.id, role: .assistant,
                       parts: [.text("日本 1000 项"), .text("日本")], createdAt: now.addingTimeInterval(1)),
            RawMessage(id: "m3", sessionId: session.id, role: .user,
                       parts: [.text(prompt)], createdAt: now.addingTimeInterval(2)),
            RawMessage(id: "m4", sessionId: session.id, role: .assistant,
                       parts: [.text("日本的委托回复")], createdAt: now.addingTimeInterval(3))
        ])
        let room = BotRoom(id: "r", name: "Reports", memberBotIds: [bot.id])
        await store.upsertRoom(room)
        await store.appendRoomMessage(BotRoomMessage(id: "m5", roomId: room.id, senderKind: .bot,
            senderId: bot.id, senderName: bot.name, text: "日本", createdAt: now.addingTimeInterval(4)))

        let matches = await store.homeHistory(query: "日本", excluding: [])
        XCTAssertEqual(matches.map(\.id), ["room:m5", "bot:m2", "bot:m1"])
        XCTAssertEqual(matches.map(\.messageId), ["m5", "m2", "m1"])
        let locked = await store.homeHistory(query: "日本", excluding: [session.id])
        XCTAssertEqual(locked.map(\.id), ["room:m5"])
        for query in ["100%", "https://example.org/a"] {
            let result = await store.homeHistory(query: query, excluding: [])
            XCTAssertEqual(result.map(\.id), ["bot:m1"])
        }
    }

    func testRoomHistoryPageIncludesTargetAndKeepsEqualTimestampOrder() async throws {
        let member = BotProfile(id: "history-bot", name: "History Bot")
        _ = await store.upsertBot(member)
        let room = BotRoom(id: "history-room", name: "History", memberBotIds: [member.id])
        _ = await store.upsertRoom(room)
        let date = Date(timeIntervalSince1970: 1_760_000_000)
        for index in 0..<205 {
            await store.appendRoomMessage(BotRoomMessage(id: "history-\(index)", roomId: room.id,
                senderKind: .person, senderId: "person", senderName: "Person", text: "Message \(index)",
                createdAt: date))
        }
        let page = await store.roomHistoryPage(roomId: room.id, containing: "history-2", limit: 4)
        XCTAssertEqual(page?.map(\.id), ["history-2", "history-3", "history-4", "history-5"])
        let older = await store.roomHistoryPage(roomId: room.id, before: "history-2", limit: 4)
        XCTAssertEqual(older?.map(\.id), ["history-0", "history-1"])
        let deleted = await store.roomHistoryPage(roomId: room.id, containing: "missing", limit: 4)
        XCTAssertNil(deleted)
    }

    func testChatStoreRoomsOrderingMemberHydrationAndDelete() async {
        await insertMembers(["bot-a", "bot-b", "bot-c"])
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        let olderUnpinned = BotRoom(
            id: "room-old",
            name: "Older Room",
            topic: "Topic 1",
            icon: "📝",
            memberBotIds: ["bot-b", "bot-a"],
            defaultResponder: .member(botId: "bot-b"),
            turnsPerMember: 3,
            holds: ["bot-a": BotRoomHold(at: 100)],
            postBudget: BotRoomPostBudget(
                posts: [BotRoomPostRecord(botId: "bot-b", text: "hi", at: 101)],
                trippedAt: nil
            ),
            pinnedAt: nil,
            createdAt: t0,
            updatedAt: t0
        )
        let newerUnpinned = BotRoom(
            id: "room-new",
            name: "Newer Room",
            memberBotIds: ["bot-a"],
            createdAt: t0,
            updatedAt: t0.addingTimeInterval(20)
        )
        let pinnedOlderUpdate = BotRoom(
            id: "room-pin",
            name: "Pinned Room",
            memberBotIds: ["bot-a", "bot-c"],
            pinnedAt: t0.addingTimeInterval(5),
            createdAt: t0,
            updatedAt: t0.addingTimeInterval(5)
        )

        await store.upsertRoom(olderUnpinned)
        await store.upsertRoom(newerUnpinned)
        await store.upsertRoom(pinnedOlderUpdate)

        let listed = await store.listRooms()
        XCTAssertEqual(listed.map(\.id), ["room-pin", "room-new", "room-old"])

        let fetchedOld = await store.getRoom("room-old")
        XCTAssertEqual(fetchedOld?.name, "Older Room")
        XCTAssertEqual(fetchedOld?.topic, "Topic 1")
        XCTAssertEqual(fetchedOld?.icon, "📝")
        XCTAssertEqual(fetchedOld?.memberBotIds, ["bot-b", "bot-a"])
        XCTAssertEqual(fetchedOld?.defaultResponder, .member(botId: "bot-b"))
        XCTAssertEqual(fetchedOld?.turnsPerMember, 3)
        XCTAssertEqual(fetchedOld?.holds, ["bot-a": BotRoomHold(at: 100)])
        XCTAssertEqual(fetchedOld?.postBudget.posts.count, 1)

        // Updating room replaces members atomically in savepoint.
        var updatedOld = fetchedOld!
        updatedOld.memberBotIds = ["bot-c"]
        updatedOld.updatedAt = t0.addingTimeInterval(40)
        await store.upsertRoom(updatedOld)

        let reFetched = await store.getRoom("room-old")
        XCTAssertEqual(reFetched?.memberBotIds, ["bot-c"])

        // Delete removes room, members, and messages.
        await store.appendRoomMessage(BotRoomMessage(
            id: "msg-del",
            roomId: "room-new",
            senderKind: .person,
            senderId: "user",
            senderName: "User",
            text: "Hello",
            createdAt: t0.addingTimeInterval(25)
        ))
        await store.deleteRoom("room-new")
        let deletedRoom = await store.getRoom("room-new")
        XCTAssertNil(deletedRoom)
        let deletedMsgs = await store.listRoomMessages(roomId: "room-new")
        XCTAssertTrue(deletedMsgs.isEmpty)
    }

    // MARK: - Room Messages, Limit Ordering & Human Timestamp

    func testRoomMessagesOldestFirstLimitAndHumanTimestamp() async {
        await insertMembers(["bot-1"])
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let room = BotRoom(
            id: "room-msgs",
            name: "Messages Room",
            memberBotIds: ["bot-1"],
            createdAt: t0,
            updatedAt: t0
        )
        await store.upsertRoom(room)

        let m1 = BotRoomMessage(
            id: "m1",
            roomId: room.id,
            senderKind: .person,
            senderId: "user",
            senderName: "Azusa",
            text: "First human",
            createdAt: t0.addingTimeInterval(10)
        )
        let m2 = BotRoomMessage(
            id: "m2",
            roomId: room.id,
            senderKind: .bot,
            senderId: "bot-1",
            senderName: "Quill",
            text: "Bot reply",
            mentionedBotIds: ["bot-2"],
            passIndex: 1,
            createdAt: t0.addingTimeInterval(20)
        )
        let m3 = BotRoomMessage(
            id: "m3",
            roomId: room.id,
            senderKind: .person,
            senderId: "user",
            senderName: "Azusa",
            text: "Second human",
            createdAt: t0.addingTimeInterval(30)
        )
        let m4 = BotRoomMessage(
            id: "m4",
            roomId: room.id,
            senderKind: .bot,
            senderId: "bot-1",
            senderName: "Quill",
            text: "Final bot reply",
            passIndex: 2,
            createdAt: t0.addingTimeInterval(40)
        )

        await store.appendRoomMessage(m1)
        await store.appendRoomMessage(m2)
        await store.appendRoomMessage(m3)
        await store.appendRoomMessage(m4)

        // Newest 2 returned oldest-first: [m3, m4].
        let latestTwo = await store.listRoomMessages(roomId: room.id, limit: 2)
        XCTAssertEqual(latestTwo.map(\.id), ["m3", "m4"])
        XCTAssertEqual(latestTwo.last?.passIndex, 2)

        let allMsgs = await store.listRoomMessages(roomId: room.id, limit: 100)
        XCTAssertEqual(allMsgs.map(\.id), ["m1", "m2", "m3", "m4"])
        XCTAssertEqual(allMsgs[1].mentionedBotIds, ["bot-2"])

        let lastHuman = await store.lastHumanMessageTimestamp(roomId: room.id)
        XCTAssertEqual(lastHuman, t0.addingTimeInterval(30).timeIntervalSince1970)

        // Appending m4 bumped room updated_at.
        let reloadedRoom = await store.getRoom(room.id)
        XCTAssertEqual(reloadedRoom?.updatedAt.timeIntervalSince1970 ?? 0, t0.addingTimeInterval(40).timeIntervalSince1970, accuracy: 0.001)
    }

    // MARK: - Eviction on Bot Delete / Private Conversion

    func testRemoveBotFromAllRoomsEvictsMemberHoldsAndDefaultResponder() async {
        await insertMembers(["bot-keep", "bot-drop"])
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let room = BotRoom(
            id: "room-evict",
            name: "Evict Test",
            memberBotIds: ["bot-keep", "bot-drop"],
            defaultResponder: .member(botId: "bot-drop"),
            holds: ["bot-drop": BotRoomHold(at: 10), "bot-keep": BotRoomHold(at: 11)],
            createdAt: t0,
            updatedAt: t0
        )
        await store.upsertRoom(room)

        await store.removeBotFromAllRooms("bot-drop")

        let reloaded = await store.getRoom("room-evict")
        XCTAssertEqual(reloaded?.memberBotIds, ["bot-keep"])
        XCTAssertNil(reloaded?.holds["bot-drop"])
        XCTAssertNotNil(reloaded?.holds["bot-keep"])
        XCTAssertEqual(reloaded?.defaultResponder, .auto(fallbackBotId: nil))
    }

    // MARK: - Validator & Tool Exposure Matrix

    func testValidatorExcludesPrivateBotsAndToolDefinitionsExposure() {
        let roster = [
            BotRosterMember(id: "chief", name: "Psyche", isMain: true),
            BotRosterMember(id: "peer", name: "Quill"),
            BotRosterMember(id: "priv", name: "Vault", isPrivate: true),
            BotRosterMember(id: "hid", name: "Ghost", isHidden: true),
        ]
        let validation = BotRoomValidator.validateMemberBotIds(
            ["peer", "priv", "peer", "hid", "unknown"],
            roster: roster
        )
        XCTAssertEqual(validation.accepted, ["peer"])
        XCTAssertEqual(validation.rejectedPrivate, ["priv"])
        XCTAssertEqual(validation.unknown, ["hid", "unknown"])

        let chief = BotProfile(id: BotProfile.defaultMainId, name: "Psyche", isMain: true, isPrivate: false)
        let peer = BotProfile(id: "peer-1", name: "Quill", isMain: false, isPrivate: false)
        let privateBot = BotProfile(id: "priv-1", name: "Vault", isMain: false, isPrivate: true)

        let privateTools = AIChatViewModel.botRoomToolDefinitions(for: privateBot)
        XCTAssertTrue(privateTools.isEmpty)

        let peerTools = AIChatViewModel.botRoomToolDefinitions(for: peer)
        XCTAssertEqual(Set(peerTools.map(\.name)), [
            AIChatViewModel.listRoomsToolName,
            AIChatViewModel.postToRoomToolName,
        ])

        let chiefTools = AIChatViewModel.botRoomToolDefinitions(for: chief)
        XCTAssertEqual(Set(chiefTools.map(\.name)), [
            AIChatViewModel.listRoomsToolName,
            AIChatViewModel.postToRoomToolName,
            AIChatViewModel.createRoomToolName,
        ])

        let createRoomDef = chiefTools.first { $0.name == AIChatViewModel.createRoomToolName }
        XCTAssertEqual(createRoomDef?.parameters["member_bot_ids"]?.type, .array)
        XCTAssertNotNil(createRoomDef?.parameters["member_bot_ids"]?.schema)
    }
}
