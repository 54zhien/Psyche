//
//  BotRoutineChecks.swift
//  Psyche - standalone Foundation-only checks for Bot routines & proactivity.
//
//  Windows machines have no Swift toolchain; run these on macOS from src/ios:
//
//    xcrun swiftc -parse-as-library \
//      Agent/Bots/BotRoutineModels.swift \
//      Agent/Bots/BotRoutineStore.swift \
//      Agent/Bots/BotRoutineEngine.swift \
//      Agent/Bots/BotRoutineTools.swift \
//      Agent/Bots/BotProactivity.swift \
//      PsycheTests/Standalone/BotRoutineChecks.swift \
//      -o /tmp/bot-routine-checks && /tmp/bot-routine-checks
//

import Foundation

@main
enum BotRoutineChecks {
    nonisolated(unsafe) static var failures: [String] = []
    nonisolated(unsafe) static var passed = 0

    // MARK: Assertions

    static func expect(_ condition: @autoclosure () -> Bool, _ label: String, file: StaticString = #file, line: UInt = #line) {
        if condition() {
            passed += 1
        } else {
            failures.append("\(label) (\(file):\(line))")
            print("FAIL: \(label)")
        }
    }

    static func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String, file: StaticString = #file, line: UInt = #line) {
        if actual == expected {
            passed += 1
        } else {
            failures.append("\(label): expected \(expected), got \(actual) (\(file):\(line))")
            print("FAIL: \(label): expected \(expected), got \(actual)")
        }
    }

    // MARK: Fixtures

    static func date(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let parsed = formatter.date(from: iso) else {
            fatalError("Bad ISO date literal: \(iso)")
        }
        return parsed
    }

    static let utc = TimeZone(identifier: "UTC")!

    static func makeFixture() -> (store: BotRoutineStore, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("psyche-bot-routine-checks-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent("routines.json")
        return (BotRoutineStore(fileURL: url), dir)
    }

    static func cleanup(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    static func sampleRoutine(
        id: String = "",
        name: String = "Sample routine",
        prompt: String = "Do the work.",
        botId: String = "bot_1",
        schedule: BotRoutineSchedule,
        target: BotRoutineTarget? = nil,
        timeZone: String? = "UTC",
        checks: [BotRoutineCheckConfig] = [],
        overlap: BotRoutineOverlapPolicy = .skip,
        continuity: Bool = false,
        timeoutMinutes: Int? = nil,
        nextRunAt: Date? = nil,
        createdAt: Date = Date()
    ) -> BotRoutine {
        BotRoutine(
            id: id,
            name: name,
            prompt: prompt,
            target: target ?? BotRoutineTarget(kind: .bot, botId: botId),
            botId: botId,
            schedule: schedule,
            timeZone: timeZone,
            timeoutMinutes: timeoutMinutes,
            overlap: overlap,
            checks: checks,
            continuity: continuity,
            nextRunAt: nextRunAt,
            createdAt: createdAt,
            updatedAt: createdAt
        )
    }

    static func intervalSchedule(everyMinutes: Int = 60, anchor: Date) -> BotRoutineSchedule {
        .interval(everyMinutes: everyMinutes, anchorAt: anchor, weekdays: [], window: nil, endsAt: nil)
    }

    static func jsonObject(_ text: String) -> [String: Any] {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else {
            return [:]
        }
        return dict
    }

    // MARK: Recorders

    actor FireRecorder {
        private(set) var requests: [BotRoutineFireRequest] = []
        private var handler: @Sendable (BotRoutineFireRequest) async throws -> BotRoutineFireResult

        init(handler: @escaping @Sendable (BotRoutineFireRequest) async throws -> BotRoutineFireResult = { _ in .succeeded(output: "done") }) {
            self.handler = handler
        }

        func fire(_ request: BotRoutineFireRequest) async throws -> BotRoutineFireResult {
            requests.append(request)
            return try await handler(request)
        }

        func setHandler(_ newHandler: @escaping @Sendable (BotRoutineFireRequest) async throws -> BotRoutineFireResult) {
            handler = newHandler
        }

        func count() -> Int { requests.count }
        func allRequests() -> [BotRoutineFireRequest] { requests }
    }

    actor RoomRecorder {
        private(set) var posts: [BotRoutineRoomPost] = []
        private var result: BotRoutineFireResult

        init(result: BotRoutineFireResult = .succeeded(output: "posted")) {
            self.result = result
        }

        func setResult(_ newResult: BotRoutineFireResult) { result = newResult }

        func post(_ post: BotRoutineRoomPost) async throws -> BotRoutineFireResult {
            posts.append(post)
            return result
        }

        func count() -> Int { posts.count }
        func allPosts() -> [BotRoutineRoomPost] { posts }
    }

    actor CheckBox {
        private(set) var calls = 0
        private var result: BotRoutineCheckResult

        init(result: BotRoutineCheckResult) { self.result = result }

        func set(_ newResult: BotRoutineCheckResult) { result = newResult }

        func run(_ routine: BotRoutine, _ now: Date) -> BotRoutineCheckResult {
            calls += 1
            return result
        }
    }

    actor EngineBox {
        var engine: BotRoutineEngine?
        func set(_ engine: BotRoutineEngine) { self.engine = engine }
        func get() -> BotRoutineEngine? { engine }
    }

    actor BusyOnce {
        var calls = 0
        func fire(_ request: BotRoutineFireRequest) async throws -> BotRoutineFireResult {
            calls += 1
            if calls == 1 { throw BotRoutineFireError.busy }
            return .succeeded(output: "ok after busy")
        }
        func count() -> Int { calls }
    }

    actor SuspendedFire {
        private var continuation: CheckedContinuation<Void, Never>?
        func fire(_ request: BotRoutineFireRequest) async throws -> BotRoutineFireResult {
            await withCheckedContinuation { continuation = $0 }
            throw BotRoutineFireError.provider("late failure")
        }
        func started() -> Bool { continuation != nil }
        func release() {
            continuation?.resume()
            continuation = nil
        }
    }

    actor WaitEvalBox {
        private var result: BotRoutineWaitEvaluation
        init(result: BotRoutineWaitEvaluation) { self.result = result }
        func set(_ newResult: BotRoutineWaitEvaluation) { result = newResult }
        func evaluate(_ wait: BotRoutineWait, _ now: Date) -> BotRoutineWaitEvaluation { result }
    }

    // MARK: Main

    static func main() async {
        do { try await testScheduleModels() } catch { recordThrow("schedule models", error) }
        do { try await testDueComputation() } catch { recordThrow("due computation", error) }
        do { try await testTickFiresAndAdvances() } catch { recordThrow("tick fires and advances", error) }
        do { try await testCatchUpAndMissed() } catch { recordThrow("catch-up and missed", error) }
        do { try await testOverlapSkip() } catch { recordThrow("overlap skip", error) }
        do { try await testFailureRecovery() } catch { recordThrow("failure recovery", error) }
        do { try await testCancellationAndMissingChecks() } catch { recordThrow("cancellation and checks", error) }
        do { try await testStartupAndResultDelivery() } catch { recordThrow("startup and delivery", error) }
        do { try await testPauseResumeRemoveUndo() } catch { recordThrow("pause resume remove undo", error) }
        do { try await testRoomTargets() } catch { recordThrow("room targets", error) }
        do { try await testChecksEvaluationAndGating() } catch { recordThrow("checks", error) }
        do { try await testWaitHandling() } catch { recordThrow("wait handling", error) }
        do { try await testPersistence() } catch { recordThrow("persistence", error) }
        do { try await testToolHandlers() } catch { recordThrow("tool handlers", error) }
        do { try await testProactivity() } catch { recordThrow("proactivity", error) }

        if failures.isEmpty {
            print("BotRoutineChecks: \(passed) checks passed.")
        } else {
            print("BotRoutineChecks: \(failures.count) failure(s), \(passed) passed.")
            for failure in failures {
                print("  - \(failure)")
            }
            exit(1)
        }
    }

    static func recordThrow(_ name: String, _ error: Error) {
        failures.append("\(name) threw: \(error)")
        print("FAIL: \(name) threw \(error)")
    }

    // MARK: Schedules

    static func testScheduleModels() async throws {
        let once = BotRoutineSchedule.once(at: date("2026-01-01T09:00:00Z"))
        expectEqual(
            once.nextOccurrence(after: date("2026-01-01T08:00:00Z"), timeZone: utc),
            date("2026-01-01T09:00:00Z"),
            "once before still returns its time"
        )
        expect(once.nextOccurrence(after: date("2026-01-01T09:00:00Z"), timeZone: utc) == nil, "once exact is exhausted")

        let daily = BotRoutineSchedule.daily(time: BotRoutineTimeOfDay(hour: 9, minute: 0), weekdays: [])
        expectEqual(
            daily.nextOccurrence(after: date("2026-01-01T08:00:00Z"), timeZone: utc),
            date("2026-01-01T09:00:00Z"),
            "daily later today"
        )
        expectEqual(
            daily.nextOccurrence(after: date("2026-01-01T09:00:00Z"), timeZone: utc),
            date("2026-01-02T09:00:00Z"),
            "daily next day after exact"
        )
        let mondayOnly = BotRoutineSchedule.daily(time: BotRoutineTimeOfDay(hour: 9, minute: 0), weekdays: [1])
        expectEqual(
            mondayOnly.nextOccurrence(after: date("2026-01-01T10:00:00Z"), timeZone: utc),
            date("2026-01-05T09:00:00Z"),
            "daily weekday filter skips to Monday"
        )

        let weekly = BotRoutineSchedule.weekly(time: BotRoutineTimeOfDay(hour: 9, minute: 0), weekdays: [1, 3])
        expectEqual(
            weekly.nextOccurrence(after: date("2026-01-01T10:00:00Z"), timeZone: utc),
            date("2026-01-05T09:00:00Z"),
            "weekly next Monday"
        )
        expectEqual(
            weekly.nextOccurrence(after: date("2026-01-05T10:00:00Z"), timeZone: utc),
            date("2026-01-07T09:00:00Z"),
            "weekly Wednesday after Monday"
        )

        let anchor = date("2026-01-01T00:00:00Z")
        let interval = BotRoutineSchedule.interval(everyMinutes: 60, anchorAt: anchor, weekdays: [], window: nil, endsAt: nil)
        expectEqual(
            interval.nextOccurrence(after: date("2026-01-01T00:30:00Z"), timeZone: utc),
            date("2026-01-01T01:00:00Z"),
            "interval next slot"
        )
        expectEqual(
            interval.nextOccurrence(after: date("2026-01-01T01:00:00Z"), timeZone: utc),
            date("2026-01-01T02:00:00Z"),
            "interval strictly after"
        )
        let ending = BotRoutineSchedule.interval(everyMinutes: 60, anchorAt: anchor, weekdays: [], window: nil, endsAt: date("2026-01-01T02:00:00Z"))
        expectEqual(
            ending.nextOccurrence(after: date("2026-01-01T01:00:00Z"), timeZone: utc),
            date("2026-01-01T02:00:00Z"),
            "interval allows its endsAt slot"
        )
        expect(ending.nextOccurrence(after: date("2026-01-01T02:00:00Z"), timeZone: utc) == nil, "interval ends at endsAt")

        let window = BotRoutineDailyWindow(start: BotRoutineTimeOfDay(hour: 9, minute: 0), end: BotRoutineTimeOfDay(hour: 17, minute: 0))
        let windowed = BotRoutineSchedule.interval(everyMinutes: 60, anchorAt: anchor, weekdays: [], window: window, endsAt: nil)
        expectEqual(
            windowed.nextOccurrence(after: date("2026-01-01T08:30:00Z"), timeZone: utc),
            date("2026-01-01T09:00:00Z"),
            "interval window opens at 09:00"
        )
        expectEqual(
            windowed.nextOccurrence(after: date("2026-01-01T16:30:00Z"), timeZone: utc),
            date("2026-01-02T09:00:00Z"),
            "interval window wraps to next day"
        )

        let cron = BotRoutineSchedule.cron(expr: "30 9 * * 1-5")
        expectEqual(
            cron.nextOccurrence(after: date("2026-01-02T10:00:00Z"), timeZone: utc),
            date("2026-01-05T09:30:00Z"),
            "cron weekday"
        )
        let every15 = BotRoutineSchedule.cron(expr: "*/15 * * * *")
        expectEqual(
            every15.nextOccurrence(after: date("2026-01-01T00:07:00Z"), timeZone: utc),
            date("2026-01-01T00:15:00Z"),
            "cron step"
        )
        do {
            _ = try BotCronExpression("61 * * * *")
            expect(false, "invalid cron rejected")
        } catch {
            expect(true, "invalid cron rejected")
        }

        do {
            _ = try BotRoutineSchedule.interval(everyMinutes: 1, anchorAt: anchor, weekdays: [], window: nil, endsAt: nil).normalized()
            expect(false, "too-small interval rejected")
        } catch {
            expect(true, "too-small interval rejected")
        }
        do {
            _ = try BotRoutineSchedule.weekly(time: BotRoutineTimeOfDay(hour: 9, minute: 0), weekdays: []).normalized()
            expect(false, "weekly without weekdays rejected")
        } catch {
            expect(true, "weekly without weekdays rejected")
        }

        expectEqual(BotRoutineTimeOfDay.parse("09:30"), BotRoutineTimeOfDay(hour: 9, minute: 30), "time of day parses HH:MM")
        expect(BotRoutineTimeOfDay.parse("25:00") == nil, "time of day rejects 25:00")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        for schedule in [once, weekly, windowed, every15] {
            let data = try encoder.encode(schedule)
            let decoded = try decoder.decode(BotRoutineSchedule.self, from: data)
            expectEqual(decoded, schedule, "schedule codable round trip \(schedule.typeName)")
        }
    }

    // MARK: Due computation

    static func testDueComputation() async throws {
        let now = date("2026-01-01T12:00:00Z")
        let onTime = sampleRoutine(
            id: "r_once",
            schedule: .once(at: now),
            nextRunAt: now
        )
        let dueNow = BotRoutineEngine.computeDueItems(routines: [onTime], now: now)
        expectEqual(dueNow.count, 1, "on-time once is due")
        expectEqual(dueNow.first?.kind, .scheduled, "on-time kind")
        expect(dueNow.first?.advancedNextRunAt == nil, "once advances to nil")

        let lateOnce = sampleRoutine(id: "r_late", schedule: .once(at: date("2026-01-01T11:00:00Z")), nextRunAt: date("2026-01-01T11:00:00Z"))
        let catchUp = BotRoutineEngine.computeDueItems(routines: [lateOnce], now: now)
        expectEqual(catchUp.count, 1, "one-hour late once is due")
        expectEqual(catchUp.first?.kind, .catchUp, "catch-up kind")
        expectEqual(catchUp.first?.scheduledFor, date("2026-01-01T11:00:00Z"), "catch-up keeps occurrence time")

        let disabled = sampleRoutine(id: "r_disabled", schedule: .once(at: now), nextRunAt: now)
        var disabledRoutine = disabled
        disabledRoutine.enabled = false
        expect(BotRoutineEngine.computeDueItems(routines: [disabledRoutine], now: now).isEmpty, "disabled not due")

        let paused = sampleRoutine(id: "r_paused", schedule: .once(at: now), nextRunAt: now)
        var pausedRoutine = paused
        pausedRoutine.pause = BotRoutinePauseState(pausedAt: now, pausedBy: "person")
        expect(BotRoutineEngine.computeDueItems(routines: [pausedRoutine], now: now).isEmpty, "paused not due")

        let missedOnce = sampleRoutine(
            id: "r_missed",
            schedule: .once(at: date("2025-12-31T00:00:00Z")),
            nextRunAt: date("2025-12-31T00:00:00Z")
        )
        let missed = BotRoutineEngine.computeDueItems(routines: [missedOnce], now: now)
        expectEqual(missed.count, 1, "old once produces one missed row")
        expectEqual(missed.first?.kind, .missed, "old once kind missed")
        expect(missed.first?.advancedNextRunAt == nil, "old once has no future run")

        let missedDaily = sampleRoutine(
            id: "r_daily_missed",
            schedule: .daily(time: BotRoutineTimeOfDay(hour: 9, minute: 0), weekdays: []),
            nextRunAt: date("2026-01-01T09:00:00Z")
        )
        let missedDayItems = BotRoutineEngine.computeDueItems(routines: [missedDaily], now: date("2026-01-01T23:00:00Z"))
        expectEqual(missedDayItems.count, 1, "14h late daily is missed")
        expectEqual(missedDayItems.first?.kind, .missed, "daily missed kind")
        expectEqual(missedDayItems.first?.occurrenceCount, 1, "daily missed count")
        expectEqual(missedDayItems.first?.advancedNextRunAt, date("2026-01-02T09:00:00Z"), "daily advances to next day")

        let intervalRoutine = sampleRoutine(
            id: "r_interval",
            schedule: intervalSchedule(anchor: date("2026-01-01T08:55:00Z")),
            nextRunAt: date("2026-01-01T08:55:00Z")
        )
        let intervalItems = BotRoutineEngine.computeDueItems(routines: [intervalRoutine], now: now)
        expectEqual(intervalItems.count, 2, "interval catch-up yields missed sibling + firing item")
        let sibling = intervalItems.first { $0.kind == .missed }
        let firing = intervalItems.first { $0.kind == .catchUp }
        expectEqual(sibling?.occurrenceCount, 3, "three earlier occurrences collapsed")
        expectEqual(sibling?.scheduledFor, date("2026-01-01T08:55:00Z"), "missed row starts at first missed")
        expectEqual(firing?.scheduledFor, date("2026-01-01T11:55:00Z"), "firing item uses latest occurrence")
        expectEqual(firing?.advancedNextRunAt, date("2026-01-01T12:55:00Z"), "interval next run")
    }

    // MARK: Tick

    static func testTickFiresAndAdvances() async throws {
        let fixture = makeFixture()
        defer { cleanup(fixture.dir) }
        let recorder = FireRecorder()
        let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
        let base = date("2026-01-01T08:00:00Z")

        let daily = BotRoutineSchedule.daily(time: BotRoutineTimeOfDay(hour: 9, minute: 0), weekdays: [])
        let routine = sampleRoutine(name: "Daily brief", prompt: "Summarize the day.", schedule: daily)
        let created = try await engine.createRoutine(routine, now: base)
        expect(!created.id.isEmpty && created.id.hasPrefix("routine_"), "create assigns routine id")
        expectEqual(created.nextRunAt, date("2026-01-01T09:00:00Z"), "create computes next run")

        let early = try await engine.tick(now: base.addingTimeInterval(1800))
        expect(early.firedRuns.isEmpty, "not due yet")
        expectEqual(await recorder.count(), 0, "no fire before due")

        let dueNow = date("2026-01-01T09:00:00Z")
        let result = try await engine.tick(now: dueNow)
        expectEqual(result.firedRuns.count, 1, "tick fires due routine")
        expectEqual(await recorder.count(), 1, "fire closure called once")
        let run = result.firedRuns.first
        expectEqual(run?.status, .succeeded, "run succeeded")
        expectEqual(run?.goalStatus, .completed, "goal completed")
        expectEqual(run?.output, "done", "output stored")
        let request = await recorder.allRequests().first
        expect(request?.prompt.contains("[Scheduled routine \"Daily brief\"") == true, "prompt frames scheduled firing")
        expect(request?.prompt.contains("Summarize the day.") == true, "prompt carries instruction")
        expect(request?.prompt.contains("Trigger id: ") == true, "prompt carries trigger id")
        let after = await engine.routine(id: created.id)
        expectEqual(after?.nextRunAt, date("2026-01-02T09:00:00Z"), "next run advances one day")
        expectEqual(after?.lastRunAt, dueNow, "last run recorded")
        expectEqual(await engine.runs(routineId: created.id).count, 1, "run history recorded")
    }

    static func testCatchUpAndMissed() async throws {
        let fixture = makeFixture()
        defer { cleanup(fixture.dir) }
        let recorder = FireRecorder()
        let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
        let base = date("2026-01-01T08:00:00Z")

        let once = sampleRoutine(name: "Once catch-up", prompt: "Do the once thing.", schedule: .once(at: base))
        let createdOnce = try await engine.createRoutine(once, now: base.addingTimeInterval(-60))
        let late = date("2026-01-01T09:00:00Z")
        let catchUpResult = try await engine.tick(now: late)
        expectEqual(catchUpResult.firedRuns.count, 1, "catch-up once fires inside grace")
        expectEqual(catchUpResult.firedRuns.first?.occurrenceFor, base, "catch-up preserves occurrence")
        let afterOnce = await engine.routine(id: createdOnce.id)
        expectEqual(afterOnce?.enabled, false, "once disables after firing")
        expect(afterOnce?.nextRunAt == nil, "once clears next run")

        let missedOnce = sampleRoutine(
            name: "Old once",
            prompt: "Too late.",
            schedule: .once(at: date("2025-12-30T00:00:00Z")),
            createdAt: date("2025-12-29T00:00:00Z")
        )
        let createdMissed = try await engine.createRoutine(missedOnce, now: date("2025-12-29T00:00:00Z"))
        let fireCountBefore = await recorder.count()
        let missedResult = try await engine.tick(now: date("2026-01-02T00:00:00Z"))
        expectEqual(await recorder.count(), fireCountBefore, "missed once does not fire")
        expect(missedResult.missedRuns.contains { $0.routineId == createdMissed.id && $0.status == .missed }, "missed run recorded")
        expectEqual(missedResult.missedRuns.first { $0.routineId == createdMissed.id }?.missedCount, 1, "missed count is one")
        let afterMissed = await engine.routine(id: createdMissed.id)
        expectEqual(afterMissed?.enabled, false, "missed once disabled")

        let interval = sampleRoutine(
            name: "Interval catch-up",
            prompt: "Hourly task.",
            schedule: intervalSchedule(anchor: date("2026-01-01T08:55:00Z")),
            createdAt: date("2026-01-01T08:00:00Z")
        )
        let createdInterval = try await engine.createRoutine(interval, now: date("2026-01-01T08:00:00Z"))
        let catchUpInterval = try await engine.tick(now: date("2026-01-01T12:00:00Z"))
        let firedIntervalRun = catchUpInterval.firedRuns.first { $0.routineId == createdInterval.id }
        expectEqual(firedIntervalRun?.occurrenceFor, date("2026-01-01T11:55:00Z"), "interval fires latest occurrence")
        let missedIntervalRun = catchUpInterval.missedRuns.first { $0.routineId == createdInterval.id }
        expectEqual(missedIntervalRun?.missedCount, 3, "interval records collapsed missed count")
        expectEqual(missedIntervalRun?.error, "Missed 3 scheduled runs.", "missed message")
        let afterInterval = await engine.routine(id: createdInterval.id)
        expectEqual(afterInterval?.nextRunAt, date("2026-01-01T12:55:00Z"), "interval advances past now")
    }

    static func testOverlapSkip() async throws {
        let fixture = makeFixture()
        defer { cleanup(fixture.dir) }
        let recorder = FireRecorder()
        let engine = BotRoutineEngine(
            store: fixture.store,
            fire: { request in try await recorder.fire(request) },
            idGenerator: { UUID().uuidString }
        )
        let base = date("2026-01-01T12:00:00Z")
        let routine = sampleRoutine(
            name: "Overlap",
            prompt: "Hourly.",
            schedule: intervalSchedule(anchor: base),
            overlap: .skip,
            createdAt: base.addingTimeInterval(-60)
        )
        let created = try await engine.createRoutine(routine, now: base.addingTimeInterval(-60))
        let active = BotRoutineRun(
            id: "run_active",
            routineId: created.id,
            routineName: created.name,
            botId: created.botId,
            target: created.target,
            scheduledFor: base.addingTimeInterval(-60),
            trigger: .schedule,
            status: .running,
            startedAt: base.addingTimeInterval(-30),
            createdAt: base.addingTimeInterval(-60),
            updatedAt: base.addingTimeInterval(-30)
        )
        try await fixture.store.recordRun(active)
        let result = try await engine.tick(now: base)
        expectEqual(await recorder.count(), 0, "overlap skip does not fire")
        expectEqual(result.firedRuns.count, 0, "no fired runs on skip")
        let skipped = result.missedRuns.first { $0.routineId == created.id }
        expectEqual(skipped?.status, .skipped, "skip run recorded")
        let after = await engine.routine(id: created.id)
        expectEqual(after?.skippedRuns, 1, "skipped counter")
        expectEqual(after?.nextRunAt, base.addingTimeInterval(3600), "schedule still advances")
    }

    // MARK: Failure recovery

    static func testCancellationAndMissingChecks() async throws {
        let base = date("2026-01-01T12:00:00Z")
        for remove in [true, false] {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let suspended = SuspendedFire()
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in
                try await suspended.fire(request)
            })
            let routine = try await engine.createRoutine(
                sampleRoutine(name: "Cancel", schedule: intervalSchedule(anchor: base)),
                now: base.addingTimeInterval(-60)
            )
            let tick = Task { try await engine.tick(now: base) }
            while !(await suspended.started()) { await Task.yield() }
            if remove {
                _ = try await engine.removeRoutine(id: routine.id, at: base)
            } else {
                var disabled = routine
                disabled.enabled = false
                _ = try await engine.updateRoutine(disabled, now: base)
            }
            await suspended.release()
            _ = try await tick.value
            let current = await engine.routine(id: routine.id)
            if remove {
                expect(current == nil, "late failure cannot recreate a removed routine")
            } else {
                expect(current?.enabled == false, "late failure cannot enable a disabled routine")
            }
            let runs = await engine.runs(routineId: routine.id, limit: -1)
            expect(!runs.contains(where: { $0.status == .pending }), "late failure cannot enqueue a retry")
        }
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder(handler: { _ in throw BotRoutineFireError.provider("retry") })
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
            let routine = try await engine.createRoutine(
                sampleRoutine(name: "Disable retry", schedule: intervalSchedule(anchor: base)),
                now: base.addingTimeInterval(-60)
            )
            _ = try await engine.tick(now: base)
            var disabled = routine
            disabled.enabled = false
            _ = try await engine.updateRoutine(disabled, now: base)
            _ = try await engine.tick(now: base.addingTimeInterval(15))
            let count = await recorder.count()
            expectEqual(count, 1, "disabling cancels a queued retry")
        }
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder()
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
            _ = try await engine.createRoutine(
                sampleRoutine(name: "Missing checks", schedule: intervalSchedule(anchor: base),
                              checks: [BotRoutineCheckConfig(kind: .calendar)]),
                now: base.addingTimeInterval(-60)
            )
            let result = try await engine.tick(now: base)
            let count = await recorder.count()
            expectEqual(count, 0, "missing check runner never calls the model")
            expectEqual(result.firedRuns.first?.status, .needsAttention, "missing check runner needs attention")
        }
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder()
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
            _ = try await engine.createRoutine(
                sampleRoutine(name: "Once", schedule: .once(at: base)), now: base.addingTimeInterval(-60)
            )
            _ = try await engine.tick(now: base)
            let count = await recorder.count()
            expectEqual(count, 1, "automatically disabled one-shot still executes")
        }
    }

    static func testStartupAndResultDelivery() async throws {
        let now = date("2026-01-01T12:00:00Z")
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder()
            let rooms = RoomRecorder()
            let engine = BotRoutineEngine(
                store: fixture.store, fire: { request in try await recorder.fire(request) },
                postRoom: { post in try await rooms.post(post) }
            )
            var definition = sampleRoutine(name: "Startup", schedule: .once(at: now.addingTimeInterval(3600)))
            definition.runOnStartup = true
            definition.deliverToRoomId = "room_1"
            definition.target.mentions = ["bot_2"]
            let routine = try await engine.createRoutine(definition, now: now)
            try await engine.runStartupRoutines(now: now)
            try await engine.runStartupRoutines(now: now.addingTimeInterval(1))
            let count = await recorder.count()
            let posts = await rooms.allPosts()
            expectEqual(count, 1, "startup fires once per engine lifetime")
            expectEqual(posts.count, 1, "successful result is delivered once")
            expectEqual(posts.first?.text, "done", "room gets result, not the instruction")
            expectEqual(posts.first?.mentions, ["bot_2"], "structured mentions reach the poster")
            let runs = await engine.runs(routineId: routine.id)
            expectEqual(runs.first?.trigger, .startup, "startup is recorded")
        }
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder()
            let engine = BotRoutineEngine(
                store: fixture.store, fire: { request in try await recorder.fire(request) },
                postRoom: { _ in throw BotRoutineFireError.setup("room unavailable") }
            )
            var definition = sampleRoutine(name: "Delivery", schedule: .once(at: now.addingTimeInterval(3600)))
            definition.deliverToRoomId = "room_1"
            let routine = try await engine.createRoutine(definition, now: now)
            let run = try await engine.runNow(routineId: routine.id, now: now)
            expectEqual(run?.status, .needsAttention, "failed delivery needs attention")
            expectEqual(run?.output, "done", "failed delivery preserves completed output")
            let count = await recorder.count()
            expectEqual(count, 1, "failed delivery does not repeat the model turn")
        }
    }

    static func testFailureRecovery() async throws {
        let base = date("2026-01-01T12:00:00Z")

        // Retry once then succeed.
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder(handler: { _ in throw BotRoutineFireError.provider("boom") })
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
            let created = try await engine.createRoutine(
                sampleRoutine(name: "Retry", prompt: "Work.", schedule: intervalSchedule(anchor: base), createdAt: base.addingTimeInterval(-60)),
                now: base.addingTimeInterval(-60)
            )
            let first = try await engine.tick(now: base)
            expectEqual(first.firedRuns.first?.status, .failed, "provider error fails run")
            expectEqual(first.firedRuns.first?.retried, .provider, "retry cause recorded")
            expect(first.firedRuns.first?.output == nil, "failed run has no output")
            let historyAfterFirst = await engine.runs(routineId: created.id)
            expectEqual(historyAfterFirst.count, 2, "failed run plus pending retry")
            let retryRun = historyAfterFirst.first { $0.status == .pending }
            expectEqual(retryRun?.trigger, .retry, "retry trigger")
            expectEqual(retryRun?.scheduledFor, base.addingTimeInterval(15), "retry delayed 15s")
            expectEqual(retryRun?.attempt, 1, "retry attempt 1")
            expectEqual(retryRun?.parentRunId, first.firedRuns.first?.id, "retry parent")
            let routineAfterFailure = await engine.routine(id: created.id)
            expectEqual(routineAfterFailure?.failureStreak, 1, "failure streak increments")

            let beforeRetry = try await engine.tick(now: base.addingTimeInterval(10))
            expect(beforeRetry.firedRuns.isEmpty, "retry not due yet")
            expectEqual(await recorder.count(), 1, "no early retry fire")

            await recorder.setHandler({ _ in .succeeded(output: "Recovered") })
            let retryTick = try await engine.tick(now: base.addingTimeInterval(15))
            expectEqual(retryTick.firedRuns.count, 1, "retry fires at delay")
            expectEqual(retryTick.firedRuns.first?.status, .succeeded, "retry succeeds")
            expectEqual(retryTick.firedRuns.first?.output, "Recovered", "retry output")
            expectEqual(retryTick.firedRuns.first?.trigger, .retry, "retry run trigger")
            expectEqual(await recorder.count(), 2, "two fire attempts")
            let settled = await engine.routine(id: created.id)
            expectEqual(settled?.failureStreak, 0, "success resets failure streak")
            expect(settled?.warning == nil, "success clears warning")
        }

        // Retry exhausted: second failure gets no further automatic retry.
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder(handler: { _ in throw BotRoutineFireError.provider("still down") })
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
            let created = try await engine.createRoutine(
                sampleRoutine(name: "Exhaust", prompt: "Work.", schedule: intervalSchedule(anchor: base), createdAt: base.addingTimeInterval(-60)),
                now: base.addingTimeInterval(-60)
            )
            _ = try await engine.tick(now: base)
            let second = try await engine.tick(now: base.addingTimeInterval(15))
            expectEqual(second.firedRuns.count, 1, "retry failure processed")
            expectEqual(second.firedRuns.first?.status, .failed, "retry failed")
            expectEqual(second.firedRuns.first?.attempt, 1, "retry attempt recorded")
            expectEqual(await recorder.count(), 2, "only one automatic retry")
            let history = await engine.runs(routineId: created.id)
            expect(history.allSatisfy { $0.status == .failed }, "no pending retry left")
            let routine = await engine.routine(id: created.id)
            expectEqual(routine?.failureStreak, 2, "failure streak two")
        }

        // Stalled running run is recovered and retried.
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder()
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
            let future = base.addingTimeInterval(3600)
            let created = try await engine.createRoutine(
                sampleRoutine(
                    name: "Stalled",
                    prompt: "Work.",
                    schedule: .once(at: future),
                    timeoutMinutes: 1,
                    createdAt: base
                ),
                now: base
            )
            let stalled = BotRoutineRun(
                id: "run_stalled",
                routineId: created.id,
                routineName: created.name,
                botId: created.botId,
                target: created.target,
                scheduledFor: base,
                trigger: .schedule,
                status: .running,
                startedAt: base,
                createdAt: base,
                updatedAt: base
            )
            try await fixture.store.recordRun(stalled)
            let recovered = try await engine.tick(now: base.addingTimeInterval(120))
            expectEqual(recovered.recoveredRuns.count, 1, "stalled run recovered")
            expectEqual(recovered.recoveredRuns.first?.status, .failed, "stalled run marked failed")
            expectEqual(recovered.recoveredRuns.first?.retried, .stalled, "stalled retry cause")
            expectEqual(recovered.recoveredRuns.first?.error, "The run stalled before finishing.", "stalled error text")
            expectEqual(await recorder.count(), 0, "retry scheduled later, not fired now")
            let pending = await engine.runs(routineId: created.id).first { $0.trigger == .retry }
            expectEqual(pending?.scheduledFor, base.addingTimeInterval(135), "stalled retry scheduled")
            let retried = try await engine.tick(now: base.addingTimeInterval(135))
            expectEqual(retried.firedRuns.first?.status, .succeeded, "recovered retry succeeds")
            expectEqual(await recorder.count(), 1, "stalled retry fired once")
        }

        // Owner actions: signed out needs attention with no retry; usage limit keeps pending until reset.
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder(handler: { _ in throw BotRoutineFireError.signedOut })
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
            let created = try await engine.createRoutine(
                sampleRoutine(name: "Signed out", prompt: "Work.", schedule: intervalSchedule(anchor: base), createdAt: base.addingTimeInterval(-60)),
                now: base.addingTimeInterval(-60)
            )
            let result = try await engine.tick(now: base)
            expectEqual(result.firedRuns.first?.status, .needsAttention, "signed out needs attention")
            expectEqual(result.firedRuns.first?.attention, "The model provider is signed out.", "signed out attention")
            let routine = await engine.routine(id: created.id)
            expectEqual(routine?.heldFor, "signed_out", "held for signed_out")
            let pending = await engine.runs(routineId: created.id).filter { $0.status == .pending }
            expect(pending.isEmpty, "signed out schedules no retry")
        }
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let resetsAt = base.addingTimeInterval(600)
            let recorder = FireRecorder(handler: { _ in throw BotRoutineFireError.usageLimit(resetsAt: resetsAt) })
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
            let created = try await engine.createRoutine(
                sampleRoutine(name: "Usage limit", prompt: "Work.", schedule: intervalSchedule(anchor: base), createdAt: base.addingTimeInterval(-60)),
                now: base.addingTimeInterval(-60)
            )
            _ = try await engine.tick(now: base)
            let afterLimit = await engine.routine(id: created.id)
            expectEqual(afterLimit?.heldFor, "usage_limit", "held for usage_limit")
            let waiting = await engine.runs(routineId: created.id).first { $0.status == .pending }
            expectEqual(waiting?.scheduledFor, resetsAt, "usage-limit run waits until reset")
            expectEqual(waiting?.retried, .usageLimit, "usage-limit cause")
            await recorder.setHandler({ _ in .succeeded(output: "After reset") })
            let resumed = try await engine.tick(now: resetsAt)
            expectEqual(resumed.firedRuns.first?.status, .succeeded, "run after reset succeeds")
            expectEqual(resumed.firedRuns.first?.output, "After reset", "output after reset")
            let cleared = await engine.routine(id: created.id)
            expect(cleared?.heldFor == nil, "heldFor cleared on success")
        }

        // Busy: same run is rechecked, then succeeds.
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let busy = BusyOnce()
            let recorder = FireRecorder(handler: { request in try await busy.fire(request) })
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
            let created = try await engine.createRoutine(
                sampleRoutine(name: "Busy", prompt: "Work.", schedule: intervalSchedule(anchor: base), createdAt: base.addingTimeInterval(-60)),
                now: base.addingTimeInterval(-60)
            )
            _ = try await engine.tick(now: base)
            let waiting = await engine.runs(routineId: created.id)
            expectEqual(waiting.count, 1, "busy keeps the same run")
            expectEqual(waiting.first?.status, .pending, "busy run stays pending")
            expectEqual(waiting.first?.busyRetries, 1, "busy retry counted")
            expectEqual(waiting.first?.scheduledFor, base.addingTimeInterval(30), "busy recheck delay")
            let second = try await engine.tick(now: base.addingTimeInterval(30))
            expectEqual(second.firedRuns.first?.status, .succeeded, "busy run succeeds on recheck")
            expectEqual(await busy.count(), 2, "busy fire called twice")
        }
    }

    // MARK: Pause / resume / remove / undo

    static func testPauseResumeRemoveUndo() async throws {
        let fixture = makeFixture()
        defer { cleanup(fixture.dir) }
        let recorder = FireRecorder()
        let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
        let base = date("2026-01-01T08:00:00Z")
        let daily = BotRoutineSchedule.daily(time: BotRoutineTimeOfDay(hour: 9, minute: 0), weekdays: [])

        let created = try await engine.createRoutine(sampleRoutine(name: "Daily", prompt: "Brief.", schedule: daily), now: base)
        let paused = try await engine.pause(routineId: created.id, at: base.addingTimeInterval(60), by: "person", reason: "Later")
        expectEqual(paused?.isPaused, true, "pause marks paused")
        expect(paused?.nextRunAt == nil, "pause clears next run")
        expect(paused?.pause?.undoToken?.isEmpty == false, "pause returns undo token")
        let pausedTick = try await engine.tick(now: date("2026-01-01T09:00:00Z"))
        expect(pausedTick.firedRuns.filter { $0.routineId == created.id }.isEmpty, "paused routine does not fire")
        expectEqual(await recorder.count(), 0, "paused routine skips fire closure")

        let resumed = try await engine.resume(routineId: created.id, at: date("2026-01-01T08:30:00Z"))
        expectEqual(resumed?.isPaused, false, "resume clears pause")
        expectEqual(resumed?.nextRunAt, date("2026-01-01T09:00:00Z"), "resume recomputes next run")
        let fireTick = try await engine.tick(now: date("2026-01-01T09:00:00Z"))
        expectEqual(fireTick.firedRuns.count, 1, "resumed routine fires")
        expectEqual(await recorder.count(), 1, "resumed routine fired once")

        // Undo pause.
        let second = try await engine.createRoutine(sampleRoutine(name: "Undo pause", prompt: "Brief.", schedule: daily), now: base)
        let secondPaused = try await engine.pause(routineId: second.id, at: base, by: "person")
        let token = try XCTUnwrapLike(secondPaused?.pause?.undoToken, "pause undo token")
        let undone = try await engine.undo(token: token, at: base.addingTimeInterval(10))
        expectEqual(undone?.isPaused, false, "undo restores pause state")
        expectEqual(undone?.nextRunAt, date("2026-01-01T09:00:00Z"), "undo restores next run")
        let consumedUndo = try await engine.undo(token: token, at: base.addingTimeInterval(20))
        expect(consumedUndo == nil, "undo token consumed once")

        // Expired undo token.
        let third = try await engine.createRoutine(sampleRoutine(name: "Expired undo", prompt: "Brief.", schedule: daily), now: base)
        let thirdPaused = try await engine.pause(routineId: third.id, at: base, by: "person")
        let expiredToken = try XCTUnwrapLike(thirdPaused?.pause?.undoToken, "expired undo token")
        let expiredUndo = try await engine.undo(token: expiredToken, at: base.addingTimeInterval(901))
        expect(expiredUndo == nil, "expired undo refused")
        expectEqual((try await engine.routine(id: third.id))?.isPaused, true, "expired undo leaves routine paused")

        // Resume once in the past is exhausted.
        let once = try await engine.createRoutine(
            sampleRoutine(name: "Once", prompt: "Do it.", schedule: .once(at: base.addingTimeInterval(3600))),
            now: base
        )
        _ = try await engine.pause(routineId: once.id, at: base.addingTimeInterval(10), by: "person")
        do {
            _ = try await engine.resume(routineId: once.id, at: base.addingTimeInterval(7200))
            expect(false, "resume past the only occurrence fails")
        } catch let error as BotRoutineEngineError {
            if case .scheduleExhausted = error {
                expect(true, "exhausted error kind")
            } else {
                expect(false, "exhausted error kind") 
            }
        }

        // Paused routine's pending retry waits until resume.
        let retryFixture = makeFixture()
        defer { cleanup(retryFixture.dir) }
        let failing = FireRecorder(handler: { _ in throw BotRoutineFireError.provider("down") })
        let retryEngine = BotRoutineEngine(store: retryFixture.store, fire: { request in try await failing.fire(request) })
        let retryRoutine = try await retryEngine.createRoutine(
            sampleRoutine(name: "Retry pause", prompt: "Work.", schedule: intervalSchedule(anchor: base), createdAt: base.addingTimeInterval(-60)),
            now: base.addingTimeInterval(-60)
        )
        _ = try await retryEngine.tick(now: base)
        _ = try await retryEngine.pause(routineId: retryRoutine.id, at: base.addingTimeInterval(5), by: "person")
        let whilePaused = try await retryEngine.tick(now: base.addingTimeInterval(15))
        expect(whilePaused.firedRuns.isEmpty, "paused retry does not fire")
        expectEqual(await failing.count(), 1, "retry fire blocked while paused")
        await failing.setHandler({ _ in .succeeded(output: "Back") })
        _ = try await retryEngine.resume(routineId: retryRoutine.id, at: base.addingTimeInterval(20))
        let afterResume = try await retryEngine.tick(now: base.addingTimeInterval(21))
        expectEqual(afterResume.firedRuns.count, 1, "pending retry fires after resume")
        expectEqual(afterResume.firedRuns.first?.output, "Back", "resumed retry output")

        // Remove, cancel pending work and undo.
        let fourth = try await engine.createRoutine(sampleRoutine(name: "Remove me", prompt: "Brief.", schedule: daily), now: base)
        let pendingRun = BotRoutineRun(
            id: "run_pending_remove",
            routineId: fourth.id,
            routineName: fourth.name,
            botId: fourth.botId,
            target: fourth.target,
            scheduledFor: date("2026-01-01T09:00:00Z"),
            trigger: .schedule,
            status: .pending,
            createdAt: base,
            updatedAt: base
        )
        try await fixture.store.recordRun(pendingRun)
        let removed = try await engine.removeRoutine(id: fourth.id, at: base.addingTimeInterval(30))
        expect(removed?.token.isEmpty == false, "remove returns undo token")
        let afterRemove = await engine.routine(id: fourth.id)
        expect(afterRemove == nil, "routine removed")
        expectEqual((await fixture.store.run(id: pendingRun.id))?.status, .cancelled, "pending run cancelled on remove")
        let restored = try await engine.undo(token: removed?.token ?? "", at: base.addingTimeInterval(40))
        expectEqual(restored?.id, fourth.id, "remove undo restores routine")
        expectEqual(restored?.nextRunAt, date("2026-01-01T09:00:00Z"), "remove undo restores schedule position")
    }

    static func XCTUnwrapLike<T>(_ value: T?, _ label: String) throws -> T {
        guard let value = value else {
            throw BotRoutineEngineError.invalidInput("Missing \(label)")
        }
        return value
    }

    // MARK: Room targets

    static func testRoomTargets() async throws {
        let legacyTarget = try JSONDecoder().decode(BotRoutineTarget.self, from: Data(
            #"{"kind":"room-goal","roomId":"room_1","mentions":["bot_2"]}"#.utf8
        ))
        expectEqual(legacyTarget.kind, .roomMessage, "legacy target becomes a room message")
        expectEqual(legacyTarget.mentions, ["bot_2"], "legacy target keeps its mentions")
        expect(BotRoutineTargetKind.parse("room-goal") == nil, "retired target unavailable to new routines")
        let base = date("2026-01-01T12:00:00Z")

        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder()
            let rooms = RoomRecorder()
            let engine = BotRoutineEngine(
                store: fixture.store,
                fire: { request in try await recorder.fire(request) },
                postRoom: { post in try await rooms.post(post) }
            )
            let target = BotRoutineTarget(kind: .roomMessage, roomId: "room_1", mentions: ["bot_2", "bot_3"])
            let routine = sampleRoutine(
                name: "Room notice",
                prompt: "Keep the launch room up to date with next steps.",
                schedule: intervalSchedule(anchor: base),
                target: target,
                createdAt: base.addingTimeInterval(-60)
            )
            let created = try await engine.createRoutine(routine, now: base.addingTimeInterval(-60))
            expectEqual(created.target.kind, .roomMessage, "room notice target kept")
            let result = try await engine.tick(now: base)
            expectEqual(await recorder.count(), 0, "room notice does not call bot fire")
            expectEqual(await rooms.count(), 1, "room notice posts to room")
            let post = await rooms.allPosts().first
            expectEqual(post?.roomId, "room_1", "room post roomId")
            expectEqual(post?.botId, "bot_1", "room post botId")
            expectEqual(post?.mentions, ["bot_2", "bot_3"], "room post mentions")
            expectEqual(post?.text, "Keep the launch room up to date with next steps.",
                        "room notice posts only the configured text")
            expectEqual(result.firedRuns.first?.status, .succeeded, "room notice run succeeds")
        }

        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let rooms = RoomRecorder(result: .needsAttention("Waiting for a reply in the room"))
            let engine = BotRoutineEngine(
                store: fixture.store,
                fire: { _ in .succeeded(output: "unused") },
                postRoom: { post in try await rooms.post(post) }
            )
            let target = BotRoutineTarget(kind: .roomMessage, roomId: "room_2")
            let routine = sampleRoutine(
                name: "Room message",
                prompt: "Post the standup prompt.",
                schedule: intervalSchedule(anchor: base),
                target: target,
                createdAt: base.addingTimeInterval(-60)
            )
            _ = try await engine.createRoutine(routine, now: base.addingTimeInterval(-60))
            let result = try await engine.tick(now: base)
            let post = await rooms.allPosts().first
            expectEqual(post?.mentions, [], "room message has no mentions by default")
            expectEqual(result.firedRuns.first?.status, .needsAttention, "room attention propagates")
            expectEqual(result.firedRuns.first?.attention, "Waiting for a reply in the room", "attention text")
            expectEqual(result.firedRuns.first?.goalStatus, .needsInput, "needsAttention maps goal status")
        }

        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder()
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
            let target = BotRoutineTarget(kind: .roomMessage, roomId: "room_3")
            let routine = sampleRoutine(
                name: "No poster",
                prompt: "Post something.",
                schedule: intervalSchedule(anchor: base),
                target: target,
                createdAt: base.addingTimeInterval(-60)
            )
            let created = try await engine.createRoutine(routine, now: base.addingTimeInterval(-60))
            let result = try await engine.tick(now: base)
            expectEqual(await recorder.count(), 0, "missing poster does not fall back to bot fire")
            expectEqual(result.firedRuns.first?.status, .needsAttention, "missing poster needs attention")
            expect(result.firedRuns.first?.attention?.contains("No room poster is configured") == true, "missing poster message")
            let after = await engine.routine(id: created.id)
            expectEqual(after?.heldFor, "setup", "missing poster held for setup")
        }

        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder()
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
            let routine = sampleRoutine(
                name: "Bad room",
                prompt: "Post.",
                schedule: intervalSchedule(anchor: base),
                target: BotRoutineTarget(kind: .roomMessage, roomId: nil)
            )
            do {
                _ = try await engine.createRoutine(routine, now: base)
                expect(false, "room routine without room id rejected")
            } catch {
                expect(true, "room routine without room id rejected")
            }
        }
    }

    // MARK: Checks

    static func testChecksEvaluationAndGating() async throws {
        let now = date("2026-01-01T12:00:00Z")

        // Pure evaluator.
        let routine = sampleRoutine(
            name: "Checked",
            prompt: "Review.",
            schedule: intervalSchedule(anchor: now),
            checks: [
                BotRoutineCheckConfig(kind: .calendar),
                BotRoutineCheckConfig(kind: .mail, query: "invoice"),
                BotRoutineCheckConfig(kind: .custom, app: "notion", query: "launch"),
            ]
        )
        let snapshot = BotRoutineCheckSnapshot(
            calendarEvents: [
                BotRoutineCalendarEvent(
                    id: "evt_1",
                    title: "Design review",
                    startsAt: now.addingTimeInterval(3600),
                    endsAt: now.addingTimeInterval(5400),
                    calendarName: "Work"
                ),
                BotRoutineCalendarEvent(
                    id: "evt_old",
                    title: "Yesterday",
                    startsAt: now.addingTimeInterval(-7200),
                    endsAt: now.addingTimeInterval(-5400)
                ),
            ],
            mailMessages: [
                BotRoutineMailMessage(id: "msg_1", subject: "Invoice #42", sender: "billing@example.com", receivedAt: now, isUnread: true, preview: "Due Friday"),
                BotRoutineMailMessage(id: "msg_2", subject: "Hello", sender: "friend@example.com", receivedAt: now, isUnread: true, preview: "Lunch?"),
                BotRoutineMailMessage(id: "msg_read", subject: "Invoice #41", sender: "billing@example.com", receivedAt: now, isUnread: false, preview: "Paid"),
            ],
            items: [
                BotRoutineExtraItem(id: "item_1", title: "Launch brief", detail: "Updated", app: "notion"),
                BotRoutineExtraItem(id: "item_2", title: "Launch brief", detail: "Other app", app: "linear"),
            ],
            now: now
        )
        let evaluated = BotRoutineCheckEvaluator.evaluate(routine: routine, snapshot: snapshot)
        expectEqual(evaluated.outcome, .raised, "evaluator raises findings")
        expectEqual(evaluated.findings.count, 3, "evaluator filters kinds and queries")
        expectEqual(Set(evaluated.findings.map { $0.kind }), Set([.calendar, .mail, .custom]), "finding kinds")
        expectEqual(evaluated.nextCheckAt, now.addingTimeInterval(900), "evaluator poll interval")

        var seenRoutine = routine
        var seenState = BotRoutineCheckState()
        seenState.seenIds = evaluated.findings.map { $0.id }
        seenRoutine.checkState = seenState
        let quiet = BotRoutineCheckEvaluator.evaluate(routine: seenRoutine, snapshot: snapshot)
        expectEqual(quiet.outcome, .quiet, "seen findings are quiet")
        expect(quiet.findings.isEmpty, "seen findings filtered")

        // Engine gating: quiet check skips the AI turn.
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder()
            let checks = CheckBox(result: BotRoutineCheckResult(outcome: .quiet, checkedAt: now))
            let engine = BotRoutineEngine(
                store: fixture.store,
                fire: { request in try await recorder.fire(request) },
                checkRunner: { routine, at in await checks.run(routine, at) }
            )
            let created = try await engine.createRoutine(
                sampleRoutine(
                    name: "Quiet check",
                    prompt: "Review.",
                    schedule: intervalSchedule(anchor: now),
                    checks: [BotRoutineCheckConfig(kind: .mail)],
                    createdAt: now.addingTimeInterval(-60)
                ),
                now: now.addingTimeInterval(-60)
            )
            let result = try await engine.tick(now: now)
            expectEqual(await recorder.count(), 0, "quiet check skips AI turn")
            expectEqual(result.firedRuns.first?.status, .succeeded, "quiet check run succeeds")
            expectEqual(result.firedRuns.first?.output, "Checked — nothing new.", "quiet check output")
            let after = await engine.routine(id: created.id)
            expectEqual(after?.checkState?.lastOutcome, .quiet, "check state records quiet")
            expectEqual(await checks.calls, 1, "check runner invoked")
        }

        // Engine gating: raised finding fires with findings; same finding next time is quiet.
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder()
            let finding = BotRoutineCheckFinding(
                id: "mail:1",
                kind: .mail,
                title: "Invoice",
                detail: "billing@example.com: Due Friday",
                createdAt: now
            )
            let raised = BotRoutineCheckResult(outcome: .raised, findings: [finding], checkedAt: now)
            let checks = CheckBox(result: raised)
            let engine = BotRoutineEngine(
                store: fixture.store,
                fire: { request in try await recorder.fire(request) },
                checkRunner: { routine, at in await checks.run(routine, at) }
            )
            let created = try await engine.createRoutine(
                sampleRoutine(
                    name: "Raised check",
                    prompt: "Review.",
                    schedule: intervalSchedule(anchor: now),
                    checks: [BotRoutineCheckConfig(kind: .mail)],
                    createdAt: now.addingTimeInterval(-60)
                ),
                now: now.addingTimeInterval(-60)
            )
            let result = try await engine.tick(now: now)
            expectEqual(await recorder.count(), 1, "raised check fires AI turn")
            let request = await recorder.allRequests().first
            expectEqual(request?.findings.count, 1, "findings passed to fire")
            expect(request?.prompt.contains("[New findings from routine checks]") == true, "findings block in prompt")
            expect(request?.prompt.contains("- Invoice") == true, "finding title in prompt")
            let after = await engine.routine(id: created.id)
            expectEqual(after?.checkState?.seenIds, ["mail:1"], "seen id stored")
            expectEqual(result.firedRuns.first?.status, .succeeded, "raised run succeeds")

            let second = try await engine.tick(now: now.addingTimeInterval(3600))
            expectEqual(await recorder.count(), 1, "seen finding does not fire again")
            expectEqual(second.firedRuns.first?.output, "Checked — nothing new.", "seen finding is quiet")
        }

        // Check failure backs off and the pending run waits for the backoff.
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let recorder = FireRecorder()
            let checks = CheckBox(result: BotRoutineCheckResult(outcome: .failed, checkedAt: now, error: "IMAP down"))
            let engine = BotRoutineEngine(
                store: fixture.store,
                fire: { request in try await recorder.fire(request) },
                checkRunner: { routine, at in await checks.run(routine, at) }
            )
            let created = try await engine.createRoutine(
                sampleRoutine(
                    name: "Failing check",
                    prompt: "Review.",
                    schedule: intervalSchedule(anchor: now),
                    checks: [BotRoutineCheckConfig(kind: .mail)],
                    createdAt: now.addingTimeInterval(-60)
                ),
                now: now.addingTimeInterval(-60)
            )
            _ = try await engine.tick(now: now)
            let afterFailure = await engine.routine(id: created.id)
            expectEqual(afterFailure?.checkState?.failureStreak, 1, "check failure streak")
            expectEqual(afterFailure?.checkState?.nextAllowedAt, now.addingTimeInterval(900), "check backoff")
            expectEqual(afterFailure?.checkState?.lastOutcome, .failed, "check outcome failed")
            let pending = await engine.runs(routineId: created.id).first { $0.status == .pending }
            expectEqual(pending?.scheduledFor, now.addingTimeInterval(15), "check failure retry scheduled")
            let deferred = try await engine.tick(now: now.addingTimeInterval(15))
            expect(deferred.firedRuns.isEmpty, "pending run deferred during check backoff")
            let moved = await engine.runs(routineId: created.id).first { $0.status == .pending }
            expectEqual(moved?.scheduledFor, now.addingTimeInterval(900), "pending run rescheduled to next allowed check")
            expectEqual(await recorder.count(), 0, "no AI turn during check failure")
            await checks.set(BotRoutineCheckResult(outcome: .quiet, checkedAt: now.addingTimeInterval(900)))
            let recovered = try await engine.tick(now: now.addingTimeInterval(900))
            expectEqual(recovered.firedRuns.first?.status, .succeeded, "check recovers after backoff")
            let cleared = await engine.routine(id: created.id)
            expectEqual(cleared?.checkState?.failureStreak, 0, "check streak reset")
            expect(cleared?.checkState?.nextAllowedAt == nil, "check backoff cleared")
        }
    }

    // MARK: Waits

    static func testWaitHandling() async throws {
        let base = date("2026-01-01T12:00:00Z")

        // Wait satisfied by duration; run resumes with follow-up prompt.
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let box = EngineBox()
            let recorder = FireRecorder()
            let engine = BotRoutineEngine(store: fixture.store, fire: { request in
                let count = try await recorder.fire(request).output
                _ = count
                if await recorder.count() == 1, let engine = await box.get() {
                    _ = try await engine.registerWait(
                        runId: request.run.id,
                        label: "Wait for reply",
                        condition: .duration(seconds: 3600),
                        followUp: "Continue after the reply arrives.",
                        now: base
                    )
                    return .succeeded(output: "Waiting for reply.")
                }
                return .succeeded(output: "Finished follow-up.")
            })
            await box.set(engine)
            let created = try await engine.createRoutine(
                sampleRoutine(name: "Waiting", prompt: "Start the check.", schedule: .once(at: base)),
                now: base.addingTimeInterval(-60)
            )
            let first = try await engine.tick(now: base)
            expectEqual(first.firedRuns.count, 1, "first fire starts the wait")
            expectEqual(first.firedRuns.first?.status, .paused, "wait keeps run paused")
            let waitsAfterFirst = await engine.waits()
            expectEqual(waitsAfterFirst.count, 1, "wait registered")
            let wait = waitsAfterFirst.first
            expectEqual(wait?.endedAt == nil, true, "wait open")
            expectEqual(wait?.runId, first.firedRuns.first?.id, "wait points at run")
            let pausedRun = await engine.runs(routineId: created.id).first
            expectEqual(pausedRun?.waitId, wait?.id, "run references wait")

            let pendingTick = try await engine.tick(now: base.addingTimeInterval(60))
            expect(pendingTick.firedRuns.isEmpty, "wait not satisfied yet")
            let pendingWait = await engine.waits().first
            expectEqual(pendingWait?.nextCheckAt, base.addingTimeInterval(3600), "pending wait schedules deadline check")
            expectEqual(pendingWait?.tries, 1, "wait try counted")

            let done = try await engine.tick(now: base.addingTimeInterval(3600))
            expectEqual(done.endedWaits.count, 1, "wait ended")
            expectEqual(done.endedWaits.first?.ending, .fired, "wait fired")
            expectEqual(done.endedWaits.first?.satisfiedAt, base.addingTimeInterval(3600), "wait satisfied time")
            expectEqual(done.firedRuns.count, 1, "follow-up run fires")
            expectEqual(done.firedRuns.first?.status, .succeeded, "follow-up succeeds")
            expectEqual(done.firedRuns.first?.trigger, .waitFollowUp, "follow-up trigger")
            expectEqual(done.firedRuns.first?.output, "Finished follow-up.", "follow-up output")
            expectEqual(await recorder.count(), 2, "fire called twice")
            let secondRequest = await recorder.allRequests().last
            expect(secondRequest?.prompt.contains("Continue after the reply arrives.") == true, "follow-up override used")
            expectEqual(secondRequest?.run.id, first.firedRuns.first?.id, "follow-up resumes same run")
        }

        // Wait expires after a failing evaluator.
        do {
            let fixture = makeFixture()
            defer { cleanup(fixture.dir) }
            let box = EngineBox()
            let evals = WaitEvalBox(result: .failed("network down"))
            let recorder = FireRecorder()
            let engine = BotRoutineEngine(
                store: fixture.store,
                fire: { request in
                    _ = try await recorder.fire(request)
                    if let engine = await box.get() {
                        _ = try await engine.registerWait(
                            runId: request.run.id,
                            label: "Watch page",
                            condition: .urlContains("https://example.com"),
                            expiresAt: base.addingTimeInterval(120),
                            now: base
                        )
                    }
                    return .succeeded(output: "Watching.")
                },
                waitEvaluator: { wait, now in await evals.evaluate(wait, now) }
            )
            await box.set(engine)
            let created = try await engine.createRoutine(
                sampleRoutine(name: "Watching", prompt: "Watch.", schedule: .once(at: base)),
                now: base.addingTimeInterval(-60)
            )
            _ = try await engine.tick(now: base)
            _ = try await engine.tick(now: base.addingTimeInterval(60))
            let failedWait = await engine.waits().first
            expectEqual(failedWait?.errors, 1, "wait evaluator failure counted")
            expectEqual(failedWait?.nextCheckAt, base.addingTimeInterval(120), "wait retries at expiry")
            let expired = try await engine.tick(now: base.addingTimeInterval(120))
            expectEqual(expired.endedWaits.first?.ending, .expired, "wait expires")
            expectEqual(await engine.waits().first?.endedAt, base.addingTimeInterval(120), "wait ended time")
            let run = await engine.runs(routineId: created.id).first
            expectEqual(run?.status, .failed, "expired wait fails run")
            expect(run?.error?.contains("Wait expired: Watch page") == true, "expired wait error")
            expect(run?.attention != nil, "expired wait attention")
            expectEqual(await recorder.count(), 1, "expired wait does not fire follow-up")
        }
    }

    // MARK: Persistence

    static func testPersistence() async throws {
        let fixture = makeFixture()
        defer { cleanup(fixture.dir) }
        let recorder = FireRecorder()
        let engine = BotRoutineEngine(store: fixture.store, fire: { request in try await recorder.fire(request) })
        let base = date("2026-01-01T08:00:00Z")
        let routine = sampleRoutine(
            name: "Persisted",
            prompt: "Persist me.",
            botId: "bot_persist",
            schedule: BotRoutineSchedule.daily(time: BotRoutineTimeOfDay(hour: 9, minute: 0), weekdays: [])
        )
        let created = try await engine.createRoutine(routine, now: base)
        _ = try await engine.tick(now: date("2026-01-01T09:00:00Z"))
        // Store writes are async file operations; allow the write to settle before reopening.
        try await Task.sleep(nanoseconds: 100_000_000)

        let reopened = BotRoutineStore(fileURL: fixture.store.fileURL)
        await reopened.load()
        let routines = await reopened.listRoutines()
        expectEqual(routines.count, 1, "routine persisted")
        expectEqual(routines.first?.name, "Persisted", "routine fields persisted")
        expectEqual(routines.first?.botId, "bot_persist", "bot id persisted")
        let runs = await reopened.runs(routineId: created.id)
        expectEqual(runs.count, 1, "run history persisted")
        expectEqual(runs.first?.status, .succeeded, "run status persisted")
        expectEqual(await reopened.routines(forBot: "bot_persist").count, 1, "routines(forBot:)")
        expectEqual(await reopened.routines(forRoom: "room_x").count, 0, "routines(forRoom:)")

        guard let completed = runs.first else { return }
        for status in [BotRoutineRunStatus.pending, .running, .paused, .needsAttention] {
            var outstanding = completed
            outstanding.id = "outstanding-\(status.rawValue)"
            outstanding.status = status
            outstanding.createdAt = base.addingTimeInterval(-3600)
            try await reopened.recordRun(outstanding)
        }
        try await reopened.pruneRuns(keepPerRoutine: 0)
        let remaining = await reopened.runs(routineId: created.id)
        expectEqual(remaining.count, 4, "pruning preserves outstanding runs")
        expectEqual((await reopened.activeRuns(status: .pending)).count, 1, "pending work remains discoverable")
        expectEqual((await reopened.activeRuns(status: .running)).count, 1, "interrupted work remains recoverable")

        // Corrupt archive: store becomes read-only and refuses writes.
        let corruptDir = fixture.dir.appendingPathComponent("corrupt", isDirectory: true)
        try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
        let corruptURL = corruptDir.appendingPathComponent("routines.json")
        try Data("not json at all".utf8).write(to: corruptURL)
        let corruptStore = BotRoutineStore(fileURL: corruptURL)
        await corruptStore.load()
        expectEqual(await corruptStore.isReadOnly(), true, "corrupt store is read-only")
        let readOnlyMessage = await corruptStore.readOnlyMessage()
        expect(readOnlyMessage != nil, "corrupt store explains itself")
        do {
            try await corruptStore.upsertRoutine(created)
            expect(false, "corrupt store refuses writes")
        } catch {
            expect(true, "corrupt store refuses writes")
        }
        let corruptList = await corruptStore.listRoutines()
        expect(corruptList.isEmpty, "corrupt store opens empty")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: corruptDir.path)) ?? []
        expect(files.contains { $0.hasPrefix("routines.json.corrupt-") }, "corrupt archive backed up")

        let defaultPath = BotRoutineStore.defaultFileURL().path
        expect(defaultPath.hasSuffix("Psyche/bots/routines/routines.json"), "default store location")
    }

    // MARK: Tools

    static func testToolHandlers() async throws {
        let fixture = makeFixture()
        defer { cleanup(fixture.dir) }
        let recorder = FireRecorder()
        // This test creates a routine with checks. Supply a real finding
        // so the gated run is permitted to call the fire handler.
        let engine = BotRoutineEngine(
            store: fixture.store,
            fire: { request in try await recorder.fire(request) },
            checkRunner: { _, now in
                BotRoutineCheckResult(
                    outcome: .raised,
                    findings: [BotRoutineCheckFinding(id: "calendar:test", kind: .calendar,
                                                      title: "Test event", createdAt: now)],
                    checkedAt: now
                )
            }
        )
        let base = date("2026-01-01T08:00:00Z")

        let createResult = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.create,
            args: [
                "name": "Morning brief",
                "prompt": "Check the calendar and summarize.",
                "bot_id": "bot_1",
                "schedule_type": "daily",
                "time": "09:00",
                "timezone": "UTC",
                "target": "bot",
                "checks": ["calendar", ["kind": "mail", "query": "invoice"]],
            ],
            engine: engine,
            now: base
        )
        expect(createResult.success, "routine_create succeeds")
        let createJSON = jsonObject(createResult.output)
        expectEqual(createJSON["ok"] as? Bool, true, "create ok flag")
        let routineDict = createJSON["routine"] as? [String: Any]
        let routineId = routineDict?["id"] as? String ?? ""
        expect(!routineId.isEmpty, "create returns routine id")
        expectEqual(routineDict?["name"] as? String, "Morning brief", "create returns name")
        expect((routineDict?["next_run_at"] as? String)?.isEmpty == false, "create returns next_run_at")
        let checksArray = routineDict?["checks"] as? [[String: Any]] ?? []
        expectEqual(checksArray.count, 2, "create parses checks")
        expectEqual(checksArray.first?["kind"] as? String, "calendar", "first check kind")
        expectEqual(checksArray.last?["query"] as? String, "invoice", "second check query")

        let listResult = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.list,
            args: ["bot_id": "bot_1"],
            engine: engine
        )
        expect(listResult.success, "routine_list succeeds")
        expectEqual(jsonObject(listResult.output)["count"] as? Int, 1, "list count")
        let emptyList = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.list,
            args: ["bot_id": "other_bot"],
            engine: engine
        )
        expectEqual(jsonObject(emptyList.output)["count"] as? Int, 0, "list filters by bot")

        let updateResult = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.update,
            args: [
                "routine_id": routineId,
                "name": "Renamed brief",
                "schedule_type": "daily",
                "time": "10:30",
            ],
            engine: engine,
            now: base
        )
        expect(updateResult.success, "routine_update succeeds")
        let updatedDict = jsonObject(updateResult.output)["routine"] as? [String: Any]
        expectEqual(updatedDict?["name"] as? String, "Renamed brief", "update changes name")
        let updatedSchedule = updatedDict?["schedule"] as? [String: Any]
        expectEqual(updatedSchedule?["time"] as? String, "10:30", "update changes schedule time")

        let pauseResult = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.pause,
            args: ["routine_id": routineId, "reason": "Travel"],
            engine: engine,
            now: base
        )
        expect(pauseResult.success, "routine_pause succeeds")
        let pauseJSON = jsonObject(pauseResult.output)
        let undoToken = pauseJSON["undo_token"] as? String ?? ""
        expect(!undoToken.isEmpty, "pause returns undo token")
        expectEqual((pauseJSON["routine"] as? [String: Any])?["paused"] as? Bool, true, "pause marks paused")

        let resumeResult = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.resume,
            args: ["routine_id": routineId],
            engine: engine,
            now: base.addingTimeInterval(60)
        )
        expect(resumeResult.success, "routine_resume succeeds")
        let resumedDict = jsonObject(resumeResult.output)["routine"] as? [String: Any]
        expectEqual(resumedDict?["paused"] as? Bool, false, "resume clears paused")

        let runResult = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.run,
            args: ["routine_id": routineId],
            engine: engine,
            now: base.addingTimeInterval(120)
        )
        expect(runResult.success, "routine_run succeeds")
        let runDict = jsonObject(runResult.output)["run"] as? [String: Any]
        expectEqual(runDict?["status"] as? String, "succeeded", "run result status")
        expectEqual(runDict?["output"] as? String, "done", "run result output")

        let runsResult = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.runs,
            args: ["routine_id": routineId, "limit": 5],
            engine: engine
        )
        expect(runsResult.success, "routine_runs succeeds")
        expectEqual(jsonObject(runsResult.output)["count"] as? Int, 1, "runs count")

        let removeResult = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.remove,
            args: ["routine_id": routineId],
            engine: engine,
            now: base.addingTimeInterval(180)
        )
        expect(removeResult.success, "routine_remove succeeds")
        let removeToken = jsonObject(removeResult.output)["undo_token"] as? String ?? ""
        expect(!removeToken.isEmpty, "remove returns undo token")
        let undoResult = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.undo,
            args: ["token": removeToken],
            engine: engine,
            now: base.addingTimeInterval(190)
        )
        expect(undoResult.success, "routine_undo succeeds")
        expectEqual((jsonObject(undoResult.output)["routine"] as? [String: Any])?["id"] as? String, routineId, "undo restores routine")
        let secondUndo = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.undo,
            args: ["token": removeToken],
            engine: engine,
            now: base.addingTimeInterval(200)
        )
        expect(!secondUndo.success, "undo token cannot be reused")
        expect((jsonObject(secondUndo.output)["error"] as? String)?.contains("unknown or expired") == true, "undo error text")

        // Errors.
        let missingPrompt = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.create,
            args: ["name": "No prompt", "schedule_type": "once", "at": 1_800_000_000],
            engine: engine,
            defaultBotId: "bot_1",
            now: base
        )
        expect(!missingPrompt.success, "create without prompt fails")
        expect((jsonObject(missingPrompt.output)["error"] as? String)?.contains("`prompt` is required") == true, "missing prompt error")

        let badSchedule = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.create,
            args: ["name": "Bad schedule", "prompt": "Work.", "schedule_type": "hourly"],
            engine: engine,
            defaultBotId: "bot_1",
            now: base
        )
        expect(!badSchedule.success, "unknown schedule type fails")
        expect((jsonObject(badSchedule.output)["error"] as? String)?.contains("Unknown schedule_type") == true, "bad schedule error")

        let badInterval = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.create,
            args: ["name": "Tiny interval", "prompt": "Work.", "schedule_type": "interval", "every_minutes": 1],
            engine: engine,
            defaultBotId: "bot_1",
            now: base
        )
        expect(!badInterval.success, "interval below minimum fails")
        expect((jsonObject(badInterval.output)["error"] as? String)?.isEmpty == false, "interval error text")

        let roomWithoutRoom = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.create,
            args: ["name": "Room", "prompt": "Work.", "schedule_type": "once", "at": 1_800_000_000, "target": "room_message"],
            engine: engine,
            defaultBotId: "bot_1",
            now: base
        )
        expect(!roomWithoutRoom.success, "room routine without room_id fails")
        expect((jsonObject(roomWithoutRoom.output)["error"] as? String)?.contains("room_id") == true, "room_id error")

        let updateMissing = await BotRoutineToolHandlers.handle(
            name: BotRoutineToolName.update,
            args: ["routine_id": "missing", "name": "X"],
            engine: engine,
            now: base
        )
        expect(!updateMissing.success, "update unknown routine fails")
        expect((jsonObject(updateMissing.output)["error"] as? String)?.contains("No routine with id") == true, "missing routine error")

        let unknownTool = await BotRoutineToolHandlers.handle(name: "routine_nope", args: [:], engine: engine)
        expect(!unknownTool.success, "unknown tool fails")
        expect((jsonObject(unknownTool.output)["error"] as? String)?.contains("Unknown routine tool") == true, "unknown tool error")

        // Catalog metadata.
        expect(BotRoutineToolCatalog.specs.count >= 12, "catalog includes routine + proactivity tools")
        expect(BotRoutineToolCatalog.routineSpecs.count == 9, "nine routine tools")
        let createSpec = BotRoutineToolCatalog.spec(named: BotRoutineToolName.create)
        expect(createSpec != nil, "catalog has routine_create")
        expect(createSpec?.requiredParameters.contains("tool_title") == true, "tool_title required")
        expect(createSpec?.requiredParameters.contains("name") == true, "name required in spec")
        expect(createSpec?.requiredParameters.contains("prompt") == true, "prompt required in spec")
        expect(createSpec?.parameterNames.contains("schedule_type") == true, "schedule_type in spec")
        expect(BotRoutineToolCatalog.spec(named: BotProactivityToolNames.offerCheckIn) != nil, "catalog has offer_check_in")
        expect(BotRoutineToolCatalog.spec(named: BotProactivityToolNames.updatePlan) != nil, "catalog has update_plan")
    }

    // MARK: Proactivity

    static func testProactivity() async throws {
        // Check-in offer.
        let offer = BotCheckInOffer.parse(args: [
            "subject": " Launch brief in Notion ",
            "focus": " mentions of launch ",
            "link": "   ",
        ])
        expectEqual(offer?.subject, "Launch brief in Notion", "offer subject trimmed")
        expectEqual(offer?.focus, "mentions of launch", "offer focus trimmed")
        expect(offer?.link == nil, "blank link omitted")
        expect(BotCheckInOffer.parse(args: ["subject": "   "]) == nil, "blank subject rejected")
        expect(offer?.dictionary["focus"] as? String == "mentions of launch", "offer dictionary")

        // Live check-in frame.
        expectEqual(BotLiveCheckIn.read(BotLiveCheckIn.frame("Check the inbox")), "Check the inbox", "live check-in round trip")
        expect(BotLiveCheckIn.read("Check the inbox") == nil, "unframed text is not a live check-in")
        expect(BotLiveCheckIn.read("Person said: " + BotLiveCheckIn.frame("Check the inbox")) == nil, "quoted frame is not a live check-in")
        expectEqual(BotRoutinePromptComposer.readFiring(BotRoutinePromptComposer.frameFiring("Ship it")), "Ship it", "firing frame round trip")
        expect(BotRoutinePromptComposer.readFiring("Ship it") == nil, "unframed firing is not a firing")

        // Look state.
        let pausedLook = BotLookRun(outcome: "running", pausedRunId: "run_1")
        expect(BotLookState.waitsOnYou(pausedLook), "paused look waits on person")
        expect(!BotLookState.isRunning(pausedLook), "paused look is not running")
        let activeLook = BotLookRun(outcome: "running", pausedRunId: nil)
        expect(!BotLookState.waitsOnYou(activeLook), "active look does not wait")
        expect(BotLookState.isRunning(activeLook), "active look is running")
        expect(!BotLookState.waitsOnYou(nil), "nil look does not wait")
        expectEqual(BotLookState.activityLookRun(outcomeState: "running", pausedRunId: "run_1"), pausedLook, "activity look mapping")

        // Looking state & badge.
        expectEqual(BotProactivityState.lookingState(on: false, offForAll: true, paused: true), .off, "look off wins")
        expectEqual(BotProactivityState.lookingState(on: true, offForAll: true, paused: false), .offForAll, "look off for all")
        expectEqual(BotProactivityState.lookingState(on: true, offForAll: false, paused: true), .paused, "look paused")
        expectEqual(BotProactivityState.lookingState(on: true, offForAll: false, paused: false), .on, "look on")
        expectEqual(BotProactivityState.badge(for: .on), BotLookingBadge(label: "Proactivity on", tone: "on"), "on badge")
        expectEqual(BotProactivityState.badge(for: .paused), BotLookingBadge(label: "Proactivity paused", tone: "paused"), "paused badge")
        expectEqual(BotProactivityState.badge(for: .off), BotLookingBadge(label: "Proactivity off", tone: "off"), "off badge")
        expect(BotProactivityState.badge(for: .offForAll) == nil, "off-for-all has no badge")

        // Findings reader bounds.
        let now = date("2026-01-01T12:00:00Z")
        let manyBots = (0..<25).map { botIndex in
            BotFinding(
                botId: "bot_\(botIndex)",
                botName: "Bot \(botIndex)",
                openItems: (0..<25).map { itemIndex in
                    BotFoundItem(
                        id: "item_\(botIndex)_\(itemIndex)",
                        botId: "bot_\(botIndex)",
                        botName: "Bot \(botIndex)",
                        title: "Item \(itemIndex)",
                        createdAt: now
                    )
                },
                lastProactive: BotProactivityLastRun(outcome: .raised, at: now, itemsRaised: 1),
                recentRoutines: (0..<10).map { index in
                    BotRoutineResultSummary(routine: "Routine \(index)", outcome: "succeeded", at: now, summary: "ok")
                }
            )
        }
        let bounded = BotFindingsReader.build(findings: manyBots, refused: [])
        expectEqual(bounded.findings.count, BotProactivityFindingsLimits.bots, "findings bot limit")
        expectEqual(bounded.findings.first?.openItems.count, BotProactivityFindingsLimits.items, "findings item limit")
        expectEqual(bounded.findings.first?.recentRoutines.count, BotProactivityFindingsLimits.routines, "findings routine limit")
        expect(bounded.refused == nil, "empty refused omitted")
        let withRefusal = BotFindingsReader.build(findings: manyBots, refused: [BotFindingsRefusal(bot: "bot_x", why: "not allowed")])
        expectEqual(withRefusal.refused?.count, 1, "refusal kept")
        let encoded = BotFindingsReader.encodeJSON(bounded)
        expect(encoded?.contains("botId") == true, "findings encode to JSON")

        // Plan reminder.
        expectEqual(BotPlanReminder.statusesOf(args: ["steps": [["text": "A", "status": "completed"], ["text": "B"], ["text": "C", "status": "in_progress"]]]),
                    ["completed", "pending", "in_progress"], "plan statuses from args")
        expectEqual(BotPlanReminder.statusesOf(argsJSON: "{\"steps\":[{\"status\":\"completed\"}]}"), ["completed"], "plan statuses from JSON string")
        expect(BotPlanReminder.unfinished(["pending", "completed"]), "pending is unfinished")
        expect(BotPlanReminder.unfinished(["in_progress"]), "in_progress is unfinished")
        expect(!BotPlanReminder.unfinished(["completed", "cancelled", "failed"]), "finished statuses are not unfinished")
        expect(!BotPlanReminder.unfinished(nil), "nil plan is not unfinished")

        let pendingPlan = BotPlan(steps: [BotPlanStep(text: "One", status: "pending"), BotPlanStep(text: "Two", status: "completed")])
        let completedPlan = BotPlan(steps: [BotPlanStep(text: "One", status: "completed")])

        // Five stale model steps (separated by tool results), then a result: reminder after that result.
        var entries: [BotPlanReminderEntry] = [.person, .model(plans: [pendingPlan], calls: true)]
        for _ in 0..<5 {
            entries.append(.result)
            entries.append(.model(plans: [], calls: true))
        }
        entries.append(.result)
        let stalePlace = entries.count - 1
        expectEqual(BotPlanReminder.planReminderPlaces(entries: entries), [stalePlace], "reminder after result once plan is stale")

        // Completed plan never reminds.
        var completedEntries: [BotPlanReminderEntry] = [.person, .model(plans: [completedPlan], calls: true)]
        for _ in 0..<6 {
            completedEntries.append(.result)
            completedEntries.append(.model(plans: [], calls: true))
        }
        completedEntries.append(.result)
        expectEqual(BotPlanReminder.planReminderPlaces(entries: completedEntries), [], "completed plan does not remind")

        // A new person message resets the stale count and the plan.
        var resetEntries: [BotPlanReminderEntry] = [.person, .model(plans: [pendingPlan], calls: true)]
        for _ in 0..<4 {
            resetEntries.append(.result)
            resetEntries.append(.model(plans: [], calls: true))
        }
        resetEntries.append(.person)
        resetEntries.append(.result)
        expectEqual(BotPlanReminder.planReminderPlaces(entries: resetEntries), [], "person message resets reminder")

        // Model messages with no tool calls do not count.
        var noCallEntries: [BotPlanReminderEntry] = [.person, .model(plans: [pendingPlan], calls: true)]
        for _ in 0..<6 {
            noCallEntries.append(.result)
            noCallEntries.append(.model(plans: [], calls: false))
        }
        noCallEntries.append(.result)
        expectEqual(BotPlanReminder.planReminderPlaces(entries: noCallEntries), [], "no-call messages do not count")

        let merged = BotPlanReminder.remindersAt([(places: [stalePlace], text: "A"), (places: [stalePlace, stalePlace + 2], text: "B")])
        expectEqual(merged[stalePlace], "A B", "reminders at the same place merge")
        expectEqual(merged[stalePlace + 2], "B", "second place keeps text")

        // Routine checklist.
        let instruction = """
        Do these:
        1. Pull the launch brief from Notion
        2. Check the inbox for replies
        3. Send the summary to the team
        """
        let parts = BotRoutineChecklist.routineParts(instruction)
        expectEqual(parts.count, 3, "checklist finds three parts")
        expectEqual(parts.first, "Pull the launch brief from Notion", "checklist first part")
        let numberedOpen = BotRoutineChecklist.openParts(parts: parts, said: "1. Done\n2. Done")
        expectEqual(numberedOpen.count, 1, "two numbered parts closed")
        expectEqual(numberedOpen.first?.number, 3, "third part still open")
        let wordOpen = BotRoutineChecklist.openParts(parts: parts, said: "Pull the launch brief from Notion — done")
        expectEqual(wordOpen.map { $0.number }, [2, 3], "part closed by its words")
        let inlineParts = BotRoutineChecklist.routineParts("Do two things: 1) pull the brief 2) send it")
        expectEqual(inlineParts, ["pull the brief", "send it"], "inline numbered parts")
        let tooMany = (1...12).map { "\($0). Item number \($0)" }.joined(separator: "\n")
        expect(BotRoutineChecklist.routineParts(tooMany).isEmpty, "too many parts ignored")
        expect(BotRoutineChecklist.openParts(parts: [], said: "anything").isEmpty, "no parts means nothing open")
    }
}
