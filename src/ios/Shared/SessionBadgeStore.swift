import Foundation
import Combine

/// Diagnostics for the badge/freshness path.
private let logger = AppLogger(category: "SessionBadgeStore")

/// A transient, prioritized status that can be shown as a small corner badge on a session's list-cell
/// icon.
enum SessionBadgeState: String, Codable {
    /// The session's agent task was suspended by the system while backgrounded (the "Interrupted - tap
    /// Resume" condition).
    case paused

    /// Reserved for future use - an explicit iCloud-syncing state, should the implementation ever move the
    /// derived `isRemote` badge into the queue.
    case iCloudSyncing

    /// A background task finished and posted its completion notification, so this session has an unread new
    /// message.
    case unread
}

/// Owns the per-session badge-state queues and their persistence.
@MainActor
final class SessionBadgeStore: ObservableObject {
    static let shared = SessionBadgeStore()

    /// sessionId → ordered badge states (index 0 = highest priority, shown).
    @Published private(set) var badgeStates: [String: [SessionBadgeState]] = [:]

    /// sessionId → state → when the session LAST ENTERED that state.
    private(set) var badgeTimestamps: [String: [SessionBadgeState: Date]] = [:]

    private static let storageKey = "sessionBadgeStates.v1"
    private static let timestampsKey = "sessionBadgeTimestamps.v1"

    private init() {
        restore()
    }

    // MARK: - Query

    /// The badge state to render for `sessionId`, or nil if the queue is empty.
    func topBadge(for sessionId: String) -> SessionBadgeState? {
        badgeStates[sessionId]?.first
    }

    /// Whether `sessionId` currently carries the `.unread` hint.
    func hasUnread(for sessionId: String) -> Bool {
        badgeStates[sessionId]?.contains(.unread) ?? false
    }

    /// The highest-priority *corner-badge* state for `sessionId`, skipping `.unread` (which renders
    /// separately as a top-trailing dot, not through the bottom-trailing corner badge).
    func topCornerBadge(for sessionId: String) -> SessionBadgeState? {
        badgeStates[sessionId]?.first { $0 != .unread }
    }

    /// Whether the session carries any corner-badge state (paused / error / any future non-unread kind)
    /// entered within `window` of now.
    func hasRecentCornerBadge(for sessionId: String, within window: TimeInterval) -> Bool {
        guard let queue = badgeStates[sessionId] else { return false }
        let cutoff = Date().addingTimeInterval(-window)
        return queue.contains { state in
            guard state != .unread else { return false }
            guard let stamped = badgeTimestamps[sessionId]?[state] else { return false }
            return stamped >= cutoff
        }
    }

    /// All session ids currently carrying `.unread`.
    var unreadSessionIds: Set<String> {
        var out: Set<String> = []
        for (sid, queue) in badgeStates where queue.contains(.unread) {
            out.insert(sid)
        }
        return out
    }

    /// All session ids passing `hasRecentCornerBadge(for:within:)`, with the cutoff computed ONCE for the
    /// whole pass (the per-member form allocates a Date per call).
    func freshCornerBadgeSessionIds(within window: TimeInterval) -> Set<String> {
        let cutoff = Date().addingTimeInterval(-window)
        var out: Set<String> = []
        for (sid, queue) in badgeStates {
            guard let stamps = badgeTimestamps[sid] else { continue }
            let fresh = queue.contains { state in
                guard state != .unread else { return false }
                guard let stamped = stamps[state] else { return false }
                return stamped >= cutoff
            }
            if fresh { out.insert(sid) }
        }
        return out
    }

    #if DEBUG
    /// Test injection: set a badge with a back-dated entry stamp so the freshness window is exercisable
    /// from the debug server.
    func debugSetBadge(_ state: SessionBadgeState, for sessionId: String, enteredAt: Date) {
        pushFront(state, for: sessionId, source: .debugInject)
        badgeTimestamps[sessionId, default: [:]][state] = enteredAt
        logger.info(
            "[BadgeStamp] debug-inject sid=\(sessionId.prefix(8)) state=\(state.rawValue) " +
            "enteredAt=\(Self.stampDesc(enteredAt)) age=\(Self.ageDesc(enteredAt))")
        persist()
    }
    #endif

    // MARK: - Mutation

    /// Push `state` to the *front* of the session's queue (highest priority).
    func pushFront(
        _ state: SessionBadgeState,
        for sessionId: String,
        restamp: Bool = true,
        source: StampSource = .push
    ) {
        var queue = badgeStates[sessionId] ?? []
        queue.removeAll { $0 == state }
        queue.insert(state, at: 0)
        badgeStates[sessionId] = queue
        let previous = badgeTimestamps[sessionId]?[state]
        let wrote = restamp || previous == nil
        if wrote {
            let now = Date()
            badgeTimestamps[sessionId, default: [:]][state] = now
            logger.info(
                "[BadgeStamp] write sid=\(sessionId.prefix(8)) state=\(state.rawValue) " +
                "source=\(source.rawValue) restamp=\(restamp) " +
                "old=\(Self.stampDesc(previous)) new=\(Self.stampDesc(now)) " +
                "overwroteAge=\(Self.ageDesc(previous))")
        } else {
            logger.info(
                "[BadgeStamp] keep sid=\(sessionId.prefix(8)) state=\(state.rawValue) " +
                "source=\(source.rawValue) restamp=false kept=\(Self.stampDesc(previous)) " +
                "age=\(Self.ageDesc(previous))")
        }
        persist()
    }

    /// Who asked for a stamp write.
    enum StampSource: String {
        /// A live interruption observed by the owning chat VM.
        case push
        /// The load/pre-warm path re-deriving an interruption that already happened.
        case redetect
        /// Launch/foreground reconcile restoring a marker from the DB tail.
        case reconcile
        /// The one-time repair of stamps polluted by earlier builds.
        case repair
        /// DEBUG injection from the debug RPC.
        case debugInject
    }

    /// Compact, greppable timestamp rendering (`nil` stays visible as "none").
    private static func stampDesc(_ date: Date?) -> String {
        guard let date else { return "none" }
        return String(format: "%.0f", date.timeIntervalSince1970)
    }

    /// How long ago a stamp was, in hours - the number that actually matters against the 24h window.
    private static func ageDesc(_ date: Date?) -> String {
        guard let date else { return "n/a" }
        return String(format: "%.1fh", -date.timeIntervalSinceNow / 3600)
    }

    /// Remove `state` from the session's queue (if present).
    func remove(_ state: SessionBadgeState, for sessionId: String) {
        guard var queue = badgeStates[sessionId] else { return }
        let before = queue.count
        queue.removeAll { $0 == state }
        guard queue.count != before else { return }
        if queue.isEmpty {
            badgeStates.removeValue(forKey: sessionId)
        } else {
            badgeStates[sessionId] = queue
        }
        let dropped = badgeTimestamps[sessionId]?[state]
        badgeTimestamps[sessionId]?.removeValue(forKey: state)
        if badgeTimestamps[sessionId]?.isEmpty == true {
            badgeTimestamps.removeValue(forKey: sessionId)
        }
        logger.info(
            "[BadgeStamp] drop sid=\(sessionId.prefix(8)) state=\(state.rawValue) " +
            "droppedStamp=\(Self.stampDesc(dropped)) age=\(Self.ageDesc(dropped))")
        persist()
    }

    /// Reconcile the `.paused` badges against the authoritative set of currently-interrupted sessions
    /// (derived from the persisted message tail by `ChatStore.interruptedSessionIds`).
    func reconcileInterruptedSessions(
        _ interruptedIds: Set<String>,
        entryDates: [String: Date] = [:],
        trigger: String = "unspecified"
    ) {
        var changed = false
        var firstStamp = 0, keptStamp = 0, fromTailDate = 0, fallbackNow = 0, cleared = 0
        for sid in interruptedIds where badgeStates[sid]?.contains(.paused) != true {
            var queue = badgeStates[sid] ?? []
            queue.insert(.paused, at: 0)
            badgeStates[sid] = queue
            if badgeTimestamps[sid]?[.paused] == nil {
                let tailDate = entryDates[sid]
                let stamp = tailDate ?? Date()
                badgeTimestamps[sid, default: [:]][.paused] = stamp
                firstStamp += 1
                if tailDate != nil { fromTailDate += 1 } else { fallbackNow += 1 }
                if tailDate == nil {
                    logger.info(
                        "[BadgeStamp] reconcile-fallback sid=\(sid.prefix(8)) — no tail date, " +
                        "stamped now (age unverified)")
                }
            } else {
                keptStamp += 1
            }
            changed = true
        }
        for (sid, queue) in badgeStates where queue.contains(.paused) && !interruptedIds.contains(sid) {
            var q = queue
            q.removeAll { $0 == .paused }
            if q.isEmpty { badgeStates.removeValue(forKey: sid) } else { badgeStates[sid] = q }
            badgeTimestamps[sid]?.removeValue(forKey: .paused)
            changed = true
            cleared += 1
        }
        if changed { persist() }
        logger.info(
            "[BadgeReconcile] trigger=\(trigger) interrupted=\(interruptedIds.count) " +
            "tailDatesAvailable=\(entryDates.count) firstStamp=\(firstStamp) " +
            "keptStamp=\(keptStamp) fromTailDate=\(fromTailDate) fallbackNow=\(fallbackNow) " +
            "clearedNoLongerInterrupted=\(cleared) changed=\(changed)")
    }

    /// Correct `.paused` stamps that earlier builds wrote as "now" for sessions that had actually been
    /// interrupted long before.
    func repairPollutedPausedStamps(entryDates: [String: Date]) {
        /// A push racing its own message write can land slightly after it.
        let tolerance: TimeInterval = 5 * 60
        var repaired = 0
        var examined = 0
        var maxShiftHours: Double = 0
        for (sid, tailDate) in entryDates {
            guard let stamped = badgeTimestamps[sid]?[.paused] else { continue }
            examined += 1
            guard stamped > tailDate.addingTimeInterval(tolerance) else { continue }
            let shiftHours = stamped.timeIntervalSince(tailDate) / 3600
            maxShiftHours = max(maxShiftHours, shiftHours)
            logger.info(
                "[BadgeRepair] fix sid=\(sid.prefix(8)) " +
                "wasStamped=\(Self.stampDesc(stamped)) (age \(Self.ageDesc(stamped))) → " +
                "tail=\(Self.stampDesc(tailDate)) (age \(Self.ageDesc(tailDate))) " +
                "shift=\(String(format: "%.1f", shiftHours))h")
            badgeTimestamps[sid, default: [:]][.paused] = tailDate
            repaired += 1
        }
        if repaired > 0 { persist() }
        logger.info(
            "[BadgeRepair] summary examined=\(examined) repaired=\(repaired) " +
            "maxShift=\(String(format: "%.1f", maxShiftHours))h " +
            "tailDatesAvailable=\(entryDates.count)")
    }

    /// Remove a session's entire queue (e.g. when the session is deleted).
    func clearAll(for sessionId: String) {
        guard badgeStates[sessionId] != nil else { return }
        badgeStates.removeValue(forKey: sessionId)
        badgeTimestamps.removeValue(forKey: sessionId)
        persist()
    }

    // MARK: - Persistence

    private func persist() {
        let raw = badgeStates
            .mapValues { $0.filter { $0 != .unread }.map(\.rawValue) }
            .filter { !$0.value.isEmpty }
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
        let rawTs = badgeTimestamps
            .mapValues { perState -> [String: Double] in
                var out: [String: Double] = [:]
                for (state, date) in perState where state != .unread {
                    out[state.rawValue] = date.timeIntervalSince1970
                }
                return out
            }
            .filter { !$0.value.isEmpty }
        if let data = try? JSONEncoder().encode(rawTs) {
            UserDefaults.standard.set(data, forKey: Self.timestampsKey)
        }
    }

    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let raw = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { return }
        var restored: [String: [SessionBadgeState]] = [:]
        for (sessionId, rawStates) in raw {
            let states = rawStates.compactMap { SessionBadgeState(rawValue: $0) }
            if !states.isEmpty { restored[sessionId] = states }
        }
        badgeStates = restored

        if let tsData = UserDefaults.standard.data(forKey: Self.timestampsKey),
           let rawTs = try? JSONDecoder().decode([String: [String: Double]].self, from: tsData) {
            var ts: [String: [SessionBadgeState: Date]] = [:]
            for (sessionId, perState) in rawTs {
                for (rawState, epoch) in perState {
                    guard let state = SessionBadgeState(rawValue: rawState) else { continue }
                    ts[sessionId, default: [:]][state] = Date(timeIntervalSince1970: epoch)
                }
            }
            badgeTimestamps = ts
        }
    }
}
