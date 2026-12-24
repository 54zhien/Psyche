//
//  BotRoomModelsChecks.swift
//  PsycheTests - standalone P2-4 BotRoomModels checks
//
//  Runs with:
//    xcrun swiftc src/ios/Agent/Bots/BotPeerRoster.swift \
//      src/ios/Agent/Bots/BotRoomEngine.swift \
//      src/ios/Agent/Bots/BotRoomModels.swift \
//      src/ios/PsycheTests/Standalone/BotRoomModelsChecks.swift \
//      -o "$RUNNER_TEMP/psyche-bot-room-models-checks"
//
//  Foundation only on purpose: BotRoomModels.swift must stay typecheckable
//  on its own without UIKit, SwiftUI, SQLite3, XCTest, or runtime types.
//

import Foundation

@main
enum BotRoomModelsChecks {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() {
        checkBotRoomCodableRoundTrip()
        checkBotRoomMessageConversionsAndCodable()
        checkMemberValidation()
        checkRoomNameValidation()
        checkSharedMemberSessionIds()

        if failures > 0 {
            print("\(failures) BotRoomModels check(s) failed.")
            exit(1)
        }
        print("BotRoomModels checks passed.")
    }

    private static func checkSharedMemberSessionIds() {
        let ids = ["bot-a", "bot-b"]
        let first = BotRoom(id: "team-1", name: "First", memberBotIds: ids)
        let second = BotRoom(id: "team-2", name: "Second", memberBotIds: ids)
        let session = BotRoom.sessionId(roomId: first.id, botId: ids[0])
        expect(session != BotRoom.sessionId(roomId: second.id, botId: ids[0]), "same members retain distinct room sessions")
        expect(BotRoom.roomId(sessionId: session, botId: ids[0]) == first.id, "hyphenated IDs route the callback to the exact origin")
        expect(BotRoom.roomId(sessionId: session, botId: ids[1]) == nil, "another member cannot reuse the caller's room session")
        expect(BotRoom.roomId(sessionId: "ordinary-chat", botId: ids[0]) == nil, "direct calls never become room deliveries")
    }

    private static func checkBotRoomCodableRoundTrip() {
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let budget = BotRoomPostBudget(
            posts: [BotRoomPostRecord(botId: "bot-1", text: "Hello room", at: 1_760_000_010)],
            trippedAt: 1_760_000_020
        )
        let room = BotRoom(
            id: "room-1",
            name: "War Room",
            topic: "Coordinate P2-4",
            icon: "🏛️",
            memberBotIds: ["bot-1", "bot-2"],
            defaultResponder: .member(botId: "bot-1"),
            turnsPerMember: 99, // sanitized to 1
            holds: ["bot-2": BotRoomHold(at: 1_760_000_005)],
            postBudget: budget,
            pinnedAt: t0,
            createdAt: t0,
            updatedAt: t0.addingTimeInterval(30)
        )

        expect(room.turnsPerMember == 1, "out-of-range turnsPerMember sanitizes to 1")
        expect(room.isPinned, "isPinned true when pinnedAt is set")

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        guard let data = try? encoder.encode(room),
              let decoded = try? decoder.decode(BotRoom.self, from: data) else {
            expect(false, "BotRoom Codable round-trip must succeed")
            return
        }
        expect(decoded == room, "BotRoom Codable round-trip preserves equality")
    }

    private static func checkBotRoomMessageConversionsAndCodable() {
        let t1 = Date(timeIntervalSince1970: 1_760_000_100)
        let humanMsg = BotRoomMessage(
            id: "msg-1",
            roomId: "room-1",
            senderKind: .person,
            senderId: "user",
            senderName: "Azusa",
            text: "@Quill summarize this",
            mentionedBotIds: ["bot-quill"],
            passIndex: 1,
            createdAt: t1
        )
        let botMsg = BotRoomMessage(
            id: "msg-2",
            roomId: "room-1",
            senderKind: .bot,
            senderId: "bot-quill",
            senderName: "Quill",
            text: "Summary ready.",
            mentionedBotIds: [],
            passIndex: 2,
            createdAt: t1.addingTimeInterval(5)
        )
        let blankSystemMsg = BotRoomMessage(
            id: "msg-3",
            roomId: "room-1",
            senderKind: .system,
            senderId: "system",
            senderName: "System",
            text: "   \n ",
            createdAt: t1.addingTimeInterval(10)
        )

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        if let data = try? encoder.encode(botMsg),
           let decoded = try? decoder.decode(BotRoomMessage.self, from: data) {
            expect(decoded == botMsg, "BotRoomMessage Codable round-trip preserves equality")
        } else {
            expect(false, "BotRoomMessage Codable round-trip must succeed")
        }

        let humanTranscript = humanMsg.asTranscriptMessage()
        expect(
            humanTranscript == BotRoomTranscriptMessage(
                senderId: "user",
                senderName: "Azusa",
                isBot: false,
                text: "@Quill summarize this",
                timestamp: 1_760_000_100
            ),
            "human asTranscriptMessage sets isBot=false"
        )

        let botTranscript = botMsg.asTranscriptMessage()
        expect(botTranscript.isBot == true && botTranscript.senderId == "bot-quill", "bot asTranscriptMessage sets isBot=true")

        let humanHistory = humanMsg.asHistoryEntry()
        expect(humanHistory == BotRoomHistoryEntry(isUser: true, isText: true, text: "@Quill summarize this"), "human asHistoryEntry")

        let botHistory = botMsg.asHistoryEntry()
        expect(botHistory == BotRoomHistoryEntry(isUser: false, isText: true, text: "Summary ready."), "bot asHistoryEntry")

        let blankHistory = blankSystemMsg.asHistoryEntry()
        expect(blankHistory.isUser == false && blankHistory.isText == false, "whitespace-only message has isText=false")
    }

    private static func checkMemberValidation() {
        let roster = [
            BotRosterMember(id: "main", name: "Psyche", isMain: true),
            BotRosterMember(id: "quill", name: "Quill"),
            BotRosterMember(id: "vault", name: "Vault", isPrivate: true),
            BotRosterMember(id: "ghost", name: "Ghost", isHidden: true),
        ]

        let result = BotRoomValidator.validateMemberBotIds(
            [" quill ", "vault", "quill", "ghost", "missing-id", "main", "vault", ""],
            roster: roster
        )

        expect(result.accepted == ["quill", "main"], "accepted deduplicates preserving order and drops Private/hidden/unknown")
        expect(result.rejectedPrivate == ["vault"], "rejectedPrivate captures deduplicated Private Bot ids")
        expect(result.unknown == ["ghost", "missing-id"], "unknown flags hidden and missing ids")
    }

    private static func checkRoomNameValidation() {
        expect(BotRoomValidator.validateRoomName("   ") == nil, "whitespace-only room name rejected")
        expect(BotRoomValidator.validateRoomName("") == nil, "empty room name rejected")
        expect(BotRoomValidator.validateRoomName("  Design Desk  ") == "Design Desk", "room name trimmed")

        let exact80 = String(repeating: "x", count: 80)
        let over80 = String(repeating: "x", count: 81)
        expect(BotRoomValidator.validateRoomName(exact80) == exact80, "80-char room name accepted")
        expect(BotRoomValidator.validateRoomName(over80) == nil, "81-char room name rejected")
    }
}
