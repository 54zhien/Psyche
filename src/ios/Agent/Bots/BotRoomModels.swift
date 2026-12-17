//
//  BotRoomModels.swift
//  Psyche - Multi-Bot Group Room Domain Models & Validation (Agent/Bots)
//
//  Foundation-only on purpose: this file must typecheck on its own via
//  `xcrun swiftc src/ios/Agent/Bots/BotPeerRoster.swift src/ios/Agent/Bots/BotRoomEngine.swift src/ios/Agent/Bots/BotRoomModels.swift ...`,
//  so it may not reference UIKit / SwiftUI / SQLite3 / Providers anywhere.
//

import Foundation

// MARK: - Room Context Preferences (advanced settings)

/// Persisted per-room context/compaction preferences. Mirrors the upstream
/// `context.roomCompactAt` (default 0.9) and `context.roomSessions` settings
/// while remaining self-contained so `BotRoomModels.swift` stays standalone.
struct BotRoomContextPreferences: Codable, Equatable, Sendable {
    static let defaultCompactAt: Double = 0.9
    static let maxCompactAt: Double = 10_000_000
    static let defaultAutoCompact: Bool = true
    static let defaultRoomSessions: Bool = false

    var autoCompact: Bool
    var roomCompactAt: Double
    var roomSessions: Bool

    init(
        autoCompact: Bool = BotRoomContextPreferences.defaultAutoCompact,
        roomCompactAt: Double = BotRoomContextPreferences.defaultCompactAt,
        roomSessions: Bool = BotRoomContextPreferences.defaultRoomSessions
    ) {
        self.autoCompact = autoCompact
        self.roomCompactAt = BotRoomContextPreferences.sanitizedCompactAt(roomCompactAt)
        self.roomSessions = roomSessions
    }

    private enum CodingKeys: String, CodingKey {
        case autoCompact
        case roomCompactAt
        case roomSessions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoCompact = try c.decodeIfPresent(Bool.self, forKey: .autoCompact)
            ?? BotRoomContextPreferences.defaultAutoCompact
        roomCompactAt = BotRoomContextPreferences.sanitizedCompactAt(
            try c.decodeIfPresent(Double.self, forKey: .roomCompactAt)
                ?? BotRoomContextPreferences.defaultCompactAt
        )
        roomSessions = try c.decodeIfPresent(Bool.self, forKey: .roomSessions)
            ?? BotRoomContextPreferences.defaultRoomSessions
    }

    static func sanitizedCompactAt(_ value: Double) -> Double {
        guard value.isFinite, value > 0, value <= maxCompactAt else {
            return defaultCompactAt
        }
        return value
    }

    /// Resolves the upstream `OMB_ROOM_SESSIONS` environment override.
    static func roomSessionsEnabled(
        settings: BotRoomContextPreferences?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        let override = environment["OMB_ROOM_SESSIONS"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if override == "1" { return true }
        if override == "0" { return false }
        return settings?.roomSessions == true
    }
}

// MARK: - Room Activities

enum BotRoomActivity: String, Codable, Equatable, Sendable {
    case idle
    case working
    case waitingOnYou = "waiting-on-you"
    case noSignal = "no-signal"

    var isBusy: Bool {
        switch self {
        case .working, .waitingOnYou, .noSignal:
            return true
        case .idle:
            return false
        }
    }
}

struct BotRoomActivityEntry: Codable, Equatable, Sendable {
    var botId: String
    var threadId: String
    var activity: BotRoomActivity
    var at: Double
    var note: String?

    init(
        botId: String,
        threadId: String = "",
        activity: BotRoomActivity,
        at: Double = Date().timeIntervalSince1970,
        note: String? = nil
    ) {
        self.botId = botId
        self.threadId = threadId
        self.activity = activity
        self.at = at
        self.note = note
    }

    private enum CodingKeys: String, CodingKey {
        case botId
        case threadId
        case activity
        case at
        case note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        botId = try c.decodeIfPresent(String.self, forKey: .botId) ?? ""
        threadId = try c.decodeIfPresent(String.self, forKey: .threadId) ?? ""
        let rawActivity = try c.decodeIfPresent(String.self, forKey: .activity) ?? BotRoomActivity.idle.rawValue
        activity = BotRoomActivity(rawValue: rawActivity) ?? .idle
        at = try c.decodeIfPresent(Double.self, forKey: .at) ?? 0
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }
}

struct BotRoomActivityState: Equatable, Sendable {
    let activity: BotRoomActivity
    let busy: Bool

    init(activity: BotRoomActivity) {
        self.activity = activity
        self.busy = activity.isBusy
    }
}

// MARK: - Room Pointed Pick

struct BotRoomPointedRef: Codable, Equatable, Sendable {
    var id: String
    var kind: String?
    var title: String?

    init(id: String, kind: String? = nil, title: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
    }
}

struct BotRoomPointed: Codable, Equatable, Sendable {
    var refs: [BotRoomPointedRef]
    var blocks: [String: String]

    init(refs: [BotRoomPointedRef] = [], blocks: [String: String] = [:]) {
        self.refs = refs
        self.blocks = blocks
    }

    var isEmpty: Bool {
        refs.isEmpty && blocks.isEmpty
    }

    func botIds() -> [String] {
        blocks.keys.sorted()
    }

    func undeliveredBotIds(responderIds: [String]) -> [String] {
        let responders = Set(responderIds)
        return botIds().filter { !responders.contains($0) }
    }

    func block(for botId: String) -> String {
        blocks[botId] ?? ""
    }

    /// Returns the pick text for this bot's turn once; mirrors upstream `takeRoomPick`.
    mutating func takeBlock(for botId: String) -> String {
        guard let block = blocks[botId] else { return "" }
        blocks.removeValue(forKey: botId)
        return block
    }

    func copying() -> BotRoomPointed {
        BotRoomPointed(refs: refs, blocks: blocks)
    }
}

// MARK: - Steer / Turn Controls / Thread Close

struct BotRoomThreadClose: Codable, Equatable, Sendable {
    var at: Double
    var byBotId: String
    var byBotName: String

    init(at: Double = Date().timeIntervalSince1970, byBotId: String, byBotName: String) {
        self.at = at
        self.byBotId = byBotId
        self.byBotName = byBotName
    }
}

/// Thread-safe per-(thread, bot) turn-level override tracker adapted from
/// upstream `room-turn-level.ts`. The level is an opaque approval-mode label
/// because Psyche's runtime seam does not yet carry a typed approval mode.
final class BotRoomTurnLevelTracker: @unchecked Sendable {
    private struct Entry {
        let level: String
        let token: UUID
    }

    private let lock = NSLock()
    private var levels: [String: Entry] = [:]

    private func key(threadId: String, botId: String) -> String {
        "\(threadId)\u{0}\(botId)"
    }

    /// Registers a level for the current turn and returns a release closure
    /// that clears it only if no newer turn replaced it.
    func dispatched(threadId: String, botId: String, level: String) -> () -> Void {
        let token = UUID()
        let entry = Entry(level: level, token: token)
        lock.lock()
        levels[key(threadId: threadId, botId: botId)] = entry
        lock.unlock()
        return { [weak self] in
            guard let self else { return }
            let k = self.key(threadId: threadId, botId: botId)
            self.lock.lock()
            if self.levels[k]?.token == token {
                self.levels.removeValue(forKey: k)
            }
            self.lock.unlock()
        }
    }

    func level(threadId: String, botId: String, own: () -> String) -> String {
        lock.lock()
        let stored = levels[key(threadId: threadId, botId: botId)]?.level
        lock.unlock()
        return stored ?? own()
    }

    func activeLevel(threadId: String, botId: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return levels[key(threadId: threadId, botId: botId)]?.level
    }

    func clear(threadId: String, botId: String) {
        lock.lock()
        levels.removeValue(forKey: key(threadId: threadId, botId: botId))
        lock.unlock()
    }

    func clearAll() {
        lock.lock()
        levels.removeAll()
        lock.unlock()
    }
}

enum BotRoomTurnTimeout {
    static let minMinutes: Int = 1
    static let maxMinutes: Int = 1440
    static let maxMCPCallTimeoutSeconds: Int = 60
    static let toolQuietLimitMs: Int = maxMCPCallTimeoutSeconds * 60 * 1000
    static let clockLookMs: Int = 5_000
    static let suspendedLooks: Int = 3

    static let parseErrorMessage =
        "Turn limit must be a whole number from 1 to 1,440, or null to use the group default."

    enum ParseResult: Equatable, Sendable {
        case ok(Int?)
        case failure(String)
    }

    static func isValidMinutes(_ value: Int?) -> Bool {
        guard let value else { return false }
        return value >= minMinutes && value <= maxMinutes
    }

    static func sanitizedMinutes(_ value: Int?) -> Int? {
        guard let value, isValidMinutes(value) else { return nil }
        return value
    }

    /// Mirrors upstream `parseConversationTurnTimeout`: null clears the
    /// override, a whole number inside 1...1440 sets it, anything else errors.
    static func parseConversationTurnTimeout(_ value: Any?) -> ParseResult {
        if value == nil || value is NSNull {
            return .ok(nil)
        }
        if let bool = value as? Bool {
            _ = bool
            return .failure(parseErrorMessage)
        }
        if let number = value as? NSNumber {
            let doubleValue = number.doubleValue
            guard doubleValue.isFinite,
                  doubleValue.rounded(.towardZero) == doubleValue,
                  doubleValue >= Double(minMinutes),
                  doubleValue <= Double(maxMinutes) else {
                return .failure(parseErrorMessage)
            }
            return .ok(Int(doubleValue))
        }
        if let intValue = value as? Int {
            guard isValidMinutes(intValue) else { return .failure(parseErrorMessage) }
            return .ok(intValue)
        }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased() == "null" {
                return .ok(nil)
            }
            if let intValue = Int(trimmed), isValidMinutes(intValue) {
                return .ok(intValue)
            }
            return .failure(parseErrorMessage)
        }
        return .failure(parseErrorMessage)
    }

    /// Effective room turn timeout: a valid per-room override wins, otherwise
    /// the global/group setting.
    static func effectiveRoomTurnTimeoutMinutes(global: Int?, override: Int?) -> Int? {
        if let override, isValidMinutes(override) {
            return override
        }
        if let global, isValidMinutes(global) {
            return global
        }
        return nil
    }

    static func roomTurnTimeoutMs(minutes: Int?) -> Int? {
        guard let minutes, isValidMinutes(minutes) else { return nil }
        return minutes * 60_000
    }

    static func timeoutMessage(botName: String, minutes: Int) -> String {
        "@\(botName) timed out after \(minutes) minute\(minutes == 1 ? "" : "s") and was stopped."
    }
}

/// Pure, clock-injectable deadline math adapted from upstream
/// `room-turn-timeout.ts`. Callers drive it with wall-clock timestamps so it
/// remains testable without timers.
struct BotRoomTurnDeadlineModel: Equatable, Sendable {
    let limitMs: Int
    var progressAt: TimeInterval
    var heldAt: TimeInterval?
    var lookedAt: TimeInterval
    var openWaits: Int
    var runningTools: Set<String>
    var waiting: Bool
    var fired: Bool

    init(limitMs: Int, startedAt: TimeInterval) {
        self.limitMs = max(0, limitMs)
        self.progressAt = startedAt
        self.heldAt = nil
        self.lookedAt = startedAt
        self.openWaits = 0
        self.runningTools = []
        self.waiting = false
        self.fired = false
    }

    /// A turn that has tools in flight is allowed at least the MCP quiet limit.
    var quietLimitMs: Int {
        runningTools.isEmpty ? limitMs : max(limitMs, BotRoomTurnTimeout.toolQuietLimitMs)
    }

    mutating func progress(at time: TimeInterval) {
        let idleBefore = max(0, time - progressAt)
        _ = idleBefore
        progressAt = max(progressAt, time)
        lookedAt = max(lookedAt, time)
    }

    mutating func openWait() {
        openWaits += 1
    }

    mutating func closeWait(at time: TimeInterval) {
        openWaits = max(0, openWaits - 1)
        progress(at: time)
    }

    mutating func toolStarted(_ id: String, at time: TimeInterval) {
        runningTools.insert(id)
        progress(at: time)
    }

    mutating func toolCompleted(_ id: String, at time: TimeInterval) {
        runningTools.remove(id)
        progress(at: time)
    }

    mutating func setWaiting(_ next: Bool, at time: TimeInterval) {
        if next == waiting { return }
        if next {
            waiting = true
            heldAt = time
        } else {
            let idleBefore = heldAt.map { max(0, time - $0) } ?? 0
            waiting = false
            heldAt = nil
            progressAt = min(time, progressAt + idleBefore)
        }
        lookedAt = time
    }

    /// Discounts time the app was suspended (a look gap larger than the
    /// suspended-look budget) and reports whether the deadline has fired.
    mutating func look(at time: TimeInterval) -> Bool {
        let gap = time - lookedAt
        let maxDiscounted = Double(BotRoomTurnTimeout.clockLookMs * BotRoomTurnTimeout.suspendedLooks) / 1000.0
        // A gap longer than the suspended-look budget (or a backwards clock
        // correction) is time the turn was not actually idle; discount it.
        if gap < 0 || gap > maxDiscounted {
            progressAt = min(time, progressAt + gap)
            if waiting, let held = heldAt {
                heldAt = min(time, held + gap)
            }
        }
        lookedAt = max(lookedAt, time)
        return expireIfNeeded(at: time)
    }

    mutating func expireIfNeeded(at time: TimeInterval) -> Bool {
        guard !fired else { return false }
        guard !waiting else { return false }
        let elapsedMs = (time - progressAt) * 1000.0
        if elapsedMs >= Double(quietLimitMs) {
            fired = true
            return true
        }
        return false
    }

    func remainingMs(at time: TimeInterval) -> Int {
        let elapsedMs = (time - progressAt) * 1000.0
        return max(0, quietLimitMs - Int(elapsedMs.rounded(.towardZero)))
    }
}

/// Thread-safe registry of active room turn stall handlers adapted from
/// upstream `RoomTurnStallRegistry`.
final class BotRoomTurnStallRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: (String) -> Void] = [:]

    @discardableResult
    func register(threadId: String, handler: @escaping (String) -> Void) -> () -> Void {
        lock.lock()
        handlers[threadId] = handler
        lock.unlock()
        return { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.handlers.removeValue(forKey: threadId)
            self.lock.unlock()
        }
    }

    @discardableResult
    func stall(threadId: String, cause: String) -> Bool {
        lock.lock()
        let handler = handlers.removeValue(forKey: threadId)
        lock.unlock()
        guard let handler else { return false }
        handler(cause)
        return true
    }

    func hasHandler(threadId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return handlers[threadId] != nil
    }
}

// MARK: - Room Model

struct BotRoom: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var topic: String
    var icon: String
    var memberBotIds: [String]
    var defaultResponder: BotRoomDefaultResponder
    var turnsPerMember: Int
    var holds: [String: BotRoomHold]
    var postBudget: BotRoomPostBudget
    var pinnedAt: Date?
    var createdAt: Date
    var updatedAt: Date

    // Advanced settings (backward-compatible; decoded with defaults for old data).
    var contextSettings: BotRoomContextPreferences
    var goal: String
    var planSummary: String
    var planRevision: String
    var activities: [BotRoomActivityEntry]
    var steerAddressee: String?
    var turnLevel: String?
    var turnBudget: Int?
    var turnTimeoutMinutes: Int?
    var threadClosed: Bool
    var threadClosedAt: Double?
    var threadClosedByBotId: String?
    var threadClosedByName: String?
    var workingDirectory: String?
    var folder: String?
    var feedSince: Double?
    var pointed: BotRoomPointed?

    var isPinned: Bool { pinnedAt != nil }

    static let maxActivityEntries: Int = 100
    static let minTurnBudget: Int = 1
    static let maxTurnBudget: Int = 50

    init(
        id: String = UUID().uuidString,
        name: String,
        topic: String = "",
        icon: String = "",
        memberBotIds: [String] = [],
        defaultResponder: BotRoomDefaultResponder = .auto(fallbackBotId: nil),
        turnsPerMember: Int = 1,
        holds: [String: BotRoomHold] = [:],
        postBudget: BotRoomPostBudget = .empty,
        pinnedAt: Date? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        contextSettings: BotRoomContextPreferences = BotRoomContextPreferences(),
        goal: String = "",
        planSummary: String = "",
        planRevision: String = "",
        activities: [BotRoomActivityEntry] = [],
        steerAddressee: String? = nil,
        turnLevel: String? = nil,
        turnBudget: Int? = nil,
        turnTimeoutMinutes: Int? = nil,
        threadClosed: Bool = false,
        threadClosedAt: Double? = nil,
        threadClosedByBotId: String? = nil,
        threadClosedByName: String? = nil,
        workingDirectory: String? = nil,
        folder: String? = nil,
        feedSince: Double? = nil,
        pointed: BotRoomPointed? = nil
    ) {
        self.id = id
        self.name = name
        self.topic = topic
        self.icon = icon
        self.memberBotIds = memberBotIds
        self.defaultResponder = defaultResponder
        self.turnsPerMember = BotRoomEngine.sanitizedTurnsPerMember(turnsPerMember)
        self.holds = holds
        self.postBudget = postBudget
        self.pinnedAt = pinnedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.contextSettings = contextSettings
        self.goal = goal
        self.planSummary = planSummary
        self.planRevision = planRevision
        self.activities = Array(activities.suffix(BotRoom.maxActivityEntries))
        self.steerAddressee = BotRoom.normalizedOptional(steerAddressee)
        self.turnLevel = BotRoom.normalizedOptional(turnLevel)
        self.turnBudget = BotRoom.sanitizedTurnBudget(turnBudget)
        self.turnTimeoutMinutes = BotRoomTurnTimeout.sanitizedMinutes(turnTimeoutMinutes)
        self.threadClosed = threadClosed
        self.threadClosedAt = BotRoom.sanitizedTimestamp(threadClosedAt)
        self.threadClosedByBotId = BotRoom.normalizedOptional(threadClosedByBotId)
        self.threadClosedByName = BotRoom.normalizedOptional(threadClosedByName)
        self.workingDirectory = BotRoom.normalizedOptional(workingDirectory)
        self.folder = BotRoom.normalizedOptional(folder)
        self.feedSince = BotRoom.sanitizedTimestamp(feedSince)
        self.pointed = pointed
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, topic, icon, memberBotIds, defaultResponder, turnsPerMember
        case holds, postBudget, pinnedAt, createdAt, updatedAt
        case contextSettings, goal, planSummary, planRevision, activities
        case steerAddressee, turnLevel, turnBudget, turnTimeoutMinutes
        case threadClosed, threadClosedAt, threadClosedByBotId, threadClosedByName
        case workingDirectory, folder, feedSince, pointed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        topic = try c.decodeIfPresent(String.self, forKey: .topic) ?? ""
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? ""
        memberBotIds = try c.decodeIfPresent([String].self, forKey: .memberBotIds) ?? []
        defaultResponder = (try? c.decodeIfPresent(BotRoomDefaultResponder.self, forKey: .defaultResponder))
            ?? .auto(fallbackBotId: nil)
        turnsPerMember = BotRoomEngine.sanitizedTurnsPerMember(
            try c.decodeIfPresent(Int.self, forKey: .turnsPerMember)
        )
        holds = try c.decodeIfPresent([String: BotRoomHold].self, forKey: .holds) ?? [:]
        postBudget = (try? c.decodeIfPresent(BotRoomPostBudget.self, forKey: .postBudget)) ?? .empty
        pinnedAt = try c.decodeIfPresent(Date.self, forKey: .pinnedAt)
        let created = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        let updated = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        createdAt = created ?? updated ?? Date(timeIntervalSince1970: 0)
        updatedAt = updated ?? createdAt

        contextSettings = (try? c.decodeIfPresent(BotRoomContextPreferences.self, forKey: .contextSettings))
            ?? BotRoomContextPreferences()
        goal = try c.decodeIfPresent(String.self, forKey: .goal) ?? ""
        planSummary = try c.decodeIfPresent(String.self, forKey: .planSummary) ?? ""
        planRevision = try c.decodeIfPresent(String.self, forKey: .planRevision) ?? ""
        let decodedActivities = try c.decodeIfPresent([BotRoomActivityEntry].self, forKey: .activities) ?? []
        activities = Array(decodedActivities.suffix(BotRoom.maxActivityEntries))
        steerAddressee = BotRoom.normalizedOptional(
            try c.decodeIfPresent(String.self, forKey: .steerAddressee)
        )
        turnLevel = BotRoom.normalizedOptional(
            try c.decodeIfPresent(String.self, forKey: .turnLevel)
        )
        turnBudget = BotRoom.sanitizedTurnBudget(
            try c.decodeIfPresent(Int.self, forKey: .turnBudget)
        )
        turnTimeoutMinutes = BotRoomTurnTimeout.sanitizedMinutes(
            try c.decodeIfPresent(Int.self, forKey: .turnTimeoutMinutes)
        )
        threadClosed = try c.decodeIfPresent(Bool.self, forKey: .threadClosed) ?? false
        threadClosedAt = BotRoom.sanitizedTimestamp(
            try c.decodeIfPresent(Double.self, forKey: .threadClosedAt)
        )
        threadClosedByBotId = BotRoom.normalizedOptional(
            try c.decodeIfPresent(String.self, forKey: .threadClosedByBotId)
        )
        threadClosedByName = BotRoom.normalizedOptional(
            try c.decodeIfPresent(String.self, forKey: .threadClosedByName)
        )
        workingDirectory = BotRoom.normalizedOptional(
            try c.decodeIfPresent(String.self, forKey: .workingDirectory)
        )
        folder = BotRoom.normalizedOptional(
            try c.decodeIfPresent(String.self, forKey: .folder)
        )
        feedSince = BotRoom.sanitizedTimestamp(
            try c.decodeIfPresent(Double.self, forKey: .feedSince)
        )
        pointed = try? c.decodeIfPresent(BotRoomPointed.self, forKey: .pointed)
    }

    var threadClose: BotRoomThreadClose? {
        guard threadClosed,
              let botId = threadClosedByBotId,
              !botId.isEmpty else { return nil }
        return BotRoomThreadClose(
            at: threadClosedAt ?? 0,
            byBotId: botId,
            byBotName: threadClosedByName ?? botId
        )
    }

    /// Pinned room working directory, falling back to the member default only
    /// when a local turn has one. Mirrors upstream `groupTurnCwd`.
    func groupTurnCwd(memberDefault: String?) -> String? {
        let pinned = workingDirectory ?? folder
        return BotRoomCwdPolicy.groupTurnCwd(memberDefault: memberDefault, pinRoomCwd: pinned)
    }

    /// Appends an activity log entry, keeping the newest `maxActivityEntries`.
    mutating func recordActivity(_ entry: BotRoomActivityEntry) {
        activities.append(entry)
        if activities.count > BotRoom.maxActivityEntries {
            activities = Array(activities.suffix(BotRoom.maxActivityEntries))
        }
    }

    /// Latest recorded activity for a bot (optionally thread-scoped).
    func latestActivity(botId: String, threadId: String? = nil) -> BotRoomActivityEntry? {
        for entry in activities.reversed() {
            if entry.botId != botId { continue }
            if let threadId, entry.threadId != threadId { continue }
            return entry
        }
        return nil
    }

    static func normalizedOptional(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func sanitizedTurnBudget(_ raw: Int?) -> Int? {
        guard let raw, raw >= minTurnBudget, raw <= maxTurnBudget else { return nil }
        return raw
    }

    static func sanitizedTimestamp(_ raw: Double?) -> Double? {
        guard let raw, raw.isFinite, raw > 0 else { return nil }
        return raw
    }
}

/// Persisted extension payload stored in `bot_rooms.room_settings_json`.
/// Keeps old databases readable: a missing/NULL column decodes to defaults.
struct BotRoomSettingsPayload: Codable, Equatable, Sendable {
    var contextSettings: BotRoomContextPreferences
    var goal: String
    var planSummary: String
    var planRevision: String
    var activities: [BotRoomActivityEntry]
    var steerAddressee: String?
    var turnLevel: String?
    var turnBudget: Int?
    var turnTimeoutMinutes: Int?
    var threadClosed: Bool
    var threadClosedAt: Double?
    var threadClosedByBotId: String?
    var threadClosedByName: String?
    var workingDirectory: String?
    var folder: String?
    var feedSince: Double?
    var pointed: BotRoomPointed?

    init(room: BotRoom) {
        contextSettings = room.contextSettings
        goal = room.goal
        planSummary = room.planSummary
        planRevision = room.planRevision
        activities = room.activities
        steerAddressee = room.steerAddressee
        turnLevel = room.turnLevel
        turnBudget = room.turnBudget
        turnTimeoutMinutes = room.turnTimeoutMinutes
        threadClosed = room.threadClosed
        threadClosedAt = room.threadClosedAt
        threadClosedByBotId = room.threadClosedByBotId
        threadClosedByName = room.threadClosedByName
        workingDirectory = room.workingDirectory
        folder = room.folder
        feedSince = room.feedSince
        pointed = room.pointed
    }

    init() {
        self.init(room: BotRoom(name: "placeholder"))
    }

    private enum CodingKeys: String, CodingKey {
        case contextSettings, goal, planSummary, planRevision, activities
        case steerAddressee, turnLevel, turnBudget, turnTimeoutMinutes
        case threadClosed, threadClosedAt, threadClosedByBotId, threadClosedByName
        case workingDirectory, folder, feedSince, pointed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contextSettings = (try? c.decodeIfPresent(BotRoomContextPreferences.self, forKey: .contextSettings))
            ?? BotRoomContextPreferences()
        goal = try c.decodeIfPresent(String.self, forKey: .goal) ?? ""
        planSummary = try c.decodeIfPresent(String.self, forKey: .planSummary) ?? ""
        planRevision = try c.decodeIfPresent(String.self, forKey: .planRevision) ?? ""
        let decodedActivities = try c.decodeIfPresent([BotRoomActivityEntry].self, forKey: .activities) ?? []
        activities = Array(decodedActivities.suffix(BotRoom.maxActivityEntries))
        steerAddressee = BotRoom.normalizedOptional(try c.decodeIfPresent(String.self, forKey: .steerAddressee))
        turnLevel = BotRoom.normalizedOptional(try c.decodeIfPresent(String.self, forKey: .turnLevel))
        turnBudget = BotRoom.sanitizedTurnBudget(try c.decodeIfPresent(Int.self, forKey: .turnBudget))
        turnTimeoutMinutes = BotRoomTurnTimeout.sanitizedMinutes(
            try c.decodeIfPresent(Int.self, forKey: .turnTimeoutMinutes)
        )
        threadClosed = try c.decodeIfPresent(Bool.self, forKey: .threadClosed) ?? false
        threadClosedAt = BotRoom.sanitizedTimestamp(try c.decodeIfPresent(Double.self, forKey: .threadClosedAt))
        threadClosedByBotId = BotRoom.normalizedOptional(
            try c.decodeIfPresent(String.self, forKey: .threadClosedByBotId)
        )
        threadClosedByName = BotRoom.normalizedOptional(
            try c.decodeIfPresent(String.self, forKey: .threadClosedByName)
        )
        workingDirectory = BotRoom.normalizedOptional(
            try c.decodeIfPresent(String.self, forKey: .workingDirectory)
        )
        folder = BotRoom.normalizedOptional(try c.decodeIfPresent(String.self, forKey: .folder))
        feedSince = BotRoom.sanitizedTimestamp(try c.decodeIfPresent(Double.self, forKey: .feedSince))
        pointed = try? c.decodeIfPresent(BotRoomPointed.self, forKey: .pointed)
    }

    func applying(to room: inout BotRoom) {
        room.contextSettings = contextSettings
        room.goal = goal
        room.planSummary = planSummary
        room.planRevision = planRevision
        room.activities = Array(activities.suffix(BotRoom.maxActivityEntries))
        room.steerAddressee = steerAddressee
        room.turnLevel = turnLevel
        room.turnBudget = turnBudget
        room.turnTimeoutMinutes = turnTimeoutMinutes
        room.threadClosed = threadClosed
        room.threadClosedAt = threadClosedAt
        room.threadClosedByBotId = threadClosedByBotId
        room.threadClosedByName = threadClosedByName
        room.workingDirectory = workingDirectory
        room.folder = folder
        room.feedSince = feedSince
        room.pointed = pointed
    }
}

// MARK: - Room Feed Since / Folder / CWD Policies

enum BotRoomFeedSincePolicy {
    static let fileName = "room-feed-since.json"
    static let version = 1

    struct FilePayload: Codable, Equatable, Sendable {
        var version: Int
        var since: Double

        init(version: Int = BotRoomFeedSincePolicy.version, since: Double) {
            self.version = version
            self.since = since
        }
    }

    static func resolvedSince(existing: Double?, now: Double) -> Double {
        if let existing, existing.isFinite, existing > 0 { return existing }
        return now
    }

    static func decodeSince(from data: Data) -> Double? {
        guard let payload = try? JSONDecoder().decode(FilePayload.self, from: data) else { return nil }
        guard payload.since.isFinite, payload.since > 0 else { return nil }
        return payload.since
    }

    static func encodeSince(_ since: Double) -> Data? {
        let payload = FilePayload(since: since)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(payload)
    }
}

enum BotRoomCwdPolicy {
    /// Mirrors upstream `groupTurnCwd`: an undefined member default means the
    /// engine runs off-host and never takes the room's host folder.
    static func groupTurnCwd(memberDefault: String?, pinRoomCwd: String?) -> String? {
        guard let memberDefault else { return nil }
        return pinRoomCwd ?? memberDefault
    }
}

struct BotRoomFolderMissingError: Error, LocalizedError, Equatable, Sendable {
    let cwd: String

    var errorDescription: String? {
        "This room's working folder no longer exists: \(cwd). Create that folder again: a room keeps the folder it started in."
    }
}

enum BotRoomFolderPolicy {
    static func missingFolderMessage(
        for cwd: String?,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> String? {
        guard let cwd, !cwd.isEmpty, !fileExists(cwd) else { return nil }
        return BotRoomFolderMissingError(cwd: cwd).errorDescription
    }

    static func assertExists(
        _ cwd: String?,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) throws {
        if missingFolderMessage(for: cwd, fileExists: fileExists) != nil {
            throw BotRoomFolderMissingError(cwd: cwd ?? "")
        }
    }
}

// MARK: - Pending Thread Close

/// Tracks a room thread close requested by a bot during its turn so it takes
/// effect at turn end (adapted from upstream `room-thread-close.ts`).
final class BotRoomPendingThreadClose: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [String: BotRoomThreadClose] = [:]

    func request(threadId: String, by botId: String, name: String, at: Double = Date().timeIntervalSince1970) {
        lock.lock()
        pending[threadId] = BotRoomThreadClose(at: at, byBotId: botId, byBotName: name)
        lock.unlock()
    }

    func pendingClose(threadId: String) -> BotRoomThreadClose? {
        lock.lock()
        defer { lock.unlock() }
        return pending[threadId]
    }

    func cancel(threadId: String) {
        lock.lock()
        pending.removeValue(forKey: threadId)
        lock.unlock()
    }

    func take(threadId: String) -> BotRoomThreadClose? {
        lock.lock()
        defer { lock.unlock() }
        return pending.removeValue(forKey: threadId)
    }

    func clearAll() {
        lock.lock()
        pending.removeAll()
        lock.unlock()
    }
}

// MARK: - Steer / Pointed Coordination Helpers (adapted from room-steer-addressee.ts, room-pointed.ts)

extension BotRoomEngine {
    /// The room lead: a designated member, or the auto default's fallback.
    static func roomLeadId(defaultResponder: BotRoomDefaultResponder) -> String? {
        switch defaultResponder {
        case .member(let botId):
            return botId
        case .auto(let fallbackBotId):
            return fallbackBotId
        case .all, .none:
            return nil
        }
    }

    /// Whether a queued room line is meant for the bot speaking now. A line
    /// that names bots is for them; an unnamed line is not for a member doing
    /// work another bot handed it, unless that member leads the room.
    static func steerMeantForSpeaker(
        speakerId: String,
        mentioned: [String],
        leadId: String?,
        speakerOnHandedWork: Bool
    ) -> Bool {
        if !mentioned.isEmpty {
            return mentioned.contains(speakerId)
        }
        return !speakerOnHandedWork || leadId == speakerId
    }

    static func aimedSteerAddressee(
        steerAddressee: String?,
        speakerId: String,
        mentioned: [String],
        leadId: String?,
        speakerOnHandedWork: Bool
    ) -> Bool {
        if let steerAddressee, !steerAddressee.isEmpty {
            return steerAddressee == speakerId
        }
        return steerMeantForSpeaker(
            speakerId: speakerId,
            mentioned: mentioned,
            leadId: leadId,
            speakerOnHandedWork: speakerOnHandedWork
        )
    }

    static func pointedResponders(
        pick: BotRoomPointed?,
        members: [BotRosterMember],
        named: () -> [BotRosterMember]
    ) -> [BotRosterMember] {
        guard let pick else { return [] }
        let ids = pick.botIds()
        guard !ids.isEmpty else { return [] }
        let idSet = Set(ids)
        let pageBots = members.filter { !$0.isHidden && idSet.contains($0.id) }
        guard !pageBots.isEmpty else { return [] }
        let pageIds = Set(pageBots.map(\.id))
        return pageBots + named().filter { !pageIds.contains($0.id) }
    }
}

// MARK: - Room Messages

enum BotRoomMessageSenderKind: String, Codable, Equatable, Sendable {
    case person
    case bot
    case system
}

struct BotRoomMessage: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let roomId: String
    let senderKind: BotRoomMessageSenderKind
    let senderId: String
    let senderName: String
    let text: String
    let mentionedBotIds: [String]
    let passIndex: Int
    let createdAt: Date

    init(
        id: String = UUID().uuidString,
        roomId: String,
        senderKind: BotRoomMessageSenderKind,
        senderId: String,
        senderName: String,
        text: String,
        mentionedBotIds: [String] = [],
        passIndex: Int = 1,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.roomId = roomId
        self.senderKind = senderKind
        self.senderId = senderId
        self.senderName = senderName
        self.text = text
        self.mentionedBotIds = mentionedBotIds
        self.passIndex = passIndex
        self.createdAt = createdAt
    }
}

extension BotRoomMessage {
    func asTranscriptMessage() -> BotRoomTranscriptMessage {
        BotRoomTranscriptMessage(
            senderId: senderId,
            senderName: senderName,
            isBot: senderKind == .bot,
            text: text,
            timestamp: createdAt.timeIntervalSince1970
        )
    }

    func asHistoryEntry() -> BotRoomHistoryEntry {
        BotRoomHistoryEntry(
            isUser: senderKind == .person,
            isText: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text: text
        )
    }
}

enum BotRoomValidator {
    static let maxRoomNameLength = 80

    /// Deduplicates `ids` preserving order, rejects `isPrivate` and `isHidden`
    /// members, and flags unknown IDs.
    static func validateMemberBotIds(
        _ ids: [String],
        roster: [BotRosterMember]
    ) -> (accepted: [String], rejectedPrivate: [String], unknown: [String]) {
        let byId = Dictionary(roster.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var accepted: [String] = []
        var rejectedPrivate: [String] = []
        var unknown: [String] = []
        var seen = Set<String>()

        for raw in ids {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            guard let member = byId[id] else {
                unknown.append(id)
                continue
            }
            if member.isPrivate {
                rejectedPrivate.append(id)
            } else if member.isHidden {
                unknown.append(id)
            } else {
                accepted.append(id)
            }
        }

        return (accepted, rejectedPrivate, unknown)
    }

    static func validateRoomName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxRoomNameLength else {
            return nil
        }
        return trimmed
    }
}
