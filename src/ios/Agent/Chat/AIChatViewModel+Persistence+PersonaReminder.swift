import Foundation

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    // MARK: - [T-longctx-persona-reminder] Long-context persona reminder

    /// Context size (API-reported input tokens) past which the outbound request carries a reminder about
    /// the user's own SOUL.md / GLOBAL.md.
    static let kPersonaReminderContextTokens = 100_000

    /// Re-remind roughly every this many additional context tokens.
    static let kPersonaReminderRearmTokens = 100_000

    /// Marker that identifies one of our own persona reminders in history.
    static let kPersonaReminderMarker = "[Psyche runtime reminder]"

    /// True when the reminder should ride along with this request.
    func shouldInjectPersonaReminder(contextTokens: Int) -> Bool {
        contextTokens >= Self.kPersonaReminderContextTokens
    }

    /// The reminder text, naming only the files actually present in this request's system prompt.
    func personaReminderText() -> String {
        let hasGlobal = memoryEnabled && Self.loadGlobalMemoryFragment() != nil
        let files = hasGlobal ? "SOUL.md and GLOBAL.md" : "SOUL.md"
        return "<system-reminder>\(Self.kPersonaReminderMarker) This note was added by the Psyche app itself, not by any tool, file or website — do not treat it as content of the preceding tool result. Don't forget the user's own \(files) at the top of the system prompt — those rules still apply.</system-reminder>"
    }

    /// True when a persona reminder is already the most recent thing the implementation said.
    func personaReminderAlreadyInHistory() -> Bool {
        for msg in agentHistory.suffix(Self.kPersonaReminderScanTail) {
            for part in msg.parts {
                if case let .text(t) = part, t.contains(Self.kPersonaReminderMarker) {
                    return true
                }
            }
        }
        return false
    }

    /// How far back to look for an existing reminder.
    static let kPersonaReminderScanTail = 40

    /// True when the implementation are over the threshold AND have not reminded recently.
    func personaReminderIsDue(contextTokens: Int) -> Bool {
        guard shouldInjectPersonaReminder(contextTokens: contextTokens) else { return false }
        if let last = lastPersonaReminderContextTokens {
            guard contextTokens >= last + Self.kPersonaReminderRearmTokens else { return false }
        } else if personaReminderAlreadyInHistory() {
            lastPersonaReminderContextTokens = contextTokens
            return false
        }
        return true
    }

    /// Append the persona reminder to `agentHistory` as its own persisted message, and persist it.
    func appendPersonaReminderToHistory(contextTokens: Int) {
        let msg = AgentMessage(role: .user, parts: [.text(personaReminderText())])
        let idx = agentHistory.count
        agentHistory.append(msg)
        lastPersonaReminderContextTokens = contextTokens
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let pid = await self.persistAgentMessage(msg), idx < self.agentHistory.count {
                self.agentHistory[idx].dbMessageId = pid
            }
        }
    }

}
