//
//  OlympusActivityCenter.swift
//  Psyche - activity → Olympus avatar state mapping.
//
//  One place decides which animation state each Olympus or Grok Bot should
//  be in: agent loop, live tool call, approval prompt, scheduled/delegated
//  work, room turn/activity, and paused profile. Every animated parametric
//  avatar observes `states` and plays the closest supported runtime state
//  from the shared 53-state Grok recipe table.
//

import Combine
import Foundation

@MainActor
final class OlympusActivityCenter: ObservableObject {
    static let shared = OlympusActivityCenter()

    /// Keyed by `BotProfile.id`. Only Bots whose icon is a `greek:<god>` token
    /// (Flat Greek or legacy Olympus) or a Grok `grok:<shape>:<color>` token
    /// appear.
    @Published private(set) var states: [String: String] = [:]

    private let bots = BotStore.shared
    private let tracker = SessionActivityTracker.shared
    private let approvals = BotApprovalCenter.shared
    private let orchestrator = BotRoomOrchestrator.shared
    private let rooms = BotRoomStore.shared

    private var cancellables = Set<AnyCancellable>()
    private var sessionToBot: [String: String] = [:]
    private var mapRefreshTask: Task<Void, Never>?
    private var recomputeScheduled = false

    private init() {
        bots.$bots
            .sink { [weak self] _ in self?.handleChange(refreshMap: true) }
            .store(in: &cancellables)
        tracker.$busySessions
            .sink { [weak self] _ in self?.handleChange(refreshMap: true) }
            .store(in: &cancellables)
        tracker.$sessionToolInfo
            .sink { [weak self] _ in self?.handleChange(refreshMap: false) }
            .store(in: &cancellables)
        approvals.$pending
            .sink { [weak self] _ in self?.handleChange(refreshMap: false) }
            .store(in: &cancellables)
        orchestrator.$activeSpeakerByRoom
            .sink { [weak self] _ in self?.handleChange(refreshMap: false) }
            .store(in: &cancellables)
        orchestrator.$activeRoundRoomIds
            .sink { [weak self] _ in self?.handleChange(refreshMap: false) }
            .store(in: &cancellables)
        rooms.$rooms
            .sink { [weak self] _ in self?.handleChange(refreshMap: false) }
            .store(in: &cancellables)

        recompute()
        refreshSessionMapIfNeeded(force: true)
    }

    /// Raw activity state name for a Bot; `idle` when unknown.
    func rawState(for botId: String?) -> String {
        guard let botId, !botId.isEmpty else { return "idle" }
        return states[botId] ?? "idle"
    }

    /// Resolved Olympus avatar state for a Bot.
    func state(for botId: String?) -> OlympusAvatarState {
        Self.avatarState(for: rawState(for: botId))
    }

    /// Maps Psyche activity categories onto the six poses the Olympus engine
    /// can render. Active work stays visibly busy (`thinking`), waiting or
    /// failed turns look alert (`surprised`), and paused Bots rest (`sleepy`).
    static func avatarState(for raw: String) -> OlympusAvatarState {
        switch raw {
        case "sleeping", "sleepy": return .sleepy
        case "waiting", "failed", "surprised": return .surprised
        case "happy", "finished": return .happy
        case "wave": return .wave
        case "thinking", "streaming", "working", "searching", "controlling",
             "running", "reading", "coding", "writing", "computing":
            return .thinking
        default: return .idle
        }
    }

    // MARK: - Change coalescing

    private func handleChange(refreshMap: Bool) {
        if refreshMap {
            refreshSessionMapIfNeeded(force: false)
        }
        scheduleRecompute()
    }

    private func scheduleRecompute() {
        guard !recomputeScheduled else { return }
        recomputeScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.recomputeScheduled = false
            self.recompute()
        }
    }

    private func recompute() {
        var next: [String: String] = [:]
        for bot in bots.bots where FlatGreekGod.parse(icon: bot.displayIcon) != nil
            || OlympusGod.parse(icon: bot.displayIcon) != nil
            || GrokAvatarIdentity.parse(icon: bot.displayIcon) != nil {
            next[bot.id] = computeState(for: bot)
        }
        if next != states {
            states = next
        }
    }

    // MARK: - State resolution

    private func computeState(for bot: BotProfile) -> String {
        if bot.isPaused { return "sleeping" }

        // A pending approval literally means the loop is waiting on the user.
        if approvals.pending.contains(where: { $0.botId == bot.id }) {
            return "waiting"
        }

        if let sessionState = sessionActivityState(for: bot) {
            return sessionState
        }

        // The Bot is taking its turn in a group room (generating/streaming).
        if orchestrator.activeSpeakerByRoom.values.contains(bot.id),
           !orchestrator.activeRoundRoomIds.isEmpty {
            return "streaming"
        }

        if let roomState = latestRoomState(for: bot.id) {
            return roomState
        }
        return "idle"
    }

    private func sessionActivityState(for bot: BotProfile) -> String? {
        let active = tracker.activeSessions
        let delegating = tracker.delegatingSessions
        let scheduled = tracker.scheduledSessions
        let ids = sessionIds(for: bot).filter {
            active.contains($0) || delegating.contains($0) || scheduled.contains($0)
        }
        guard !ids.isEmpty else { return nil }

        // An actively looping conversation is the strongest signal: inspect its
        // most recently active tool call.
        let activeIds = ids.filter { active.contains($0) }
        if !activeIds.isEmpty {
            let sessionId = activeIds.max { lhs, rhs in
                let a = tracker.sessionToolInfo[lhs]?.lastActivity ?? .distantPast
                let b = tracker.sessionToolInfo[rhs]?.lastActivity ?? .distantPast
                return a < b
            } ?? activeIds[0]
            let tool = (tracker.sessionToolInfo[sessionId]?.toolName ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if tool.isEmpty { return "thinking" }
            if tool == "text" { return "streaming" }
            return state(forTool: tool)
        }

        if ids.contains(where: { delegating.contains($0) }) { return "working" }
        if ids.contains(where: { scheduled.contains($0) }) { return "waiting" }
        return nil
    }

    private func state(forTool rawTool: String) -> String {
        // MCP tools arrive as `mcp__server__tool`; classify by the leaf name.
        let tool = rawTool.split(separator: "__").last.map(String.init) ?? rawTool
        switch tool {
        case "thinking", "reasoning":
            return "thinking"
        case "text", "streaming":
            return "streaming"
        case "web_search", "web_fetch", "fetch_content", "source_check", "search", "find", "grep", "glob":
            return "searching"
        case "browser_use", "browser", "computer_use", "controlling":
            return "controlling"
        case "shell_execute", "shell", "terminal", "execute":
            return "running"
        case "file_read", "read_file", "read_image", "memory", "memory_get", "memory_context",
             "memory_search", "memory_list", "memory_show", "memory_stats",
             "read_guide", "read_bot_findings", "list_bots", "list_rooms",
             "list_threads", "read_own_chat", "handoff_status", "room_activity":
            return "reading"
        case "coding":
            return "coding"
        case "file_write", "write_file", "file_edit", "edit_file",
             "memory_write", "memory_add", "memory_remember", "memory_forget",
             "update_bot_profile", "create_bot", "create_room", "post_to_room",
             "room_goal", "room_plan", "room_settings", "close_thread",
             "start_thread", "writing":
            return "writing"
        case "coordinate_bots":
            return "controlling"
        case "user_ask":
            return "waiting"
        case "delegate":
            return "working"
        default:
            return "working"
        }
    }

    private func latestRoomState(for botId: String) -> String? {
        let now = Date().timeIntervalSince1970
        var latest: BotRoomActivityEntry?
        for room in rooms.rooms {
            guard let entry = room.activities.last(where: { $0.botId == botId }) else { continue }
            if let current = latest, entry.at <= current.at { continue }
            latest = entry
        }
        guard let entry = latest else { return nil }
        // A stale busy entry from a killed app session should not pin the
        // avatar to a working state forever.
        guard now - entry.at < 180 else { return nil }
        switch entry.activity {
        case .working: return "working"
        case .waitingOnYou: return "waiting"
        case .noSignal: return "failed"
        case .idle: return nil
        }
    }

    // MARK: - Session → Bot mapping

    private func sessionIds(for bot: BotProfile) -> [String] {
        var ids = Set<String>()
        if let active = bot.activeSessionId, !active.isEmpty {
            ids.insert(active)
        }
        for (sessionId, botId) in sessionToBot where botId == bot.id {
            ids.insert(sessionId)
        }
        return Array(ids)
    }

    private func refreshSessionMapIfNeeded(force: Bool) {
        var merged = sessionToBot
        for bot in bots.bots {
            if let sid = bot.activeSessionId, !sid.isEmpty {
                merged[sid] = bot.id
            }
        }
        if merged != sessionToBot {
            sessionToBot = merged
        }

        let hasUnknownBusy = tracker.busySessions.contains { sessionToBot[$0] == nil }
        guard force || hasUnknownBusy else { return }
        guard mapRefreshTask == nil else { return }

        mapRefreshTask = Task { @MainActor [weak self] in
            let sessions = await ChatStore.shared.listSessions(limit: 200)
            guard let self else { return }
            self.mapRefreshTask = nil
            var map: [String: String] = [:]
            for bot in self.bots.bots {
                if let sid = bot.activeSessionId, !sid.isEmpty {
                    map[sid] = bot.id
                }
            }
            for session in sessions {
                if let botId = session.botId, !botId.isEmpty {
                    map[session.id] = botId
                }
            }
            // Delegate children / side threads usually carry no `botId` of
            // their own; inherit it through the parent chain so a Bot's
            // avatar also reacts while it works in a helper session.
            for _ in 0..<4 {
                var changed = false
                for session in sessions where map[session.id] == nil {
                    if let parent = session.parentSessionId, let botId = map[parent] {
                        map[session.id] = botId
                        changed = true
                    }
                }
                if !changed { break }
            }
            self.sessionToBot = map
            self.recompute()
        }
    }
}
