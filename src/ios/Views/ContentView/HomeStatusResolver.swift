//
//  HomeStatusResolver.swift
//  Psyche - Home status-filter resolution for Bots and multi-Bot rooms
//
//  Resolves which Home status capsule (Working / Needs Reply / Idle /
//  Failed / Scheduled) each Bot and room belongs to. The snapshot stores only
//  value-type inputs so it is cheap to build once per Home body pass and can
//  be unit-tested without touching the shared activity singletons.
//

import Foundation

struct HomeStatusSnapshot {
    /// Room activity entries older than this are ignored so a turn that died
    /// with the app cannot pin a Bot or room to a busy state forever.
    /// Matches the activity cutoff used by the avatar activity projection.
    static let defaultActivityFreshness: TimeInterval = 180

    private let activeSessionIds: Set<String>
    private let delegatingSessionIds: Set<String>
    private let scheduledSessionIds: Set<String>
    private let failedSessionIds: Set<String>
    private let routineRoomIDs: Set<String>
    private let routineBotIDs: Set<String>
    private let userAskSessionIds: Set<String>
    private let pendingApprovalBotIds: Set<String>
    private let activeRoundRoomIds: Set<String>
    private let activeSpeakerBotIds: Set<String>
    private let activeSpeakerByRoom: [String: String]
    private let botSessionIds: [String: Set<String>]
    private let latestRoomActivityByBotId: [String: BotRoomActivityEntry]
    private let activityFreshness: TimeInterval
    private let now: TimeInterval

    init(
        activeSessionIds: Set<String> = [],
        delegatingSessionIds: Set<String> = [],
        scheduledSessionIds: Set<String> = [],
        failedSessionIds: Set<String> = [],
        routineBotIDs: Set<String> = [],
        routineRoomIDs: Set<String> = [],
        userAskSessionIds: Set<String> = [],
        pendingApprovalBotIds: Set<String> = [],
        activeRoundRoomIds: Set<String> = [],
        activeSpeakerByRoom: [String: String] = [:],
        rooms: [BotRoom] = [],
        sessions: [ChatSession] = [],
        bots: [BotProfile] = [],
        activityFreshness: TimeInterval = HomeStatusSnapshot.defaultActivityFreshness,
        now: Date = Date()
    ) {
        self.activeSessionIds = activeSessionIds
        self.delegatingSessionIds = delegatingSessionIds
        self.scheduledSessionIds = scheduledSessionIds
        self.userAskSessionIds = userAskSessionIds
        self.routineRoomIDs = routineRoomIDs
        self.routineBotIDs = routineBotIDs
        self.failedSessionIds = failedSessionIds
        self.pendingApprovalBotIds = pendingApprovalBotIds
        self.activeRoundRoomIds = activeRoundRoomIds
        self.activeSpeakerByRoom = activeSpeakerByRoom
        self.activeSpeakerBotIds = Set(activeRoundRoomIds.compactMap { activeSpeakerByRoom[$0] })
        self.activityFreshness = activityFreshness
        self.now = now.timeIntervalSince1970

        var sessionMap: [String: Set<String>] = [:]
        for bot in bots {
            if let sessionId = bot.activeSessionId, !sessionId.isEmpty {
                sessionMap[bot.id, default: []].insert(sessionId)
            }
        }
        for session in sessions {
            guard let botId = session.botId, !botId.isEmpty else { continue }
            if session.isChild || session.isArchivedBotSegment { continue }
            sessionMap[botId, default: []].insert(session.id)
        }
        self.botSessionIds = sessionMap

        var latestByBot: [String: BotRoomActivityEntry] = [:]
        for room in rooms {
            for entry in room.activities where !entry.botId.isEmpty {
                if let existing = latestByBot[entry.botId], existing.at >= entry.at { continue }
                latestByBot[entry.botId] = entry
            }
        }
        self.latestRoomActivityByBotId = latestByBot
    }

    /// Builds a snapshot from the app's live activity sources. Call on the
    /// main actor; the resulting value can be read from anywhere.
    @MainActor
    static func live(
        bots: [BotProfile],
        sessions: [ChatSession],
        rooms: [BotRoom],
        tracker: SessionActivityTracker,
        approvals: BotApprovalCenter,
        orchestrator: BotRoomOrchestrator,
        routineBotIDs: Set<String> = [],
        routineRoomIDs: Set<String> = [],
        failedSessionIDs: Set<String> = [],
        pendingAsks: Set<String> = [],
        now: Date = Date()
    ) -> HomeStatusSnapshot {
        let activeIds = tracker.activeSessions
        let userAskSessionIds = Set(tracker.sessionToolInfo.compactMap { entry -> String? in
            guard activeIds.contains(entry.key),
                  Self.leafToolName(entry.value.toolName) == "user_ask" else { return nil }
            return entry.key
        })
        let pendingApprovalBotIds = Set(approvals.pending.map(\.botId).filter { !$0.isEmpty })
        return HomeStatusSnapshot(
            activeSessionIds: activeIds,
            delegatingSessionIds: tracker.delegatingSessions,
            scheduledSessionIds: tracker.scheduledSessions,
            failedSessionIds: tracker.failedSessions.union(failedSessionIDs),
            routineBotIDs: routineBotIDs,
            routineRoomIDs: routineRoomIDs,
            userAskSessionIds: userAskSessionIds.union(pendingAsks),
            pendingApprovalBotIds: pendingApprovalBotIds,
            activeRoundRoomIds: orchestrator.activeRoundRoomIds,
            activeSpeakerByRoom: orchestrator.activeSpeakerByRoom,
            rooms: rooms,
            sessions: sessions,
            bots: bots,
            now: now
        )
    }

    // MARK: - Classification

    /// Precedence: needsReply → working → failed → scheduled → idle.
    /// A Bot can carry several signals at once; the highest-precedence one
    /// wins so filtering stays deterministic.
    func status(for bot: BotProfile) -> HomeFilterKind {

        let sessionIds = botSessionIds[bot.id] ?? []
        if needsReply(botId: bot.id, sessionIds: sessionIds) { return .needsReply }
        if isWorking(botId: bot.id, sessionIds: sessionIds) { return .working }
        if !sessionIds.isDisjoint(with: failedSessionIds) || isFresh(latestRoomActivityByBotId[bot.id], matching: .noSignal) { return .failed }
        if routineBotIDs.contains(bot.id) || !sessionIds.isDisjoint(with: scheduledSessionIds) { return .scheduled }
        return .idle
    }

    /// Active rounds/speakers win; otherwise the room's latest fresh activity
    /// decides. An enabled routine is the fallback when no one is speaking.
    func status(for room: BotRoom) -> HomeFilterKind {
        if activeRoundRoomIds.contains(room.id) || activeSpeakerByRoom[room.id] != nil {
            return .working
        }
        if room.deliveries.contains(where: \.needsAttention) { return .failed }
        let resting: HomeFilterKind = routineRoomIDs.contains(room.id) ? .scheduled : .idle
        guard let latest = room.activities.max(by: { $0.at < $1.at }), isFresh(latest) else {
            return resting
        }
        switch latest.activity {
        case .working: return .working
        case .waitingOnYou: return .needsReply
        case .noSignal: return .failed
        case .idle: return resting
        }
    }

    func matches(bot: BotProfile, filter: HomeFilterKind?) -> Bool {
        guard let filter else { return true }
        return status(for: bot) == filter
    }

    func matches(room: BotRoom, filter: HomeFilterKind?) -> Bool {
        guard let filter else { return true }
        return status(for: room) == filter
    }

    // MARK: - Signals

    private func needsReply(botId: String, sessionIds: Set<String>) -> Bool {
        pendingApprovalBotIds.contains(botId)
            || !sessionIds.isDisjoint(with: userAskSessionIds)
            || isFresh(latestRoomActivityByBotId[botId], matching: .waitingOnYou)
    }

    private func isWorking(botId: String, sessionIds: Set<String>) -> Bool {
        if !sessionIds.isDisjoint(with: activeSessionIds) { return true }
        if !sessionIds.isDisjoint(with: delegatingSessionIds) { return true }
        if activeSpeakerBotIds.contains(botId) { return true }
        return isFresh(latestRoomActivityByBotId[botId], matching: .working)
    }

    private func isFresh(_ entry: BotRoomActivityEntry?, matching activity: BotRoomActivity) -> Bool {
        guard let entry, entry.activity == activity else { return false }
        return isFresh(entry)
    }

    private func isFresh(_ entry: BotRoomActivityEntry) -> Bool {
        // Entries persisted without a usable timestamp (decoded as 0) are stale.
        guard entry.at > 0 else { return false }
        let age = now - entry.at
        return age >= -5 && age <= activityFreshness
    }

    private static func leafToolName(_ raw: String) -> String {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.split(separator: "__").last.map(String.init) ?? normalized
    }
}
