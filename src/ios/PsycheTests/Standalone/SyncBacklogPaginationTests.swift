// Run the app's backlog reader, checkpointing and actor scheduling against
// SQLite in memory. Keep defaults, CloudKit and the app database untouched.
import Foundation

let ios = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let source = try String(contentsOf: ios.appendingPathComponent("Agent/Chat/ChatStore+SyncDirty.swift"), encoding: .utf8)
func section(_ start: String, _ end: String) -> String {
    let lower = source.range(of: start)!.lowerBound
    let upper = source.range(of: end, range: lower..<source.endIndex)!.lowerBound
    return String(source[lower..<upper]).replacingOccurrences(of: "UserDefaults.", with: "MemoryDefaults.")
}
let script = """
import Foundation
import SQLite3
final class MemoryDefaults {
    static let standard = MemoryDefaults()
    var values: [String: Any] = [:]
    func set(_ value: Any, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
    func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    func double(forKey key: String) -> Double { values[key] as? Double ?? 0 }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
}
struct Log { func info(_ text: String) {} }
actor Store {
    let iCloudLogger = Log()
    let syncZoneName = "test"
    var db: OpaquePointer?
    var historicalScanTask: Task<Void, Never>?
    var staged: [String] = []
    func countDirtyRecords() -> (total: Int, byType: [String: Int]) { (0, [:]) }
    func stageSessionAndChildrenForReupload(sessionId: String, priority: Int) {
        precondition(priority == 1)
        staged.append(sessionId)
    }
    func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        precondition(sqlite3_bind_text(stmt, index, value, -1, transient) == SQLITE_OK)
    }
\(section("    func markAllLocalForReupload(", "    /// Stage one session"))
\(section("    private func kickHistoricalBacklogScan(", "    /// Force-mark a session and"))
\(section("    func clearMigrationBacklog()", "    /// Count V2 records"))
""" + #"""

    func verify() async {
        precondition(sqlite3_open(":memory:", &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            CREATE TABLE sessions (id TEXT PRIMARY KEY, updated_at REAL NOT NULL);
            CREATE TABLE messages (session_id TEXT);
            CREATE TABLE sync_dirty_records (priority INTEGER);
            CREATE INDEX idx_sessions_updated_at ON sessions(updated_at DESC);
            CREATE INDEX idx_messages_session ON messages(session_id);
            WITH RECURSIVE n(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM n WHERE x<300)
            INSERT INTO sessions SELECT printf('%04d',x), 1700000000.5+x/139 FROM n ORDER BY x DESC;
            INSERT INTO messages SELECT id FROM sessions;
            INSERT INTO sessions VALUES ('empty', 1700000001.5);
            """
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        markAllLocalForReupload()
        precondition(staged.count == 100)
        let first = historicalScanTask!
        markAllLocalForReupload()
        precondition(first == historicalScanTask)
        _ = clearMigrationBacklog()
        precondition(historicalScanTask == nil && first.isCancelled)
        await first.value
        precondition(staged.count == 100)

        // Resume after cancellation. A forced restart supersedes the queued
        // scan, and simultaneous normal kicks must all share its replacement.
        kickHistoricalBacklogScan(force: false)
        let replaced = historicalScanTask!
        kickHistoricalBacklogScan(force: true)
        let active = historicalScanTask!
        precondition(replaced.isCancelled && active != replaced)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask { await self.markAllLocalForReupload() }
            }
        }
        await active.value
        precondition(staged.count == 301 && Set(staged).count == 301 && !staged.contains("empty"))
        precondition(MemoryDefaults.standard.double(forKey: Self.backlogTimestampKey) == 0)

        // Timestamp-only checkpoints from earlier versions should replay
        // the tied edge, even when a stale ID from a different time exists.
        saveBacklogCursor((id: "9999", updatedAt: 1700000001.5))
        precondition(backlogWindow(before: 1700000000.5)?.first?.id == "0000")
        precondition(sqlite3_exec(db, "DROP TABLE messages", nil, nil, nil) == SQLITE_OK)
        precondition(backlogWindow() == nil)
        print("Backlog pagination, cancellation and concurrent restarts passed")
    }
}
await Store().verify()
"""#

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
process.arguments = ["swift", "-"]
let pipe = Pipe()
process.standardInput = pipe
try process.run()
pipe.fileHandleForWriting.write(Data(script.utf8))
pipe.fileHandleForWriting.closeFile()
process.waitUntilExit()
exit(process.terminationStatus)
