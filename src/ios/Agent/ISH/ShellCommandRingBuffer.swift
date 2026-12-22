import Foundation

struct ShellCommandEntry {
    let index: Int
    let startedAt: Date
    let command: String
    let sessionId: String
    var exitCode: Int?
    var duration: TimeInterval?
    var exitedAt: Date?
}

actor ShellCommandRingBuffer {
    static let shared = ShellCommandRingBuffer()
    private let capacity = 10
    private var entries: [ShellCommandEntry] = []
    private var counter = 0

    private static let _lock = NSLock()
    nonisolated(unsafe) private static var _runningCount = 0
    nonisolated(unsafe) private static var _lastSnapshot: [ShellCommandEntry] = []

    nonisolated static var hasRunningCommand: Bool {
        _lock.lock(); defer { _lock.unlock() }
        return _runningCount > 0
    }

    nonisolated static var syncSnapshot: [ShellCommandEntry] {
        _lock.lock(); defer { _lock.unlock() }
        return _lastSnapshot
    }

    func didStart(command: String, sessionId: String) -> Int {
        let idx = counter
        counter += 1
        let trimmed = command.count > 500 ? String(command.prefix(500)) : command
        let entry = ShellCommandEntry(
            index: idx,
            startedAt: Date(),
            command: trimmed,
            sessionId: sessionId
        )
        entries.append(entry)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        liveStarts.insert(idx)
        Self._lock.lock()
        Self._runningCount += 1
        Self._lastSnapshot = entries
        Self._lock.unlock()
        return idx
    }

    func didExit(index: Int, exitCode: Int) {
        finish(index: index, exitCode: exitCode)
    }

    /// Terminal state for a command that never returned an exit code - it threw, was cancelled, or its
    /// process was killed.
    func didAbort(index: Int) {
        finish(index: index, exitCode: nil)
    }

    /// Shared terminal transition.
    private func finish(index: Int, exitCode: Int?) {
        guard liveStarts.remove(index) != nil else { return }

        if let pos = entries.firstIndex(where: { $0.index == index }) {
            let now = Date()
            entries[pos].exitCode = exitCode
            entries[pos].exitedAt = now
            entries[pos].duration = now.timeIntervalSince(entries[pos].startedAt)
        }
        Self._lock.lock()
        Self._runningCount = max(0, Self._runningCount - 1)
        Self._lastSnapshot = entries
        Self._lock.unlock()
    }

    /// Indices handed out by `didStart` that have not yet reached a terminal state.
    private var liveStarts: Set<Int> = []

    func snapshot() -> [ShellCommandEntry] {
        entries
    }
}
