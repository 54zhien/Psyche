//
//  BotRoutineStore.swift
//  Psyche - JSON persistence for Bot routines, runs, waits and undo records (Agent/Bots)
//
//  A resilient file actor: routines live in one JSON archive under the Psyche bot
//  directory (injected by the app; `defaultFileURL()` is the standalone fallback).
//  Writes are atomic. An unreadable archive is preserved as a `.corrupt-<time>`
//  copy and the store becomes read-only rather than overwriting it.
//
//  Foundation only so the standalone routine checks can compile it directly.
//

import Foundation

enum BotRoutineStoreError: Error, Equatable, Sendable, LocalizedError {
    case unreadableArchive(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableArchive(let reason):
            return "Routine storage is read-only: \(reason)"
        case .writeFailed(let reason):
            return "Could not save routines: \(reason)"
        }
    }
}

extension Notification.Name {
    static let botRoutinesDidChange = Notification.Name("PsycheBotRoutinesDidChange")
}

actor BotRoutineStore {
    nonisolated let fileURL: URL
    private let fileManager: FileManager
    private var database: BotRoutineDatabase
    private var didLoad = false
    private var readOnlyReason: String?
    private var invalidatedRunIds = Set<String>()

    init(fileURL: URL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.database = BotRoutineDatabase()
    }

    /// Fallback location when the app has not injected its App Group bot directory.
    static func defaultFileURL(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base
            .appendingPathComponent("Psyche", isDirectory: true)
            .appendingPathComponent("bots", isDirectory: true)
            .appendingPathComponent("routines", isDirectory: true)
            .appendingPathComponent("routines.json")
    }

    // MARK: Loading & saving

    /// Loads the archive if it has not been loaded yet. Read errors never throw: they are
    /// recorded in `readOnlyReason` and the store serves an empty database.
    func load() {
        ensureLoaded()
    }

    func readOnlyMessage() -> String? {
        ensureLoaded()
        return readOnlyReason
    }

    func isReadOnly() -> Bool {
        ensureLoaded()
        return readOnlyReason != nil
    }

    private func ensureLoaded() {
        guard !didLoad else { return }
        didLoad = true
        guard fileManager.fileExists(atPath: fileURL.path) else {
            database = BotRoutineDatabase()
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            database = try decoder.decode(BotRoutineDatabase.self, from: data)
        } catch {
            let reason = "Could not read \(fileURL.lastPathComponent): \(error.localizedDescription)"
            readOnlyReason = reason
            let backupURL = corruptBackupURL()
            try? fileManager.copyItem(at: fileURL, to: backupURL)
            database = BotRoutineDatabase()
        }
    }

    private func corruptBackupURL() -> URL {
        let stamp = Int(Date().timeIntervalSince1970)
        let directory = fileURL.deletingLastPathComponent()
        return directory.appendingPathComponent("\(fileURL.lastPathComponent).corrupt-\(stamp)")
    }

    private func persist(_ snapshot: BotRoutineDatabase) throws {
        if let readOnlyReason = readOnlyReason {
            throw BotRoutineStoreError.unreadableArchive(readOnlyReason)
        }
        do {
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            let data = try encoder.encode(snapshot)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            throw BotRoutineStoreError.writeFailed(error.localizedDescription)
        }
    }

    // MARK: Routines

    func listRoutines() -> [BotRoutine] {
        ensureLoaded()
        return database.routines.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id < rhs.id
        }
    }

    func routine(id: String) -> BotRoutine? {
        ensureLoaded()
        return database.routines.first { $0.id == id }
    }

    func routines(forBot botId: String) -> [BotRoutine] {
        ensureLoaded()
        return listRoutines().filter { routine in
            routine.botId == botId || routine.target.botId == botId
        }
    }

    func routines(forRoom roomId: String) -> [BotRoutine] {
        ensureLoaded()
        return listRoutines().filter { routine in
            routine.target.roomId == roomId || routine.deliverToRoomId == roomId
        }
    }

    func routinesDue(at date: Date) -> [BotRoutine] {
        ensureLoaded()
        return listRoutines().filter { routine in
            guard routine.enabled, routine.pause == nil else { return false }
            guard let nextRunAt = routine.nextRunAt else { return false }
            return nextRunAt <= date
        }
    }

    func upsertRoutine(_ routine: BotRoutine) throws {
        ensureLoaded()
        var next = database
        if let index = next.routines.firstIndex(where: { $0.id == routine.id }) {
            next.routines[index] = routine
        } else {
            next.routines.append(routine)
        }
        try persist(next)
        database = next
        NotificationCenter.default.post(name: .botRoutinesDidChange, object: nil)
    }

    /// Update an existing routine without recreating one removed during an
    /// asynchronous fire. User disables cancel outstanding work atomically.
    @discardableResult
    func replaceRoutine(_ routine: BotRoutine, ifUnchangedFrom expected: BotRoutine? = nil,
                        cancelOutstanding: Bool = false, at now: Date) throws -> Bool {
        ensureLoaded()
        guard let index = database.routines.firstIndex(where: { $0.id == routine.id }) else { return false }
        if let expected, database.routines[index] != expected { return false }
        var next = database
        next.routines[index] = routine
        if cancelOutstanding {
            Self.cancelOutstandingRuns(in: &next, routineId: routine.id, at: now, reason: "Routine was disabled.")
        }
        try persist(next)
        database = next
        if cancelOutstanding {
            invalidatedRunIds.formUnion(next.runs.filter { $0.routineId == routine.id }.map(\.id))
        }
        NotificationCenter.default.post(name: .botRoutinesDidChange, object: nil)
        return true
    }

    private static func cancelOutstandingRuns(in database: inout BotRoutineDatabase, routineId: String, at now: Date, reason: String) {
        for index in database.runs.indices where database.runs[index].routineId == routineId {
            switch database.runs[index].status {
            case .pending, .running, .paused:
                database.runs[index].status = .cancelled
                database.runs[index].error = reason
                database.runs[index].finishedAt = now
                database.runs[index].updatedAt = now
            default: break
            }
        }
    }

    /// Merge only execution bookkeeping into the current configuration.
    /// A callback must never overwrite edits made while its provider awaited.
    func updateRuntimeState(_ routine: BotRoutine, for runId: String) throws {
        ensureLoaded()
        guard !invalidatedRunIds.contains(runId),
              let index = database.routines.firstIndex(where: { $0.id == routine.id }) else { return }
        var next = database
        next.routines[index].lastRunAt = routine.lastRunAt
        next.routines[index].failureStreak = routine.failureStreak
        next.routines[index].warning = routine.warning
        next.routines[index].heldFor = routine.heldFor
        next.routines[index].checkState = routine.checkState
        next.routines[index].updatedAt = max(next.routines[index].updatedAt, routine.updatedAt)
        try persist(next)
        database = next
        NotificationCenter.default.post(name: .botRoutinesDidChange, object: nil)
    }

    @discardableResult
    func removeRoutine(id: String) throws -> BotRoutine? {
        ensureLoaded()
        guard let index = database.routines.firstIndex(where: { $0.id == id }) else { return nil }
        var next = database
        let removed = next.routines.remove(at: index)
        Self.cancelOutstandingRuns(in: &next, routineId: id, at: Date(), reason: "Routine was removed.")
        try persist(next)
        database = next
        invalidatedRunIds.formUnion(next.runs.filter { $0.routineId == id }.map(\.id))
        NotificationCenter.default.post(name: .botRoutinesDidChange, object: nil)
        return removed
    }

    // MARK: Runs

    func recordRun(_ run: BotRoutineRun) throws {
        ensureLoaded()
        var next = database
        if let index = next.runs.firstIndex(where: { $0.id == run.id }) {
            next.runs[index] = run
        } else {
            next.runs.append(run)
        }
        try persist(next)
        database = next
    }

    /// Scheduling may suspend between reading a routine and writing its run.
    /// Reject that write if the person changed or removed the routine.
    @discardableResult
    func recordRun(_ run: BotRoutineRun, ifCurrent routine: BotRoutine) throws -> Bool {
        ensureLoaded()
        guard database.routines.contains(routine) else { return false }
        try recordRun(run)
        return true
    }

    func updateRun(_ run: BotRoutineRun) throws {
        try recordRun(run)
    }

    @discardableResult
    func updatePendingRun(_ run: BotRoutineRun, ifCurrent routine: BotRoutine) throws -> Bool {
        ensureLoaded()
        guard !invalidatedRunIds.contains(run.id),
              database.routines.contains(routine),
              database.runs.contains(where: { $0.id == run.id && $0.status == .pending }) else { return false }
        try recordRun(run)
        return true
    }

    /// Ignore a late callback after cancellation, deletion or recovery.
    @discardableResult
    func finishRunningRun(_ run: BotRoutineRun) throws -> Bool {
        ensureLoaded()
        guard let index = database.runs.firstIndex(where: { $0.id == run.id }),
              database.runs[index].status == .running,
              !invalidatedRunIds.contains(run.id),
              database.routines.contains(where: { $0.id == run.routineId }) else { return false }
        var next = database
        next.runs[index] = run
        try persist(next)
        database = next
        return true
    }

    func enqueueRetry(_ run: BotRoutineRun, after failedRunId: String) throws {
        ensureLoaded()
        guard !invalidatedRunIds.contains(failedRunId),
              database.routines.contains(where: { $0.id == run.routineId }),
              database.runs.contains(where: { $0.id == failedRunId && $0.status == .failed }) else { return }
        try recordRun(run)
    }

    func run(id: String) -> BotRoutineRun? {
        ensureLoaded()
        return database.runs.first { $0.id == id }
    }

    /// Runs newest first (by scheduled time, then creation time).
    func runs(routineId: String? = nil, limit: Int = 50) -> [BotRoutineRun] {
        ensureLoaded()
        var filtered = database.runs
        if let routineId = routineId {
            filtered = filtered.filter { $0.routineId == routineId }
        }
        filtered.sort { lhs, rhs in
            if lhs.scheduledFor != rhs.scheduledFor { return lhs.scheduledFor > rhs.scheduledFor }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id > rhs.id
        }
        if limit >= 0 {
            return Array(filtered.prefix(limit))
        }
        return filtered
    }

    /// Work queues are independent of the display history and its page limit.
    func activeRuns(status: BotRoutineRunStatus, dueBy: Date? = nil) -> [BotRoutineRun] {
        ensureLoaded()
        return database.runs.filter { run in
            guard run.status == status else { return false }
            if let dueBy { return run.scheduledFor <= dueBy }
            return true
        }
    }

    /// Retention applies only to completed history, never outstanding work.
    func pruneRuns(keepPerRoutine: Int = 100) throws {
        ensureLoaded()
        guard keepPerRoutine >= 0 else { return }
        var grouped: [String: [BotRoutineRun]] = [:]
        var keptIds = Set<String>()
        for run in database.runs {
            switch run.status {
            case .pending, .running, .paused, .needsAttention:
                keptIds.insert(run.id)
            default:
                grouped[run.routineId, default: []].append(run)
            }
        }
        for (_, runs) in grouped {
            let sorted = runs.sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.id > rhs.id
            }
            for run in sorted.prefix(keepPerRoutine) {
                keptIds.insert(run.id)
            }
        }
        let trimmed = database.runs.filter { keptIds.contains($0.id) }
        guard trimmed.count != database.runs.count else { return }
        var next = database
        next.runs = trimmed
        try persist(next)
        database = next
    }

    // MARK: Waits

    func listWaits() -> [BotRoutineWait] {
        ensureLoaded()
        return database.waits.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id < rhs.id
        }
    }

    func wait(id: String) -> BotRoutineWait? {
        ensureLoaded()
        return database.waits.first { $0.id == id }
    }

    func upsertWait(_ wait: BotRoutineWait) throws {
        ensureLoaded()
        var next = database
        if let index = next.waits.firstIndex(where: { $0.id == wait.id }) {
            next.waits[index] = wait
        } else {
            next.waits.append(wait)
        }
        try persist(next)
        database = next
    }

    @discardableResult
    func removeWait(id: String) throws -> Bool {
        ensureLoaded()
        guard let index = database.waits.firstIndex(where: { $0.id == id }) else { return false }
        var next = database
        next.waits.remove(at: index)
        try persist(next)
        database = next
        return true
    }

    /// Drops the oldest ended waits once more than `keepEnded` have finished.
    /// Open waits are never touched; recent ended waits stay for inspection.
    func pruneEndedWaits(keepEnded: Int = 100) throws {
        ensureLoaded()
        guard keepEnded >= 0 else { return }
        let ended = database.waits.filter { $0.endedAt != nil }
        guard ended.count > keepEnded else { return }
        let sorted = ended.sorted { lhs, rhs in
            let l = lhs.endedAt ?? lhs.createdAt
            let r = rhs.endedAt ?? rhs.createdAt
            if l != r { return l > r }
            return lhs.id > rhs.id
        }
        let keepIds = Set(sorted.prefix(keepEnded).map(\.id))
        let remaining = database.waits.filter { $0.endedAt == nil || keepIds.contains($0.id) }
        guard remaining.count != database.waits.count else { return }
        var next = database
        next.waits = remaining
        try persist(next)
        database = next
    }

    // MARK: Undo records

    func addUndo(_ record: BotRoutineUndoRecord) throws {
        ensureLoaded()
        var next = database
        next.undos.removeAll { $0.token == record.token }
        next.undos.append(record)
        next.undos.removeAll { $0.expiresAt <= record.createdAt }
        if next.undos.count > BotRoutineLimits.maxUndoRecords {
            next.undos.sort { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.token > rhs.token
            }
            next.undos = Array(next.undos.prefix(BotRoutineLimits.maxUndoRecords))
        }
        try persist(next)
        database = next
    }

    func undoRecord(token: String) -> BotRoutineUndoRecord? {
        ensureLoaded()
        return database.undos.first { $0.token == token }
    }

    @discardableResult
    func removeUndo(token: String) throws -> Bool {
        ensureLoaded()
        guard let index = database.undos.firstIndex(where: { $0.token == token }) else { return false }
        var next = database
        next.undos.remove(at: index)
        try persist(next)
        database = next
        return true
    }

    func pruneUndos(now: Date) throws {
        ensureLoaded()
        let before = database.undos.count
        let remaining = database.undos.filter { $0.expiresAt > now }
        guard remaining.count != before else { return }
        var next = database
        next.undos = remaining
        try persist(next)
        database = next
    }
}
