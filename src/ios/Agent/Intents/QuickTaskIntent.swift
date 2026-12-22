import AppIntents
import Foundation
import UserNotifications

/// Predefined tasks that Siri can invoke by name in a single utterance. e.g.
enum QuickTask: String, AppEnum {
    case analyzeSleep
    case healthReport
    case checkWeather
    case morningBriefing
    case checkCalendar
    case takePhoto
    case setAlarm
    case controlHome

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Quick Task")

    static var caseDisplayRepresentations: [QuickTask: DisplayRepresentation] = [
        .analyzeSleep:   DisplayRepresentation(title: "Analyze Sleep", subtitle: "分析睡眠"),
        .healthReport:   DisplayRepresentation(title: "Health Report", subtitle: "健康报告"),
        .checkWeather:   DisplayRepresentation(title: "Check Weather", subtitle: "查看天气"),
        .morningBriefing: DisplayRepresentation(title: "Morning Briefing", subtitle: "早间简报"),
        .checkCalendar:  DisplayRepresentation(title: "Check Calendar", subtitle: "查看日程"),
        .takePhoto:      DisplayRepresentation(title: "Take Photo", subtitle: "拍照"),
        .setAlarm:       DisplayRepresentation(title: "Set Alarm", subtitle: "设置闹钟"),
        .controlHome:    DisplayRepresentation(title: "Control Home", subtitle: "智能家居"),
    ]

    var prompt: String {
        switch self {
        case .analyzeSleep:
            return "Read my recent sleep data (apple-healthkit sleep), analyze sleep quality and generate a report"
        case .healthReport:
            return "Read my health data for today: steps (apple-healthkit steps --today), heart rate (apple-healthkit heart-rate --today), blood oxygen, and generate a daily health report"
        case .checkWeather:
            return "Check today's weather (apple-weather) and give clothing and travel suggestions"
        case .morningBriefing:
            return "Give me a morning briefing for today: first check the weather (apple-weather), then check today's calendar events (apple-calendar), finally search for important news today using the browser, and summarize into a briefing"
        case .checkCalendar:
            return "Check my schedule for today and tomorrow (apple-calendar)"
        case .takePhoto:
            return "Take a photo using the device camera (apple-media camera) and describe what was captured"
        case .setAlarm:
            return "Set an alarm to remind me in 5 minutes"
        case .controlHome:
            return "List the status of my HomeKit smart home devices (apple-homekit list)"
        }
    }
}

/// Runs a predefined quick task - enables single-utterance Siri invocation.
struct QuickTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Quick Task"
    static var description = IntentDescription("Runs a predefined Psyche task like sleep analysis, weather check, or morning briefing.")
    static var openAppWhenRun = false

    @Parameter(title: "Task")
    var task: QuickTask

    @Parameter(title: "Attachments", description: "Images, videos, or files to attach to the task. Accepts output from previous Shortcuts actions (e.g. filtered photos or documents).",
               supportedTypeIdentifiers: ["public.image", "public.movie", "public.data"],
               inputConnectionBehavior: .connectToPreviousIntentResult)
    var files: [IntentFile]?

    @Parameter(title: "Model", description: "Specify a model or model group to use. Leave empty to use the app default.")
    var model: ModelSelectionEntity?

    @Parameter(title: "Wait for Result", description: "When enabled, waits for the AI to finish and returns the full response for use in subsequent actions.", default: false)
    var waitForResult: Bool

    @Parameter(title: "Send Notifications", description: "When enabled, posts a system notification when the task starts and again when it finishes. Turn this off for automations that run silently. The app's global task-notification setting still applies.", default: true)
    var sendCompletionNotification: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<SendPromptResult> & ProvidesDialog {
        BackgroundKeepAliveManager.shared.setup()

        let placeholderSid = "intent-eager:\(UUID().uuidString)"
        let eagerResult = BackgroundKeepAliveManager.shared.armEagerlyForShortcut(
            sessionId: placeholderSid, caller: "QuickTaskIntent")
        defer {
            if eagerResult.armed {
                SessionActivityTracker.shared.setInactive(placeholderSid,
                    source: "QuickTaskIntent.eager.cleanupDefer")
            }
        }
        ShortcutRunTracker.logPerformEntry(
            intent: "QuickTaskIntent",
            sessionId: placeholderSid,
            eagerKeepAliveArmed: eagerResult.armed,
            eagerKeepAliveSkippedReason: eagerResult.skipReason
        )
        let pendingId = ShortcutRunTracker.markPending(
            intent: "QuickTaskIntent",
            sessionId: placeholderSid,
            waitForResult: waitForResult,
            eagerKeepAliveArmed: eagerResult.armed,
            eagerKeepAliveSkippedReason: eagerResult.skipReason
        )

        let vm = ViewModelCache.shared.createDraft()
        vm.sessionSource = "shortcut"
        vm.suppressGeneralCompletionNotification = true
        await MountedFoldersManager.shared.ensureActivated(timeout: 12)
        await vm.ensureSessionReturningId()
        if let realSid = vm.sessionId {
            BackgroundKeepAliveManager.shared.armEagerlyForShortcut(
                sessionId: realSid, caller: "QuickTaskIntent.swap")
            SessionActivityTracker.shared.setInactive(placeholderSid,
                source: "QuickTaskIntent.eager.placeholderSwap")
        }

        if let modelSelection = model, let sid = vm.sessionId {
            let store = ProviderConfigStore.shared
            if let binding = modelSelection.toSessionModelBinding(sessionId: sid, store: store) {
                store.setBinding(binding, for: sid)
            }
        }

        if let intentFiles = files {
            for file in intentFiles {
                let name = SendPromptIntent.resolvedFileName(for: file)
                vm.addDataAttachment(data: file.data, fileName: name)
            }
        }

        vm.send(overrideText: task.prompt)

        let sid = vm.sessionId ?? "unknown"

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

        let taskDisplay = QuickTask.caseDisplayRepresentations[task]
        let taskName: String
        if let res = taskDisplay?.title {
            taskName = String(localized: res)
        } else {
            taskName = "Task"
        }

        if sendCompletionNotification {
            ShortcutNotification.post(
                id: "shortcut-start-\(sid)",
                title: AppLocalized("Psyche: \(taskName)"),
                body: AppLocalized("\(modelName) is working on it…"),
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
                    id: "shortcut-done-\(sid)",
                    title: AppLocalized("Psyche: \(taskName) Done"),
                    body: "\(modelName): \(String(responseText.prefix(200)))",
                    sessionId: sid
                )
            }

            let result = SendPromptResult(
                sessionId: sid,
                modelName: modelName,
                status: "Completed",
                isNewSession: true,
                prompt: task.prompt,
                responseText: responseText
            )
            return .result(value: result, dialog: "\(responseText.prefix(500))")
        }

        let capturedModelName = modelName
        let capturedSid = sid
        let capturedTaskName = taskName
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
                    id: "shortcut-done-\(capturedSid)",
                    title: AppLocalized("Psyche: \(capturedTaskName) Done"),
                    body: "\(capturedModelName): \(summary)",
                    sessionId: capturedSid
                )
            }
        }

        let result = SendPromptResult(
            sessionId: sid,
            modelName: modelName,
            status: "Running",
            isNewSession: true,
            prompt: task.prompt
        )

        return .result(value: result, dialog: IntentDialog(stringLiteral: AppLocalized("\(taskName) started with \(modelName).")))
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$task) in Psyche") {
            \.$files
            \.$model
            \.$waitForResult
            \.$sendCompletionNotification
        }
    }
}
