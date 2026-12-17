//
//  BotAPITriggerDispatcherChecks.swift
//  Standalone checks for BotAPIThreadStore (persistent thread state backing
//  BotAPITriggerDispatcher). The dispatcher itself depends on app-only types
//  (ChatStore, BotRuntime, BotApprovalCenter) and is compiled only in the app
//  target; this file exercises the Foundation-only store directly.
//
//  xcrun swiftc src/ios/Agent/Bots/BotAPIThreadStore.swift \
//    src/ios/PsycheTests/Standalone/BotAPITriggerDispatcherChecks.swift \
//    -o /tmp/psyche-bot-api-thread-store-checks
//

import Foundation

final class ThreadStoreTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ date: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.value = date
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        value = value.addingTimeInterval(seconds)
        lock.unlock()
    }
}

@main
enum BotAPITriggerDispatcherChecks {
    static func main() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("psyche-bot-api-thread-store-\(UUID().uuidString)", isDirectory: true)
        var failures = 0

        func expect(_ condition: Bool, _ message: String) {
            if !condition {
                failures += 1
                print("FAIL: \(message)")
            }
        }

        func makeDirectory(_ name: String) -> URL {
            let url = root.appendingPathComponent(name, isDirectory: true)
            do {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                failures += 1
                print("FAIL: could not create test directory \(name): \(error)")
            }
            return url
        }

        func makeStore(
            _ fileURL: URL,
            clock: ThreadStoreTestClock
        ) -> BotAPIThreadStore {
            BotAPIThreadStore(fileURL: fileURL, now: { clock.now() })
        }

        func decodeObject(at url: URL) -> [String: Any]? {
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            return object
        }

        defer {
            try? fm.removeItem(at: root)
        }

        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            print("FAIL: could not create temp root: \(error)")
            exit(1)
        }

        // MARK: Default path shape (no filesystem side effects)

        let defaultURL = BotAPIThreadStore.defaultFileURL()
        expect(defaultURL.lastPathComponent == "threads.json", "default file name is threads.json")
        let defaultComponents = defaultURL.pathComponents
        expect(defaultComponents.count >= 4, "default file URL has nested directory components")
        if defaultComponents.count >= 4 {
            let suffix = Array(defaultComponents.suffix(4))
            expect(
                suffix == ["Psyche", "bots", "api", "threads.json"],
                "default path ends with Psyche/bots/api/threads.json (got \(suffix.joined(separator: "/")))"
            )
        }
        expect(BotAPIThreadStore.maxTrackedThreads == 100, "store keeps at most 100 threads")
        expect(BotAPIThreadStore.activeTTL == 60 * 60, "active TTL is 1 hour")
        expect(BotAPIThreadStore.completedTTL == 24 * 60 * 60, "completed TTL is 24 hours")

        // MARK: Persistence roundtrip across every state

        let roundtripDir = makeDirectory("roundtrip")
        let roundtripFile = roundtripDir.appendingPathComponent("threads.json")
        let clock = ThreadStoreTestClock()
        do {
            let store = makeStore(roundtripFile, clock: clock)
            expect(store.record(botId: "bot-a", threadId: "missing") == nil, "missing record is nil")
            expect(!fm.fileExists(atPath: roundtripFile.path), "no file before first mutation")

            let created = store.setState(botId: "bot-a", threadId: "thread-1", state: .working)
            expect(created?.botId == "bot-a", "working record keeps botId")
            expect(created?.threadId == "thread-1", "working record keeps threadId")
            expect(created?.state == .working, "working state is returned")
            expect(created?.updatedAt == clock.now(), "working updatedAt uses clock")
            expect(created?.createdAt == clock.now(), "working createdAt uses clock")
            expect(created?.lastActivityAt == clock.now(), "working lastActivityAt set")

            clock.advance(5)
            let approval = store.setState(botId: "bot-a", threadId: "thread-1", state: .needsApproval)
            expect(approval?.state == .needsApproval, "needsApproval state is stored")
            expect(
                approval?.createdAt == created?.createdAt,
                "state update preserves createdAt"
            )
            expect(approval?.updatedAt == clock.now(), "state update bumps updatedAt")
            expect(store.state(botId: "bot-a", threadId: "thread-1") == .needsApproval, "state lookup sees needsApproval")

            clock.advance(5)
            let completed = store.setState(
                botId: "bot-a",
                threadId: "thread-1",
                state: .completed(reply: "line one\nline two"),
                at: clock.now()
            )
            expect(completed?.state == .completed(reply: "line one\nline two"), "completed reply is stored")
            expect(completed?.createdAt == created?.createdAt, "completed update preserves createdAt")
            expect(store.record(botId: "bot-a", threadId: "thread-1")?.state == .completed(reply: "line one\nline two"), "completed lookup matches")

            // Empty reply is valid (turn produced no visible text).
            _ = store.setState(botId: "bot-a", threadId: "thread-2", state: .completed(reply: ""))
            expect(store.record(botId: "bot-a", threadId: "thread-2")?.state == .completed(reply: ""), "empty completed reply decodes")

            expect(fm.fileExists(atPath: roundtripFile.path), "mutations write threads.json")

            // On-disk shape: status strings + reply + timestamps.
            if let object = decodeObject(at: roundtripFile),
               let records = object["records"] as? [[String: Any]] {
                expect(object["version"] as? Int == 1, "file carries schema version 1")
                expect(records.count == 2, "file contains both records")
                let first = records.first(where: { ($0["threadId"] as? String) == "thread-1" })
                expect(first?["status"] as? String == "completed", "completed status encodes as string")
                expect(first?["reply"] as? String == "line one\nline two", "completed reply encodes on disk")
                expect(first?["botId"] as? String == "bot-a", "botId encodes on disk")
                expect(first?["updatedAt"] != nil, "updatedAt encodes on disk")
                expect(first?["createdAt"] != nil, "createdAt encodes on disk")
            } else {
                expect(false, "threads.json is valid JSON with a records array")
            }

            // Reload with a fresh instance: persisted state must be identical.
            let beforeReload = store.allRecords()
            let reloaded = makeStore(roundtripFile, clock: clock)
            let afterReload = reloaded.allRecords()
            expect(afterReload == beforeReload, "reload returns identical records")
            expect(reloaded.record(botId: "bot-a", threadId: "thread-1")?.state == .completed(reply: "line one\nline two"), "reloaded completed state matches")
            expect(reloaded.record(botId: "bot-a", threadId: "thread-2")?.state == .completed(reply: ""), "reloaded empty reply matches")
            expect(reloaded.record(botId: "bot-b", threadId: "thread-1") == nil, "records are scoped by botId")

            // Remove is scoped + persisted.
            expect(reloaded.remove(botId: "bot-a", threadId: "thread-1") == true, "remove reports removal")
            expect(reloaded.remove(botId: "bot-a", threadId: "thread-1") == false, "second remove is a no-op")
            expect(reloaded.record(botId: "bot-a", threadId: "thread-1") == nil, "removed record is gone")
            let afterRemoveReload = makeStore(roundtripFile, clock: clock)
            expect(afterRemoveReload.record(botId: "bot-a", threadId: "thread-1") == nil, "remove persists across reload")
            expect(afterRemoveReload.record(botId: "bot-a", threadId: "thread-2") != nil, "unrelated record survives remove")

            expect(afterRemoveReload.removeAll() == 1, "removeAll returns removed count")
            expect(makeStore(roundtripFile, clock: clock).allRecords().isEmpty, "removeAll persists across reload")
        }

        // MARK: Empty/missing directory creation for injected file URL

        let nestedDir = makeDirectory("nested-parent").appendingPathComponent("a/b/c", isDirectory: true)
        let nestedFile = nestedDir.appendingPathComponent("threads.json")
        let nestedStore = makeStore(nestedFile, clock: ThreadStoreTestClock())
        expect(nestedStore.record(botId: "bot", threadId: "t") == nil, "missing nested file loads empty")
        _ = nestedStore.setState(botId: "bot", threadId: "t", state: .working)
        expect(fm.fileExists(atPath: nestedFile.path), "first write creates missing parent directories")

        // MARK: Corrupt JSON is tolerated, backed up, and never silently lost

        let corruptDir = makeDirectory("corrupt")
        let corruptFile = corruptDir.appendingPathComponent("threads.json")
        let corruptOriginal = Data("{ this is not valid json".utf8)
        do {
            try corruptOriginal.write(to: corruptFile)
        } catch {
            expect(false, "could not write corrupt fixture: \(error)")
        }
        let corruptClock = ThreadStoreTestClock()
        let corruptStore = makeStore(corruptFile, clock: corruptClock)
        expect(corruptStore.record(botId: "bot", threadId: "t") == nil, "corrupt file loads as empty")
        expect(corruptStore.allRecords().isEmpty, "corrupt file produces no records")

        let backupNames = ((try? fm.contentsOfDirectory(atPath: corruptDir.path)) ?? [])
            .filter { $0.hasPrefix("threads.corrupt-") && $0.hasSuffix(".json") }
        expect(!backupNames.isEmpty, "corrupt file is backed up next to the store")
        if let backupName = backupNames.first {
            let backupData = try? Data(contentsOf: corruptDir.appendingPathComponent(backupName))
            expect(backupData == corruptOriginal, "backup preserves the original corrupt bytes")
        }
        if let stillOriginal = try? Data(contentsOf: corruptFile) {
            expect(stillOriginal == corruptOriginal, "loading a corrupt file does not overwrite it")
        } else {
            expect(false, "corrupt original file still exists after load")
        }

        // A later mutation recovers by atomically replacing the corrupt file,
        // while the backup remains available.
        _ = corruptStore.setState(botId: "bot", threadId: "t", state: .working)
        let recovered = makeStore(corruptFile, clock: corruptClock)
        expect(recovered.record(botId: "bot", threadId: "t")?.state == .working, "mutation after corrupt load writes a readable file")
        let backupNamesAfter = ((try? fm.contentsOfDirectory(atPath: corruptDir.path)) ?? [])
            .filter { $0.hasPrefix("threads.corrupt-") && $0.hasSuffix(".json") }
        expect(!backupNamesAfter.isEmpty, "corrupt backup is retained after recovery")

        // MARK: Per-record tolerance + unknown top-level fields

        let tolerantDir = makeDirectory("tolerant")
        let tolerantFile = tolerantDir.appendingPathComponent("threads.json")
        let tolerantClock = ThreadStoreTestClock(Date(timeIntervalSince1970: 10))
        let tolerantJSON = """
        {
          "version": 1,
          "futureField": {"anything": [1, 2, 3]},
          "records": [
            {"botId":"bot-1","threadId":"good","status":"completed","reply":"ok","updatedAt":0,"createdAt":0,"extra":"ignored"},
            {"botId":"bot-1","threadId":"bad-status","status":"mystery","updatedAt":0,"createdAt":0},
            {"botId":"","threadId":"empty-bot","status":"working","updatedAt":0,"createdAt":0}
          ]
        }
        """
        do {
            try Data(tolerantJSON.utf8).write(to: tolerantFile)
        } catch {
            expect(false, "could not write tolerant fixture: \(error)")
        }
        let tolerantStore = makeStore(tolerantFile, clock: tolerantClock)
        expect(
            tolerantStore.record(botId: "bot-1", threadId: "good")?.state == .completed(reply: "ok"),
            "unknown fields are ignored and valid record loads"
        )
        expect(
            tolerantStore.record(botId: "", threadId: "good") == nil,
            "empty botId record is rejected"
        )
        expect(tolerantStore.allRecords().count == 1, "malformed sibling records are skipped independently")
        expect(
            tolerantStore.record(botId: "bot-1", threadId: "bad-status") == nil,
            "record with unknown status is skipped"
        )

        // MARK: TTL expiry (active 1h, completed 24h)

        let ttlDir = makeDirectory("ttl")
        let ttlFile = ttlDir.appendingPathComponent("threads.json")
        let ttlClock = ThreadStoreTestClock(Date(timeIntervalSince1970: 2_000_000_000))
        let ttlStore = makeStore(ttlFile, clock: ttlClock)
        _ = ttlStore.setState(botId: "bot", threadId: "working", state: .working)
        _ = ttlStore.setState(botId: "bot", threadId: "approval", state: .needsApproval)
        _ = ttlStore.setState(botId: "bot", threadId: "completed", state: .completed(reply: "done"))
        expect(ttlStore.allRecords().count == 3, "TTL fixture has three records")

        ttlClock.advance(BotAPIThreadStore.activeTTL)
        expect(ttlStore.record(botId: "bot", threadId: "working")?.state == .working, "active record survives exactly at TTL boundary")
        expect(ttlStore.record(botId: "bot", threadId: "approval")?.state == .needsApproval, "needsApproval survives at TTL boundary")

        ttlClock.advance(1)
        expect(ttlStore.record(botId: "bot", threadId: "working") == nil, "working record expires after 1h")
        expect(ttlStore.record(botId: "bot", threadId: "approval") == nil, "needsApproval record expires after 1h")
        expect(ttlStore.record(botId: "bot", threadId: "completed")?.state == .completed(reply: "done"), "completed record survives while active records expire")
        // Query-time pruning is persisted: a fresh store sees only the completed record.
        let ttlReloaded = makeStore(ttlFile, clock: ttlClock)
        expect(ttlReloaded.allRecords().count == 1, "expired active records are pruned on disk")
        expect(ttlReloaded.allRecords().first?.threadId == "completed", "only completed record remains after active TTL")

        ttlClock.advance(BotAPIThreadStore.completedTTL)
        expect(ttlReloaded.record(botId: "bot", threadId: "completed") == nil, "completed record expires after 24h")
        expect(ttlReloaded.allRecords().isEmpty, "all records eventually expire")
        expect(makeStore(ttlFile, clock: ttlClock).allRecords().isEmpty, "expiry persisted on disk")

        // Stay-active touch extends TTL from the latest update.
        let touchDir = makeDirectory("touch")
        let touchFile = touchDir.appendingPathComponent("threads.json")
        let touchClock = ThreadStoreTestClock(Date(timeIntervalSince1970: 2_100_000_000))
        let touchStore = makeStore(touchFile, clock: touchClock)
        _ = touchStore.setState(botId: "bot", threadId: "t", state: .working)
        touchClock.advance(1800)
        _ = touchStore.setState(botId: "bot", threadId: "t", state: .needsApproval)
        touchClock.advance(1800)
        expect(touchStore.record(botId: "bot", threadId: "t")?.state == .needsApproval, "updating record refreshes its TTL")
        touchClock.advance(1801)
        expect(touchStore.record(botId: "bot", threadId: "t") == nil, "record expires 1h after last update")

        // pruneExpired reports removals and keeps live records.
        let pruneDir = makeDirectory("prune")
        let pruneFile = pruneDir.appendingPathComponent("threads.json")
        let pruneClock = ThreadStoreTestClock(Date(timeIntervalSince1970: 2_200_000_000))
        let pruneStore = makeStore(pruneFile, clock: pruneClock)
        _ = pruneStore.setState(botId: "bot", threadId: "old-active", state: .working)
        pruneClock.advance(10)
        _ = pruneStore.setState(botId: "bot", threadId: "fresh", state: .working)
        pruneClock.advance(BotAPIThreadStore.activeTTL)
        expect(pruneStore.pruneExpired() == 1, "pruneExpired reports the expired record count")
        expect(pruneStore.pruneExpired() == 0, "pruneExpired is idempotent")
        expect(pruneStore.record(botId: "bot", threadId: "old-active") == nil, "pruned old-active record is gone")
        expect(pruneStore.record(botId: "bot", threadId: "fresh")?.state == .working, "fresh record survives prune")

        // MARK: Capacity: max 100, oldest updatedAt evicted first

        let capDir = makeDirectory("capacity")
        let capFile = capDir.appendingPathComponent("threads.json")
        let capClock = ThreadStoreTestClock(Date(timeIntervalSince1970: 2_300_000_000))
        let capStore = makeStore(capFile, clock: capClock)
        for index in 0..<BotAPIThreadStore.maxTrackedThreads {
            _ = capStore.setState(
                botId: "bot",
                threadId: String(format: "t%03d", index),
                state: .completed(reply: "r\(index)")
            )
            capClock.advance(1)
        }
        expect(capStore.allRecords().count == 100, "100 records fit in the store")
        expect(capStore.record(botId: "bot", threadId: "t000") != nil, "oldest record present at capacity")
        expect(capStore.record(botId: "bot", threadId: "t099") != nil, "newest record present at capacity")

        capClock.advance(1)
        _ = capStore.setState(botId: "bot", threadId: "t100", state: .working)
        expect(capStore.allRecords().count == 100, "101st record keeps count at 100")
        expect(capStore.record(botId: "bot", threadId: "t000") == nil, "oldest updatedAt record evicted")
        expect(capStore.record(botId: "bot", threadId: "t001") != nil, "second-oldest record survives first eviction")
        expect(capStore.record(botId: "bot", threadId: "t100")?.state == .working, "new record is retained")

        // Touching t001 makes it newest, so t002 becomes the next eviction.
        capClock.advance(1)
        _ = capStore.setState(botId: "bot", threadId: "t001", state: .completed(reply: "updated"))
        capClock.advance(1)
        _ = capStore.setState(botId: "bot", threadId: "t101", state: .completed(reply: "new"))
        expect(capStore.allRecords().count == 100, "capacity remains 100 after another insert")
        expect(capStore.record(botId: "bot", threadId: "t002") == nil, "eviction uses updatedAt, not insertion order")
        expect(capStore.record(botId: "bot", threadId: "t001")?.state == .completed(reply: "updated"), "touched record survives eviction")
        expect(capStore.record(botId: "bot", threadId: "t101")?.state == .completed(reply: "new"), "newest record survives eviction")

        let capReloaded = makeStore(capFile, clock: capClock)
        let capReloadedRecords = capReloaded.allRecords()
        expect(capReloadedRecords.count == 100, "capacity limit persists across reload")
        expect(capReloadedRecords == capStore.allRecords(), "eviction + reload roundtrip is consistent")
        let sortedNewestFirst = capReloadedRecords.enumerated().allSatisfy { pair in
            guard pair.offset > 0 else { return true }
            return capReloadedRecords[pair.offset - 1].updatedAt >= pair.element.updatedAt
        }
        expect(sortedNewestFirst, "allRecords is sorted newest updatedAt first")

        // MARK: allRecords ordering + programmatic clock injection via `at:`

        let orderDir = makeDirectory("order")
        let orderFile = orderDir.appendingPathComponent("threads.json")
        let orderClock = ThreadStoreTestClock(Date(timeIntervalSince1970: 2_400_000_000))
        let orderStore = makeStore(orderFile, clock: orderClock)
        let base = orderClock.now()
        _ = orderStore.setState(botId: "bot", threadId: "middle", state: .working, at: base.addingTimeInterval(20))
        _ = orderStore.setState(botId: "bot", threadId: "oldest", state: .working, at: base.addingTimeInterval(10))
        _ = orderStore.setState(botId: "bot", threadId: "newest", state: .working, at: base.addingTimeInterval(30))
        let ordered = orderStore.allRecords().map(\.threadId)
        expect(ordered == ["newest", "middle", "oldest"], "explicit `at` timestamps order records newest first")
        // All three are still within the active TTL relative to the clock (base).
        expect(orderStore.record(botId: "bot", threadId: "newest")?.updatedAt == base.addingTimeInterval(30), "explicit `at` timestamp is persisted")

        if failures > 0 {
            print("\(failures) BotAPITriggerDispatcherChecks failure(s).")
            exit(1)
        }
        print("BotAPITriggerDispatcherChecks passed.")
    }
}
