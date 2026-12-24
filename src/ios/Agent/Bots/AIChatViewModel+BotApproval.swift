//
//  AIChatViewModel+BotApproval.swift
//  Psyche - runtime gate and glue for per-Bot tool approval
//
//  `BotApprovalPolicy` is the pure classifier; this file is the execution-time
//  gate that turns its `.ask` into a real pause, its `.deny` into a refusal,
//  and `.allow` into normal execution. Called from
//  `executeSingleToolUse` right after `botPolicyDenial` and before any tool
//  side effect, so it covers every tool in the organized path.
//
//  Lives in Agent/Bots (file-system synchronized Xcode group) alongside
//  `AIChatViewModel+BotExtraTools.swift` so no pbxproj edit is needed.
//

import Foundation

/// Outcome of the async Bot approval gate in `executeSingleToolUse`.
enum BotApprovalGateResult {
    /// Execute the tool normally.
    case proceed
    /// Refuse the call without executing it. `uiMessage` is what the tool
    /// block shows, `modelMessage` is the tool_result content handed to the
    /// model, and `logReason` is a short tag for logs.
    case denied(uiMessage: String, modelMessage: String, logReason: String)
    /// Abandon the call because the run was stopped while waiting (or before
    /// waiting). `content` is the synthetic tool result for the transcript.
    case cancelled(content: String)
}

private let botApprovalGateLogger = AppLogger(category: "BotApproval")

extension AIChatViewModel {

    // MARK: - Context

    /// Policy context for the owning Bot: its own workspace directory is the
    /// only root trusted for safe-read auto-approval. `ownFilesRead` stays
    /// false, so a file read has to prove its path is inside that root rather
    /// than being allowed wholesale.
    nonisolated static func botApprovalContext(for profile: BotProfile) -> BotApprovalContext {
        guard BotDirectoryLayout.isValidBotId(profile.id) else {
            return BotApprovalContext()
        }
        let workspaceRoot = BotDirectoryLayout.workspaceDir(for: profile.id)
            .standardizedFileURL
            .path
        return BotApprovalContext(
            ownFilesRead: false,
            workspaceRoots: [workspaceRoot],
            requiresExplicitApproval: false
        )
    }

    /// Session the approval banner is shown under. A helper (sub-agent /
    /// scheduled child) runs in a hidden child session that inherits its
    /// parent's Bot policy, so its request must surface on the parent
    /// conversation the human is actually looking at.
    var botApprovalSurfaceSessionId: String? {
        helperConfig?.parentSessionId ?? sessionId
    }

    // MARK: - Gate

    /// Async approval gate for one tool call.
    ///
    /// - Non-Bot (legacy) sessions return `.proceed` immediately, so existing
    ///   behaviour is unchanged.
    /// - `.allow` returns `.proceed`.
    /// - `.deny` returns a refusal without touching the tool.
    /// - `.ask` with reason `.asksPerson` returns `.proceed`: `user_ask` and
    ///   its aliases already pause on their own UserAskCenter card, and
    ///   stacking a second "may I ask?" prompt in front of a question is
    ///   never what the person wants.
    /// - Every other `.ask` suspends in `BotApprovalCenter` until the human
    ///   taps Allow / Deny, or until the wait is cancelled (Stop / task
    ///   cancellation / a live Bot profile edit).
    func botApprovalGate(
        toolName: String,
        args: [String: Any],
        toolUseId: String
    ) async -> BotApprovalGateResult {
        guard let profile = policyBotProfile else { return .proceed }

        let assessment = BotApprovalPolicy.assess(
            toolName: toolName,
            args: args,
            profile: profile,
            context: Self.botApprovalContext(for: profile)
        )

        switch assessment.decision {
        case .allow:
            return .proceed

        case .deny:
            // `botPolicyDenial` already refused exact `toolsOff` names and
            // disabled tool groups before this gate runs; this arm catches
            // glob `toolsOff` patterns (and any future policy-level deny).
            botApprovalGateLogger.warning(
                "[BotApproval] DENIED-BY-POLICY tool=\(toolName) id=\(toolUseId) reason=\(assessment.reason.rawValue)"
            )
            return Self.botApprovalPolicyDenial(toolName: toolName, detail: assessment.message)

        case .ask:
            if assessment.reason == .asksPerson {
                return .proceed
            }

            if Task.isCancelled || self.userDidCancel {
                return .cancelled(content: Self.botApprovalUserCancelReminder)
            }

            // No visible conversation to show the prompt in: fail closed
            // instead of leaving the tool task blocked on a card no one can see.
            guard let surfaceSession = botApprovalSurfaceSessionId, !surfaceSession.isEmpty else {
                botApprovalGateLogger.warning(
                    "[BotApproval] NO-SURFACE tool=\(toolName) id=\(toolUseId) — refusing rather than blocking forever"
                )
                return Self.botApprovalNoSurfaceDenial(toolName: toolName)
            }

            // A session can also have an unrelated private turn in flight
            // while the coordinator awaits an idle slot. Mirror only cards
            // created by an actual active peer assignment.
            let owner = helperConfig == nil ? self : ViewModelCache.shared.get(for: surfaceSession)
            let origin: String?
            if owner?.isolatedBotTurn?.isAssignment == true {
                origin = await BotHandoffCoordinator.shared.approvalOrigin(
                    forSession: surfaceSession, botId: profile.id
                )
            } else {
                origin = nil
            }
            if Task.isCancelled || userDidCancel {
                return .cancelled(content: Self.botApprovalUserCancelReminder)
            }
            let request = BotApprovalRequest(
                id: UUID().uuidString,
                sessionId: surfaceSession,
                botId: profile.id,
                botName: profile.name,
                toolUseId: toolUseId,
                toolName: toolName,
                argumentSummary: BotApprovalPolicy.argumentSummary(args: args),
                detail: assessment.message,
                createdAt: Date(),
                originatingSessionId: origin
            )
            botApprovalGateLogger.info(
                "[BotApproval] WAIT tool=\(toolName) id=\(toolUseId) bot=\(profile.id.prefix(8)) reason=\(assessment.reason.rawValue)"
            )
            let outcome = await BotApprovalCenter.shared.request(request)

            // Stop wins over every answer, even one that raced the tap.
            if Task.isCancelled || self.userDidCancel {
                return .cancelled(content: Self.botApprovalUserCancelReminder)
            }

            switch outcome {
            case .approved:
                botApprovalGateLogger.info("[BotApproval] ALLOWED tool=\(toolName) id=\(toolUseId)")
                return .proceed
            case .denied:
                botApprovalGateLogger.info("[BotApproval] DENIED-BY-USER tool=\(toolName) id=\(toolUseId)")
                return Self.botApprovalUserDenial(toolName: toolName)
            case .cancelled:
                // Not Stop (checked above): the prompt was dismissed because
                // the Bot's profile changed under the waiting call. Refuse
                // this call so nothing runs under a stale policy; the model
                // gets a clear result and can re-issue under the new policy.
                botApprovalGateLogger.info("[BotApproval] DISMISSED tool=\(toolName) id=\(toolUseId)")
                return Self.botApprovalDismissal(toolName: toolName)
            }
        }
    }

    // MARK: - Result copy

    static let botApprovalUserCancelReminder =
        "<system-reminder>The user cancelled this operation. The returned result may be incomplete.</system-reminder>"

    /// Denial produced by `BotApprovalPolicy` itself (glob `toolsOff` deny).
    private static func botApprovalPolicyDenial(toolName: String, detail: String) -> BotApprovalGateResult {
        let uiMessage = AppLocalized("Blocked by Bot tool policy")
        let modelMessage: String
        if toolName == SubAgentDefinition.toolName {
            modelMessage = Self.jsonString([
                "ok": false,
                "status": "rejected",
                "reason": "bot_policy",
                "detail": "Not executed: \(detail)."
            ])
        } else {
            modelMessage = "Error: This call was NOT executed: \(detail). Do not retry it; use a different approach or tell the user the capability is unavailable."
        }
        return .denied(uiMessage: uiMessage, modelMessage: modelMessage, logReason: "policy-deny")
    }

    /// Denial produced by the human tapping Deny.
    private static func botApprovalUserDenial(toolName: String) -> BotApprovalGateResult {
        let uiMessage = AppLocalized("Denied by user")
        let modelMessage: String
        if toolName == SubAgentDefinition.toolName {
            modelMessage = Self.jsonString([
                "ok": false,
                "status": "rejected",
                "reason": "user_denied",
                "denied": true,
                "detail": "The user denied permission for this tool call. It was not executed."
            ])
        } else {
            modelMessage = "Error: The user denied permission for this tool call. It was NOT executed. Do not retry it unless the user explicitly asks you to."
        }
        return .denied(uiMessage: uiMessage, modelMessage: modelMessage, logReason: "user-deny")
    }

    /// Refusal when the pending prompt was dismissed without an answer (the
    /// Bot's profile changed while the call was waiting). Returned as a
    /// normal denial so the model can re-evaluate under the current policy
    /// instead of the whole turn being marked user-cancelled.
    private static func botApprovalDismissal(toolName: String) -> BotApprovalGateResult {
        let uiMessage = AppLocalized("Approval request cancelled")
        let modelMessage: String
        if toolName == SubAgentDefinition.toolName {
            modelMessage = Self.jsonString([
                "ok": false,
                "status": "rejected",
                "reason": "approval_cancelled",
                "denied": true,
                "detail": "The approval request was cancelled before the user answered. The call was not executed."
            ])
        } else {
            modelMessage = "Error: The approval request for this tool call was cancelled before the user answered (the Bot's approval settings may have changed). It was NOT executed. If the action is still needed, retry it so the current policy can be evaluated."
        }
        return .denied(uiMessage: uiMessage, modelMessage: modelMessage, logReason: "approval-cancelled")
    }

    /// Fail-closed refusal when the Bot-governed call has no conversation to
    /// surface the approval prompt in. Nothing executes.
    private static func botApprovalNoSurfaceDenial(toolName: String) -> BotApprovalGateResult {
        let uiMessage = AppLocalized("Approval prompt unavailable")
        let modelMessage: String
        if toolName == SubAgentDefinition.toolName {
            modelMessage = Self.jsonString([
                "ok": false,
                "status": "rejected",
                "reason": "approval_unavailable",
                "denied": true,
                "detail": "This tool call needed user approval, but there is no visible conversation to ask in. It was not executed."
            ])
        } else {
            modelMessage = "Error: This tool call needs the user's approval, but there is no visible conversation to ask in, so it was NOT executed. Tell the user which action was blocked instead of retrying it."
        }
        return .denied(uiMessage: uiMessage, modelMessage: modelMessage, logReason: "no-approval-surface")
    }
}
