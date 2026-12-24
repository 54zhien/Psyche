// swift ChatModelSelectionTests.swift
// Compile the shipping resolver and Codable selections against an in-memory
// catalog. No provider, Keychain, network or user settings are touched.
import Foundation

let ios = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func part(_ file: String, from start: String, to end: String) throws -> String {
    let source = try String(contentsOf: ios.appendingPathComponent(file), encoding: .utf8)
    guard let lower = source.range(of: start)?.lowerBound,
          let upper = source.range(of: end, range: lower..<source.endIndex)?.lowerBound else {
        fatalError("Missing production code in \(file)")
    }
    return String(source[lower..<upper])
}
let types = "Providers/LLMTypes.swift"
let bindings = try part(types, from: "enum SessionModelSource:", to: "extension LLMModel {")
let inference = try part(types, from: "struct SessionInferenceConfig:", to: "// MARK: - LLM Messages")
let selection = "Providers/ProviderConfigStore+Selections.swift"
let issue = try part(selection, from: "enum ChatModelIssue:", to: "extension ProviderConfigStore")
let resolver = try part(selection, from: "    func availableEntry(", to: "    func clearSelections(")
let chat = "Agent/Chat/AIChatViewModel+"
let cache = try part(chat + "ProviderFactory.swift", from: "    private struct ResolveCacheKey:",
                     to: "    /// Resolve a sub-model entry")
let retry = try part(chat + "Send.swift", from: "    func retry() {", to: "        guard let lastMsg = messages.last, lastMsg.role == .assistant")
let script = """
import Foundation
func AppLocalized(_ value: String) -> String { value }
\(bindings)
\(inference)
\(issue)
struct ModelEntry: Equatable {
    let id: String
    var isHidden = false
    var uuid: String { id }
    var model: ModelEntry { ModelEntry(id: String(id.split(separator: "/").last!)) }
    var providerInstanceId: String { String(id.split(separator: "/").first!) }
}
struct Instance { var isEnabled = true, hasAnyCredential = true }
struct Config {
    var sessionBindings = [String: SessionModelBinding]()
    var sessionInferenceConfigs = [String: SessionInferenceConfig]()
}
final class ProviderConfigStore {
    static let shared = ProviderConfigStore()
    var configRevision: UInt = 0, authRevision: UInt = 0
    var config = Config()
    var instances = [String: Instance]()
    var entries = [ModelEntry]()
    var defaultPrimaryEntryId: String?
    var defaultSubEntryId: String?
    func entry(for id: String) -> ModelEntry? { entries.first { $0.id == id } }
    func instance(for id: String) -> Instance? { instances[id] }
    var chatEntries: [ModelEntry] { entries.filter { availableEntry($0.id) != nil } }
    func binding(for id: String) -> SessionModelBinding? { config.sessionBindings[id] }
    func inferenceConfig(for id: String) -> SessionInferenceConfig? { config.sessionInferenceConfigs[id] }
    func save() {}
\(resolver)
}
struct Bot { var modelIdOverride: String? }
enum Role { case user, assistant }
struct Message {
    let id = UUID()
    let role: Role
    var isQueued = false
    var historyAnchorId: UUID?
    let anchorId = UUID()
}
final class Chat {
    var sessionId: String?
    var activeBotProfile: Bot?
    var messages: [Message] = [], agentHistory: [Message] = []
    var resumes = 0, regularRetries = 0, isProcessing = false
    var modelRetryMessageID: UUID?
    var currentTurnIsPeerAssignment = false
    func settlePendingStop(before: String) {}
    func resumeUnansweredUserTurn() { resumes += 1 }
\(cache)
\(retry)
        regularRetries += 1
    }
}
""" + #"""

let store = ProviderConfigStore.shared
func resolve(_ bot: String? = nil) -> Result<ModelEntry, ChatModelIssue> {
    store.chatModel(sessionId: "chat", botModelId: bot)
}
precondition(resolve() == .failure(.noProvider))
let a = ModelEntry(id: "a/chat"), b = ModelEntry(id: "b/chat")
store.entries = [a, b, ModelEntry(id: "b/hidden", isHidden: true)]
store.instances = ["a": Instance(), "b": Instance()]
precondition(resolve() == .failure(.noSelection))
precondition(resolve("chat") == .failure(.unavailable)) // ambiguous account
store.defaultPrimaryEntryId = a.id
precondition(resolve("chat") == .success(a))
precondition(resolve(b.id) == .success(b))
precondition(resolve("b/hidden") == .failure(.unavailable))
let pin = SessionModelBinding(sessionId: "chat", primarySource: a.sessionSource)
let decoder = JSONDecoder()
let encoder = JSONEncoder()
store.config.sessionBindings["chat"] = try decoder.decode(SessionModelBinding.self, from: encoder.encode(pin))
store.defaultPrimaryEntryId = b.id
precondition(resolve(b.id) == .success(a))
store.instances["a"]?.isEnabled = false
precondition(resolve(b.id) == .failure(.disabled))
store.instances["a"] = Instance(hasAnyCredential: false)
precondition(resolve(b.id) == .failure(.missingCredential))
store.instances["a"] = Instance()
precondition(resolve() == .success(a))
let legacy = Data(#"{"sessionId":"chat","primarySource":{"directEntry":{"modelEntryId":"a/chat"}}}"#.utf8)
let old = try decoder.decode(SessionModelBinding.self, from: legacy)
store.config.sessionBindings["chat"] = old
precondition(resolve() == .success(a))
store.entries.removeFirst()
precondition(resolve() == .success(b))
store.entries.append(a)
store.config.sessionInferenceConfigs["chat"] = try decoder.decode(SessionInferenceConfig.self,
    from: Data(#"{"thinkingLevel":"high"}"#.utf8))
store.markInheritedSelections(sessionIds: ["chat"], oldModelId: a.id, oldLevel: .high)
precondition(resolve(b.id) == .success(b))
precondition(store.inferenceConfig(for: "chat")?.inheritsThinkingLevel == true)
var level = try decoder.decode(SessionInferenceConfig.self, from: encoder.encode(SessionInferenceConfig(inheriting: .high)))
precondition(level.inheritsThinkingLevel == true)
level.thinkingLevel = .high
store.config.sessionInferenceConfigs["chat"] = level
store.config.sessionBindings["chat"] = pin
store.markInheritedSelections(sessionIds: ["chat"], oldModelId: a.id, oldLevel: .high)
precondition(resolve(b.id) == .success(a))
precondition(store.inferenceConfig(for: "chat")?.inheritsThinkingLevel == false)

let draft = Chat()
draft.activeBotProfile = Bot(modelIdOverride: b.id)
store.instances["b"]?.hasAnyCredential = false
precondition(draft.resolveChatModel() == .failure(.missingCredential))
store.instances["b"]?.hasAnyCredential = true
precondition(draft.resolveCurrentEntry() == b) // No config revision on Keychain sync.
draft.activeBotProfile?.modelIdOverride = a.id
precondition(draft.resolveCurrentEntry() == a)
draft.activeBotProfile?.modelIdOverride = nil
precondition(draft.resolveCurrentEntry() == b)
draft.sessionId = "chat"
precondition(draft.resolveCurrentEntry() == a)
store.instances["a"]?.hasAnyCredential = false
precondition(draft.resolveChatModel() == .failure(.missingCredential))

let original = Message(role: .user)
draft.agentHistory = [original]
draft.messages = [Message(role: .user, historyAnchorId: original.anchorId)]
draft.modelRetryMessageID = draft.messages.last?.id
draft.currentTurnIsPeerAssignment = true
draft.retry()
precondition(draft.resumes == 0 && draft.regularRetries == 0)
draft.currentTurnIsPeerAssignment = false
draft.retry()
precondition(draft.resumes == 1 && draft.regularRetries == 0 && draft.messages.count == 1)
draft.messages.append(Message(role: .user))
draft.retry()
precondition(draft.resumes == 1 && draft.regularRetries == 0) // Stale target.
draft.modelRetryMessageID = nil
draft.messages.append(Message(role: .assistant))
draft.retry()
precondition(draft.regularRetries == 1)
print("Chat model selection, recovery and inheritance passed")
"""#

let runner = Process()
let input = Pipe()
runner.executableURL = URL(fileURLWithPath: "/usr/bin/env")
runner.arguments = ["swift", "-"]
runner.standardInput = input
try runner.run()
try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
try input.fileHandleForWriting.close()
runner.waitUntilExit()
exit(runner.terminationStatus)
