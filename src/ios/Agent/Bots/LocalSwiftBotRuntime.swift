//
//  LocalSwiftBotRuntime.swift
//  Psyche - local iOS BotRuntime (Agent/Bots)
//
//  Phase 1 execution: a Bot turn is an ordinary AIChatViewModel programmatic
//  prompt. The VM cache gives us the same live instance the chat screen uses,
//  so a Bot run and a user-opened conversation share state instead of racing
//  two copies of the session.
//

import Combine
import Foundation

@MainActor
final class LocalSwiftBotRuntime: BotRuntime {
    static let shared = LocalSwiftBotRuntime()

    private init() {}

    func isRunning(sessionId: String) -> Bool {
        (ViewModelCache.shared.get(for: sessionId)?.isProcessing ?? false)
            || SessionActivityTracker.shared.activeSessions.contains(sessionId)
    }

    func cancel(sessionId: String) {
        ViewModelCache.shared.get(for: sessionId)?.cancel()
    }

    func cancelHandoff(id: String, sessionId: String) {
        guard let vm = ViewModelCache.shared.get(for: sessionId),
              vm.isolatedBotTurn?.handoffId == id else { return }
        vm.cancel()
    }

    func sendTurn(_ request: BotTurnRequest) -> AsyncStream<BotRuntimeEvent> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                await self.runTurn(request, continuation: continuation)
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// Drive one turn and stream its lifecycle. Runs on the main actor because
    /// every VM member it touches is main-actor isolated.
    private func runTurn(
        _ request: BotTurnRequest,
        continuation: AsyncStream<BotRuntimeEvent>.Continuation
    ) async {
        // Keep the filesystem router pointed at the Bot whose turn this is, so
        // psyche:// and shell paths resolve inside the Bot's own workspace even
        // when the session was opened by another surface first.
        guard let session = await ChatStore.shared.getSession(request.sessionId),
              session.botId == request.botId,
              session.source == "room"
                || (session.source == "bot" && !session.isArchivedBotSegment)
                || (session.source == "scheduled" && request.initiator == .routine) else {
            continuation.yield(.failed("Conversation unavailable"))
            continuation.finish()
            return
        }
        if let bot = BotStore.shared.bot(id: request.botId) {
            guard session.source != "room" || !bot.isPrivate else {
                continuation.yield(.failed("Bot unavailable"))
                continuation.finish()
                return
            }
            PsycheFsRouter.shared.registerBotBinding(
                sessionId: request.sessionId,
                botId: bot.id,
                isPrivate: bot.isPrivate
            )
        }

        let (vm, isNew) = ViewModelCache.shared.getOrCreate(for: request.sessionId)
        if isNew {
            await vm.loadSession()
        }

        if request.handoffId != nil {
            guard !Task.isCancelled,
                  await ChatStore.shared.handoffEndpoint(botId: request.botId, threadId: request.sessionId) != nil else {
                continuation.yield(.failed("Bot or conversation unavailable"))
                continuation.finish()
                return
            }
        }
        let isolated = request.initiator == .handoff
        if isolated && vm.isProcessing {
            // A person can start a turn while the session is hydrating. Never
            // join the shared prompt batch or take over that person's turn.
            guard await vm.awaitProgrammaticTurn(queuedPromptId: nil) else {
                continuation.yield(.cancelled)
                continuation.finish()
                return
            }
        }
        if isolated && (Task.isCancelled || vm.isProcessing || vm.isolatedBotTurn != nil
                         || vm.sessionId != request.sessionId || !vm.promptQueue.isEmpty
                         || vm.conversationInputs.hasNewInput) {
            continuation.yield(.failed("Conversation is busy"))
            continuation.finish()
            return
        }
        if session.source == "room" {
            guard let roomID = BotRoom.roomId(sessionId: session.id, botId: request.botId),
                  await ChatStore.shared.canRunRoomTurn(roomId: roomID, botId: request.botId),
                  !Task.isCancelled else {
                continuation.yield(.cancelled)
                continuation.finish()
                return
            }
            prepareRoomContext(vm, sessionId: session.id, newlyLoaded: isNew, reset: request.resetRoomContext)
        }
        let baselineCount = vm.messages.count
        let turnId = UUID().uuidString

        let jobId = request.handoffId.map { "peer-\($0)" }
            ?? "bot-\(request.initiator.rawValue)-\(turnId.prefix(8))"
        let outcome = vm.submitProgrammaticPrompt(
            request.prompt,
            origin: .job(jobId: jobId),
            silent: request.initiator != .person,
            bypassContextPrompt: request.initiator != .person,
            attachmentURLs: request.attachments
        )

        if case .rejected(let reason) = outcome {
            continuation.yield(.failed(reason))
            continuation.finish()
            return
        }

        if isolated {
            // send() inserts the prompt synchronously. Pin that exact row
            // before its async task can enter the provider or a user can type.
            guard case .sent = outcome, vm.messages.count > baselineCount,
                  let prompt = vm.messages.last, prompt.role == .user,
                  prompt.content == request.prompt.trimmingCharacters(in: .whitespacesAndNewlines) else {
                continuation.yield(.failed("Could not identify the Bot assignment."))
                continuation.finish()
                return
            }
            vm.isolatedBotTurn = IsolatedBotTurn(
                prompt: prompt,
                handoffId: request.handoffId,
                isAssignment: BotHandoffLedger.peerPromptKind(prompt.content) == .assignment,
                continuation: continuation
            )
            vm.conversationInputs.isDeferred = true
            continuation.yield(.started(turnId: turnId))
            return
        }
        continuation.yield(.started(turnId: turnId))

        // `.queued` means the session was already busy with an EARLIER turn;
        // the first `isProcessing == false` would settle on that turn, not
        // ours. This helper waits for both the queue hand-off and the idle
        // state (Combine over $isProcessing + $promptQueue), which is the
        // completion rule this stream promises.
        let queuedPromptId = vm.lastQueuedProgrammaticPromptId(for: outcome)
        let finished = await vm.awaitProgrammaticTurn(queuedPromptId: queuedPromptId)

        guard finished, !Task.isCancelled else {
            continuation.yield(.cancelled)
            continuation.finish()
            return
        }

        // The assistant turn this submit produced is the last assistant message
        // appended after the baseline. Its visible answer is the concatenation
        // of `.text` blocks (tool / thinking blocks are not part of the reply).
        // Internal role-alternation bridges are assistant-role rows too, and
        // their text is prompt plumbing — never hand it back as the answer
        // (same guard as SendPromptIntent.extractResponseText).
        let lastAssistant = vm.messages
            .dropFirst(baselineCount)
            .last(where: { $0.role == .assistant && !$0.isInternalBridge })
        let finalText = (lastAssistant?.blocks ?? [])
            .filter { $0.kind == .text }
            .map(\.content)
            .joined()

        let errorText = (lastAssistant?.error ?? vm.errorMessage ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !errorText.isEmpty && (lastAssistant?.error != nil ||
            finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            continuation.yield(.failed(errorText))
        } else {
            continuation.yield(.completed(finalText: finalText))
        }
        continuation.finish()
    }

    /// Keep the stored transcript intact. The boundary only controls which
    /// execution messages are sent to the provider on subsequent room turns.
    private func prepareRoomContext(_ vm: AIChatViewModel, sessionId: String, newlyLoaded: Bool, reset: Bool) {
        let key = "room.context.boundary.\(sessionId)"
        let defaults = UserDefaults.standard
        if reset {
            if let last = vm.agentHistory.last {
                defaults.set(last.dbMessageId ?? "", forKey: key)
            }
            vm.agentHistory.removeAll()
            vm.cachedLatestMarker = nil
            vm.usageReportSupersededByCompaction = nil
            return
        }
        guard newlyLoaded, let boundary = defaults.string(forKey: key) else { return }
        if !boundary.isEmpty, let index = vm.agentHistory.lastIndex(where: { $0.dbMessageId == boundary }) {
            vm.agentHistory = Array(vm.agentHistory.suffix(from: vm.agentHistory.index(after: index)))
        } else {
            // The boundary was pruned or was never persisted. Avoid reusing
            // history that the preceding reset excluded.
            vm.agentHistory.removeAll()
        }
        vm.cachedLatestMarker = nil
        vm.usageReportSupersededByCompaction = nil
    }
}

/// Exists only while a Bot programmatic turn owns the provider. Nothing is
/// stored outside the existing session, permission and workspace bindings.
struct IsolatedBotTurn {
    let prompt: ChatMessage
    let handoffId: String?
    let isAssignment: Bool
    let continuation: AsyncStream<BotRuntimeEvent>.Continuation
}

extension AIChatViewModel {
    func finishIsolatedBotTurn(interrupted: Bool, promptID: UUID? = nil) {
        guard let turn = isolatedBotTurn, promptID == nil || turn.prompt.id == promptID else { return }
        let assistant = BotReplyBoundary.response(
            after: turn.prompt.id, in: messages,
            id: { $0.id },
            startsAnotherTurn: { $0.role == .user && !$0.isQueued && !$0.isInternalBridge },
            isAssistant: { $0.role == .assistant && !$0.isInternalBridge }
        )
        let outcome: BotRuntimeEvent
        if userDidCancel {
            outcome = .cancelled
        } else if let error = assistant?.error ?? errorMessage, !error.isEmpty {
            outcome = .failed(error)
        } else if !interrupted, let assistant {
            let text = assistant.blocks.filter { $0.kind == .text }.map(\.content).joined()
            outcome = .completed(finalText: text)
        } else {
            outcome = .failed("Bot turn ended without a response.")
        }
        isolatedBotTurn = nil
        conversationInputs.isDeferred = false
        // A user may type before the assistant placeholder is born. Restore
        // the real send order so the reply cannot follow a private bubble.
        let queued = messages.filter(\.isQueued)
        if !queued.isEmpty {
            let settled = messages.filter { !$0.isQueued }
            for bubble in queued where bubble.queuedPromptId == nil { bubble.isQueued = false }
            messages = settled + queued
        }
        if conversationInputs.hasNewInput || !promptQueue.isEmpty {
            programmaticTurnOrigin = nil
            programmaticSilentTurn = !conversationInputs.hasNewInput && promptQueue.allSatisfy { silentQueuedPromptIds.contains($0.id) }
            botHandoffTurnId = UUID().uuidString
        }
        turn.continuation.yield(outcome)
        turn.continuation.finish()
    }
}
