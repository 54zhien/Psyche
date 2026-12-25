// xcrun swiftc src/ios/Agent/Bots/BotRoomReplyLinks.swift \
//   src/ios/Views/ContentView/RoomReplyComparison.swift \
//   src/ios/PsycheTests/Standalone/RoomReplyComparisonChecks.swift -o /tmp/room-reply-checks
// /tmp/room-reply-checks
import Foundation

@main
struct RoomReplyComparisonChecks {
    @MainActor
    static func main() throws {
        typealias Item = RoomReplyComparison.Item
        func person(_ id: String) -> Item { Item(id: id, senderId: "user", isPerson: true, isBot: false) }
        func bot(_ id: String, _ sender: String) -> Item { Item(id: id, senderId: sender, isPerson: false, isBot: true) }
        let items = [person("q1"), person("q2"), bot("a1", "A"), bot("b2", "B"),
                     bot("a1-again", "A"), bot("b1", "B"), bot("a2", "A"), bot("unknown", "C")]
        let links = ["a1": "q1", "b2": "q2", "a1-again": "q1", "b1": "q1", "a2": "q2",
                     "unknown": "missing"]
        let groups = RoomReplyComparison.groups(items: items, links: links)
        precondition(groups == ["b1": ["a1", "b1"], "a2": ["b2", "a2"]])
        precondition(RoomReplyComparison.groups(items: items, links: [:]).isEmpty)
        precondition(RoomReplyComparison.groups(items: [bot("a", "A"), bot("b", "B")],
                                                links: ["a": "q", "b": "q"]).isEmpty)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("links.json")
        let store = BotRoomReplyLinks(file: file)
        precondition(store.record(roomId: "room-1", replyId: "reply-1", triggerId: "question-1", passIndex: 1))
        precondition(store.record(roomId: "room-2", replyId: "reply-1", triggerId: "question-2", passIndex: 1))
        precondition(!store.record(roomId: "room-1", replyId: "follow-up", triggerId: "question-1", passIndex: 2))
        precondition(store.links(roomId: "room-1", messageIds: ["follow-up", "question-1"]).isEmpty)
        let stored = try String(contentsOf: file, encoding: .utf8)
        precondition(!stored.contains("room-1") && !stored.contains("reply-1") && !stored.contains("question-1"))
        let reopened = BotRoomReplyLinks(file: file)
        precondition(reopened.links(roomId: "room-1", messageIds: ["reply-1", "question-1", "question-2"])
                     == ["reply-1": "question-1"])
        precondition(reopened.links(roomId: "room-2", messageIds: ["reply-1", "question-2"])
                     == ["reply-1": "question-2"])
        precondition(reopened.links(roomId: "room-1", messageIds: ["reply-1"]).isEmpty)
        try Data("invalid".utf8).write(to: file)
        let broken = BotRoomReplyLinks(file: file)
        precondition(!broken.record(roomId: "r", replyId: "a", triggerId: "q", passIndex: 1))
        let unchanged = try String(contentsOf: file, encoding: .utf8)
        precondition(unchanged == "invalid")
        print("Room reply comparison checks passed.")
    }
}
