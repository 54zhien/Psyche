import AppIntents
import Foundation

/// Retries (re-runs) from a specific user message in a session.
@available(iOS 17.0, *)
struct RetryRunIntent: AppIntent {
    static var title: LocalizedStringResource = "Retry Run"
    static var description = IntentDescription("Re-runs the AI agent from a specific user message in a session. Presents a list of user messages to choose from, then retries from that point.")
    static var openAppWhenRun = false

    @Parameter(title: "Session")
    var session: SessionEntity

    @Parameter(title: "Message")
    var message: UserMessageEntity?

    @Parameter(title: "Attachments", description: "Images, videos, or files to replace existing attachments. Accepts output from previous Shortcuts actions. If empty, keeps original attachments.",
               supportedTypeIdentifiers: ["public.image", "public.movie", "public.data"],
               inputConnectionBehavior: .connectToPreviousIntentResult)
    var files: [IntentFile]?

    @Parameter(title: "Wait for Result", description: "When enabled, waits for the AI to finish and returns the full response for use in subsequent actions.", default: false)
    var waitForResult: Bool

    @Parameter(title: "Send Notifications", description: "When enabled, posts a system notification when the task starts and again when it finishes. Turn this off for automations that run silently. The app's global task-notification setting still applies.", default: true)
    var sendCompletionNotification: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<SendPromptResult> & ProvidesDialog {
        BackgroundKeepAliveManager.shared.setup()

        let eagerResult = BackgroundKeepAliveManager.shared.armEagerlyForShortcut(
            sessionId: session.id, caller: "RetryRunIntent")
        ShortcutRunTracker.logPerformEntry(
            intent: "RetryRunIntent",
            sessionId: session.id,
            eagerKeepAliveArmed: eagerResult.armed,
            eagerKeepAliveSkippedReason: eagerResult.skipReason
        )
        let pendingId = ShortcutRunTracker.markPending(
            intent: "RetryRunIntent",
            sessionId: session.id,
            waitForResult: waitForResult,
            eagerKeepAliveArmed: eagerResult.armed,
            eagerKeepAliveSkippedReason: eagerResult.skipReason
        )

        let (vm, isNew) = ViewModelCache.shared.getOrCreate(for: session.id)
        vm.suppressGeneralCompletionNotification = true
        await MountedFoldersManager.shared.ensureActivated(timeout: 12)
        if isNew {
            await vm.loadSession()
        }

        if vm.isProcessing {
            for await processing in vm.$isProcessing.values {
                if !processing { break }
            }
        }

        let userMessages = vm.messages.filter { $0.role == .user }
        guard !userMessages.isEmpty else {
            ShortcutRunTracker.markCompleted(recordId: pendingId, reason: "earlyReturn.noUserMessages")
            if eagerResult.armed {
                SessionActivityTracker.shared.setInactive(session.id,
                    source: "RetryRunIntent.eager.earlyReturnNoUserMessages")
            }
            return .result(
                value: SendPromptResult(sessionId: session.id, modelName: "N/A", status: "Error", isNewSession: false),
                dialog: IntentDialog(stringLiteral: AppLocalized("No user messages found in this session."))
            )
        }

        let sessionTitle = session.displayName
        let entities = userMessages.enumerated().map { idx, msg -> UserMessageEntity in
            let text = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = text.isEmpty ? "(attachment)" : String(text.prefix(80))
            return UserMessageEntity(
                id: "\(session.id):\(idx)",
                sessionId: session.id,
                preview: preview,
                index: idx + 1,
                sessionTitle: sessionTitle
            )
        }

        let chosenEntity: UserMessageEntity
        if let provided = message {
            chosenEntity = provided
        } else if entities.count == 1 {
            chosenEntity = entities[0]
        } else {
            chosenEntity = try await $message.requestDisambiguation(
                among: entities,
                dialog: IntentDialog("Which message do you want to retry from?")
            )
        }

        let targetIdx = chosenEntity.index - 1
        let targetMessage: ChatMessage
        if targetIdx >= 0 && targetIdx < userMessages.count {
            targetMessage = userMessages[targetIdx]
        } else {
            targetMessage = userMessages.last!
        }

        let promptPreview = String(targetMessage.content.prefix(50))

        var replacementAttachments: [InputAttachment]? = nil
        if let intentFiles = files, !intentFiles.isEmpty {
            let countBefore = vm.attachments.count
            for file in intentFiles {
                let name = SendPromptIntent.resolvedFileName(for: file)
                vm.addDataAttachment(data: file.data, fileName: name)
            }
            replacementAttachments = Array(vm.attachments.dropFirst(countBefore))
            vm.attachments.removeSubrange(countBefore...)
        }

        vm.retryFromMessage(targetMessage.id, replacementAttachments: replacementAttachments)

        let sid = vm.sessionId ?? session.id

        var modelName = vm.selectedModel.displayName
        let store = ProviderConfigStore.shared
        if let binding = store.binding(for: sid) {
            switch binding.primarySource {
            case .group(_, let resolvedEntryId):
                if let entry = store.entry(for: resolvedEntryId) {
                    modelName = entry.model.displayName
                }
            case .directEntry(let modelEntryId, _):
                if let entry = store.entry(for: modelEntryId) {
                    modelName = entry.model.displayName
                }
            }
        }

        if sendCompletionNotification {
            ShortcutNotification.post(
                id: "shortcut-retry-\(sid)",
                title: AppLocalized("Psyche: Retrying"),
                body: "\(modelName): \(promptPreview)\(targetMessage.content.count > 50 ? "…" : "")",
                sessionId: sid
            )
        }

        if waitForResult {
            for await processing in vm.$isProcessing.values {
                if !processing { break }
            }

            ShortcutRunTracker.markCompleted(recordId: pendingId, reason: "waitForResult.done")

            let responseText = SendPromptIntent.extractResponseText(from: vm)

            if sendCompletionNotification {
                ShortcutNotification.post(
                    id: "shortcut-retry-done-\(sid)",
                    title: AppLocalized("Psyche: Retry Done"),
                    body: "\(modelName): \(String(responseText.prefix(200)))",
                    sessionId: sid
                )
            }

            let result = SendPromptResult(
                sessionId: sid,
                modelName: modelName,
                status: "Completed",
                isNewSession: false,
                prompt: targetMessage.content,
                responseText: responseText
            )
            return .result(value: result, dialog: "\(responseText.prefix(500))")
        }

        let capturedModelName = modelName
        let capturedSid = sid
        let capturedPendingId = pendingId
        let capturedSendCompletionNotification = sendCompletionNotification
        Task { @MainActor in
            for await processing in vm.$isProcessing.values {
                if !processing { break }
            }

            ShortcutRunTracker.markCompleted(recordId: capturedPendingId, reason: "async.done")

            let summary = String(SendPromptIntent.extractResponseText(from: vm).prefix(200))

            if capturedSendCompletionNotification {
                ShortcutNotification.post(
                    id: "shortcut-retry-done-\(capturedSid)",
                    title: AppLocalized("Psyche: Retry Done"),
                    body: "\(capturedModelName): \(summary)",
                    sessionId: capturedSid
                )
            }
        }

        let result = SendPromptResult(
            sessionId: sid,
            modelName: modelName,
            status: "Retrying",
            isNewSession: false,
            prompt: targetMessage.content
        )

        let elidedPreview = promptPreview + (targetMessage.content.count > 50 ? "…" : "")
        return .result(value: result, dialog: IntentDialog(stringLiteral: AppLocalized("Retrying from message: \(elidedPreview)")))
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Retry \(\.$session) from \(\.$message)") {
            \.$files
            \.$waitForResult
            \.$sendCompletionNotification
        }
    }
}
