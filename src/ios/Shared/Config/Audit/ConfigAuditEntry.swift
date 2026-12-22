import Foundation

/// Who initiated the change.
enum ConfigAuditActor: String, Codable {
    /// LLM agent invoked `psyche-config <topic> set …`.
    case agent
    /// User interacted with a Settings UI control directly.
    case user
    /// Agent invoked `psyche-config audit revert <id>`.
    case agentRevert = "agent-revert"
    /// User tapped Revert in Logs → Config Changes.
    case userRevert = "user-revert"
}

/// Final disposition of a config-change attempt.
enum ConfigAuditStatus: String, Codable {
    /// Confirmed by user, value written successfully.
    case applied
    /// User tapped Cancel in the confirmation sheet.
    case rejected
    /// Confirmation sheet timed out (30 s default).
    case timeout
    /// A later revert undid this entry.
    case reverted
}

/// One row in the rolling audit log.
struct ConfigAuditEntry: Identifiable, Codable, Hashable {
    let id: String
    let at: Date
    let actor: ConfigAuditActor
    /// Active session id at the time of the agent call.
    let sessionId: String?
    /// Top-level scope, e.g. `appearance`, `models`, `groups`.
    let scope: String
    /// Human-readable dot path of the affected field, e.g. `appearance.theme` or
    /// `models.<uuid>.maxOutputTokens`.
    let key: String
    /// JSON-encoded prior value.
    let oldValueJSON: String
    /// JSON-encoded new value.
    let newValueJSON: String
    /// When the user acted on the confirmation sheet.
    let confirmedAt: Date?
    var status: ConfigAuditStatus
    /// If this entry IS a revert, points back at the audit id it undid.
    let revertOf: String?
    /// Caller-supplied description (`psyche-config set --caption "..."`), shown alongside the row in the
    /// Logs UI to make the agent's intent scannable.
    let caption: String?
    /// Human-readable description rendered when the change was requested (names frozen at that moment).
    let readable: ReadableSummary?
}
