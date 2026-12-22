import Foundation

private let logger = AppLogger(category: "Backup")

/// Owns the one backup that may be running, so anything on screen can observe or stop it.
@MainActor
final class BackupRunController: ObservableObject {
    static let shared = BackupRunController()

    /// History id of the run in flight, if any.
    @Published private(set) var runningRecordId: UUID?
    /// Latest progress line, mirrored for callers that do not read history.
    @Published private(set) var statusText: String = ""

    private var task: Task<Void, Never>?

    var isRunning: Bool { runningRecordId != nil }

    private init() {}

    /// Register the running task.
    private var runToken = UUID()

    @discardableResult
    func started(task: Task<Void, Never>) -> Bool {
        guard !isRunning else {
            logger.warning("[Backup] start refused — a backup is already running")
            task.cancel()
            return false
        }
        self.task = task
        self.runToken = UUID()
        self.runningRecordId = UUID()
        BackupKeepAlive.begin()
        return true
    }

    /// The token a caller must present to `finished(token:)`.
    var currentToken: UUID { runToken }

    /// Point the controller at the real history record for this run.
    func attach(recordId: UUID) { runningRecordId = recordId }

    func update(status: String) { statusText = status }

    /// Tear down, but only if `token` still owns the controller.
    func finished(token: UUID) {
        guard token == runToken else {
            logger.info("[Backup] ignoring finish from a superseded run")
            return
        }
        finished()
    }

    func finished() {
        runningRecordId = nil
        statusText = ""
        task = nil
        BackupKeepAlive.end()
        if BackupScreenAwake.isEnabled {
            BackupScreenAwake.set(false)
        }
    }

    /// Stop the running backup.
    func stop() {
        guard let task else { return }
        logger.info("[Backup] user requested stop")
        task.cancel()
    }

    /// Stop AND discard the partial work, so the next run starts clean.
    func stopAndDiscard() {
        stop()
        BackupExportJournal.abandonInProgress()
        logger.info("[Backup] user requested stop + discard")
    }
}
