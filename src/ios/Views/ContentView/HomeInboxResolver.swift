//
//  HomeInboxResolver.swift
//  Psyche - Home inbox items that need the user's action
//
//  Collects actionable states from the existing live sources without owning
//  any state: pending tool approvals, pending user_ask questions, fresh room
//  "waiting on you" activity, room no-signal failures, and persisted model
//  errors on each Bot's current session.
//

import Foundation

enum HomeInboxItemKind: String, CaseIterable, Identifiable, Sendable {
    case approval
    case needsReply
    case error

    var id: String { rawValue }
}

enum HomeInboxTarget: Equatable, Sendable {
    case bot(String)
    case room(String)
    case session(String)
}

struct HomeInboxItem: Identifiable, Equatable, Sendable {
    let id: String
    let kind: HomeInboxItemKind
    let title: String
    /// Monospace context (approval tool name + argument summary).
    let codeDetail: String?
    let detail: String
    let timestamp: Date?
    let target: HomeInboxTarget
    /// Set for approval items so the row can offer Allow / Deny in place.
    let approvalId: String?
}

@MainActor
enum HomeInboxResolver {
    private static var activityFreshness: TimeInterval {
        HomeStatusSnapshot.defaultActivityFreshness
    }

    static func items(
        bots: [BotProfile],
        sessions: [ChatSession],
        rooms: [BotRoom],
        pendingApprovals: [BotApprovalRequest],
        pendingAsks: [PendingAsk],
        persistedErrors: [PersistedSessionError],
        now: Date = Date()
    ) -> [HomeInboxItem] {
        items(bots: bots, sessionIndex: HomeSessionIndex(sessions), rooms: rooms,
              pendingApprovals: pendingApprovals, pendingAsks: pendingAsks,
              persistedErrors: persistedErrors, now: now)
    }

    static func items(
        bots: [BotProfile],
        sessionIndex: HomeSessionIndex,
        rooms: [BotRoom],
        pendingApprovals: [BotApprovalRequest],
        pendingAsks: [PendingAsk],
        persistedErrors: [PersistedSessionError],
        now: Date = Date()
    ) -> [HomeInboxItem] {
        var items: [HomeInboxItem] = []

        let botById = Dictionary(uniqueKeysWithValues: bots.map { ($0.id, $0) })
        let sessionById = sessionIndex.byID
        var botByActiveSession: [String: String] = [:]
        for bot in bots {
            if let id = bot.activeSessionId, botByActiveSession[id] == nil {
                botByActiveSession[id] = bot.id
            }
        }

        let openAsks = pendingAsks
            .filter { $0.state == .pending }
            .sorted { $0.createdAt > $1.createdAt }
        let askSessionIds = Set(openAsks.map(\.sessionId))

        // 1. Pending tool approvals — need permission to run.
        for request in pendingApprovals {
            let room = matchingRoom(for: request.sessionId, in: rooms)
            let botName = displayName(
                botId: request.botId,
                bots: botById,
                fallback: request.botName
            )
            let codeParts = [request.toolName, request.argumentSummary]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let policy = request.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = approvalTarget(
                sessionId: request.sessionId,
                botId: request.botId,
                room: room
            )
            items.append(HomeInboxItem(
                id: "approval-\(request.id)",
                kind: .approval,
                title: room?.name ?? botName,
                codeDetail: codeParts.isEmpty ? nil : codeParts.joined(separator: "\n"),
                detail: policy.isEmpty ? AppLocalized("Needs your approval to continue.") : policy,
                timestamp: request.createdAt,
                target: target,
                approvalId: request.id
            ))
        }

        // 2. Pending user_ask questions — the Bot is waiting for an answer.
        for ask in openAsks {
            let room = matchingRoom(for: ask.sessionId, in: rooms)
            let session = sessionById[ask.sessionId]
            let botId = session?.botId
                ?? room.flatMap { roomBotId(sessionId: ask.sessionId, room: $0) }
                ?? botByActiveSession[ask.sessionId]
            let botName = displayName(botId: botId, bots: botById, fallback: nil)
            let title = room?.name
                ?? nonEmpty(ask.sessionTitle)
                ?? botName
            let question = ask.questions.first?.question
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = question.isEmpty
                ? AppLocalized("A Bot is waiting for your reply.")
                : question
            let target: HomeInboxTarget
            if let room {
                target = .room(room.id)
            } else if !ask.sessionId.isEmpty {
                target = .session(ask.sessionId)
            } else if let botId, !botId.isEmpty {
                target = .bot(botId)
            } else {
                continue
            }
            items.append(HomeInboxItem(
                id: "ask-\(ask.requestId)",
                kind: .needsReply,
                title: title,
                codeDetail: nil,
                detail: detail,
                timestamp: ask.createdAt,
                target: target,
                approvalId: nil
            ))
        }

        // 3. Room per-Bot activity — waiting-on-you replies and no-signal failures.
        for room in rooms {
            for item in room.deliveries where item.needsAttention {
                items.append(HomeInboxItem(id: "delivery-\(item.id)", kind: .error,
                    title: room.name, codeDetail: botById[item.botId]?.name,
                    detail: item.explanation, timestamp: item.createdAt,
                    target: .room(room.id), approvalId: nil))
            }
            var latestByBot: [String: BotRoomActivityEntry] = [:]
            for entry in room.activities where !entry.botId.isEmpty {
                if let existing = latestByBot[entry.botId], existing.at >= entry.at { continue }
                latestByBot[entry.botId] = entry
            }
            for (botId, entry) in latestByBot {
                guard isFresh(entry, now: now) else { continue }
                let botName = nonEmpty(botById[botId]?.name)
                let timestamp = Date(timeIntervalSince1970: entry.at)
                let note = nonEmpty(entry.note)
                switch entry.activity {
                case .waitingOnYou:
                    // An open user_ask already covers this exact room/Bot turn.
                    if askSessionIds.contains("room-\(room.id)-\(botId)") { continue }
                    items.append(HomeInboxItem(
                        id: "room-wait-\(room.id)-\(botId)",
                        kind: .needsReply,
                        title: room.name,
                        codeDetail: nil,
                        detail: note ?? AppLocalized("A bot is waiting for your reply."),
                        timestamp: timestamp,
                        target: .room(room.id),
                        approvalId: nil
                    ))
                case .noSignal:
                    items.append(HomeInboxItem(
                        id: "room-error-\(room.id)-\(botId)",
                        kind: .error,
                        title: room.name,
                        codeDetail: botName,
                        detail: note ?? AppLocalized("Bot stopped responding"),
                        timestamp: timestamp,
                        target: .room(room.id),
                        approvalId: nil
                    ))
                case .working, .idle:
                    break
                }
            }
        }

        // 4. Persisted model/turn errors on each Bot's current session.
        for error in persistedErrors {
            if matchingRoom(for: error.sessionId, in: rooms) != nil { continue }
            let session = sessionById[error.sessionId]
            if let session, session.isChild || session.isArchivedBotSegment { continue }
            let botId = session?.botId
                ?? botByActiveSession[error.sessionId]
            guard let botId, let bot = botById[botId] else { continue }
            let currentSessionId = bot.activeSessionId ?? sessionIndex.latestIDByBot[bot.id]
            guard currentSessionId == nil || currentSessionId == error.sessionId else { continue }
            let text = error.error.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            items.append(HomeInboxItem(
                id: "error-\(error.sessionId)",
                kind: .error,
                title: bot.name,
                codeDetail: nil,
                detail: text,
                timestamp: error.createdAt,
                target: .session(error.sessionId),
                approvalId: nil
            ))
        }

        let order: [HomeInboxItemKind: Int] = [.approval: 0, .needsReply: 1, .error: 2]
        return items.sorted { lhs, rhs in
            let lRank = order[lhs.kind] ?? 0
            let rRank = order[rhs.kind] ?? 0
            if lRank != rRank { return lRank < rRank }
            switch (lhs.timestamp, rhs.timestamp) {
            case let (a?, b?):
                if a != b { return a > b }
            case (nil, _?):
                return false
            case (_?, nil):
                return true
            case (nil, nil):
                break
            }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Helpers

    private static func displayName(
        botId: String?,
        bots: [String: BotProfile],
        fallback: String?
    ) -> String {
        if let botId, let name = nonEmpty(bots[botId]?.name) { return name }
        if let fallback = nonEmpty(fallback) { return fallback }
        return AppLocalized("Bot")
    }

    private static func approvalTarget(
        sessionId: String,
        botId: String,
        room: BotRoom?
    ) -> HomeInboxTarget {
        if let room { return .room(room.id) }
        if !sessionId.isEmpty { return .session(sessionId) }
        return .bot(botId)
    }

    /// Room Bot turns run in synthetic sessions named `room-<roomId>-<botId>`.
    private static func matchingRoom(for sessionId: String, in rooms: [BotRoom]) -> BotRoom? {
        guard sessionId.hasPrefix("room-") else { return nil }
        return rooms.lazy
            .filter { sessionId.hasPrefix("room-\($0.id)-") }
            .max(by: { $0.id.count < $1.id.count })
    }

    private static func roomBotId(sessionId: String, room: BotRoom) -> String? {
        let prefix = "room-\(room.id)-"
        guard sessionId.hasPrefix(prefix) else { return nil }
        let botId = String(sessionId.dropFirst(prefix.count))
        return botId.isEmpty ? nil : botId
    }

    private static func isFresh(_ entry: BotRoomActivityEntry, now: Date) -> Bool {
        guard entry.at > 0 else { return false }
        let age = now.timeIntervalSince1970 - entry.at
        return age >= -5 && age <= activityFreshness
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
