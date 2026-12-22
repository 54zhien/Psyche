import AppIntents
import Foundation
import UIKit
import UniformTypeIdentifiers
import UserNotifications

/// Sends a prompt to the Psyche AI agent and returns immediately with structured session info.
struct SendPromptIntent: AppIntent {
    static var title: LocalizedStringResource = "Send Prompt"
    static var description = IntentDescription("Sends a prompt to the Psyche AI agent. Returns session info immediately while the task runs in the background.")
    static var openAppWhenRun = false

    @Parameter(title: "Prompt",
               requestValueDialog: "What would you like to ask Psyche?",
               inputConnectionBehavior: .connectToPreviousIntentResult)
    var prompt: String

    @Parameter(title: "Attachments", description: "Images, videos, or files to attach to the prompt. Accepts output from previous Shortcuts actions (e.g. filtered photos or documents).",
               supportedTypeIdentifiers: ["public.image", "public.movie", "public.data"],
               inputConnectionBehavior: .connectToPreviousIntentResult)
    var files: [IntentFile]?

    @Parameter(title: "Session", description: "Existing session to continue. Leave empty for a new session.")
    var session: SessionEntity?

    @Parameter(title: "Model", description: "Specify a model or model group to use. Leave empty to use the app default.")
    var model: ModelSelectionEntity?

    @Parameter(title: "Wait for Result", description: "When enabled, waits for the AI to finish and returns the full response. Use this to chain the result into subsequent Shortcuts actions.", default: false)
    var waitForResult: Bool

    @Parameter(title: "Send Notifications", description: "When enabled, posts a system notification when the task starts and again when it finishes. Turn this off for automations that run silently. The app's global task-notification setting still applies.", default: true)
    var sendCompletionNotification: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<SendPromptResult> & ProvidesDialog {
        BackgroundKeepAliveManager.shared.setup()

        let placeholderSid: String? = (session == nil) ? "intent-eager:\(UUID().uuidString)" : nil
        let eagerInitialSid = session?.id ?? placeholderSid ?? ""
        var eagerArmed = false
        var eagerSkipReason: String? = nil
        if !eagerInitialSid.isEmpty {
            let r = BackgroundKeepAliveManager.shared.armEagerlyForShortcut(
                sessionId: eagerInitialSid, caller: "SendPromptIntent")
            eagerArmed = r.armed
            eagerSkipReason = r.skipReason
        }
        defer {
            if let placeholder = placeholderSid, eagerArmed {
                SessionActivityTracker.shared.setInactive(placeholder,
                    source: "SendPromptIntent.eager.cleanupDefer")
            }
        }
        let diagSessionId = eagerInitialSid.isEmpty ? "unknown" : eagerInitialSid
        ShortcutRunTracker.logPerformEntry(
            intent: "SendPromptIntent",
            sessionId: diagSessionId,
            eagerKeepAliveArmed: eagerArmed,
            eagerKeepAliveSkippedReason: eagerSkipReason
        )
        let pendingId = ShortcutRunTracker.markPending(
            intent: "SendPromptIntent",
            sessionId: diagSessionId,
            waitForResult: waitForResult,
            eagerKeepAliveArmed: eagerArmed,
            eagerKeepAliveSkippedReason: eagerSkipReason
        )

        let vm: AIChatViewModel
        let isNewSession: Bool
        await MountedFoldersManager.shared.ensureActivated(timeout: 12)
        if let session = session {
            let (cached, _) = ViewModelCache.shared.getOrCreate(for: session.id)
            vm = cached
            await vm.loadSession()
            isNewSession = false
        } else {
            vm = ViewModelCache.shared.createDraft()
            isNewSession = true
        }

        vm.suppressGeneralCompletionNotification = true

        if isNewSession {
            vm.sessionSource = "shortcut"
            await vm.ensureSessionReturningId()
            if let placeholder = placeholderSid, let realSid = vm.sessionId {
                BackgroundKeepAliveManager.shared.armEagerlyForShortcut(
                    sessionId: realSid, caller: "SendPromptIntent.swap")
                SessionActivityTracker.shared.setInactive(placeholder,
                    source: "SendPromptIntent.eager.placeholderSwap")
            }
        }

        if let modelSelection = model, let sid = vm.sessionId {
            let store = ProviderConfigStore.shared
            if let binding = modelSelection.toSessionModelBinding(sessionId: sid, store: store) {
                store.setBinding(binding, for: sid)
            }
        }

        if let intentFiles = files {
            for file in intentFiles {
                let name = Self.resolvedFileName(for: file)
                vm.addDataAttachment(data: file.data, fileName: name)
            }
        }

        let submitOutcome = vm.submitProgrammaticPrompt(prompt, origin: .shortcut, silent: true)

        let sid = vm.sessionId ?? "unknown"
        let queuedPromptId = vm.lastQueuedProgrammaticPromptId(for: submitOutcome)

        if case .rejected(let reason) = submitOutcome {
            ShortcutRunTracker.markCompleted(recordId: pendingId, reason: "rejected.\(reason)")
            let rejected = SendPromptResult(
                sessionId: sid,
                modelName: vm.selectedModel.displayName,
                status: "Rejected",
                isNewSession: isNewSession,
                prompt: prompt,
                responseText: reason
            )
            return .result(value: rejected, dialog: IntentDialog(stringLiteral: AppLocalized("Psyche could not accept the prompt (\(reason)).")))
        }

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
                id: "shortcut-start-\(sid)",
                title: AppLocalized("Psyche Task Started"),
                body: "\(modelName): \(promptPreview)\(prompt.count > 50 ? "…" : "")",
                sessionId: sid
            )
        }

        if waitForResult {
            let finished = await vm.awaitProgrammaticTurn(queuedPromptId: queuedPromptId)

            ShortcutRunTracker.markCompleted(recordId: pendingId,
                                             reason: finished ? "waitForResult.done" : "waitForResult.cancelled")

            guard finished else {
                let partial = SendPromptResult(
                    sessionId: sid,
                    modelName: modelName,
                    status: "Running",
                    isNewSession: isNewSession,
                    prompt: prompt,
                    responseText: Self.extractResponseText(from: vm)
                )
                return .result(value: partial, dialog: IntentDialog(stringLiteral: AppLocalized("Psyche is still working on it. I'll notify you when it's done.")))
            }

            let responseText = Self.extractResponseText(from: vm)

            if sendCompletionNotification {
                ShortcutNotification.post(
                    id: "shortcut-done-\(sid)",
                    title: AppLocalized("Psyche Task Completed"),
                    body: "\(modelName): \(String(responseText.prefix(200)))",
                    sessionId: sid
                )
            }

            let result = SendPromptResult(
                sessionId: sid,
                modelName: modelName,
                status: "Completed",
                isNewSession: isNewSession,
                prompt: prompt,
                responseText: responseText
            )
            return .result(value: result, dialog: "\(responseText.prefix(500))")
        }

        let capturedModelName = modelName
        let capturedSid = sid
        let capturedPendingId = pendingId
        let capturedSendCompletionNotification = sendCompletionNotification
        let capturedQueuedPromptId = queuedPromptId
        Task { @MainActor in
            let finished = await vm.awaitProgrammaticTurn(queuedPromptId: capturedQueuedPromptId)

            ShortcutRunTracker.markCompleted(recordId: capturedPendingId,
                                             reason: finished ? "async.done" : "async.cancelled")
            guard finished else { return }

            let summary = String(Self.extractResponseText(from: vm).prefix(200))

            if capturedSendCompletionNotification {
                ShortcutNotification.post(
                    id: "shortcut-done-\(capturedSid)",
                    title: AppLocalized("Psyche Task Completed"),
                    body: "\(capturedModelName): \(summary)",
                    sessionId: capturedSid
                )
            }
        }

        let result = SendPromptResult(
            sessionId: sid,
            modelName: modelName,
            status: submitOutcome == .queued ? "Queued" : "Running",
            isNewSession: isNewSession,
            prompt: prompt
        )

        return .result(value: result, dialog: IntentDialog(stringLiteral: AppLocalized("Task started with \(modelName). I'll notify you when it's done.")))
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Send \(\.$prompt) to Psyche") {
            \.$files
            \.$session
            \.$model
            \.$waitForResult
            \.$sendCompletionNotification
        }
    }

    /// Ensures the IntentFile has a usable filename with a correct extension.
    static func resolvedFileName(for file: IntentFile) -> String {
        let name = file.filename
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty { return name }
        if let type = file.type,
           let preferred = type.preferredFilenameExtension {
            return "\(name).\(preferred)"
        }
        return name
    }

    /// Extracts the full response text from the last assistant message in the VM.
    @MainActor
    static func extractResponseText(from vm: AIChatViewModel) -> String {
        guard let lastAssistant = vm.messages.last(where: { $0.role == .assistant && !$0.isInternalBridge }) else {
            return "No response."
        }
        let textBlocks = lastAssistant.blocks
            .filter { $0.kind == .text }
            .map { $0.content }
        let text = textBlocks.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Task completed." : text
    }
}

/// Helper for posting local notifications from Shortcuts intents.
enum ShortcutNotification {
    /// Category ID for shortcut task notifications - enables tap-to-open-session.
    static let categoryId = "SHORTCUT_TASK"

    static func post(id: String, title: String, body: String, sessionId: String) {
        guard UserDefaults.standard.object(forKey: "backgroundNotificationsEnabled") == nil
                || UserDefaults.standard.bool(forKey: "backgroundNotificationsEnabled") else { return }

        let center = UNUserNotificationCenter.current()

        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }

        let category = UNNotificationCategory(
            identifier: categoryId,
            actions: [],
            intentIdentifiers: []
        )
        NotificationCategoryCenter.shared.register([category])

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = categoryId
        content.userInfo = ["sessionId": sessionId]

        Task { @MainActor in
            content.badge = NSNumber(value: BackgroundKeepAliveManager.shared.noteUnseenNotification())
            let request = UNNotificationRequest(
                identifier: id,
                content: content,
                trigger: nil
            )
            center.add(request)
        }
    }
}

/// Cold-launch handoff for a notification-tap navigation.
@MainActor
final class NotificationNavigationStore {
    static let shared = NotificationNavigationStore()

    private var pendingSessionId: String?
    private var pendingSetAt: Date?
    private var handledAt: Date?

    /// Buffer a tap target (called from didReceive before posting the event).
    func setPending(_ sessionId: String) {
        pendingSessionId = sessionId
        pendingSetAt = Date()
    }

    /// One-shot consume for the cold-launch path.
    func takePending() -> String? {
        defer { pendingSessionId = nil; pendingSetAt = nil }
        guard let sid = pendingSessionId,
              let t = pendingSetAt,
              Date().timeIntervalSince(t) < 30 else { return nil }
        return sid
    }

    /// Warm path: `.onReceive` navigated directly - drop the buffered copy so a later launch cannot replay
    /// it.
    func markHandled() {
        pendingSessionId = nil
        pendingSetAt = nil
        handledAt = Date()
    }

    /// True when a notification navigation happened moments ago - the launch-screen logic must not override
    /// it.
    var handledRecently: Bool {
        guard let t = handledAt else { return false }
        return Date().timeIntervalSince(t) < 10
    }
}

/// Handles notification tap → navigates to the session.
final class ShortcutNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ShortcutNotificationDelegate()

    /// Call once at app startup to register as delegate.
    func register() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Called when user taps the notification (app in foreground or background).
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if userInfo["userAskRequestId"] != nil {
            let bgTask = UIApplication.shared.beginBackgroundTask(withName: "user-ask-answer")
            Task { @MainActor in
                let outcome = UserAskCenter.shared.handleNotificationResponse(response)
                if outcome == .openApp { Self.openSession(from: userInfo) }
                completionHandler()
                DispatchQueue.main.asyncAfter(deadline: .now() + 25) {
                    if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask) }
                }
            }
            return
        }
        Self.openSession(from: userInfo)
        completionHandler()
    }

    private static func openSession(from userInfo: [AnyHashable: Any]) {
        if let sessionId = userInfo["sessionId"] as? String, !sessionId.isEmpty {
            DispatchQueue.main.async {
                NotificationNavigationStore.shared.setPending(sessionId)
                NotificationCenter.default.post(
                    name: .openSessionFromIntent,
                    object: nil,
                    userInfo: ["sessionId": sessionId]
                )
                if let childId = userInfo["childSessionId"] as? String, !childId.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        NotificationCenter.default.post(
                            name: .openHelperSheet, object: nil,
                            userInfo: ["childSessionId": childId, "title": "", "parentSessionId": sessionId])
                    }
                }
            }
        }
    }

    /// Show notification even when app is in foreground.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.content.userInfo["userAskRequestId"] != nil {
            DispatchQueue.main.async {
                let away = MainActor.assumeIsolated { BackgroundKeepAliveManager.shared.userIsAway }
                completionHandler(away ? [.banner, .sound] : [])
            }
            return
        }
        completionHandler([.banner, .sound])
    }
}
