import Foundation

/// Decides whether a session-list refresh may run now or must wait out a cooldown.
enum SessionRefreshScheduler {

    /// Minimum idle time between the end of one refresh and the start of the next.
    static let cooldown: TimeInterval = 3

    enum Decision: Equatable {
        /// Nothing has run recently enough to matter - go.
        case runNow
        /// Wait this long, then run.
        case `defer`(TimeInterval)
    }

    /// Parameters.
    static func decide(
        now: Date,
        lastFinishedAt: Date?,
        cooldown: TimeInterval = SessionRefreshScheduler.cooldown
    ) -> Decision {
        guard let last = lastFinishedAt else { return .runNow }

        let elapsed = now.timeIntervalSince(last)

        if elapsed < -1 { return .runNow }

        guard elapsed < cooldown else { return .runNow }
        return .defer(max(cooldown - elapsed, 0.001))
    }
}
