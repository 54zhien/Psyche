// Run with swift ReplyTimelineTests.swift. Compile the actual rendering and
// playback predicates with lightweight models so this also works on Linux.
import Foundation

let ios = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func part(_ path: String, _ beginning: String, _ end: String) throws -> String {
    let source = try String(contentsOf: ios.appendingPathComponent(path), encoding: .utf8)
    guard let first = source.range(of: beginning),
          let last = source.range(of: end, range: first.upperBound..<source.endIndex) else {
        fatalError("Missing \(beginning) in \(path)")
    }
    return String(source[first.lowerBound..<last.lowerBound])
}

let models = "Agent/Chat/ChatModels.swift"
let ledger = "Agent/Bots/BotHandoffLedger.swift"
let speech = "Agent/Chat/AIChatViewModel+Speech.swift"
let harness = try #"""
import Foundation

\#(part(models, "enum ChatMessageRole {", "/// Execution status"))
\#(part(models, "extension AssistantBlock {", "// BEGIN ToolDisplayTitle"))
\#(part(ledger, "enum BotPeerPromptKind:", "struct BotPeerMessage:"))
enum BotHandoffLedger {
    \#(part(ledger, "static let consentRule =", "private static let fieldMax"))
    \#(part(ledger, "static func peerPromptKind(", "static func belongsToThread("))
}
struct AssistantBlock {
    let kind: AssistantBlockKind
    var content: String = ""
    enum Status { case streaming, running, finished }
    var toolStatus: Status = .finished
}
struct ChatMessage {
    let id = UUID()
    let role: ChatMessageRole
    var content = ""
    var blocks: [AssistantBlock] = []
    var error: String?
    var isAwaitingModelResponse = false
    var isQueued = false
    var isInternalCallback = false
    var isInternalBridge = false
    \#(part(models, "var isUnanswered: Bool {", "/// A user prompt queued"))

let hidden: [AssistantBlockKind] = [
    .thinking, .shellTool(command: "pwd"), .fileReadTool(path: ""), .fileWriteTool(path: ""),
    .fileEditTool(path: ""), .browserTool(action: ""), .readImageTool(path: ""),
    .memoryTool(action: ""), .delegateTool(title: ""), .info
]
var reply = ChatMessage(role: .assistant, blocks: hidden.map { AssistantBlock(kind: $0, content: "internal") })
precondition(reply.blocks.allSatisfy { !$0.isReplyContent })
precondition(!reply.isUnanswered && reply.shouldShowTypingIndicator(replyOnly: true))
reply.blocks.append(AssistantBlock(kind: .text, content: " \n"))
precondition(reply.shouldShowTypingIndicator(replyOnly: true))
reply.blocks[reply.blocks.count - 1].content += "visible"
precondition(!reply.shouldShowTypingIndicator(replyOnly: true))
reply.blocks.append(AssistantBlock(kind: .browserTool(action: "test"), toolStatus: .running))
precondition(!reply.shouldShowTypingIndicator(replyOnly: true))
precondition(reply.blocks.filter(\.isReplyContent).map(\.content) == [" \nvisible"])
let ask = ChatMessage(role: .assistant, blocks: [AssistantBlock(kind: .userAskTool)])
precondition(ask.blocks[0].isReplyContent && !ask.shouldShowTypingIndicator(replyOnly: true))

let assignment = ChatMessage(role: .user, content: BotPeerPromptKind.assignment.marker + "task")
let resume = ChatMessage(role: .user, content: BotPeerPromptKind.resume.marker + "result")
let user = ChatMessage(role: .user, content: "[From @a] is this quoted?")
let callback = ChatMessage(role: .user, isInternalCallback: true)
let bridge = ChatMessage(role: .assistant, isInternalBridge: true)
var timeline = ReplyTimeline()
let rows = [user, assignment, reply, callback, reply, ask, bridge, resume, reply, assignment, user, reply]
precondition(rows.map { timeline.includes($0) } == [
    true, false, false, false, false, true, false, false, true, false, true, true
])

var privateTurn = ReplyTimeline()
precondition(!privateTurn.includes(assignment))
var failed = reply
failed.error = "failure"
precondition(privateTurn.includes(failed))
precondition(failed.blocks.filter(privateTurn.includes).isEmpty)
var question = reply
question.blocks.append(AssistantBlock(kind: .userAskTool))
precondition(privateTurn.includes(question))
precondition(question.blocks.filter(privateTurn.includes).map(\.kind) == [.userAskTool])
precondition(ReplyTimeline.isPeerAssignment([assignment, failed, callback][...]))
precondition(!ReplyTimeline.isPeerAssignment([assignment, failed, resume, reply][...]))
precondition(privateTurn.includes(user))
precondition(reply.blocks.filter(privateTurn.includes).count == 1)

struct ReplyPlayback {
    \#(part(speech, "enum Phase {", "@Published private(set) var messageID"))
    var messageID: UUID?
}
struct Unit { var explicitReply: UUID?; var failed: Bool }
struct Player {
    var playingReply: UUID?
    var queue: [Unit] = []
    var isPaused = false
    \#(part("Providers/Voice/VoiceOutputPlayer.swift", "func replyPhase(for id:", "/// Owner id used by non-session"))
}
final class Voice {
    var replyPlayback = ReplyPlayback()
    var stops = 0
    func stopSpeechForThisSession() { stops += 1; replyPlayback.messageID = nil }
    func readReplyFromStart(_ message: ChatMessage) { replyPlayback.messageID = message.id }
    \#(part(speech, "func toggleReplyPlayback(", "func readReplyFromStart("))
}
let voice = Voice()
voice.toggleReplyPlayback(reply)
precondition(voice.replyPlayback.messageID == reply.id)
voice.toggleReplyPlayback(reply)
precondition(voice.stops == 1 && voice.replyPlayback.messageID == nil)
var player = Player(playingReply: user.id, queue: [Unit(explicitReply: reply.id, failed: false)])
precondition(player.replyPhase(for: reply.id) == .preparing)
player.playingReply = reply.id
precondition(player.replyPhase(for: reply.id) == .playing)
player.isPaused = true
precondition(player.replyPhase(for: reply.id) == .paused)
player.playingReply = nil
player.queue[0].failed = true
precondition(player.replyPhase(for: reply.id) == nil)
print("Reply visibility, peer boundaries and inline playback checks passed.")
"""#
let file = FileManager.default.temporaryDirectory.appendingPathComponent("reply-\(UUID().uuidString).swift")
try harness.write(to: file, atomically: true, encoding: .utf8)
defer { try? FileManager.default.removeItem(at: file) }
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
process.arguments = ["swift", file.path]
try process.run()
process.waitUntilExit()
if process.terminationStatus != 0 { exit(process.terminationStatus) }
