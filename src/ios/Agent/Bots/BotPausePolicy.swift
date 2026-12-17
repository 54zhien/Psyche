//
//  BotPausePolicy.swift
//  Psyche - per-Bot pause state and gates
//
//  Foundation-only pure policy mirroring upstream docs/pausing-bots.md:
//  a paused Bot takes no new work:
//  - routines/webhooks are skipped quietly;
//  - a room skips the paused member and continues for everyone else;
//  - a direct message is refused with a line explaining it is paused and how
//    to resume;
//  - a handoff is told the Bot is paused;
//  - API/headless callers get 409 `bot_held`;
//  - running conversations/routines stop immediately when pause begins;
//  - conversations, memory, settings, and routines are retained; resuming
//    makes the Bot pick up again.
//

import Foundation

enum BotPauseGate: String, Codable, Equatable, Hashable, Sendable {
    case routine
    case handoff
    case message
    case roomMember
    case api
}

enum BotPauseReason: String, Codable, Equatable, Hashable, Sendable {
    case paused = "bot_paused"
}

enum BotPauseDecision: Equatable, Hashable, Sendable {
    case allowed
    /// Quietly skip the work without delivering a message to the person.
    case skipped(BotPauseReason)
    /// Refuse the request and tell the caller why.
    case refused(BotPauseReason)

    var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }

    var reason: BotPauseReason? {
        switch self {
        case .allowed: return nil
        case .skipped(let reason), .refused(let reason): return reason
        }
    }
}

struct BotPauseAPIResponse: Equatable, Hashable, Sendable {
    let httpStatus: Int
    let code: String
    let message: String
}

enum BotPausePolicy {
    /// API error code for a paused Bot (upstream `bot_held`).
    static let apiHeldCode = "bot_held"
    /// Direct-message line: says paused + how to resume.
    static let pausedMessage = "This Bot is paused. Resume it in the Bot editor to send a message or start work."
    /// Handoff refusal reason.
    static let handoffRefusalMessage = "This Bot is paused, so it cannot accept handoffs until it is resumed."
    /// Quiet routine/webhook skip reason (for logs, not user delivery).
    static let routineSkipReason = "Bot is paused; routine run skipped."

    // MARK: - State helpers

    static func isPaused(_ profile: BotProfile) -> Bool {
        profile.pausedAt != nil
    }

    static func isPaused(at pausedAt: Date?) -> Bool {
        pausedAt != nil
    }

    /// Idempotently pauses a profile, preserving the original pause timestamp.
    /// Returns true when this call actually changed the profile.
    @discardableResult
    static func pause(_ profile: inout BotProfile, at date: Date = Date()) -> Bool {
        guard profile.pausedAt == nil else { return false }
        profile.pausedAt = date
        return true
    }

    /// Clears the pause timestamp. Returns true when the profile was paused.
    @discardableResult
    static func resume(_ profile: inout BotProfile) -> Bool {
        guard profile.pausedAt != nil else { return false }
        profile.pausedAt = nil
        return true
    }

    /// Value for a toggle/edit path: pausing keeps an existing pause date;
    /// resuming always clears it.
    static func pausedAt(
        afterSetting paused: Bool,
        existing: Date?,
        at now: Date = Date()
    ) -> Date? {
        if paused { return existing ?? now }
        return nil
    }

    /// Assigning a pause must stop running work immediately. Resuming does not.
    static func shouldStopRunningWork(wasPaused: Bool, isPaused: Bool) -> Bool {
        !wasPaused && isPaused
    }

    static func shouldStopRunningWork(previous: BotProfile, updated: BotProfile) -> Bool {
        shouldStopRunningWork(wasPaused: previous.isPaused, isPaused: updated.isPaused)
    }

    // MARK: - Gates

    static func evaluate(_ gate: BotPauseGate, profile: BotProfile) -> BotPauseDecision {
        guard isPaused(profile) else { return .allowed }
        switch gate {
        case .routine, .roomMember:
            return .skipped(.paused)
        case .handoff, .message, .api:
            return .refused(.paused)
        }
    }

    static func canFireRoutine(_ profile: BotProfile) -> BotPauseDecision {
        evaluate(.routine, profile: profile)
    }

    static func canStartHandoff(_ profile: BotProfile) -> BotPauseDecision {
        evaluate(.handoff, profile: profile)
    }

    static func canAcceptMessage(_ profile: BotProfile) -> BotPauseDecision {
        evaluate(.message, profile: profile)
    }

    static func canRunRoomMember(_ profile: BotProfile) -> BotPauseDecision {
        evaluate(.roomMember, profile: profile)
    }

    static func canServeAPI(_ profile: BotProfile) -> BotPauseDecision {
        evaluate(.api, profile: profile)
    }

    /// User-facing text for a refused direct message or handoff; nil when the
    /// gate allowed the action.
    static func refusalMessage(for decision: BotPauseDecision, gate: BotPauseGate) -> String? {
        guard case .refused = decision else { return nil }
        switch gate {
        case .handoff:
            return handoffRefusalMessage
        case .message, .api:
            return pausedMessage
        case .routine, .roomMember:
            return nil
        }
    }

    /// Non-nil only when a headless/API request must answer 409 `bot_held`.
    static func apiResponse(for profile: BotProfile) -> BotPauseAPIResponse? {
        guard case .refused = canServeAPI(profile) else { return nil }
        return BotPauseAPIResponse(httpStatus: 409, code: apiHeldCode, message: pausedMessage)
    }
}
