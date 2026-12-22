//
//  OnceInitNoBlockingTests.swift
//  Psyche
//

import Foundation

/// The sources that used to be the single file Agent/Chat/ChatStore.swift - the actor plus the files it
/// was split into - read as one text.
func chatStoreSource() -> String {
    let chat = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Agent/Chat")
    let names = ["ChatStore", "ChatStore+Schema", "ChatStore+SessionCRUD", "ChatStore+SessionList",
                 "ChatStore+Search", "ChatStore+SessionQueries", "ChatStore+Folders",
                 "ChatStore+SessionDeletion", "ChatStore+StoredPreview", "ChatStore+Messages",
                 "ChatStore+Media", "ChatStore+CompactMarkers", "ChatStore+Tombstones",
                 "ChatStore+WebAppShortcuts", "ChatStore+Maintenance", "ChatStore+Helpers",
                 "ChatStore+UsageStats", "ChatStoreModels", "ContentPart+ProviderConversion",
                 "RawMessage+Conversion", "ChatStore+SyncDirty", "ChatStore+SyncRemoteSessions",
                 "ChatStore+SyncRemoteRecords", "ChatStore+BackupRestore"]
    return names.compactMap { try? String(contentsOf: chat.appendingPathComponent($0 + ".swift"), encoding: .utf8) }
        .joined(separator: "\n")
}

var failures = 0
func check(_ l: String, _ a: Bool, _ e: Bool = true) {
    if a == e { print("  ✅ \(l)") } else { print("  ❌ \(l) — expected \(e), got \(a)"); failures += 1 }
}
func checkEq<T: Equatable>(_ l: String, _ a: T, _ b: T) {
    if a == b { print("  ✅ \(l)") } else { print("  ❌ \(l)\n     expected: \(b)\n     actual:   \(a)"); failures += 1 }
}

// MARK: - Model of AppLogger's deferral (mirrors src/ios/Shared/AppLogger.swift)

final class LoggerModel {
    /// Lines that actually reached the system logging stack.
    private(set) var emitted: [String] = []
    private let lock = NSLock()
    private var buffer: [String] = []
    private var depth = 0
    private let bufferCap = 512

    /// Stands in for NSLog + CrashReporter.appendLog.
    var emitHook: (() -> Void)?

    func log(_ message: String) {
        lock.lock()
        let deferring = depth > 0
        if deferring, buffer.count < bufferCap { buffer.append(message) }
        lock.unlock()
        if deferring { return }
        emitHook?()
        lock.lock(); emitted.append(message); lock.unlock()
    }

    func withDeferredLogging<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); depth += 1; lock.unlock()
        defer {
            lock.lock()
            depth -= 1
            let flush = depth == 0
            let pending = flush ? buffer : []
            if flush { buffer.removeAll() }
            lock.unlock()
            for m in pending {
                emitHook?()
                lock.lock(); emitted.append(m); lock.unlock()
            }
        }
        return try body()
    }

    var bufferedCount: Int { lock.lock(); defer { lock.unlock() }; return buffer.count }
}

// MARK: - 1. The deadlock reproduction

print("\n▶️  a blocking logging stack no longer stalls the once body")

let blockingLogger = LoggerModel()
var emitCalls = 0
blockingLogger.emitHook = { emitCalls += 1 }

var emitsDuringUnguardedBody = 0
blockingLogger.emitHook = { emitCalls += 1; emitsDuringUnguardedBody += 1 }
func unguardedOnceBody(_ l: LoggerModel) {
    l.log("[part_flags] backfill done: updated 91234 row(s)")
}
unguardedOnceBody(blockingLogger)
checkEq("unguarded: the log reaches the (blocking) stack inside the once body",
        emitsDuringUnguardedBody, 1)

let guarded = LoggerModel()
var emitsDuringGuardedBody = 0
var bodyFinished = false
guarded.emitHook = { if !bodyFinished { emitsDuringGuardedBody += 1 } }
guarded.withDeferredLogging {
    guarded.log("[iCloudTrace] v1 dirty-row zombie cleanup: deleted=28431")
    guarded.log("[part_flags] backfill done: updated 91234 row(s)")
    checkEq("nothing emitted while still inside the once body", emitsDuringGuardedBody, 0)
    checkEq("but both lines are buffered", guarded.bufferedCount, 2)
    bodyFinished = true
}
checkEq("both lines survive the deferral", guarded.emitted.count, 2)
check("in order", guarded.emitted.first?.contains("zombie cleanup") == true)

// MARK: - 2. Re-entrancy

print("\n▶️  nested deferral: only the outermost flushes")
let nested = LoggerModel()
nested.withDeferredLogging {
    nested.log("outer-1")
    nested.withDeferredLogging {
        nested.log("inner-1")
        checkEq("inner scope emits nothing", nested.emitted.count, 0)
    }
    checkEq("leaving the INNER scope still emits nothing", nested.emitted.count, 0)
    checkEq("both lines buffered", nested.bufferedCount, 2)
    nested.log("outer-2")
}
checkEq("the outermost scope flushes all three", nested.emitted.count, 3)

// MARK: - 3. The buffer is bounded

print("\n▶️  a runaway initializer cannot become a memory problem")
let flood = LoggerModel()
flood.withDeferredLogging {
    for i in 0..<5000 { flood.log("line \(i)") }
    checkEq("buffer is capped at 512", flood.bufferedCount, 512)
}
checkEq("and only the cap is flushed", flood.emitted.count, 512)

// MARK: - 4. Values still come back

print("\n▶️  withDeferredLogging is transparent to its body")
let ret = LoggerModel()
let value = ret.withDeferredLogging { () -> Int in
    ret.log("work")
    return 42
}
checkEq("returns the body's value", value, 42)

enum TestError: Error { case boom }
let thrower = LoggerModel()
var threw = false
do {
    _ = try thrower.withDeferredLogging { () -> Int in
        thrower.log("before the throw")
        throw TestError.boom
    }
} catch { threw = true }
check("rethrows", threw)
checkEq("and still flushes what was buffered before the throw", thrower.emitted.count, 1)

// MARK: - 5. Source invariants

print("\n▶️  the once-init path is clean in the real source")

func read(_ p: String) -> String? { try? String(contentsOfFile: p, encoding: .utf8) }
let cloudSyncSource = ["CloudSyncEngine.swift","CloudSyncLog.swift","CloudSyncEngine+DevicePrefs.swift","CloudSyncEngine+Lifecycle.swift","CloudSyncEngine+ZoneRecord.swift","CloudSyncEngine+RecordMapping.swift","CloudSyncEngine+RemoteRecords.swift","CloudSyncEngine+State.swift","CloudSyncEngine+Secrets.swift","CloudSyncEngine+ConfigMerge.swift","CloudSyncEngine+SessionCache.swift","CloudSyncEngine+Delegate.swift"].compactMap { read("../../Agent/Sync/" + $0) }.joined(separator: "\n")
guard let chatStore = Optional(chatStoreSource()), !chatStore.isEmpty,
      let appLogger = read("../../Shared/AppLogger.swift"),
      let psycheApp = read("../../PsycheApp.swift"),
      !cloudSyncSource.isEmpty else {
    print("  ❌ could not read sources"); failures += 1; exit(1)
}

check("ChatStore.init defers its logging",
      chatStore.contains("AppLogger.withDeferredLogging {"))

func body(of fn: String, in src: String) -> String? {
    guard let r = src.range(of: fn) else { return nil }
    var depth = 0, started = false
    var out = ""
    for ch in src[r.lowerBound...] {
        out.append(ch)
        if ch == "{" { depth += 1; started = true }
        if ch == "}" { depth -= 1; if started && depth == 0 { return out } }
    }
    return out
}
if let ct = body(of: "func createTables()", in: chatStore) {
    check("part_flags backfill is NOT in createTables",
          !ct.contains("UPDATE messages SET part_flags"))
    check("v1 zombie dirty-row DELETE is NOT in createTables",
          !ct.contains("DELETE FROM sync_dirty_records WHERE record_type IN"))
    check("no logging call remains in createTables",
          !ct.contains("iCloudLogger.info") && !ct.contains("iCloudLogger.error"))
    check("ADD COLUMN for part_flags stays in createTables",
          ct.contains("column: \"part_flags\""))
} else {
    check("found createTables", false)
}

check("runDeferredMigrations exists", chatStore.contains("func runDeferredMigrations()"))
check("it runs the part_flags backfill", chatStore.contains("backfillPartFlagsIfNeeded()"))
check("it runs the v1 zombie cleanup", chatStore.contains("cleanupV1ZombieDirtyRowsIfNeeded()"))
check("the launch path calls it", psycheApp.contains("await ChatStore.shared.runDeferredMigrations()"))

check("part_flags backfill is still UserDefaults-guarded",
      chatStore.contains("chatStore.partFlagsBackfillV1Done"))
check("zombie cleanup is still UserDefaults-guarded",
      chatStore.contains("cloudSync.v2.zombieDirtyCleanupV1Done"))

check("the deferral buffer is capped at 512",
      appLogger.contains("< 512") && appLogger.contains("buffer.append"))
check("the flush hops off the caller's thread",
      appLogger.contains("DispatchQueue.global(qos: .utility).async"))
check("deferral is re-entrant (depth-counted)",
      appLogger.contains("depth += 1") && appLogger.contains("depth -= 1"))
check("deferral state is thread-local, not process-global",
      appLogger.contains("threadDictionary"))

check("CloudSyncEngine defers its legacy-cache cleanup",
      cloudSyncSource.contains("DispatchQueue.global(qos: .utility).async { [logger] in"))

print("\n" + String(repeating: "─", count: 60))
if failures == 0 {
    print("✅ All once-init non-blocking tests passed")
    exit(0)
} else {
    print("❌ \(failures) failure(s)")
    exit(1)
}
