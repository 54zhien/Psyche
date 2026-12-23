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
        let send = try String(contentsOfFile: "src/ios/Views/Chat/AIChatView/AIChatView+Send.swift", encoding: .utf8)
        precondition(!send.contains("vm.enqueuePrompt("), "Composer still uses the job queue")
        print("Conversation inputs OK")
    }
}
