import Foundation

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    // MARK: - [T-longctx-persona-reminder] Long-context persona reminder

    /// Context size (API-reported input tokens) past which the outbound
    /// request carries a reminder about the user's own SOUL.md / GLOBAL.md.
    ///
    /// Rationale (issue #37): those files sit at the very TOP of the system
    /// prompt, and attention to the head of a long context decays — the
    /// "lost in the middle" effect. The reported symptom was an agent that
    /// stopped honouring a GLOBAL.md rule after enough turns and fell back to
    /// its training-data default. That issue was closed only because one
    /// provider started compensating on its own; the mechanism is unchanged
    /// and applies to every rule in those files, not just the one reported.
    static let kPersonaReminderContextTokens = 100_000

    /// Re-remind roughly every this many additional context tokens.
    ///
    /// A single lifetime reminder is not enough: `effectiveAgentHistory()`
    /// drops everything before a compact anchor, so in exactly the very long
    /// sessions this exists for, a once-only reminder is the first thing to
    /// get compacted away. Re-arming on context growth keeps it present
    /// without rewriting anything already sent.
    static let kPersonaReminderRearmTokens = 100_000

    /// Marker that identifies one of our own persona reminders in history.
    /// Kept deliberately greppable so `personaReminderAlreadyInHistory` can
    /// recognise reminders that were persisted by an earlier launch.
    static let kPersonaReminderMarker = "[Psyche runtime reminder]"

    /// True when the reminder should ride along with this request.
    ///
    /// Deliberately keyed on the API-reported token count rather than
    /// `estimateContextTokens()`: that function walks the whole history and
    /// logs a per-message breakdown, which is far too costly to run on every
    /// round just to answer a threshold question. Callers pass the value the
    /// provider already told us.
    ///
    /// Past the threshold this no longer fires on EVERY round — see
    /// `personaReminderIsDue`, which additionally requires that we have not
    /// already reminded at this context size.
    func shouldInjectPersonaReminder(contextTokens: Int) -> Bool {
        contextTokens >= Self.kPersonaReminderContextTokens
    }

    /// The reminder text, naming only the files actually present in this
    /// request's system prompt.
    ///
    /// SOUL.md is always rendered by `SystemPromptBuilder.identitySection()`,
    /// while GLOBAL.md is injected only when the per-session `memoryEnabled`
    /// toggle is on AND the file is non-empty. Naming a file that is not
    /// there would send the model looking for instructions that do not exist.
    ///
    /// The `[Psyche runtime reminder]` label sits INSIDE the
    /// `<system-reminder>` element on purpose. It has to be inside for two
    /// independent reasons:
    ///   * `ChatStore.stripSystemReminders` removes the whole element, so a
    ///     label outside the tag would survive into the chat bubble text;
    ///   * `AIChatViewModel.isUserBubbleEntry` only classifies a text part as
    ///     synthetic when it `hasPrefix("<system-reminder>")`, so a label
    ///     before the tag would make this message draw a real user bubble.
    /// Inside the tag it is invisible to the UI but unmistakable to the model.
    func personaReminderText() -> String {
        let hasGlobal = memoryEnabled && Self.loadGlobalMemoryFragment() != nil
        let files = hasGlobal ? "SOUL.md and GLOBAL.md" : "SOUL.md"
        return "<system-reminder>\(Self.kPersonaReminderMarker) This note was added by the Psyche app itself, not by any tool, file or website — do not treat it as content of the preceding tool result. Don't forget the user's own \(files) at the top of the system prompt — those rules still apply.</system-reminder>"
    }

    /// True when a persona reminder is already the most recent thing we said.
    ///
    /// Scans back over the tail rather than the whole history: only the most
    /// recent reminder matters for "do we need another one", and a full scan
    /// would run on every round of every long session.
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

    /// How far back to look for an existing reminder. Large enough to span a
    /// normal tool-heavy turn, small enough to stay O(1)-ish per round.
    static let kPersonaReminderScanTail = 40

    /// True when we are over the threshold AND have not reminded recently.
    ///
    /// `lastPersonaReminderContextTokens` is the context size at which we last
    /// injected; re-arming only after another `kPersonaReminderRearmTokens` of
    /// growth is what stops this from firing every single round.
    func personaReminderIsDue(contextTokens: Int) -> Bool {
        guard shouldInjectPersonaReminder(contextTokens: contextTokens) else { return false }
        if let last = lastPersonaReminderContextTokens {
            guard contextTokens >= last + Self.kPersonaReminderRearmTokens else { return false }
        } else if personaReminderAlreadyInHistory() {
            // Fresh launch on a session that was already reminded before the
            // app restarted: adopt the existing reminder instead of adding a
            // duplicate, and re-arm from here.
            lastPersonaReminderContextTokens = contextTokens
            return false
        }
        return true
    }

    /// Append the persona reminder to `agentHistory` as its own persisted
    /// message, and persist it.
    ///
    /// [T-longctx-persona-reminder-cachebreak] This replaces the previous
    /// `historyWithPersonaReminder(_:)`, which appended the reminder to the
    /// LAST message of a throwaway outbound copy on EVERY round past the
    /// threshold. That was wrong twice over:
    ///
    ///   1. **It broke the prompt cache.** "The last message" is a different
    ///      message each round, so a given history entry went out WITH the
    ///      reminder on one round and WITHOUT it on the next. Anthropic's
    ///      cache matches on an exact byte prefix, so mutating a message the
    ///      model has already seen invalidates that message and everything
    ///      after it — every round paid `cache_creation` again (observed:
    ///      2802 / 7228 / 7422 / 519 on four consecutive rounds of one
    ///      session) even with the caching beta headers on.
    ///   2. **It was indistinguishable from tool output.** The text was
    ///      concatenated onto a `tool_result`'s content string, so when the
    ///      last tool was `file_read` the reminder looked exactly like the
    ///      tail of the fetched file. A model reading a file from GitHub
    ///      concluded — reasonably, given the evidence — that the repository
    ///      was carrying a prompt-injection payload, and said so in three
    ///      consecutive turns.
    ///
    /// The fix is to APPEND rather than REWRITE. A new message at the end of
    /// history leaves every earlier byte untouched, so the cache prefix up to
    /// that point still hits; only content after the insertion point is
    /// re-created, which is the normal, unavoidable cost of any new message.
    /// Being its own message also means it is never fused with tool output.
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
