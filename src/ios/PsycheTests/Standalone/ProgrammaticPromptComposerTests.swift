// Tests for [T-programmatic-prompt-no-composer] — a prompt nobody typed must
// never travel through `inputText`, the composer's two-way binding.
//
// Standalone (`swift ProgrammaticPromptComposerTests.swift`) like its
// neighbours: the PsycheTests target has a pre-existing compile break, and
// AIChatViewModel cannot be instantiated headlessly. A minimal model of the
// composer + send/enqueue contract is reproduced here, and section [5]
// re-reads the shipping sources so the model cannot drift from them.

import Foundation

/// The sources that used to be the single file Agent/Chat/AIChatViewModel.swift -
/// the class body plus the AIChatViewModel+<Concern>.swift files it was split
/// into (the older extension files are NOT included) - read as one text.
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
func check(_ l: String, _ a: Bool, _ e: Bool = true) {
    if a == e { print("  ✅ \(l)") } else { print("  ❌ \(l) — expected \(e), got \(a)"); failures += 1 }
}
func checkEq<T: Equatable>(_ l: String, _ a: T, _ b: T) {
    if a == b { print("  ✅ \(l)") } else { print("  ❌ \(l)\n     expected: \(b)\n     actual:   \(a)"); failures += 1 }
}

// MARK: - Model of the composer + send path

final class VMModel {
    /// The composer binding. Every write is counted: the real one is @Published
    /// with a didSet driving the slash/mention menus, so an extra write is a
    /// visible UI event, not a no-op.
    var inputText = "" { didSet { inputWrites += 1 } }
    var inputWrites = 0
    var attachments: [String] = []
    var editing = false
    var delivered: [[String]] = []
    var isProcessing = false
    var sent: [String] = []
    var queued: [String] = []

    var pendingSendText: String?
    var pendingSendIsFromComposer = false
    var needsCompact = false

    /// Mirrors send(overrideText:).
    func send(overrideText: String? = nil, submittedAttachments: [String] = []) {
        let usingComposer = overrideText == nil
        let text = (overrideText ?? inputText).trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = usingComposer ? attachments : submittedAttachments
        guard !text.isEmpty || !pending.isEmpty, !isProcessing else { return }
        if needsCompact {
            pendingSendText = text
            pendingSendIsFromComposer = usingComposer
            if usingComposer { inputText = "" }
            if usingComposer { attachments = [] }
            return
        }
        if usingComposer { inputText = "" }
        delivered.append(pending)
        if usingComposer { attachments = []; editing = false }
        isProcessing = true
        sent.append(text)
    }

    /// Mirrors enqueuePrompt(overrideText:).
    func enqueuePrompt(overrideText: String? = nil, submittedAttachments: [String] = []) {
        let usingComposer = overrideText == nil
        let text = (overrideText ?? inputText).trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = usingComposer ? attachments : submittedAttachments
        guard !text.isEmpty || !pending.isEmpty, isProcessing else { return }
        queued.append(text)
        if usingComposer { inputText = "" }
        delivered.append(pending)
        if usingComposer { attachments = []; editing = false }
    }

    /// Mirrors cancelCompactBeforeSend().
    func cancelCompactBeforeSend() {
        if pendingSendIsFromComposer { inputText = pendingSendText ?? "" }
        pendingSendText = nil
        pendingSendIsFromComposer = false
    }

    /// Mirrors submitProgrammaticPrompt's hand-off.
    @discardableResult
    func submitProgrammatic(_ text: String, files: [String] = []) -> String {
        guard !text.isEmpty || !files.isEmpty else { return "rejected" }
        if isProcessing { enqueuePrompt(overrideText: text, submittedAttachments: files); return "queued" }
        send(overrideText: text, submittedAttachments: files)
        return isProcessing ? "sent" : "rejected"
    }
}

let draft = "我正在写的半句话"

print("\n[1] An idle session: a job callback does not touch the draft")
do {
    let vm = VMModel()
    vm.inputText = draft
    let writesAfterTyping = vm.inputWrites
    checkEq("submit reports sent", vm.submitProgrammatic("job result: build ok"), "sent")
    checkEq("the job's text is what was sent", vm.sent, ["job result: build ok"])
    checkEq("the draft is intact", vm.inputText, draft)
    checkEq("the composer was not written at all", vm.inputWrites, writesAfterTyping)
}

print("\n[2] A busy session: the callback queues without touching the draft")
do {
    let vm = VMModel()
    vm.inputText = draft
    vm.isProcessing = true
    let writesAfterTyping = vm.inputWrites
    checkEq("submit reports queued", vm.submitProgrammatic("scheduled: 10am standup"), "queued")
    checkEq("the job's text is what was queued", vm.queued, ["scheduled: 10am standup"])
    checkEq("the draft is intact", vm.inputText, draft)
    checkEq("the composer was not written at all", vm.inputWrites, writesAfterTyping)
}

print("\n[3] The user's own send still behaves exactly as before")
do {
    let vm = VMModel()
    vm.inputText = "hello"
    vm.send()
    checkEq("their text is sent", vm.sent, ["hello"])
    checkEq("and the composer IS cleared", vm.inputText, "")

    let vm2 = VMModel()
    vm2.isProcessing = true
    vm2.inputText = "queued by me"
    vm2.enqueuePrompt()
    checkEq("their queued text is queued", vm2.queued, ["queued by me"])
    checkEq("and the composer IS cleared", vm2.inputText, "")
}

print("\n[4] The compact-before-send holding area keeps provenance")
do {
    // A programmatic prompt parked for compaction, then the user cancels.
    let vm = VMModel()
    vm.inputText = draft
    vm.needsCompact = true
    vm.submitProgrammatic("job: summarize the log")
    checkEq("the job's text is parked", vm.pendingSendText, "job: summarize the log")
    check("parked text is marked NOT from the composer", vm.pendingSendIsFromComposer, false)
    checkEq("draft survived the park", vm.inputText, draft)
    vm.cancelCompactBeforeSend()
    checkEq("cancelling does NOT pour the job's text into the composer", vm.inputText, draft)

    // The user's own text parked the same way IS restored on cancel.
    let vm2 = VMModel()
    vm2.inputText = "my long question"
    vm2.needsCompact = true
    vm2.send()
    check("parked text is marked from the composer", vm2.pendingSendIsFromComposer, true)
    checkEq("the composer was emptied while parked", vm2.inputText, "")
    vm2.cancelCompactBeforeSend()
    checkEq("cancelling restores THEIR text", vm2.inputText, "my long question")
}

print("\n[5] Shipping sources match these assumptions")
for busy in [false, true] {
    let vm = VMModel()
    vm.inputText = draft
    vm.attachments = ["private.png"]
    vm.editing = true
    vm.isProcessing = busy
    checkEq("no implicit draft attachment", vm.submitProgrammatic(""), "rejected")
    checkEq("external file accepted", vm.submitProgrammatic("", files: ["job.jpg"]), busy ? "queued" : "sent")
    checkEq("only caller files delivered", vm.delivered, [["job.jpg"]])
    checkEq("draft files preserved", vm.attachments, ["private.png"])
    check("edit remains active", vm.editing)
}

func source(_ rel: String) -> String {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
let vmSrc = chatViewModelSource()
let miscSrc = source("Agent/Chat/AIChatViewModel+Misc.swift")
let progSrc = source("Agent/Chat/AIChatViewModel+ProgrammaticPrompt.swift")
let compSrc = source("Agent/Chat/AIChatViewModel+Compaction.swift")

if vmSrc.isEmpty || progSrc.isEmpty { print("  ⏭  sources not readable from this sandbox") } else {
    check("send() takes an optional overrideText",
          vmSrc.contains("func send(overrideText: String? = nil, submittedAttachments: [InputAttachment] = []) {"))
    check("…and derives usingComposer from it",
          vmSrc.contains("let usingComposer = overrideText == nil"))
    check("…and reads the draft only as the fallback",
          vmSrc.contains("let text = (overrideText ?? inputText).trimmingCharacters"))
    check("automation requires its own text and accepts only submitted attachments",
          miscSrc.contains("overrideText: String, submittedAttachments: [InputAttachment] = []")
          && miscSrc.contains("let text = overrideText.trimmingCharacters")
          && miscSrc.contains("let pendingAttachments = submittedAttachments"))
    let jobBody = miscSrc.components(separatedBy: "func enqueuePrompt(").last?.components(separatedBy: "func removeQueuedPrompt(").first ?? ""
    check("the scheduler has no composer path", !jobBody.isEmpty && !jobBody.contains("inputText")
          && !jobBody.contains("planPastedCards(") && !jobBody.contains("attachments = []"))

    // The whole point: no unguarded clear survives on the send path. Scoped to
    // send() itself — `cancelEdit()` also clears the composer, and should: it
    // is the user tapping cancel on their own edit, with no programmatic
    // caller. A repo-wide match would be asserting the wrong invariant.
    let sendBody: String = {
        guard let start = vmSrc.range(of: "func send(overrideText: String? = nil, submittedAttachments: [InputAttachment] = []) {"),
              let end = vmSrc.range(of: "\n    func ", range: start.upperBound..<vmSrc.endIndex)
        else { return "" }
        return String(vmSrc[start.upperBound..<end.lowerBound])
    }()
    check("send()'s body was located", !sendBody.isEmpty)
    for (label, body) in [("send", sendBody)] {
        check("\(label) selects only the submitted files",
              body.contains("usingComposer ? attachments : submittedAttachments"))
        check("\(label) only plans composer paste cards",
              body.contains("planPastedCards(for: text, fromComposer: usingComposer)"))
        let code = body.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        for (i, line) in code.enumerated() where line.contains("inputText = \"\"") || line.contains("attachments = []") {
            let scope = code[max(0, i-2)...i].joined(separator: "\n")
            check("\(label) draft clear is guarded", scope.contains("if usingComposer"))
        }
    }
    check("edits can only truncate on manual send", sendBody.contains("if usingComposer, editingMessageIndex != nil"))
    check("the chips are cleared only by manual send", sendBody.contains("if usingComposer { clearAttachments() }"))
    check("compaction rejection precedes caching",
          (progSrc.range(of: "guard !isCompacting")?.lowerBound ?? progSrc.endIndex) <
          (progSrc.range(of: "cacheSubmittedAttachments(")?.lowerBound ?? progSrc.startIndex))
    check("the programmatic entry point no longer assigns the composer",
          !progSrc.contains("\n        inputText = text\n"))
    check("it forwards to send(overrideText:)",
          progSrc.contains("send(overrideText: text, submittedAttachments: submitted)"))
    check("it forwards to enqueuePrompt(overrideText:)",
          progSrc.contains("enqueuePrompt(silent: silent, deferUntilIdle: gentle, overrideText: text, submittedAttachments: submitted)"))

    check("parked text records its provenance",
          vmSrc.contains("pendingSendIsFromComposer = usingComposer"))
    check("cancel restores only the user's own text",
          compSrc.contains("if pendingSendIsFromComposer {"))

    // The three App Intents that bypassed the entry point entirely.
    for f in ["Agent/Intents/FollowUpSessionIntent.swift",
              "Agent/Intents/AskPsycheIntent.swift",
              "Agent/Intents/QuickTaskIntent.swift"] {
        let s = source(f)
        let name = (f as NSString).lastPathComponent
        check("\(name) no longer writes vm.inputText",
              !s.contains("vm.inputText ="))
        check("\(name) sends an isolated prompt", s.contains("vm.send(overrideText:") || s.contains("vm.submitProgrammaticPrompt("))
        check("\(name) does not stage into the composer", !s.contains("vm.addDataAttachment("))
    }
}

print("\n\(failures == 0 ? "✅ ALL PASSED" : "❌ \(failures) FAILURE(S)")")
exit(failures == 0 ? 0 : 1)
