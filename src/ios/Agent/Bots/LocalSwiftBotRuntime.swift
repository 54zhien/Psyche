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
              session.source == "room" || (session.source == "bot" && !session.isArchivedBotSegment) else {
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
}
