//
//  BotRoomContext.swift
//  Psyche - Per-Thread, Per-Bot Room Context Window & Compaction Tracker (Agent/Bots)
//
//  1:1 strict port of OpenMausBot/server/room-context.ts.
//
//  Foundation-only on purpose: this file must typecheck on its own via
//  `xcrun swiftc src/ios/Agent/Bots/BotPeerRoster.swift src/ios/Agent/Bots/BotRoomEngine.swift src/ios/Agent/Bots/BotRoomContext.swift ...`,
//  so it may not reference UIKit / SwiftUI / SQLite3 / Providers anywhere.
//

import Foundation

struct BotRoomMemberContext: Equatable, Sendable {
    var tokens: Int
    var window: Int
    var compactRequested: Bool

    init(tokens: Int, window: Int, compactRequested: Bool = false) {
        self.tokens = tokens
        self.window = window
        self.compactRequested = compactRequested
    }
}

struct BotRoomContextSettings: Codable, Equatable, Sendable {
    static let defaultCompactAt: Double = 0.9
    static let maxCompactAt: Double = 10_000_000

    var autoCompact: Bool
    var roomCompactAt: Double?
    var roomSessions: Bool

    init(autoCompact: Bool = true, roomCompactAt: Double? = nil, roomSessions: Bool = false) {
        self.autoCompact = autoCompact
        if let roomCompactAt, roomCompactAt.isFinite, roomCompactAt > 0, roomCompactAt <= Self.maxCompactAt {
            self.roomCompactAt = roomCompactAt
        } else {
            self.roomCompactAt = nil
        }
        self.roomSessions = roomSessions
    }

    private enum CodingKeys: String, CodingKey {
        case autoCompact
        case roomCompactAt
        case roomSessions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoCompact = try c.decodeIfPresent(Bool.self, forKey: .autoCompact) ?? true
        let at = try c.decodeIfPresent(Double.self, forKey: .roomCompactAt)
        if let at, at.isFinite, at > 0, at <= Self.maxCompactAt {
            roomCompactAt = at
        } else {
            roomCompactAt = nil
        }
        roomSessions = try c.decodeIfPresent(Bool.self, forKey: .roomSessions) ?? false
    }

    /// Mirrors upstream roomSessionsEnabled: env `OMB_ROOM_SESSIONS` trims to
    /// "1" (on) or "0" (off), otherwise the room setting decides.
    static func roomSessionsEnabled(
        _ settings: BotRoomContextSettings?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        let override = environment["OMB_ROOM_SESSIONS"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if override == "1" { return true }
        if override == "0" { return false }
        return settings?.roomSessions == true
    }
}

enum BotRoomResetReason: String, Equatable, Sendable {
    case requested
    case threshold
}

struct BotRoomReset: Equatable, Sendable {
    let reason: BotRoomResetReason
    let percent: Int

    init(reason: BotRoomResetReason, percent: Int) {
        self.reason = reason
        self.percent = percent
    }
}

enum BotRoomContext {
    static let defaultCompactAt: Double = 0.9
    private static let defaultWindowFallback: Int = 128_000

    static func compactTokens(window: Int, settings: BotRoomContextSettings?) -> Int? {
        if settings?.autoCompact == false { return nil }
        let value: Double
        if let at = settings?.roomCompactAt, at.isFinite, at > 0 {
            value = at
        } else {
            value = defaultCompactAt
        }
        return value < 1 ? Int(floor(Double(window) * value)) : Int(floor(value))
    }

    fileprivate static func resolvedWindow(_ window: Int) -> Int {
        window > 0 ? window : defaultWindowFallback
    }

    /// Include replies completed after a later question was queued, provided
    /// their original trigger belongs to that question's history. Replies to
    /// the current question remain independent of one another.
    static func includingEarlierReplies<Message>(
        in history: [Message], replies: [(triggerId: String, message: Message)],
        id: (Message) -> String
    ) -> [Message] {
        let historyIds = Set(history.map(id))
        var included = historyIds
        var result: [Message] = []
        for message in history {
            result.append(message)
            for reply in replies where reply.triggerId == id(message) && !included.contains(id(reply.message)) {
                result.append(reply.message)
                included.insert(id(reply.message))
            }
        }
        return result
    }
}

final class BotRoomContextTracker: @unchecked Sendable {
    private struct Measured {
        var tokens: Int
        var window: Int
        var compactRequested: Bool
        var at: TimeInterval
    }

    private let lock = NSLock()
    private var threads: [String: [String: Measured]] = [:]
    private let idleSec: TimeInterval
    private let nowProvider: @Sendable () -> TimeInterval
    private let heldUntilProvider: (@Sendable (String) -> TimeInterval?)?

    init(
        idleSec: TimeInterval = 1800,
        now: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 },
        heldUntil: (@Sendable (String) -> TimeInterval?)? = nil
    ) {
        self.idleSec = idleSec
        self.nowProvider = now
        self.heldUntilProvider = heldUntil
    }

    func record(threadId: String, botId: String, tokens: Int, window: Int) {
        guard tokens > 0 else { return }
        lock.lock()
        defer { lock.unlock() }

        let previous = liveLocked(threadId: threadId, botId: botId)
        var members = threads[threadId] ?? [:]
        let measured = Measured(
            tokens: tokens,
            window: BotRoomContext.resolvedWindow(window),
            compactRequested: previous?.compactRequested ?? false,
            at: nowProvider()
        )
        members[botId] = measured
        threads[threadId] = members
    }

    func requestCompact(threadId: String, botId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard var current = liveLocked(threadId: threadId, botId: botId),
              var members = threads[threadId] else {
            return false
        }
        current.compactRequested = true
        members[botId] = current
        threads[threadId] = members
        return true
    }

    func forThread(_ threadId: String) -> [String: BotRoomMemberContext]? {
        lock.lock()
        defer { lock.unlock() }

        guard let members = threads[threadId] else { return nil }
        for botId in Array(members.keys) {
            _ = liveLocked(threadId: threadId, botId: botId)
        }
        guard let remaining = threads[threadId], !remaining.isEmpty else {
            return nil
        }
        return remaining.mapValues { measured in
            BotRoomMemberContext(
                tokens: measured.tokens,
                window: measured.window,
                compactRequested: measured.compactRequested
            )
        }
    }

    func dispatch(
        threadId: String,
        botId: String,
        settings: BotRoomContextSettings?
    ) -> BotRoomReset? {
        lock.lock()
        defer { lock.unlock() }

        let reset = takeResetLocked(
            threadId: threadId,
            botId: botId,
            settings: settings
        )
        if BotRoomContextSettings.roomSessionsEnabled(settings) {
            return reset
        }
        // Only the most recent speaker keeps a warm session for this thread.
        if let current = threads[threadId]?[botId] {
            threads[threadId] = [botId: current]
        } else {
            threads.removeValue(forKey: threadId)
        }
        return reset
    }

    func takeReset(
        threadId: String,
        botId: String,
        settings: BotRoomContextSettings?
    ) -> BotRoomReset? {
        lock.lock()
        defer { lock.unlock() }
        return takeResetLocked(
            threadId: threadId,
            botId: botId,
            settings: settings
        )
    }
    func forget(threadId: String) {
        lock.lock()
        defer { lock.unlock() }
        threads.removeValue(forKey: threadId)
    }

    // MARK: - Private Locked Helpers

    private func takeResetLocked(
        threadId: String,
        botId: String,
        settings: BotRoomContextSettings?
    ) -> BotRoomReset? {
        guard let current = liveLocked(threadId: threadId, botId: botId),
              var members = threads[threadId] else {
            return nil
        }
        let percent = Int((Double(current.tokens) / Double(current.window) * 100.0).rounded(.toNearestOrAwayFromZero))
        let limit = BotRoomContext.compactTokens(window: current.window, settings: settings)
        let reason: BotRoomResetReason?
        if current.compactRequested {
            reason = .requested
        } else if let limit, current.tokens >= limit {
            reason = .threshold
        } else {
            reason = nil
        }
        guard let reason else { return nil }
        members.removeValue(forKey: botId)
        if members.isEmpty {
            threads.removeValue(forKey: threadId)
        } else {
            threads[threadId] = members
        }
        return BotRoomReset(reason: reason, percent: percent)
    }

    private func warmUntil(threadId: String, reading: Measured) -> TimeInterval {
        max(reading.at + idleSec, heldUntilProvider?(threadId) ?? 0)
    }

    private func liveLocked(threadId: String, botId: String) -> Measured? {
        guard var members = threads[threadId],
              let current = members[botId] else {
            return nil
        }
        if nowProvider() < warmUntil(threadId: threadId, reading: current) {
            return current
        }
        members.removeValue(forKey: botId)
        if members.isEmpty {
            threads.removeValue(forKey: threadId)
        } else {
            threads[threadId] = members
        }
        return nil
    }
}
