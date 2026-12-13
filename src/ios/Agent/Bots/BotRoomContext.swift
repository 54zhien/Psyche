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

struct BotRoomContextSettings: Equatable, Sendable {
    var autoCompact: Bool
    var roomCompactAt: Double?

    init(autoCompact: Bool = true, roomCompactAt: Double? = nil) {
        self.autoCompact = autoCompact
        self.roomCompactAt = roomCompactAt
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
}

final class BotRoomContextTracker: @unchecked Sendable {
    private struct Measured {
        var tokens: Int
        var window: Int
        var compactRequested: Bool
        var instanceId: String?
        var at: TimeInterval
    }

    private let lock = NSLock()
    private var threads: [String: [String: Measured]] = [:]
    private var dispatchedOn: [String: [String: String]] = [:]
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
        let instanceId = dispatchedOn[threadId]?[botId]
        let measured = Measured(
            tokens: tokens,
            window: BotRoomContext.resolvedWindow(window),
            compactRequested: previous?.compactRequested ?? false,
            instanceId: instanceId,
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
        engineId: String,
        settings: BotRoomContextSettings?
    ) -> (reset: BotRoomReset?, displaced: Bool) {
        lock.lock()
        defer { lock.unlock() }

        let reset = takeResetLocked(threadId: threadId, botId: botId, settings: settings)
        let displaced = dispatchedLocked(threadId: threadId, botId: botId, engineId: engineId)
        return (reset, displaced)
    }

    /// Each engine keeps one warm session per thread, so this turn closes the other members' sessions on its engine.
    @discardableResult
    func dispatched(threadId: String, botId: String, engineId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return dispatchedLocked(threadId: threadId, botId: botId, engineId: engineId)
    }

    func takeReset(
        threadId: String,
        botId: String,
        settings: BotRoomContextSettings?
    ) -> BotRoomReset? {
        lock.lock()
        defer { lock.unlock() }
        return takeResetLocked(threadId: threadId, botId: botId, settings: settings)
    }

    func forget(threadId: String) {
        lock.lock()
        defer { lock.unlock() }
        threads.removeValue(forKey: threadId)
        dispatchedOn.removeValue(forKey: threadId)
    }

    // MARK: - Private Locked Helpers

    private func dispatchedLocked(threadId: String, botId: String, engineId: String) -> Bool {
        var engines = dispatchedOn[threadId] ?? [:]
        engines[botId] = engineId
        dispatchedOn[threadId] = engines

        guard var members = threads[threadId] else { return false }
        var dropped = false
        for (other, reading) in Array(members) {
            // A reading from before its engine was known is assumed to share it.
            if other == botId { continue }
            if let knownInstance = reading.instanceId, knownInstance != engineId { continue }
            members.removeValue(forKey: other)
            dropped = true
        }
        if members.isEmpty {
            threads.removeValue(forKey: threadId)
        } else {
            threads[threadId] = members
        }
        return dropped
    }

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
