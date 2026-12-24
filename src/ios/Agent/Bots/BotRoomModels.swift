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
        blocks.isEmpty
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

struct RoomDelivery: Equatable, Identifiable, Sendable {
    enum State: String, Sendable {
        case queued, running, unstarted, interrupted, failed
    }
    let messageId: String
    let botId: String
    let roomId: String
    let state: State
    let note: String
    let createdAt: Date
    var id: String { "\(messageId.utf8.count):\(messageId)\(botId)" }
    var needsAttention: Bool { state == .failed || state == .interrupted || state == .unstarted }
}

struct BotRoom: Codable, Equatable, Identifiable, Sendable {
    static func sessionId(roomId: String, botId: String) -> String {
        "room-\(roomId)-\(botId)"
    }

    /// Both IDs can contain hyphens. The caller has already verified the
    /// session's owner and source, so remove the entire known Bot suffix.
    static func roomId(sessionId: String, botId: String) -> String? {
        let suffix = "-\(botId)"
        guard !botId.isEmpty, sessionId.hasPrefix("room-"), sessionId.hasSuffix(suffix) else { return nil }
        let id = sessionId.dropFirst("room-".count).dropLast(suffix.count)
        return id.isEmpty ? nil : String(id)
    }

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

    // Hydrated separately, excluded from CodingKeys and room settings.
    var deliveries: [RoomDelivery] = []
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
        case contextSettings, activities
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
        case contextSettings, activities
        case steerAddressee, turnLevel, turnBudget, turnTimeoutMinutes
        case threadClosed, threadClosedAt, threadClosedByBotId, threadClosedByName
        case workingDirectory, folder, feedSince, pointed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contextSettings = (try? c.decodeIfPresent(BotRoomContextPreferences.self, forKey: .contextSettings))
            ?? BotRoomContextPreferences()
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
    /// Apply a room directory only to members with an existing workspace.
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

// MARK: - Room Attachments

enum BotRoomAttachmentKind: String, Codable, Equatable, Sendable {
    case image
    case video
    case file
}

/// Metadata for a file attached to a room message. The bytes themselves live
/// in `BotRoomAttachmentStorage` (Application Support), never in SQLite or
/// JSON; `relativePath` is relative to the storage root.
struct BotRoomAttachment: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var kind: BotRoomAttachmentKind
    var fileName: String
    var mimeType: String
    var relativePath: String
    var fileSize: Int64
    var width: Int?
    var height: Int?
    var duration: Double?

    init(
        id: String = UUID().uuidString,
        kind: BotRoomAttachmentKind,
        fileName: String,
        mimeType: String,
        relativePath: String,
        fileSize: Int64,
        width: Int? = nil,
        height: Int? = nil,
        duration: Double? = nil
    ) {
        self.id = id
        self.kind = kind
        self.fileName = fileName
        self.mimeType = mimeType
        self.relativePath = relativePath
        self.fileSize = fileSize
        self.width = width
        self.height = height
        self.duration = duration
    }
}

/// Persistent on-device store for room message attachments. Foundation-only so
/// `BotRoomModels.swift` keeps typechecking standalone.
enum BotRoomAttachmentStorage {
    static let rootDirectoryName = "PsycheRoomAttachments"

    static var rootURL: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(rootDirectoryName, isDirectory: true)
    }

    static func directory(forRoomId roomId: String) -> URL {
        rootURL.appendingPathComponent(sanitizedComponent(roomId, fallback: "room"), isDirectory: true)
    }

    static func fileURL(for attachment: BotRoomAttachment) -> URL {
        fileURL(relativePath: attachment.relativePath)
    }

    /// Resolves `relativePath` under `rootURL`, discarding `.` / `..` segments
    /// so a corrupted row can never point outside the attachment store.
    static func fileURL(relativePath: String) -> URL {
        let parts = relativePath.split(separator: "/").map(String.init)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return parts.reduce(rootURL) { $0.appendingPathComponent($1, isDirectory: false) }
    }

    /// Copies `sourceURL` into the room's persistent directory and returns its
    /// metadata. Throws if the copy fails; the caller keeps ownership of the
    /// source file and should remove any temporary copy afterwards.
    static func persist(
        sourceURL: URL,
        roomId: String,
        kind: BotRoomAttachmentKind,
        fileName: String? = nil,
        mimeType: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        duration: Double? = nil
    ) throws -> BotRoomAttachment {
        let fm = FileManager.default
        let dirName = sanitizedComponent(roomId, fallback: "room")
        let dir = rootURL.appendingPathComponent(dirName, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let fallbackName: String
        switch kind {
        case .image: fallbackName = "image.jpg"
        case .video: fallbackName = "video.mov"
        case .file: fallbackName = "file"
        }
        let displayName = normalizedDisplayName(fileName ?? sourceURL.lastPathComponent, fallback: fallbackName)
        let storedName = storedFileName(for: displayName)
        let destURL = dir.appendingPathComponent(storedName)
        if fm.fileExists(atPath: destURL.path) {
            try? fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: sourceURL, to: destURL)

        let attrs = try? fm.attributesOfItem(atPath: destURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return BotRoomAttachment(
            kind: kind,
            fileName: displayName,
            mimeType: mimeType ?? BotRoomAttachmentStorage.mimeType(forFileName: displayName),
            relativePath: "\(dirName)/\(storedName)",
            fileSize: size,
            width: width,
            height: height,
            duration: duration
        )
    }

    static func removeFiles(_ attachments: [BotRoomAttachment]) {
        let fm = FileManager.default
        for attachment in attachments {
            try? fm.removeItem(at: fileURL(for: attachment))
        }
    }

    static func removeRoomDirectory(forRoomId roomId: String) {
        try? FileManager.default.removeItem(at: directory(forRoomId: roomId))
    }

    static func mimeType(forFileName fileName: String) -> String {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        case "bmp": return "image/bmp"
        case "tif", "tiff": return "image/tiff"
        case "mov": return "video/quicktime"
        case "mp4": return "video/mp4"
        case "m4v": return "video/x-m4v"
        case "avi": return "video/x-msvideo"
        case "mkv": return "video/x-matroska"
        case "pdf": return "application/pdf"
        case "txt", "log": return "text/plain"
        case "md", "markdown": return "text/markdown"
        case "json": return "application/json"
        case "csv": return "text/csv"
        case "html", "htm": return "text/html"
        case "xml": return "application/xml"
        case "zip": return "application/zip"
        case "doc": return "application/msword"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xls": return "application/vnd.ms-excel"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "ppt": return "application/vnd.ms-powerpoint"
        case "pptx": return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        default: return "application/octet-stream"
        }
    }

    private static func sanitizedComponent(_ raw: String, fallback: String) -> String {
        let filtered = raw.unicodeScalars.map { scalar -> String in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" {
                return String(scalar)
            }
            return "_"
        }.joined()
        let trimmed = String(filtered.prefix(96))
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func normalizedDisplayName(_ raw: String, fallback: String) -> String {
        let base = (raw as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = base.isEmpty || base == "." || base == ".." ? fallback : base
        return String(name.prefix(180))
    }

    private static func storedFileName(for displayName: String) -> String {
        let ns = displayName as NSString
        let rawExt = ns.pathExtension.lowercased()
        let ext = rawExt.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) } ? rawExt : ""
        let rawStem = ext.isEmpty ? displayName : ns.deletingPathExtension
        var stem = rawStem.unicodeScalars.map { scalar -> String in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" {
                return String(scalar)
            }
            return "_"
        }.joined()
        while stem.contains("__") {
            stem = stem.replacingOccurrences(of: "__", with: "_")
        }
        stem = String(stem.prefix(48))
        if stem.isEmpty { stem = "file" }
        let prefix = String(UUID().uuidString.prefix(8))
        return ext.isEmpty ? "\(prefix)_\(stem)" : "\(prefix)_\(stem).\(ext)"
    }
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
    let attachments: [BotRoomAttachment]

    init(
        id: String = UUID().uuidString,
        roomId: String,
        senderKind: BotRoomMessageSenderKind,
        senderId: String,
        senderName: String,
        text: String,
        mentionedBotIds: [String] = [],
        passIndex: Int = 1,
        createdAt: Date = Date(),
        attachments: [BotRoomAttachment] = []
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
        self.attachments = attachments
    }

    private enum CodingKeys: String, CodingKey {
        case id, roomId, senderKind, senderId, senderName, text
        case mentionedBotIds, passIndex, createdAt, attachments
    }

    /// Hand-rolled decode so rows/JSON written before attachments existed
    /// (missing key) still decode with an empty attachment list.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        roomId = try container.decode(String.self, forKey: .roomId)
        senderKind = try container.decode(BotRoomMessageSenderKind.self, forKey: .senderKind)
        senderId = try container.decode(String.self, forKey: .senderId)
        senderName = try container.decode(String.self, forKey: .senderName)
        text = try container.decode(String.self, forKey: .text)
        mentionedBotIds = try container.decodeIfPresent([String].self, forKey: .mentionedBotIds) ?? []
        passIndex = try container.decodeIfPresent(Int.self, forKey: .passIndex) ?? 1
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        attachments = try container.decodeIfPresent([BotRoomAttachment].self, forKey: .attachments) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(roomId, forKey: .roomId)
        try container.encode(senderKind, forKey: .senderKind)
        try container.encode(senderId, forKey: .senderId)
        try container.encode(senderName, forKey: .senderName)
        try container.encode(text, forKey: .text)
        try container.encode(mentionedBotIds, forKey: .mentionedBotIds)
        try container.encode(passIndex, forKey: .passIndex)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(attachments, forKey: .attachments)
    }
}

extension BotRoomMessage {
    /// Builds the transcript entry handed to `BotRoomEngine`. `attachments`
    /// become plain metadata entries; `attachmentPathResolver` lets the caller
    /// substitute a bot-readable path (the room's staged `/var/psyche/attachments/…`
    /// path) for the store's host path.
    func asTranscriptMessage(
        attachmentPathResolver: ((BotRoomAttachment) -> String)? = nil
    ) -> BotRoomTranscriptMessage {
        BotRoomTranscriptMessage(
            senderId: senderId,
            senderName: senderName,
            isBot: senderKind == .bot,
            text: text,
            timestamp: createdAt.timeIntervalSince1970,
            attachments: attachments.map { attachment in
                BotRoomTranscriptAttachment(
                    kind: attachment.kind.rawValue,
                    fileName: attachment.fileName,
                    localPath: attachmentPathResolver?(attachment)
                        ?? BotRoomAttachmentStorage.fileURL(for: attachment).path,
                    byteCount: attachment.fileSize,
                    width: attachment.width,
                    height: attachment.height,
                    duration: attachment.duration
                )
            }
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

// MARK: - Activity Log Core (adapted from room-activities.ts)

final class BotRoomActivityLog: @unchecked Sendable {
    private let lock = NSLock()
    private var store: [String: [String: [String: BotRoomActivity]]] = [:]
    private let maxEntriesPerRoom: Int

    init(maxEntriesPerRoom: Int = BotRoom.maxActivityEntries) {
        self.maxEntriesPerRoom = max(1, maxEntriesPerRoom)
    }

    /// Records a bot's activity. Returns false when unchanged (default idle).
    @discardableResult
    func set(
        roomId: String,
        botId: String,
        threadId: String = "",
        activity: BotRoomActivity
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var bots = store[roomId] ?? [:]
        var threads = bots[botId] ?? [:]
        let previous = threads[threadId] ?? .idle
        guard previous != activity else { return false }
        if activity == .idle {
            threads.removeValue(forKey: threadId)
        } else {
            threads[threadId] = activity
        }
        if threads.isEmpty {
            bots.removeValue(forKey: botId)
        } else {
            bots[botId] = threads
        }
        if bots.isEmpty {
            store.removeValue(forKey: roomId)
        } else {
            store[roomId] = bots
        }
        return true
    }

    /// Activity for a bot on a thread (or the default idle state).
    func of(roomId: String, botId: String, threadId: String = "") -> BotRoomActivityState {
        lock.lock()
        defer { lock.unlock() }
        let activity = store[roomId]?[botId]?[threadId] ?? .idle
        return BotRoomActivityState(activity: activity)
    }

    /// All thread activities for a bot.
    func activities(roomId: String, botId: String) -> [String: BotRoomActivity] {
        lock.lock()
        defer { lock.unlock() }
        return store[roomId]?[botId] ?? [:]
    }

    /// Threads where the bot is busy (non-idle activity).
    func busyThreads(roomId: String, botId: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard let threads = store[roomId]?[botId] else { return [] }
        return threads.keys.filter { threads[$0]?.isBusy == true }.sorted()
    }

    func busyIn(roomId: String, botId: String, threadId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let threads = store[roomId]?[botId]
        return threads?[threadId]?.isBusy == true || threads?[""]?.isBusy == true
    }

    func forget(roomId: String, botId: String) {
        lock.lock()
        defer { lock.unlock() }
        store[roomId]?.removeValue(forKey: botId)
        if store[roomId]?.isEmpty == true {
            store.removeValue(forKey: roomId)
        }
    }

    func forgetRoom(_ roomId: String) {
        lock.lock()
        defer { lock.unlock() }
        store.removeValue(forKey: roomId)
    }

    /// Entries for the persisted room activity log, newest last.
    func entries(roomId: String) -> [BotRoomActivityEntry] {
        lock.lock()
        defer { lock.unlock() }
        guard let bots = store[roomId] else { return [] }
        var result: [BotRoomActivityEntry] = []
        for (botId, threads) in bots {
            for (threadId, activity) in threads {
                result.append(BotRoomActivityEntry(
                    botId: botId,
                    threadId: threadId,
                    activity: activity,
                    at: 0
                ))
            }
        }
        return result.sorted { $0.botId < $1.botId || ($0.botId == $1.botId && $0.threadId < $1.threadId) }
    }
}
