import AppIntents
import Foundation
import UniformTypeIdentifiers

private let logger = AppLogger(category: "FollowUpIntent")

/// Sends a follow-up prompt to an existing session, continuing the conversation.
struct FollowUpSessionIntent: AppIntent {
    static var title: LocalizedStringResource = "Follow Up Session"
    static var description = IntentDescription("Sends a follow-up prompt to an existing Psyche session, continuing the conversation with the AI agent.")
    static var openAppWhenRun = false

    @Parameter(title: "Session")
    var session: SessionEntity

    @Parameter(title: "Prompt", requestValueDialog: "What follow-up would you like to send?")
    var prompt: String

    @Parameter(title: "Attachments", description: "Images, videos, or files to attach to the prompt. Accepts output from previous Shortcuts actions (e.g. filtered photos or documents).",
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
            sessionId: session.id, caller: "FollowUpSessionIntent")
        ShortcutRunTracker.logPerformEntry(
            intent: "FollowUpSessionIntent",
            sessionId: session.id,
            eagerKeepAliveArmed: eagerResult.armed,
            eagerKeepAliveSkippedReason: eagerResult.skipReason
        )
        let pendingId = ShortcutRunTracker.markPending(
            intent: "FollowUpSessionIntent",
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

        logger.info("📎 FollowUp files param: \(files == nil ? "nil" : "\(files!.count) files")")
        if let intentFiles = files {
            for (i, file) in intentFiles.enumerated() {
                let name = SendPromptIntent.resolvedFileName(for: file)
                let dataSize = file.data.count
                logger.info("📎 FollowUp file[\(i)]: name=\(name) dataSize=\(dataSize) type=\(file.type?.identifier ?? "nil")")
                vm.addDataAttachment(data: file.data, fileName: name)
            }
        }
        logger.info("📎 FollowUp vm.attachments after add: \(vm.attachments.count)")

        vm.send(overrideText: prompt)
        logger.info("📎 FollowUp send() called, isProcessing=\(vm.isProcessing)")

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
            let promptPreview = String(prompt.prefix(50))
            ShortcutNotification.post(
                id: "shortcut-followup-\(sid)",
                title: AppLocalized("Psyche: Follow-up Sent"),
                body: "\(modelName): \(promptPreview)\(prompt.count > 50 ? "…" : "")",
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
                    id: "shortcut-followup-done-\(sid)",
                    title: AppLocalized("Psyche: Follow-up Done"),
                    body: "\(modelName): \(String(responseText.prefix(200)))",
                    sessionId: sid
                )
            }

            let result = SendPromptResult(
                sessionId: sid,
                modelName: modelName,
                status: "Completed",
                isNewSession: false,
                prompt: prompt,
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
                    id: "shortcut-followup-done-\(capturedSid)",
                    title: AppLocalized("Psyche: Follow-up Done"),
                    body: "\(capturedModelName): \(summary)",
                    sessionId: capturedSid
                )
            }
        }

        let result = SendPromptResult(
            sessionId: sid,
            modelName: modelName,
            status: "Running",
            isNewSession: false,
            prompt: prompt
        )

        return .result(value: result, dialog: IntentDialog(stringLiteral: AppLocalized("Follow-up sent to \(session.displayName) with \(modelName).")))
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Send \(\.$prompt) to \(\.$session)") {
            \.$files
            \.$waitForResult
            \.$sendCompletionNotification
        }
    }
}
