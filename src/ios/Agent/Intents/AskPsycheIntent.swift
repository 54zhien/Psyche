import AppIntents
import Foundation

private let logger = AppLogger(category: "AskPsycheIntent")

/// Siri-facing "ask Psyche" entry point.
struct AskPsycheIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Psyche"
    static var description = IntentDescription("Opens Psyche, sends your prompt, and shows the conversation. Starts a new session, or continues an existing one when you pick a session.")

    static var openAppWhenRun = true

    @Parameter(title: "Prompt", requestValueDialog: "What would you like to ask Psyche?")
    var prompt: String

    @Parameter(title: "Session", description: "Existing session to continue. Leave empty to start a new session.")
    var session: SessionEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        BackgroundKeepAliveManager.shared.setup()
        let placeholderSid: String? = (session == nil) ? "intent-eager:\(UUID().uuidString)" : nil
        let eagerInitialSid = session?.id ?? placeholderSid ?? ""
        var eagerArmed = false
        if !eagerInitialSid.isEmpty {
            eagerArmed = BackgroundKeepAliveManager.shared.armEagerlyForShortcut(
                sessionId: eagerInitialSid, caller: "AskPsycheIntent").armed
        }
        defer {
            if let placeholder = placeholderSid, eagerArmed {
                SessionActivityTracker.shared.setInactive(placeholder,
                    source: "AskPsycheIntent.eager.cleanupDefer")
            }
        }

        let vm: AIChatViewModel
        if let session = session {
            let (cached, _) = ViewModelCache.shared.getOrCreate(for: session.id)
            vm = cached
            await vm.loadSession()
        } else {
            vm = ViewModelCache.shared.createDraft()
            vm.sessionSource = "siri"
            await vm.ensureSessionReturningId()
            if let placeholder = placeholderSid, let realSid = vm.sessionId {
                BackgroundKeepAliveManager.shared.armEagerlyForShortcut(
                    sessionId: realSid, caller: "AskPsycheIntent.swap")
                SessionActivityTracker.shared.setInactive(placeholder,
                    source: "AskPsycheIntent.eager.placeholderSwap")
            }
        }

        if vm.isProcessing {
            for await processing in vm.$isProcessing.values where !processing { break }
        }

        vm.send(overrideText: prompt)

        let sid = vm.sessionId ?? session?.id ?? ""
        logger.info("AskPsyche send sid=\(sid.prefix(8)) new=\(session == nil)")

        if !sid.isEmpty {
            NotificationNavigationStore.shared.setPending(sid)
            NotificationCenter.default.post(
                name: .openSessionFromIntent,
                object: nil,
                userInfo: ["sessionId": sid]
            )
        }

        return .result(dialog: "On it — opening Psyche.")
    }
}
