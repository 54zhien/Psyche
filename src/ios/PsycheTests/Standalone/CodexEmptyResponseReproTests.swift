//
//  CodexEmptyResponseReproTests.swift
//  Psyche
//

import Foundation

/// The sources that used to be the single file Agent/Chat/AIChatViewModel.swift - the class body plus
/// the AIChatViewModel+<Concern>.swift files it was split into (the older extension files are not
/// included).
func chatViewModelSource() -> String {
    let chat = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Agent/Chat")
    let names = ["AIChatViewModel", "AIChatViewModel+Lifecycle", "AIChatViewModel+ContextUsage",
                 "AIChatViewModel+StreamingUI", "AIChatViewModel+Speech", "AIChatViewModel+AutoPlayAudio",
                 "AIChatViewModel+SystemPrompt", "AIChatViewModel+Send", "AIChatViewModel+Rerun",
                 "AIChatViewModel+EditMessage", "AIChatViewModel+Cancel", "AIChatViewModel+PromptQueue",
                 "AIChatViewModel+DebugDumps", "AIChatViewModel+TurnCompletion", "AIChatViewModel+AgentLoop",
                 "AIChatViewModel+ThinkingLevel", "LLMProviderError"]
    return names.compactMap { try? String(contentsOf: chat.appendingPathComponent($0 + ".swift"), encoding: .utf8) }
        .joined(separator: "\n")
}

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}
func checkEq<T: Equatable>(_ label: String, _ actual: T, _ expected: T) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label)\n     expected: \(expected)\n     actual:   \(actual)"); failures += 1 }
}

// MARK: - Reproduced from AIChatViewModel.isEmptyResponse

enum StopReason { case endTurn, toolUse, maxTokens, refusal }

struct StreamResult {
    var assistantText: String = ""
    var toolEntries: [String] = []
    var reasoningContent: String? = nil
    var isStreamInterrupted: Bool = false
    var stopReason: StopReason? = nil
}

/// Verbatim port of the shipping predicate (AIChatViewModel.swift:6434).
func isEmptyResponse(_ r: StreamResult) -> Bool {
    return r.assistantText.isEmpty && r.toolEntries.isEmpty
        && !r.isStreamInterrupted
        && r.stopReason != .maxTokens
        && r.stopReason != .refusal
}

// MARK: - Reproduced from AIChatViewModel+Persistence

enum Part {
    case text(String)
    case toolResult(String)
    case image
}

struct AgentMsg {
    enum Role { case user, assistant }
    var role: Role
    var parts: [Part]
}

let callbackTag = "agent_callback"
func isCallbackText(_ t: String) -> Bool {
    t.hasPrefix("<\(callbackTag) ") || t.hasPrefix("<\(callbackTag)>")
}

func lastEffectiveMessageIsToolResult(_ history: [AgentMsg]) -> Bool {
    guard let last = history.last else { return false }
    return last.parts.contains { if case .toolResult = $0 { return true }; return false }
}

/// Verbatim port of the shipping predicate (AIChatViewModel+Persistence.swift).
func lastEffectiveMessageIsBareAgentCallback(_ history: [AgentMsg]) -> Bool {
    guard let last = history.last, last.role == .user else { return false }
    var sawCallback = false
    for part in last.parts {
        switch part {
        case .text(let t):
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard isCallbackText(trimmed) else { return false }
            sawCallback = true
        default:
            return false
        }
    }
    return sawCallback
}

/// The shipping guard's decision: does this empty turn earn the one-shot reminder?
func selfHealFires(history: [AgentMsg], alreadyInjected: Bool = false) -> Bool {
    let tailIsToolResult = lastEffectiveMessageIsToolResult(history)
    let tailIsBareCallback = !tailIsToolResult && lastEffectiveMessageIsBareAgentCallback(history)
    return !alreadyInjected && (tailIsToolResult || tailIsBareCallback)
}

// MARK: - Fixtures

/// The exact envelope AgentJobRegistry.completionCallback produces.
let finishedCallback = """
<agent_callback kind="finished" job="ab12cd34" session="S1" title="check the docs" \
status="done" model="primary" elapsed="8m06s">
<summary>tools 3 (browser_use 2, read_file 1) · turns 4 · tokens in 12k / out 2k</summary>
<result>
The docs confirm the feature shipped in 1.12.
</result>
</agent_callback>
"""

// MARK: - [1] reasoning-only turns

print("\n[1] isEmptyResponse — reasoning-only turns")

check("reasoning-only + endTurn is EMPTY (the Codex/Terra stall)",
      isEmptyResponse(StreamResult(reasoningContent: "Let me think about this…",
                                   stopReason: .endTurn)))

check("reasoning-only + nil stop is EMPTY",
      isEmptyResponse(StreamResult(reasoningContent: "thinking…", stopReason: nil)))

check("reasoning + toolUse stop is NOT empty (interleaved thinking continues)",
      isEmptyResponse(StreamResult(toolEntries: ["read_file"],
                                   reasoningContent: "I should read the file",
                                   stopReason: .toolUse)),
      false)
check("reasoning + toolUse stop with no tool entries IS empty",
      isEmptyResponse(StreamResult(reasoningContent: "picking a tool",
                                   stopReason: .toolUse)),
      true)

check("text present is NOT empty",
      isEmptyResponse(StreamResult(assistantText: "Here is the answer.", stopReason: .endTurn)),
      false)
check("tool call present is NOT empty",
      isEmptyResponse(StreamResult(toolEntries: ["shell_execute"], stopReason: .toolUse)),
      false)
check("maxTokens is NOT empty (has its own surfaced path)",
      isEmptyResponse(StreamResult(stopReason: .maxTokens)), false)
check("refusal is NOT empty (deterministic, must not burn retries)",
      isEmptyResponse(StreamResult(stopReason: .refusal)), false)
check("interrupted stream is NOT empty (Resume path owns it)",
      isEmptyResponse(StreamResult(isStreamInterrupted: true, stopReason: nil)), false)
check("totally empty turn is EMPTY (pre-existing behaviour)",
      isEmptyResponse(StreamResult(stopReason: .endTurn)))

// MARK: - [2] callback tail detection

print("\n[2] lastEffectiveMessageIsBareAgentCallback")

check("a bare finished callback is a bare callback tail",
      lastEffectiveMessageIsBareAgentCallback([
        AgentMsg(role: .user, parts: [.text("do the thing")]),
        AgentMsg(role: .assistant, parts: [.text("delegating")]),
        AgentMsg(role: .user, parts: [.text(finishedCallback)]),
      ]))

check("a progress callback counts too (same instruction-free shape)",
      lastEffectiveMessageIsBareAgentCallback([
        AgentMsg(role: .user, parts: [.text("<agent_callback kind=\"progress\" job=\"x\">…</agent_callback>")]),
      ]))

check("callback + real user text is NOT a bare callback tail",
      lastEffectiveMessageIsBareAgentCallback([
        AgentMsg(role: .user, parts: [.text(finishedCallback), .text("now summarise that")]),
      ]),
      false)

check("plain user text is NOT a bare callback tail",
      lastEffectiveMessageIsBareAgentCallback([
        AgentMsg(role: .user, parts: [.text("hello")]),
      ]),
      false)

check("an assistant tail is NOT a bare callback tail",
      lastEffectiveMessageIsBareAgentCallback([
        AgentMsg(role: .assistant, parts: [.text(finishedCallback)]),
      ]),
      false)

check("a tool-result tail is NOT a bare callback tail (the other path owns it)",
      lastEffectiveMessageIsBareAgentCallback([
        AgentMsg(role: .user, parts: [.toolResult("file contents")]),
      ]),
      false)

check("a callback plus an image is NOT a bare callback tail",
      lastEffectiveMessageIsBareAgentCallback([
        AgentMsg(role: .user, parts: [.text(finishedCallback), .image]),
      ]),
      false)

check("empty history is NOT a bare callback tail",
      lastEffectiveMessageIsBareAgentCallback([]), false)

check("whitespace around the envelope still detects",
      lastEffectiveMessageIsBareAgentCallback([
        AgentMsg(role: .user, parts: [.text("\n\n" + finishedCallback + "\n")]),
      ]))

check("text mentioning the tag mid-sentence is NOT a bare callback tail",
      lastEffectiveMessageIsBareAgentCallback([
        AgentMsg(role: .user, parts: [.text("what does <agent_callback> mean?")]),
      ]),
      false)

// MARK: - [3] the end-to-end decision

print("\n[3] self-heal decision for an empty turn")

let callbackTail = [
    AgentMsg(role: .user, parts: [.text("research this")]),
    AgentMsg(role: .assistant, parts: [.text("delegating")]),
    AgentMsg(role: .user, parts: [.text(finishedCallback)]),
]
let toolResultTail = [
    AgentMsg(role: .assistant, parts: [.text("calling a tool")]),
    AgentMsg(role: .user, parts: [.toolResult("ok")]),
]
let plainUserTail = [AgentMsg(role: .user, parts: [.text("hi")])]

check("THE BUG: empty turn after a bare callback now self-heals",
      selfHealFires(history: callbackTail))
check("tool-result tail still self-heals (pre-existing behaviour)",
      selfHealFires(history: toolResultTail))
check("plain user tail does NOT self-heal (ordinary empty response)",
      selfHealFires(history: plainUserTail), false)
check("the one-shot flag still caps it — callback tail, already injected",
      selfHealFires(history: callbackTail, alreadyInjected: true), false)
check("the one-shot flag still caps it — tool-result tail, already injected",
      selfHealFires(history: toolResultTail, alreadyInjected: true), false)

print("\n[3b] reminder selection")
check("callback tail selects the callback reminder",
      !lastEffectiveMessageIsToolResult(callbackTail)
        && lastEffectiveMessageIsBareAgentCallback(callbackTail))
check("tool-result tail selects the tool-result reminder",
      lastEffectiveMessageIsToolResult(toolResultTail))

// MARK: - [4] the shipping source still matches these copies

print("\n[4] shipping source cross-check")

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let vm = chatViewModelSource()
let persistence = ["AIChatViewModel+Persistence.swift", "AIChatViewModel+Persistence+LoadSession.swift", "AIChatViewModel+Persistence+HistoryRecovery.swift", "AIChatViewModel+Persistence+SessionSetup.swift", "AIChatViewModel+Persistence+MessageEncoding.swift", "AIChatViewModel+Persistence+PersonaReminder.swift", "AIChatViewModel+Persistence+EffectiveHistory.swift", "AIChatViewModel+Persistence+ImageParts.swift"].map { (try? String(contentsOf: root.appendingPathComponent("Agent/Chat/" + $0), encoding: .utf8)) ?? "" }.joined(separator: "\n")

check("AIChatViewModel.swift was read", !vm.isEmpty)
check("AIChatViewModel+Persistence.swift was read", !persistence.isEmpty)

check("isEmptyResponse has no stop-reason reasoning exemption left",
      vm.contains("reasoningLedSomewhere"), false)
check("isEmptyResponse no longer exempts every reasoning-bearing turn",
      vm.contains("&& !hasReasoning && !r.isStreamInterrupted"), false)

check("the self-heal guard consults the callback predicate",
      vm.contains("lastEffectiveMessageIsBareAgentCallback()"))
check("the guard accepts either tail shape",
      vm.contains("tailIsToolResult || tailIsBareCallback"))
check("the retry request picks the reminder matching the tail",
      vm.contains("tailIsToolResult ? historyWithEmptyToolResultReminder() : historyWithEmptyCallbackReminder()"))

check("the callback predicate ships",
      persistence.contains("func lastEffectiveMessageIsBareAgentCallback() -> Bool"))
check("the callback reminder builder ships",
      persistence.contains("func historyWithEmptyCallbackReminder() -> [AgentMessage]"))
check("the tool-result reminder builder is untouched",
      persistence.contains("func historyWithEmptyToolResultReminder() -> [AgentMessage]"))

let callbackReminderLine = persistence
    .split(separator: "\n")
    .first { $0.contains("The message above is a sub agent's completion report") }
    .map(String.init) ?? ""
check("the callback reminder exists and is distinct",
      !callbackReminderLine.isEmpty)
check("the callback reminder does not claim a tool result was provided",
      callbackReminderLine.contains("A tool result was just provided"), false)
check("the callback reminder still forbids an empty answer",
      callbackReminderLine.contains("Do not return an empty response."))
check("the callback reminder says the user typed nothing",
      callbackReminderLine.contains("the user has not typed anything new"))

check("the predicate uses AgentCallback.isCallbackText",
      persistence.contains("AgentCallback.isCallbackText(trimmed)"))


// MARK: - [5] tail shape × stop reason matrix [T-ios-empty-turn-matrix]

enum EmptyTurnDecision: Equatable {
    case notEmpty
    case reminderToolResult
    case reminderCallback
    case transientError
}

func decideEmptyTurn(_ r: StreamResult, history: [AgentMsg], alreadyInjected: Bool) -> EmptyTurnDecision {
    guard isEmptyResponse(r) else { return .notEmpty }
    let tailIsToolResult = lastEffectiveMessageIsToolResult(history)
    let tailIsBareCallback = !tailIsToolResult && lastEffectiveMessageIsBareAgentCallback(history)
    guard !alreadyInjected, tailIsToolResult || tailIsBareCallback else { return .transientError }
    return tailIsToolResult ? .reminderToolResult : .reminderCallback
}

/// What happens to the reminder round's own result (the `isEmptyResponse(reminderResult)` branch).
enum ReminderRoundOutcome: Equatable { case recovered, providerError }
func afterReminderRound(_ reminderResult: StreamResult) -> ReminderRoundOutcome {
    isEmptyResponse(reminderResult) ? .providerError : .recovered
}

/// Ports of the two reminder builders (AIChatViewModel+Persistence.swift ~1644 / ~1690): they take a
/// VALUE copy of the effective history and mutate only the last part.
let toolResultReminder = "\n\n<system-reminder>The previous response was empty. A tool result was just provided and you MUST continue: respond with the next tool call(s) if more work is needed, or a final text answer for the user. Do not return an empty response.</system-reminder>"
let callbackReminder = "\n\n<system-reminder>The previous response was empty. The message above is a sub agent's completion report, delivered by the system — the user has not typed anything new. You MUST still respond: tell the user what the sub agent found and what it means for the task, call the next tool if more work is needed, or delegate the next step. Do not return an empty response.</system-reminder>"

func historyWithEmptyToolResultReminder(_ effective: [AgentMsg]) -> [AgentMsg] {
    var history = effective
    guard let lastIdx = history.indices.last else { return history }
    var parts = history[lastIdx].parts
    if let partIdx = parts.indices.last(where: { if case .toolResult = parts[$0] { return true }; return false }),
       case let .toolResult(content) = parts[partIdx] {
        parts[partIdx] = .toolResult(content + toolResultReminder)
        history[lastIdx] = AgentMsg(role: history[lastIdx].role, parts: parts)
    }
    return history
}
func historyWithEmptyCallbackReminder(_ effective: [AgentMsg]) -> [AgentMsg] {
    var history = effective
    guard let lastIdx = history.indices.last else { return history }
    var parts = history[lastIdx].parts
    guard let partIdx = parts.indices.last(where: { if case .text = parts[$0] { return true }; return false }),
          case let .text(existing) = parts[partIdx] else { return history }
    parts[partIdx] = .text(existing + callbackReminder)
    history[lastIdx] = AgentMsg(role: history[lastIdx].role, parts: parts)
    return history
}

extension Part: Equatable {}
extension AgentMsg: Equatable {}

print("\n[5] tail shape × stop reason matrix")

let emptyEndTurn = StreamResult(stopReason: .endTurn)
let imageOnlyTail = [
    AgentMsg(role: .user, parts: [.text("look at this")]),
    AgentMsg(role: .assistant, parts: [.text("sure")]),
    AgentMsg(role: .user, parts: [.image]),
]
let callbackPlusText = [
    AgentMsg(role: .assistant, parts: [.text("delegating")]),
    AgentMsg(role: .user, parts: [.text(finishedCallback), .text("now summarise that")]),
]

check("image-only tail: not a bare callback tail",
      lastEffectiveMessageIsBareAgentCallback(imageOnlyTail), false)
check("image-only tail: not a tool-result tail",
      lastEffectiveMessageIsToolResult(imageOnlyTail), false)
checkEq("image-only tail + empty → transient error path (retry/fallback), never silent success",
        decideEmptyTurn(emptyEndTurn, history: imageOnlyTail, alreadyInjected: false), .transientError)
checkEq("image-only tail + empty is still classified EMPTY (not treated as a finished turn)",
        isEmptyResponse(emptyEndTurn), true)

checkEq("callback + user text + empty → transient error, no reminder",
        decideEmptyTurn(emptyEndTurn, history: callbackPlusText, alreadyInjected: false), .transientError)

for (name, tail) in [("tool-result tail", toolResultTail), ("callback tail", callbackTail), ("plain tail", plainUserTail)] {
    checkEq("stop=maxTokens, no text, \(name) → notEmpty (maxTokens path)",
            decideEmptyTurn(StreamResult(stopReason: .maxTokens), history: tail, alreadyInjected: false), .notEmpty)
}
checkEq("stop=refusal, no text, tool-result tail → notEmpty (refusal path)",
        decideEmptyTurn(StreamResult(stopReason: .refusal), history: toolResultTail, alreadyInjected: false), .notEmpty)
checkEq("interrupted, tool-result tail → notEmpty (resume path)",
        decideEmptyTurn(StreamResult(isStreamInterrupted: true), history: toolResultTail, alreadyInjected: false), .notEmpty)

for (name, tail) in [("tool-result tail", toolResultTail), ("callback tail", callbackTail)] {
    for (sname, r) in [("endTurn", emptyEndTurn), ("nil stop", StreamResult(stopReason: nil)),
                       ("reasoning-only", StreamResult(reasoningContent: "hmm", stopReason: .endTurn))] {
        checkEq("\(name), \(sname): first empty → reminder",
                decideEmptyTurn(r, history: tail, alreadyInjected: false),
                name == "tool-result tail" ? .reminderToolResult : .reminderCallback)
        checkEq("\(name), \(sname): already injected → transient error (no loop)",
                decideEmptyTurn(r, history: tail, alreadyInjected: true), .transientError)
    }
}
checkEq("reminder round still empty → providerError (surfaced, not another reminder)",
        afterReminderRound(emptyEndTurn), .providerError)
checkEq("reminder round with text → recovered",
        afterReminderRound(StreamResult(assistantText: "Here you go.", stopReason: .endTurn)), .recovered)
checkEq("reminder round with a tool call → recovered",
        afterReminderRound(StreamResult(toolEntries: ["shell_execute"], stopReason: .toolUse)), .recovered)

do {
    let before = toolResultTail
    let withReminder = historyWithEmptyToolResultReminder(before)
    check("tool-result reminder: source history unchanged", before == toolResultTail)
    check("tool-result reminder: appended to the last tool result",
          withReminder.last?.parts.last == .toolResult("ok" + toolResultReminder))
    check("tool-result reminder: nothing else changed",
          withReminder.count == before.count && withReminder.dropLast() == before.dropLast())

    let cb = callbackTail
    let withCb = historyWithEmptyCallbackReminder(cb)
    check("callback reminder: source history unchanged", cb == callbackTail)
    check("callback reminder: appended to the last text part",
          withCb.last?.parts.last == .text(finishedCallback + callbackReminder))
    check("callback reminder never claims a tool result was provided",
          callbackReminder.contains("A tool result was just provided"), false)
    check("the two reminders differ", toolResultReminder != callbackReminder)
    check("callback builder on a tool-result tail leaves it untouched",
          historyWithEmptyCallbackReminder(toolResultTail) == toolResultTail)
    check("tool-result builder on a callback tail leaves it untouched",
          historyWithEmptyToolResultReminder(callbackTail) == callbackTail)
}

check("tool-result builder starts from a copy of effectiveAgentHistory()",
      persistence.contains("func historyWithEmptyToolResultReminder() -> [AgentMessage] {\n        var history = effectiveAgentHistory()"))
check("callback builder starts from a copy of effectiveAgentHistory()",
      persistence.contains("func historyWithEmptyCallbackReminder() -> [AgentMessage] {\n        var history = effectiveAgentHistory()"))
checkEq("tool-result builder is called from exactly one place in the view model",
        vm.components(separatedBy: "historyWithEmptyToolResultReminder()").count - 1, 1)
checkEq("callback builder is called from exactly one place in the view model",
        vm.components(separatedBy: "historyWithEmptyCallbackReminder()").count - 1, 1)
check("that place is the reminder request itself (messages: of streamWithAutoRetry)",
      vm.contains("messages: applyRequestImageBudget(tailIsToolResult ? historyWithEmptyToolResultReminder() : historyWithEmptyCallbackReminder())"))
check("the builders are never fed to persistAgentMessage / agentHistory",
      vm.contains("agentHistory = historyWithEmpty") || vm.contains("persistAgentMessage(historyWithEmpty")
        || persistence.contains("agentHistory = historyWithEmpty"), false)
check("one-shot flag is set BEFORE the reminder request is sent",
      (vm.range(of: "didInjectEmptyToolReminderThisRun = true")?.lowerBound ?? vm.endIndex)
        < (vm.range(of: "let reminderStream = try await streamWithAutoRetry(")?.lowerBound ?? vm.startIndex))
check("a still-empty reminder round throws providerError, not another reminder",
      vm.contains("if isEmptyResponse(reminderResult) {")
        && vm.contains("throw LLMError.providerError(message: \"The model returned no response after a tool result, even after a reminder."))
check("the empty-turn guard falls through to transientError for every other tail",
      vm.contains("guard !didInjectEmptyToolReminderThisRun, tailIsToolResult || tailIsBareCallback else {")
        && vm.contains("throw LLMError.transientError(message: \"Server returned an empty response (overloaded or upstream error)\")"))

print("\n\(failures == 0 ? "✅ ALL PASSED" : "❌ \(failures) FAILURE(S)")")
exit(failures == 0 ? 0 : 1)
