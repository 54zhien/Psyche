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

    func testSameBotsCanBelongToTwoIndependentRooms() async {
        let memberIds = ["bot-a", "bot-b"]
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

    func testChatStoreRoomsOrderingMemberHydrationAndDelete() async {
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
