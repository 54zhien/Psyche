import Foundation

@main
struct ConversationInputChecks {
    static func main() throws {
        var inputs = ConversationInputs<String>()
        let a = UUID(), b = UUID(), c = UUID()
        inputs.accept(id: a, value: "same")
        inputs.accept(id: b, value: "same")
        inputs.accept(id: b, value: "replayed")
        let boundary = inputs.entries
        inputs.accept(id: c, value: "during attachment mount")
        precondition(boundary.map(\.id) == [a, b])
        precondition(boundary.compactMap { inputs.remove($0.id) } == ["same", "same"])
        precondition(inputs.remove(a) == nil && inputs.entries.map(\.id) == [c])
        inputs.stop()
        precondition(!inputs.hasNewInput && inputs.interrupted.map(\.id) == [c])
        let d = UUID()
        inputs.accept(id: d, value: "new turn")
        precondition(inputs.hasNewInput && inputs.interrupted.map(\.id) == [c])
        precondition(inputs.remove(c) != nil && inputs.interrupted.isEmpty)
        precondition(inputs.remove(d) == "new turn" && !inputs.hasNewInput)
        // A live delegated request must be insulated from private drafts at
        // both SSE and tool boundaries, including a Stop while they are staged.
        inputs.isDeferred = true
        inputs.accept(id: a, value: "private 1")
        inputs.accept(id: b, value: "private 2")
        inputs.stop()
        precondition(!inputs.hasNewInput && inputs.interrupted.isEmpty)
        inputs.isDeferred = false
        precondition(inputs.hasNewInput)
        precondition(inputs.entries.map(\.value) == ["private 1", "private 2"])

        struct Row {
            let id: Int
            let user: Bool
            let text: String
        }
        let rows = [
            Row(id: 1, user: true, text: "same"),
            Row(id: 2, user: false, text: "old"),
            Row(id: 3, user: true, text: "same"),
            Row(id: 4, user: false, text: "brief answer"),
            Row(id: 5, user: true, text: "new private user input"),
            Row(id: 6, user: false, text: "private answer")
        ]
        func result(_ id: Int, _ rows: [Row]) -> String? {
            BotReplyBoundary.response(after: id, in: rows, id: { $0.id },
                                      startsAnotherTurn: { $0.user }, isAssistant: { !$0.user })?.text
        }
        precondition(result(3, rows) == "brief answer")
        precondition(result(3, rows.filter { $0.id != 4 }) == nil)
        precondition(result(3, rows.filter { $0.id != 3 }) == nil)
        let send = try String(contentsOfFile: "src/ios/Views/Chat/AIChatView/AIChatView+Send.swift", encoding: .utf8)
        precondition(!send.contains("vm.enqueuePrompt("), "Composer still uses the job queue")
        print("Conversation inputs OK")
    }
}
