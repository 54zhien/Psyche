//
//  UnobservedSnapshotFlushTests.swift
//  Psyche
//

import Foundation

/// CollectionViewMessageListV3.swift became the folder Agent/MessageList/CollectionViewMessageListV3/
/// (code moved verbatim); read all of it as one text, the way the single file used to be read.
func messageListV3Source() -> String {
    let ios = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let dir = ios.appendingPathComponent("Agent/MessageList/CollectionViewMessageListV3")
    let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
        .filter { $0.pathExtension == "swift" }
    return files.sorted { $0.path < $1.path }
        .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
}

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
func checkEq<T: Equatable>(_ l: String, _ a: T, _ b: T) {
    if a == b { print("  ✅ \(l)") } else { print("  ❌ \(l)\n     expected: \(b)\n     actual:   \(a)"); failures += 1 }
}

// MARK: - Ported model

final class Message {
    let id = UUID()
    var blocks: [String] = []
}

/// The coordinator half (CollectionViewMessageListV3 Coordinator).
final class Coordinator {
    private(set) var hasPendingSnapshot = false
    private(set) var snapshotItems = 0
    private(set) var snapshotGeneration: [UUID] = []
    private(set) var flushCallers: [String] = []
    weak var vm: VM?

    /// applySnapshot(messages:caller:).
    func applySnapshot(messages: [Message], caller: String) {
        snapshotGeneration = messages.map(\.id)
        snapshotItems = messages.reduce(0) { $0 + $1.blocks.count }
    }
    /// flushPendingSnapshotIfNeeded(caller:) - L2536.
    func flushPendingSnapshotIfNeeded(caller: String) {
        guard hasPendingSnapshot else { return }
        hasPendingSnapshot = false
        flushCallers.append(caller)
        if let msgs = vm?.messages { applySnapshot(messages: msgs, caller: "flushPending(\(caller))") }
    }
    /// bind4b - lastMessageBlockCountSub sink (~L2520).
    func blockCountChanged() {
        guard let vm else { return }
        if vm.streamingUIUpdatesSuspended {
            hasPendingSnapshot = true
            return
        }
        applySnapshot(messages: vm.messages, caller: "bind4b-blockCount")
    }
    /// STREAM-END terminal rescue (~L2497).
    func streamEnded() {
        if hasPendingSnapshot, vm?.streamingUIUpdatesSuspended != true {
            flushPendingSnapshotIfNeeded(caller: "stream-end")
        }
    }
    /// vm.onStreamingUIUpdatesResumed hook (~L1952) - post-b5088f72c: no isProcessing gate.
    func onResumed() {
        guard hasPendingSnapshot else { return }
        flushPendingSnapshotIfNeeded(caller: "suspend-resume")
    }
    /// The pre-b5088f72c hook.
    func onResumed_preFix() {
        guard hasPendingSnapshot, vm?.isProcessing == false else { return }
        flushPendingSnapshotIfNeeded(caller: "suspend-resume")
    }
    /// retrySnapshotReloadSignal sink (~L1974).
    func retrySnapshotReload() {
        guard let vm else { return }
        applySnapshot(messages: vm.messages, caller: "retrySnapshotReload")
    }
}

/// The view-model half.
final class VM {
    static var activeSessionId: String? = nil
    let sessionId: String
    var messages: [Message] = []
    var agentHistoryParts = 0
    private(set) var streamingUIUpdatesSuspended = false
    var transitionSuspended = false
    var appActive = true
    var isProcessing = false { didSet { if oldValue == true && isProcessing == false { loopEndDidSet() } } }
    var needsSnapshotReloadOnResume = false
    var onStreamingUIUpdatesResumed: (() -> Void)?
    var retrySnapshotReloadSignalCount = 0
    var postedDetachedLoopEnd = false
    var subscriber: Coordinator?
    var lateLoopEndFired = 0

    init(sessionId: String) { self.sessionId = sessionId }

    private func sendRetrySnapshotReload() {
        retrySnapshotReloadSignalCount += 1
        subscriber?.retrySnapshotReload()
    }

    /// isProcessing didSet, the "agent loop finished" branch (AIChatViewModel.swift ~L860-935).
    private func loopEndDidSet() {
        let inTransitionWindow = transitionSuspended
        if !inTransitionWindow,
           !streamingUIUpdatesSuspended,
           appActive,
           Self.activeSessionId == sessionId {
            sendRetrySnapshotReload()
        } else {
            needsSnapshotReloadOnResume = true
        }
        if Self.activeSessionId != sessionId {
            postedDetachedLoopEnd = true
        }
    }

    /// clearStreamingUIUpdatesSuspended() - L1538, the single chokepoint.
    private func clearStreamingUIUpdatesSuspended() {
        guard streamingUIUpdatesSuspended else { return }
        streamingUIUpdatesSuspended = false
        onStreamingUIUpdatesResumed?()
        if needsSnapshotReloadOnResume {
            needsSnapshotReloadOnResume = false
            sendRetrySnapshotReload()
        }
    }
    /// setStreamingUIUpdatesSuspended(_:) - L7420 (background / sheet).
    func setStreamingUIUpdatesSuspended(_ suspended: Bool) {
        guard streamingUIUpdatesSuspended != suspended else { return }
        if suspended { streamingUIUpdatesSuspended = true } else { clearStreamingUIUpdatesSuspended() }
    }
    /// setSuspendedForTransition(_:) - L7435 (session-switch animation window).
    func setSuspendedForTransition(_ suspended: Bool) {
        guard transitionSuspended != suspended else { return }
        transitionSuspended = suspended
        if suspended { streamingUIUpdatesSuspended = true } else { clearStreamingUIUpdatesSuspended() }
    }
    /// didBecomeActive observer - L330-360, post-017bc8494 (gated on the active session).
    func didBecomeActive() {
        appActive = true
        let gatePassed = Self.activeSessionId == sessionId
        guard needsSnapshotReloadOnResume else { return }
        guard gatePassed else { return }
        needsSnapshotReloadOnResume = false
        sendRetrySnapshotReload()
    }
    /// The pre-017bc8494 observer: consumed the flag with no active-session check.
    func didBecomeActive_preFix() {
        appActive = true
        guard needsSnapshotReloadOnResume else { return }
        needsSnapshotReloadOnResume = false
        sendRetrySnapshotReload()
    }
    /// consumeDeferredSnapshotIfNeeded() - L1561 (onAppear re-use of a cached VM).
    func consumeDeferredSnapshotIfNeeded() {
        guard needsSnapshotReloadOnResume else { return }
        needsSnapshotReloadOnResume = false
        sendRetrySnapshotReload()
    }

    func appendBlock(_ content: String) {
        agentHistoryParts += 1
        guard let last = messages.last else { return }
        last.blocks.append(content)
        subscriber?.blockCountChanged()
    }

    /// compactBefore's isProcessing handling (+Compaction.swift L740-761).
    func compactBefore(fixed: Bool) {
        let wasProcessingOnEntry = isProcessing
        isProcessing = true
        if fixed {
            isProcessing = wasProcessingOnEntry
        } else {
            isProcessing = false
        }
    }
}

func bind(_ vm: VM) -> Coordinator {
    let c = Coordinator()
    c.vm = vm
    vm.subscriber = c
    vm.onStreamingUIUpdatesResumed = { [weak c] in c?.onResumed() }
    c.applySnapshot(messages: vm.messages, caller: "bind")
    return c
}

func newRun(_ vm: VM) { vm.messages.append(Message()); vm.isProcessing = true }

// MARK: - [1] Background during a multi-tool loop

print("\n[1] Three tool blocks land while backgrounded → the list shows three after foreground")
do {
    VM.activeSessionId = "S1"
    let vm = VM(sessionId: "S1"); let c = bind(vm)
    newRun(vm)
    vm.appendBlock("text")
    checkEq("foreground streaming applies live", c.snapshotItems, 1)

    vm.appActive = false
    vm.setStreamingUIUpdatesSuspended(true)
    vm.appendBlock("shell_execute"); vm.appendBlock("read_file"); vm.appendBlock("browser_use")
    checkEq("while suspended the snapshot is frozen", c.snapshotItems, 1)
    check("…and the deferral is recorded", c.hasPendingSnapshot)

    vm.appActive = true
    vm.setStreamingUIUpdatesSuspended(false)
    checkEq("foreground flush applies the deferred snapshot", c.snapshotItems, 4)
    checkEq("…through the suspend-resume caller", c.flushCallers, ["suspend-resume"])
    check("nothing left pending", !c.hasPendingSnapshot)
    checkEq("snapshot matches agentHistory", c.snapshotItems, vm.agentHistoryParts)

    let pre = VM(sessionId: "S1"); let pc = bind(pre)
    pre.onStreamingUIUpdatesResumed = { [weak pc] in pc?.onResumed_preFix() }
    newRun(pre)
    pre.setStreamingUIUpdatesSuspended(true)
    pre.appendBlock("a"); pre.appendBlock("b")
    pre.setStreamingUIUpdatesSuspended(false)
    check("PRE-b5088f72c: the resume flush was skipped while the loop ran", pc.hasPendingSnapshot && pc.snapshotItems == 0)

    vm.appendBlock("final text")
    checkEq("blocks after the resume apply live", c.snapshotItems, 5)
}

print("\n[1b] Stream ends while still suspended → left pending, flushed on resume (e0526fd90)")
do {
    VM.activeSessionId = "S1"
    let vm = VM(sessionId: "S1"); let c = bind(vm)
    newRun(vm)
    vm.setStreamingUIUpdatesSuspended(true)
    vm.appendBlock("t1"); vm.appendBlock("t2")
    c.streamEnded()
    check("stream-end leaves the snapshot pending", c.hasPendingSnapshot && c.snapshotItems == 0)
    vm.isProcessing = false
    check("loop end while suspended sets needsSnapshotReloadOnResume", vm.needsSnapshotReloadOnResume)
    vm.setStreamingUIUpdatesSuspended(false)
    checkEq("resume flushes the pending snapshot", c.snapshotItems, 2)
    check("…and the deferred loop-end replay also fired", vm.retrySnapshotReloadSignalCount == 1 && !vm.needsSnapshotReloadOnResume)

    let vm2 = VM(sessionId: "S1"); let c2 = bind(vm2)
    newRun(vm2)
    vm2.setStreamingUIUpdatesSuspended(true); vm2.appendBlock("x"); vm2.setStreamingUIUpdatesSuspended(true)
    vm2.setStreamingUIUpdatesSuspended(false)
    c2.streamEnded()
    check("stream-end with nothing pending is a no-op", !c2.hasPendingSnapshot && c2.snapshotItems == 1)
}

// MARK: - [2] In-loop compaction mid-stream

print("\n[2] In-loop compaction mid-stream does not fire a false loop-end (512fb88aa)")
do {
    VM.activeSessionId = "S1"
    let vm = VM(sessionId: "S1"); let c = bind(vm)
    newRun(vm)
    vm.appendBlock("round 1")
    let signalsBefore = vm.retrySnapshotReloadSignalCount
    vm.compactBefore(fixed: true)
    check("isProcessing is still true after a mid-loop compaction", vm.isProcessing)
    checkEq("no loop-end replay fired mid-loop", vm.retrySnapshotReloadSignalCount, signalsBefore)
    vm.appendBlock("round 2"); vm.appendBlock("round 3")
    checkEq("blocks after the compaction still reach the list", c.snapshotItems, 3)
    checkEq("snapshot matches agentHistory", c.snapshotItems, vm.agentHistoryParts)

    let pre = VM(sessionId: "S1"); _ = bind(pre)
    newRun(pre)
    pre.appendBlock("round 1")
    pre.compactBefore(fixed: false)
    check("PRE-512fb88aa: the compaction flipped isProcessing off mid-loop", !pre.isProcessing)
    check("PRE-512fb88aa: …and fired the loop-end replay early", pre.retrySnapshotReloadSignalCount == 1)
    let before = pre.retrySnapshotReloadSignalCount
    pre.isProcessing = false
    checkEq("PRE-FIX: the real loop end is a no-op (false→false)", pre.retrySnapshotReloadSignalCount, before)

    let idle = VM(sessionId: "S1"); _ = bind(idle)
    idle.compactBefore(fixed: true)
    check("an idle compaction ends with isProcessing false", !idle.isProcessing)
}

// MARK: - [3] Loop ends off-screen

print("\n[3] Loop ends while another session is on screen → final snapshot equals agentHistory on return")
do {
    VM.activeSessionId = "S2"
    let vm = VM(sessionId: "S1")
    vm.subscriber = nil
    vm.messages.append(Message()); vm.isProcessing = true
    vm.appendBlock("a"); vm.appendBlock("b"); vm.appendBlock("c")
    vm.isProcessing = false                              // detached loop end
    check("loop end without a subscriber defers the replay", vm.needsSnapshotReloadOnResume)
    check("…and posts the detached loop-end notification", vm.postedDetachedLoopEnd)

    vm.appActive = false
    vm.didBecomeActive()
    check("didBecomeActive on a non-active session keeps the flag", vm.needsSnapshotReloadOnResume)
    checkEq("…and does not fire into the void", vm.retrySnapshotReloadSignalCount, 0)

    let pre = VM(sessionId: "S1"); pre.subscriber = nil
    pre.messages.append(Message()); pre.isProcessing = true; pre.appendBlock("a"); pre.isProcessing = false
    pre.didBecomeActive_preFix()
    check("PRE-017bc8494: the flag was consumed with no subscriber (lost)", !pre.needsSnapshotReloadOnResume && pre.retrySnapshotReloadSignalCount == 1)

    VM.activeSessionId = "S1"
    let c = bind(vm)
    vm.consumeDeferredSnapshotIfNeeded()
    checkEq("the final snapshot equals agentHistory", c.snapshotItems, vm.agentHistoryParts)
    check("the flag is consumed exactly once", !vm.needsSnapshotReloadOnResume && vm.retrySnapshotReloadSignalCount == 1)
    vm.consumeDeferredSnapshotIfNeeded()
    checkEq("a second consume is a no-op", vm.retrySnapshotReloadSignalCount, 1)

    VM.activeSessionId = "S3"
    let t = VM(sessionId: "S3"); let tc = bind(t)
    newRun(t)
    t.setSuspendedForTransition(true)
    t.appendBlock("x"); t.appendBlock("y")
    t.isProcessing = false
    check("loop end inside the transition window sets the flag", t.needsSnapshotReloadOnResume)
    t.setSuspendedForTransition(false)
    checkEq("leaving the window flushes + replays", tc.snapshotItems, 2)
    check("flag consumed", !t.needsSnapshotReloadOnResume)

    VM.activeSessionId = "S4"
    let b = VM(sessionId: "S4"); let bc = bind(b)
    newRun(b)
    b.appActive = false
    b.appendBlock("bg1"); b.appendBlock("bg2")
    b.isProcessing = false
    check("backgrounded loop end defers", b.needsSnapshotReloadOnResume)
    b.didBecomeActive()
    checkEq("didBecomeActive on the active session replays", bc.snapshotItems, 2)
    check("…and clears the flag", !b.needsSnapshotReloadOnResume)
}

// MARK: - [4] Source-grep guard: every trigger site still calls into the funnel

print("\n[4] Shipping sources: each known trigger site still reaches the flush funnel")
func source(_ rel: String) -> String {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
let vmSrc = chatViewModelSource()
let cv3 = messageListV3Source()
let comp = source("Agent/Chat/AIChatViewModel+Compaction.swift")
if vmSrc.isEmpty || cv3.isEmpty || comp.isEmpty {
    print("  ⏭  a source is not readable"); failures += 1
} else {
    func count(_ needle: String, in s: String) -> Int { s.components(separatedBy: needle).count - 1 }
    check("loop-end didSet gates on transition / suspended / active app / active session",
          vmSrc.contains("if !inTransitionWindow,\n                   !streamingUIUpdatesSuspended,\n                   UIApplication.shared.applicationState == .active,\n                   let sid = sessionId, Self.activeSessionId == sid {\n                    retrySnapshotReloadSignal.send()"))
    check("…and sets the deferral flag in every other case",
          vmSrc.contains("} else {\n                    needsSnapshotReloadOnResume = true"))
    check("a detached loop end posts .sessionAgentLoopDidEnd",
          vmSrc.contains("NotificationCenter.default.post(name: .sessionAgentLoopDidEnd, object: sid)"))
    check("clearStreamingUIUpdatesSuspended is the ONLY place the flag is cleared",
          count("\n        streamingUIUpdatesSuspended = false", in: vmSrc) == 1)
    check("…it fires the resume hook and replays the deferred reload",
          vmSrc.contains("streamingUIUpdatesSuspended = false\n        onStreamingUIUpdatesResumed?()\n        if needsSnapshotReloadOnResume {"))
    check("setStreamingUIUpdatesSuspended resumes through the chokepoint",
          vmSrc.contains("flushDeferredStreamingTextUpdateIfNeeded()\n            clearStreamingUIUpdatesSuspended()"))
    check("setSuspendedForTransition resumes through the chokepoint too",
          count("\n            clearStreamingUIUpdatesSuspended()", in: vmSrc) >= 2)
    check("didBecomeActive replay is gated on the active session and keeps the flag otherwise",
          vmSrc.contains("guard needsFlag else { return }\n                guard gatePassed else {"))
    check("consumeDeferredSnapshotIfNeeded exists for the onAppear re-use path",
          vmSrc.contains("func consumeDeferredSnapshotIfNeeded() {") && vmSrc.contains("guard needsSnapshotReloadOnResume else { return }"))
    check("the detached-loop-end observer reloads the on-screen VM",
          vmSrc.contains("await self.reloadMessagesFromDB(reason: \"detachedVMLoopEnd\")"))
    check("block-count sink defers while suspended",
          cv3.contains("if self.vm?.streamingUIUpdatesSuspended == true {") && cv3.contains("self.hasPendingSnapshot = true\n                        return"))
    check("stream-end terminal rescue flushes when not suspended",
          cv3.contains("if self.hasPendingSnapshot, self.vm?.streamingUIUpdatesSuspended != true {\n                            self.flushPendingSnapshotIfNeeded(caller: \"stream-end\")"))
    check("…and logs the left-pending case instead of dropping it", cv3.contains("STREAM-END left pending"))
    if let hookStart = cv3.range(of: "vm.onStreamingUIUpdatesResumed = { [weak self] in")?.lowerBound,
       let hookEnd = cv3.range(of: "vm.retrySnapshotReloadSignal", range: hookStart..<cv3.endIndex)?.lowerBound {
        let hook = String(cv3[hookStart..<hookEnd])
        check("the resume hook flushes the pending snapshot", hook.contains("self.flushPendingSnapshotIfNeeded(caller: \"suspend-resume\")"))
        check("the resume hook is NOT gated on isProcessing (b5088f72c)",
              !hook.contains("isProcessing == false") && !hook.contains("!vm.isProcessing") && !hook.contains("isProcessing != true") && !hook.contains("guard !"))
    } else { check("resume hook located", false) }
    check("retrySnapshotReloadSignal rebuilds the snapshot", cv3.contains("self.applySnapshot(messages: msgs, caller: \"retrySnapshotReload\")"))
    check("flushPendingSnapshotIfNeeded is the single apply funnel for deferred snapshots",
          cv3.contains("func flushPendingSnapshotIfNeeded(caller: String = \"?\") {\n            guard hasPendingSnapshot else { return }\n            hasPendingSnapshot = false"))
    for caller in ["sheetDismiss", "settle", "stream-end", "suspend-resume", "updateUIVC-backstop", "flushStreamingLayout"] {
        check("flush caller \"\(caller)\" still exists", cv3.contains("flushPendingSnapshotIfNeeded(caller: \"\(caller)\")"))
    }
    check("cells are configured against the snapshot's generation (c11545f51)", cv3.contains("snapshotMessages"))
    check("compactBefore restores isProcessing to its entry value (512fb88aa)",
          comp.contains("let wasProcessingOnEntry = isProcessing") && comp.contains("isProcessing = wasProcessingOnEntry"))
    check("…and no longer forces it false",
          !comp.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == "defer { isProcessing = false }" })
}

print("\n\(failures == 0 ? "✅ ALL PASSED" : "❌ \(failures) FAILURE(S)")")
exit(failures == 0 ? 0 : 1)
