import Foundation

/// Turns "Exporting chats…" into a line that changes while it works.
struct BackupProgressReporter {

    /// Human label for the unit being counted, e.g. "conversations".
    private let noun: String
    private let total: Int
    private let started: Date
    /// `transient` marks a line the next one should REPLACE - see BackupHistory.LogEntry.isTransient.
    private let emit: (String, _ transient: Bool) -> Void

    /// Throttle state. `nil` until the first throttled update is emitted.
    private var lastEmit: Date?
    private var done = 0

    /// Minimum gap between progress lines.
    private static let interval: TimeInterval = 1.0

    init(noun: String, total: Int,
         emit: @escaping (String, _ transient: Bool) -> Void) {
        self.noun = noun
        self.total = total
        self.started = Date()
        self.emit = emit
    }

    /// Announce the category with the amount of work it involves.
    func begin(_ label: String) {
        emit(total > 0
             ? AppLocalized("\(label) — \(total) \(noun)")
             : label, false)
    }

    /// Record one completed item, emitting at most once a second.
    mutating func step() {
        done += 1
        guard total > 0 else { return }
        let now = Date()
        if let last = lastEmit, now.timeIntervalSince(last) < Self.interval { return }
        guard done > 1 else { lastEmit = now; return }
        lastEmit = now

        let elapsed = now.timeIntervalSince(started)
        let perItem = elapsed / Double(done)
        let remaining = perItem * Double(max(0, total - done))
        emit(AppLocalized("\(done)/\(total) \(noun) · about \(Self.durationText(remaining)) left"),
             true)
    }

    /// Final line for the category: what it produced and how long it took.
    func finish(_ label: String, detail: String? = nil) {
        let elapsed = Date().timeIntervalSince(started)
        let took = Self.durationText(elapsed)
        if let detail {
            emit(AppLocalized("\(label) — \(detail) in \(took)"), false)
        } else {
            emit(AppLocalized("\(label) — \(total) \(noun) in \(took)"), false)
        }
    }

    /// Coarse on purpose: seconds below a minute, whole minutes above.
    static func durationText(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return AppLocalized("less than a second") }
        if seconds < 60 { return AppLocalized("\(Int(seconds.rounded()))s") }
        let minutes = Int((seconds / 60).rounded())
        return AppLocalized("\(minutes)m")
    }
}
