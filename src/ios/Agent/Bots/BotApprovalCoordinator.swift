//
//  BotApprovalCoordinator.swift
//  Psyche - runtime center for per-Bot tool approval (`BotApprovalPolicy`)
//
//  When the policy classifies a Bot tool call as `.ask`, the executing tool
//  task suspends in `BotApprovalCenter.request(_:)` until the human taps
//  Allow / Deny on the approval card, or the wait is cancelled (Stop, task
//  cancellation, or a live Bot profile edit). The center is the single source
//  of truth for both the chat banner UI and the suspended tool task.
//
//  Nothing is persisted: a pending approval only makes sense while its tool
//  call is alive in this process. If the process dies, the call is gone.
//
//  Kept in Agent/Bots (file-system synchronized Xcode group) so no pbxproj
//  edit is needed to add it.
//

import Combine
import Foundation
#if canImport(UIKit)
import UIKit
import UserNotifications
#endif

/// The human's answer to a pending Bot approval request.
enum BotApprovalOutcome: Equatable, Sendable {
    /// The human tapped Allow. The tool executes normally this one time.
    case approved
    /// The human tapped Deny. Nothing executes; the model gets a denial.
    case denied
    /// The wait ended without an answer: Stop, task cancellation, a profile
    /// edit, or session teardown. Nothing executes.
    case cancelled

    var logLabel: String {
        switch self {
        case .approved: return "approved"
        case .denied: return "denied"
        case .cancelled: return "cancelled"
        }
    }
}

/// One pending "may this Bot run this tool?" prompt.
struct BotApprovalRequest: Identifiable, Equatable, Sendable {
    /// Unique per tool call (not the toolUseId, which providers may reuse on a
    /// retry). Also the key used to resolve the waiting continuation.
    let id: String
    /// Session whose chat canvas shows the prompt. Helper (sub-agent) calls
    /// are routed to their parent conversation.
    let sessionId: String
    let botId: String
    let botName: String
    let toolUseId: String
    let toolName: String
    /// Secret-redacted, bounded summary of the tool arguments.
    let argumentSummary: String
    /// Policy assessment message (e.g. "This action needs your approval.").
    let detail: String
    let createdAt: Date
    /// Additional presentation in the initiating chat. Authorization,
    /// cancellation, API access and identity stay on the executing Bot.
    var originatingSessionId: String? = nil
}

/// Registry of pending Bot approval prompts and the continuations waiting on
/// them. Main-actor isolated because it is observed by SwiftUI and resolved
/// from button taps / profile-change notifications.
@MainActor
final class BotApprovalCenter: ObservableObject {
    static let shared = BotApprovalCenter()

    /// Pending prompts in creation order. The chat banner shows the first
    /// request belonging to its session; resolving it advances to the next.
    @Published private(set) var pending: [BotApprovalRequest] = []

    private var waiters: [String: CheckedContinuation<BotApprovalOutcome, Never>] = [:]
    /// Outcome for a request that was resolved before its waiting task
    /// attached a continuation (possible when cancellation races the start of
    /// `request(_:)`). Removed as soon as the continuation consumes it.
    private var earlyOutcomes: [String: BotApprovalOutcome] = [:]
    private let logger = AppLogger(category: "BotApproval")
#if canImport(UIKit)
    /// Whether the one-time local-notification permission prompt has been
    /// requested (only used for background approval reminders).
    private var didRequestNotificationAuthorization = false
#endif

    private init() {}

    // MARK: - Queries

    func presentedApprovals(inSession sessionId: String) -> [BotApprovalRequest] {
        guard !sessionId.isEmpty else { return [] }
        return pending.filter { $0.sessionId == sessionId || $0.originatingSessionId == sessionId }
    }

    func pendingApprovals(inSession sessionId: String) -> [BotApprovalRequest] {
        guard !sessionId.isEmpty else { return [] }
        return pending.filter { $0.sessionId == sessionId }
    }

    /// Pending prompts for one Bot in one session, shaped for the Bot API
    /// approvals route. Values only: the router never sees `argumentSummary`
    /// or any tool arguments.
    func pendingSnapshots(botId: String, sessionId: String) -> [BotApprovalPendingSnapshot] {
        guard !botId.isEmpty, !sessionId.isEmpty else { return [] }
        return pending
            .filter { $0.botId == botId && $0.sessionId == sessionId }
            .map { request in
                BotApprovalPendingSnapshot(
                    approvalId: request.id,
                    toolName: request.toolName,
                    sessionId: request.sessionId
                )
            }
    }

    /// Resolve one pending request on behalf of the Bot API (the remote
    /// caller is the human's authenticated client). One-shot only: never
    /// edits `alwaysAllow`. When `approvalId` is omitted, resolves only if
    /// exactly one prompt is pending for this Bot/session, so an ambiguous
    /// request can never approve the wrong tool call.
    func resolvePendingApproval(
        botId: String,
        sessionId: String,
        approvalId: String?,
        allow: Bool
    ) -> Bool {
        let trimmedSession = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !botId.isEmpty, !trimmedSession.isEmpty else { return false }
        let matches = pending.filter { $0.botId == botId && $0.sessionId == trimmedSession }
        guard !matches.isEmpty else { return false }
        let target: BotApprovalRequest
        let trimmedApprovalId = approvalId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedApprovalId.isEmpty {
            guard let match = matches.first(where: { $0.id == trimmedApprovalId }) else {
                return false
            }
            target = match
        } else {
            guard matches.count == 1, let only = matches.first else { return false }
            target = only
        }
        resolve(
            id: target.id,
            outcome: allow ? .approved : .denied,
            reason: allow ? "bot API allowed" : "bot API denied"
        )
        return true
    }

    var pendingCount: Int { pending.count }

    // MARK: - Request / wait

    /// Surface `request` to the UI and suspend until it is resolved.
    ///
    /// Task cancellation (the user tapped Stop, the run was torn down, or a
    /// live Bot profile edit cancelled the request) removes the prompt and
    /// returns `.cancelled`, so the waiting tool task never blocks forever
    /// and no continuation is leaked.
    func request(_ request: BotApprovalRequest) async -> BotApprovalOutcome {
        if Task.isCancelled { return .cancelled }
        let id = request.id
        earlyOutcomes.removeValue(forKey: id)
        pending.append(request)
        scheduleLocalNotification(for: request)
        logger.info("[BotApproval] ASK req=\(id.prefix(8)) sid=\(request.sessionId.prefix(8)) bot=\(request.botId.prefix(8)) tool=\(request.toolName)")
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<BotApprovalOutcome, Never>) in
                if let early = earlyOutcomes.removeValue(forKey: id) {
                    continuation.resume(returning: early)
                } else if pending.contains(where: { $0.id == id }) {
                    waiters[id] = continuation
                } else {
                    // Resolved before the continuation attached; nothing left
                    // to wait for.
                    continuation.resume(returning: .cancelled)
                }
            }
        } onCancel: {
            Task { @MainActor in
                BotApprovalCenter.shared.resolve(id: id, outcome: .cancelled, reason: "task cancelled")
            }
        }
        // The prompt must never outlive its wait, whatever path resolved it.
        removePending(id: id)
        earlyOutcomes.removeValue(forKey: id)
        return outcome
    }

    // MARK: - Resolution (user actions)

    /// Allow this call once. Does not edit `profile.alwaysAllow`; persistent
    /// grants belong to Bot settings.
    func approve(id: String) {
        resolve(id: id, outcome: .approved, reason: "user allowed")
    }

    /// Deny this call. The waiting tool task returns a denial result to the
    /// model and nothing executes.
    func deny(id: String) {
        resolve(id: id, outcome: .denied, reason: "user denied")
    }

    // MARK: - Resolution (cancellation)

    /// Cancel every pending request shown in a session (Stop / teardown).
    func cancelPending(inSession sessionId: String, reason: String) {
        let ids = pending.filter { $0.sessionId == sessionId }.map(\.id)
        for id in ids {
            resolve(id: id, outcome: .cancelled, reason: reason)
        }
    }

    /// Cancel every pending request for a Bot whose profile just changed: a
    /// prompt approved under the old policy must not run under the new one.
    func cancelPending(botId: String, reason: String) {
        let ids = pending.filter { $0.botId == botId }.map(\.id)
        for id in ids {
            resolve(id: id, outcome: .cancelled, reason: reason)
        }
    }

    /// Cancel everything (app teardown / tests).
    func cancelAll(reason: String) {
        let ids = pending.map(\.id)
        for id in ids {
            resolve(id: id, outcome: .cancelled, reason: reason)
        }
    }

    // MARK: - Private

    /// Resolve one request. Removing it from `pending` publishes the UI
    /// change and resumes the singular waiting continuation, if any.
    private func resolve(id: String, outcome: BotApprovalOutcome, reason: String) {
        let wasPending = pending.contains(where: { $0.id == id })
        let continuation = waiters.removeValue(forKey: id)
        guard wasPending || continuation != nil else {
            earlyOutcomes.removeValue(forKey: id)
            return
        }
        removePending(id: id)
        if let continuation = continuation {
            continuation.resume(returning: outcome)
            logger.info("[BotApproval] RESOLVED req=\(id.prefix(8)) outcome=\(outcome.logLabel) reason=\(reason)")
        } else if wasPending {
            // Pending but no waiter attached yet: hand the outcome to the
            // continuation when `request(_:)` registers it.
            earlyOutcomes[id] = outcome
        }
    }

    private func removePending(id: String) {
        guard pending.contains(where: { $0.id == id }) else { return }
        pending.removeAll { $0.id == id }
#if canImport(UIKit)
        Self.clearLocalNotification(approvalId: id)
#endif
    }

    // MARK: - Local notifications (UIKit only)

    /// Remind the user about a Bot approval when the app is not frontmost.
    /// Fire-and-forget: never blocks `request(_:)` and never changes its
    /// outcome. Title/body carry only the Bot name and tool name (no
    /// arguments or secrets).
    private func scheduleLocalNotification(for request: BotApprovalRequest) {
#if canImport(UIKit)
        guard UIApplication.shared.applicationState != .active else { return }
        let approvalId = request.id
        let identifier = Self.notificationIdentifier(for: approvalId)
        let botName = request.botName
        let toolName = request.toolName
        let logger = self.logger
        let center = UNUserNotificationCenter.current()
        if !didRequestNotificationAuthorization {
            didRequestNotificationAuthorization = true
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        Task { @MainActor [weak self] in
            guard let self, self.pending.contains(where: { $0.id == approvalId }) else {
                Self.clearLocalNotification(approvalId: approvalId)
                return
            }
            let content = UNMutableNotificationContent()
            content.title = AppLocalized("Bot needs your approval")
            content.body = AppLocalized("\(botName) wants to use \(toolName)")
            content.sound = .default
            let notificationRequest = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(notificationRequest) { error in
                if let error {
                    logger.warning("[BotApproval] notification failed req=\(approvalId.prefix(8)): \(error.localizedDescription)")
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if !self.pending.contains(where: { $0.id == approvalId }) {
                        Self.clearLocalNotification(approvalId: approvalId)
                    }
                }
            }
        }
#endif
    }

#if canImport(UIKit)
    private static func notificationIdentifier(for approvalId: String) -> String {
        "bot-approval-\(approvalId)"
    }

    /// Clear delivered and still-scheduled notifications for an approval that
    /// was answered or cancelled.
    private static func clearLocalNotification(approvalId: String) {
        let identifiers = [notificationIdentifier(for: approvalId)]
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }
#endif
}
