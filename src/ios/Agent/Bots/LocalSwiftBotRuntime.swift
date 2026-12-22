//
//  LocalSwiftBotRuntime.swift
//  Psyche
//

import Combine
import Foundation

@MainActor
final class LocalSwiftBotRuntime: BotRuntime {
    static let shared = LocalSwiftBotRuntime()

    private init() {}

    var targetKindKey: String { "localIOS" }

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

    /// Drive one turn and stream its lifecycle.
    private func runTurn(
        _ request: BotTurnRequest,
        continuation: AsyncStream<BotRuntimeEvent>.Continuation
    ) async {
        if let bot = BotStore.shared.bot(id: request.botId) {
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

        let baselineCount = vm.messages.count
        let turnId = UUID().uuidString

        let outcome = vm.submitProgrammaticPrompt(
            request.prompt,
            origin: .job(jobId: "bot-\(request.initiator.rawValue)-\(turnId.prefix(8))"),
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

        let queuedPromptId = vm.lastQueuedProgrammaticPromptId(for: outcome)
        let finished = await vm.awaitProgrammaticTurn(queuedPromptId: queuedPromptId)

        guard finished, !Task.isCancelled else {
            continuation.yield(.cancelled)
            continuation.finish()
            return
        }

        let lastAssistant = vm.messages
            .dropFirst(baselineCount)
            .last(where: { $0.role == .assistant && !$0.isInternalBridge })
        let finalText = (lastAssistant?.blocks ?? [])
            .filter { $0.kind == .text }
            .map(\.content)
            .joined()

        let errorText = (vm.errorMessage ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !errorText.isEmpty,
           finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            continuation.yield(.failed(errorText))
        } else {
            continuation.yield(.completed(finalText: finalText))
        }
        continuation.finish()
    }
}
