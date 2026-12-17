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

actor BotRoutineStore {
    nonisolated let fileURL: URL
    private let fileManager: FileManager
    private var database: BotRoutineDatabase
    private var didLoad = false
    private var readOnlyReason: String?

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

    private func persist() throws {
        if let readOnlyReason = readOnlyReason {
            throw BotRoutineStoreError.unreadableArchive(readOnlyReason)
        }
        do {
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .secondsSince1970
            let data = try encoder.encode(database)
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
        if let index = database.routines.firstIndex(where: { $0.id == routine.id }) {
            database.routines[index] = routine
        } else {
            database.routines.append(routine)
        }
        try persist()
    }

    @discardableResult
    func removeRoutine(id: String) throws -> BotRoutine? {
        ensureLoaded()
        guard let index = database.routines.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = database.routines.remove(at: index)
        try persist()
        return removed
    }

    // MARK: Runs

    func recordRun(_ run: BotRoutineRun) throws {
        ensureLoaded()
        if let index = database.runs.firstIndex(where: { $0.id == run.id }) {
            database.runs[index] = run
        } else {
            database.runs.append(run)
        }
        try persist()
    }

    func updateRun(_ run: BotRoutineRun) throws {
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

    /// Trims the run history to the newest `keepPerRoutine` runs for each routine.
    func pruneRuns(keepPerRoutine: Int = 100) throws {
        ensureLoaded()
        guard keepPerRoutine >= 0 else { return }
        var grouped: [String: [BotRoutineRun]] = [:]
        for run in database.runs {
            grouped[run.routineId, default: []].append(run)
        }
        var keptIds = Set<String>()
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
        database.runs = trimmed
        try persist()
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
        if let index = database.waits.firstIndex(where: { $0.id == wait.id }) {
            database.waits[index] = wait
        } else {
            database.waits.append(wait)
        }
        try persist()
    }

    @discardableResult
    func removeWait(id: String) throws -> Bool {
        ensureLoaded()
        guard let index = database.waits.firstIndex(where: { $0.id == id }) else { return false }
        database.waits.remove(at: index)
        try persist()
        return true
    }

    // MARK: Undo records

    func addUndo(_ record: BotRoutineUndoRecord) throws {
        ensureLoaded()
        database.undos.removeAll { $0.token == record.token }
        database.undos.append(record)
        database.undos.removeAll { $0.expiresAt <= record.createdAt }
        if database.undos.count > BotRoutineLimits.maxUndoRecords {
            database.undos.sort { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.token > rhs.token
            }
            database.undos = Array(database.undos.prefix(BotRoutineLimits.maxUndoRecords))
        }
        try persist()
    }

    func undoRecord(token: String) -> BotRoutineUndoRecord? {
        ensureLoaded()
        return database.undos.first { $0.token == token }
    }

    @discardableResult
    func removeUndo(token: String) throws -> Bool {
        ensureLoaded()
        guard let index = database.undos.firstIndex(where: { $0.token == token }) else { return false }
        database.undos.remove(at: index)
        try persist()
        return true
    }

    func pruneUndos(now: Date) throws {
        ensureLoaded()
        let before = database.undos.count
        database.undos.removeAll { $0.expiresAt <= now }
        guard database.undos.count != before else { return }
        try persist()
    }
}
