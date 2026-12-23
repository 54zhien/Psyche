//
//  BotHandoffTickChecks.swift
//  PsycheTests - standalone checks for BotHandoffTickRunner,
//  and BotFindings.
//
//  Runs with:
//    xcrun swiftc src/ios/Agent/Bots/BotPeerRoster.swift \
//      src/ios/Agent/Bots/BotHandoffLedger.swift \
//      src/ios/Agent/Bots/BotHandoffTickRunner.swift \
//      src/ios/Agent/Bots/BotFindings.swift \
//      src/ios/PsycheTests/Standalone/BotHandoffTickChecks.swift \
//      -o "$RUNNER_TEMP/psyche-bot-handoff-tick-checks"
//
//  Foundation only on purpose: all three production files stay typecheckable
//  from a standalone swiftc invocation without the app target.
//

import Foundation

@main
enum BotHandoffTickChecks {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() async {
        await checkAdaptivePaceAndDelays()
        await checkSessionExpiry()
        await checkBackgroundBudget()
        await checkMaxTicks()
        await checkStopDuringSleepAndManualReuse()
        await checkReentrancyAndInFlightStop()
        await checkFindingsRoundtripAndLimits()
        await checkFindingsScopingAndCaps()

        if failures > 0 {
            print("\(failures) BotHandoffTick check(s) failed.")
            exit(1)
        }
        print("BotHandoffTick checks passed.")
    }

    // MARK: - Shared Test Doubles

    final class BotTickCheckClock: @unchecked Sendable {
        private let lock = NSLock()
        private var _now: TimeInterval
        private var _counter = 0
        private var _sleepCalls: [Int] = []

        init(now: TimeInterval) {
            self._now = now
        }

        var now: TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return _now
        }

        var sleepCalls: [Int] {
            lock.lock()
            defer { lock.unlock() }
            return _sleepCalls
        }

        func recordSleep(_ milliseconds: Int) {
            lock.lock()
            _sleepCalls.append(milliseconds)
            lock.unlock()
        }

        func advance(by seconds: TimeInterval) {
            lock.lock()
            _now += seconds
            lock.unlock()
        }

        func nextId(_ prefix: String) -> String {
            lock.lock()
            defer { lock.unlock() }
            _counter += 1
            return "\(prefix)-\(_counter)"
        }
    }

    final class BotTickCheckBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _records: [BotHandoffRecord]
        private var _nextStates: [[BotHandoffRecord]]
        private var _advanceCalls = 0

        init(records: [BotHandoffRecord], nextStates: [[BotHandoffRecord]] = []) {
            self._records = records
            self._nextStates = nextStates
        }

        var records: [BotHandoffRecord] {
            lock.lock()
            defer { lock.unlock() }
            return _records
        }

        var advanceCalls: Int {
            lock.lock()
            defer { lock.unlock() }
            return _advanceCalls
        }

        func advance() -> BotHandoffTickAdvanceResult {
            lock.lock()
            defer { lock.unlock() }
            _advanceCalls += 1
            if !_nextStates.isEmpty {
                _records = _nextStates.removeFirst()
            }
            return BotHandoffTickAdvanceResult(advanced: 1)
        }
    }

    actor BotCheckAsyncGate {
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if opened { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                waiters.append(continuation)
            }
        }

        func open() {
            guard !opened else { return }
            opened = true
            let pending = waiters
            waiters.removeAll()
            for waiter in pending {
                waiter.resume()
            }
        }
    }

    final class BotCheckStringLog: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []

        func append(_ value: String) {
            lock.lock()
            values.append(value)
            lock.unlock()
        }

        func snapshot() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return values
        }
    }

    static func makeRecord(id: String, status: BotHandoffStatus) -> BotHandoffRecord {
        BotHandoffRecord(
            id: id,
            rootId: "root-\(id)",
            requesterBotId: "bot-requester",
            requesterThreadId: "thread-requester",
            assigneeBotId: "bot-assignee",
            assigneeThreadId: "thread-assignee",
            brief: "Check the handoff tick runner.",
            status: status,
            createdAt: 0,
            lastActivityAt: 0
        )
    }

    static func autoClock(_ clock: BotTickCheckClock) -> BotHandoffTickClock {
        BotHandoffTickClock(
            now: { clock.now },
            sleep: { milliseconds in
                clock.recordSleep(milliseconds)
                clock.advance(by: TimeInterval(milliseconds) / 1000)
                await Task.yield()
            }
        )
    }

    static func tempLocation(_ filename: String) -> (fileURL: URL, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("psyche-botchecks-\(UUID().uuidString)", isDirectory: true)
        return (directory.appendingPathComponent(filename), directory)
    }

    // MARK: - 1. Adaptive Pace (busy 250ms -> parked 10s -> idle 1h)

    static func checkAdaptivePaceAndDelays() async {
        let queued = makeRecord(id: "h-queued", status: .queued)
        let parked = makeRecord(id: "h-parked", status: .needsInput)
        let clock = BotTickCheckClock(now: 0)
        let box = BotTickCheckBox(records: [queued], nextStates: [[parked], []])
        let runner = BotHandoffTickRunner(
            clock: autoClock(clock),
            budget: BotHandoffTickBudget(idleStopAfter: 0, maxTicks: 10),
            loadActive: { box.records },
            advance: { _, _, _ in box.advance() }
        )

        await runner.start()
        await runner.awaitCompletion()

        let state = await runner.currentState()
        expect(state.stopReason == .idleExpired, "empty ledger stops with idleExpired when idleStopAfter is 0")
        expect(state.tickCount == 3, "busy -> parked -> idle fires three ticks")
        expect(state.lastPace == .idle, "final tick reports idle pace")
        expect(state.lastReport?.pace == .idle, "last report keeps idle pace")
        expect(state.lastReport?.intervalMs == 3_600_000, "idle interval is one hour")
        expect(state.lastScheduledDelayMs == 3_600_000, "last announced delay is the idle interval")
        expect(clock.sleepCalls == [250, 250, 10_000], "sleep delays adapt busy 250 -> busy 250 -> parked 10000")
        expect(box.advanceCalls == 3, "advance called once per tick")
        expect(!state.isRunning && !state.isTicking, "runner is quiescent after idle stop")
    }

    // MARK: - 2. Session Expiry

    static func checkSessionExpiry() async {
        let queued = makeRecord(id: "h-queued", status: .queued)
        let clock = BotTickCheckClock(now: 0)
        let box = BotTickCheckBox(records: [queued])
        let runner = BotHandoffTickRunner(
            clock: autoClock(clock),
            budget: BotHandoffTickBudget(sessionExpiry: 0.5, idleStopAfter: nil, maxTicks: 10),
            loadActive: { box.records },
            advance: { _, _, _ in box.advance() }
        )

        await runner.start(now: 0)
        await runner.awaitCompletion()

        let state = await runner.currentState()
        expect(state.stopReason == .sessionExpired, "loop stops at sessionExpiry")
        expect(state.tickCount == 1, "only the tick before the 0.5s boundary runs")
        expect(clock.sleepCalls == [250, 250], "expiry checked before the next tick")
        expect(box.advanceCalls == 1, "no advance after expiry")
    }

    // MARK: - 3. Background Budget

    static func checkBackgroundBudget() async {
        let queued = makeRecord(id: "h-queued", status: .queued)
        let clock = BotTickCheckClock(now: 0)
        let box = BotTickCheckBox(records: [queued])
        let runner = BotHandoffTickRunner(
            clock: autoClock(clock),
            budget: BotHandoffTickBudget(backgroundBudget: 1.0, idleStopAfter: nil, maxTicks: 20),
            loadActive: { box.records },
            advance: { _, _, _ in box.advance() }
        )

        await runner.enterBackground(now: 0)
        await runner.start(now: 0)
        await runner.awaitCompletion()

        let state = await runner.currentState()
        expect(state.stopReason == .backgroundBudgetExhausted, "background budget stops the loop")
        expect(state.tickCount == 4, "ticks at 0.25/0.5/0.75/1.0s run before the budget is exceeded")
        expect(clock.sleepCalls == [250, 250, 250, 250, 250], "background loop keeps busy 250ms cadence")

        // Foreground clears the background window.
        let clock2 = BotTickCheckClock(now: 0)
        let box2 = BotTickCheckBox(records: [queued])
        let runner2 = BotHandoffTickRunner(
            clock: autoClock(clock2),
            budget: BotHandoffTickBudget(backgroundBudget: 0.4, idleStopAfter: nil, maxTicks: 2),
            loadActive: { box2.records },
            advance: { _, _, _ in box2.advance() }
        )
        await runner2.enterBackground(now: 0)
        await runner2.enterForeground()
        await runner2.start(now: 0)
        await runner2.awaitCompletion()
        let state2 = await runner2.currentState()
        expect(state2.stopReason == .maxTicksReached, "foreground clearing background budget leaves maxTicks as the stop")
        expect(state2.tickCount == 2, "maxTicks bounds the loop")

        // Per-background tick cap.
        let clock3 = BotTickCheckClock(now: 0)
        let box3 = BotTickCheckBox(records: [queued])
        let runner3 = BotHandoffTickRunner(
            clock: autoClock(clock3),
            budget: BotHandoffTickBudget(backgroundBudget: nil, maxBackgroundTicks: 2, idleStopAfter: nil, maxTicks: 10),
            loadActive: { box3.records },
            advance: { _, _, _ in box3.advance() }
        )
        await runner3.enterBackground(now: 0)
        await runner3.start(now: 0)
        await runner3.awaitCompletion()
        let state3 = await runner3.currentState()
        expect(state3.stopReason == .backgroundBudgetExhausted, "maxBackgroundTicks stops the loop")
        expect(state3.tickCount == 2, "background tick cap of two runs two ticks")
    }

    // MARK: - 4. Max Ticks

    static func checkMaxTicks() async {
        let queued = makeRecord(id: "h-queued", status: .queued)
        let clock = BotTickCheckClock(now: 0)
        let box = BotTickCheckBox(records: [queued])
        let runner = BotHandoffTickRunner(
            clock: autoClock(clock),
            budget: BotHandoffTickBudget(idleStopAfter: nil, maxTicks: 2),
            loadActive: { box.records },
            advance: { _, _, _ in box.advance() }
        )

        await runner.start(now: 0)
        await runner.awaitCompletion()

        let state = await runner.currentState()
        expect(state.stopReason == .maxTicksReached, "maxTicks stops the loop")
        expect(state.tickCount == 2, "maxTicks of two fires exactly two ticks")
        expect(box.advanceCalls == 2, "advance called twice")
        expect(clock.sleepCalls == [250, 250], "maxTicks stops in postTick without an extra sleep")
    }

    // MARK: - 5. Stop During Sleep + Manual Reuse

    static func checkStopDuringSleepAndManualReuse() async {
        let queued = makeRecord(id: "h-queued", status: .queued)
        let clockState = BotTickCheckClock(now: 0)
        let enteredSleep = BotCheckAsyncGate()
        let exitedSleep = BotCheckAsyncGate()
        let box = BotTickCheckBox(records: [queued])
        let clock = BotHandoffTickClock(
            now: { clockState.now },
            sleep: { milliseconds in
                clockState.recordSleep(milliseconds)
                await enteredSleep.open()
                do {
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                } catch {
                    await exitedSleep.open()
                    throw error
                }
            }
        )
        let runner = BotHandoffTickRunner(
            clock: clock,
            budget: BotHandoffTickBudget(idleStopAfter: nil, maxTicks: 10),
            loadActive: { box.records },
            advance: { _, _, _ in box.advance() }
        )

        await runner.start()
        await enteredSleep.wait()
        let runningState = await runner.currentState()
        expect(runningState.isRunning, "runner is running while sleeping")
        expect(clockState.sleepCalls == [250], "first wait is the busy 250ms")

        await runner.stop()
        await exitedSleep.wait()
        let stoppedState = await runner.currentState()
        expect(!stoppedState.isRunning, "stop clears running state")
        expect(stoppedState.stopReason == .stoppedByCaller, "stop records stoppedByCaller")
        expect(stoppedState.tickCount == 0, "stopped sleep never fires a tick")
        expect(box.advanceCalls == 0, "advance not called after stop during sleep")

        // Manual pumping still works on a stopped runner (tests/coordinator hooks).
        let report = await runner.tickOnce(now: 1)
        expect(!report.skipped, "manual tickOnce works after stop")
        expect(report.tick == 1, "manual tick is numbered 1")
        expect(report.pace == .busy, "manual tick computes busy pace")
        expect(report.intervalMs == 250, "manual tick reports busy interval")
        expect(box.advanceCalls == 1, "manual tick advances once")
        let finalState = await runner.currentState()
        expect(finalState.tickCount == 1, "manual tick increments the counter")
        expect(finalState.stopReason == .stoppedByCaller, "manual tick preserves the last stop reason")
    }

    // MARK: - 6. Reentrancy + In-flight Stop

    static func checkReentrancyAndInFlightStop() async {
        let queued = makeRecord(id: "h-queued", status: .queued)

        // Concurrent tickOnce calls: the second is skipped, never overlapped.
        let entered = BotCheckAsyncGate()
        let release = BotCheckAsyncGate()
        let box = BotTickCheckBox(records: [queued])
        let runner = BotHandoffTickRunner(
            clock: BotHandoffTickClock(now: { 100 }, sleep: { _ in await Task.yield() }),
            budget: BotHandoffTickBudget(idleStopAfter: nil),
            loadActive: { box.records },
            advance: { _, _, _ in
                await entered.open()
                await release.wait()
                return box.advance()
            }
        )
        let firstTask = Task { await runner.tickOnce(now: 100) }
        await entered.wait()
        let second = await runner.tickOnce(now: 101)
        expect(second.skipped, "concurrent tickOnce returns a skipped report")
        expect(second.tick == 0, "skipped tick does not increment the tick number")
        expect(second.advance == BotHandoffTickAdvanceResult(), "skipped tick has zero counts")
        await release.open()
        let first = await firstTask.value
        expect(!first.skipped, "first tick completes normally")
        expect(first.tick == 1, "first tick is numbered 1")
        expect(first.pace == .busy, "queued handoff uses busy pace")
        expect(first.intervalMs == 250, "busy interval is 250ms")
        expect(first.advance.advanced == 1, "first tick keeps advance counts")
        expect(box.advanceCalls == 1, "advance invoked once across reentrant calls")

        // stop() while advance is suspended: the awaited result is discarded.
        let enteredStop = BotCheckAsyncGate()
        let releaseStop = BotCheckAsyncGate()
        let stopBox = BotTickCheckBox(records: [queued])
        let stopRunner = BotHandoffTickRunner(
            clock: BotHandoffTickClock(now: { 200 }, sleep: { _ in await Task.yield() }),
            budget: BotHandoffTickBudget(idleStopAfter: nil),
            loadActive: { stopBox.records },
            advance: { _, _, _ in
                await enteredStop.open()
                await releaseStop.wait()
                return stopBox.advance()
            }
        )
        let pending = Task { await stopRunner.tickOnce(now: 200) }
        await enteredStop.wait()
        await stopRunner.stop()
        await releaseStop.open()
        let discarded = await pending.value
        expect(discarded.skipped, "tick completing after stop is marked skipped")
        expect(discarded.advance.advanced == 0, "discarded tick drops advance counts")
        let stopState = await stopRunner.currentState()
        expect(stopState.tickCount == 0, "stopped in-flight tick does not increment tick count")
        expect(stopState.lastReport == nil, "stopped in-flight tick does not publish a report")
        expect(!stopState.isRunning && !stopState.isTicking, "runner clears ticking state after discarded work")
    }

    // MARK: - 10. Findings: Roundtrip, Limits, Provenance, Persistence

    static func findingDraft(
        botId: String,
        botName: String,
        title: String,
        detail: String = "detail",
        origin: BotFindingOrigin = .manual,
        sourceApp: String? = nil,
        sourceRef: String? = nil
    ) -> BotFindingDraft {
        BotFindingDraft(
            botId: botId,
            botName: botName,
            title: title,
            detail: detail,
            provenance: BotFindingProvenance(
                origin: origin,
                raisedByBotId: botId,
                raisedByBotName: botName,
                sourceApp: sourceApp,
                sourceRef: sourceRef
            )
        )
    }

    @discardableResult
    static func writeFinding(
        _ store: BotFindingsStore,
        botId: String,
        botName: String,
        title: String,
        origin: BotFindingOrigin = .manual
    ) async -> Bool {
        do {
            _ = try await store.writeItem(
                findingDraft(botId: botId, botName: botName, title: title, origin: origin)
            )
            return true
        } catch {
            return false
        }
    }

    static func checkFindingsRoundtripAndLimits() async {
        let location = tempLocation("findings.json")
        defer { try? FileManager.default.removeItem(at: location.directory) }
        let clock = BotTickCheckClock(now: 100)
        let store = BotFindingsStore(
            now: { clock.now },
            idGenerator: { clock.nextId("finding") },
            fileURL: location.fileURL
        )

        // 25 open items for bot-a, one per second.
        for index in 1...25 {
            clock.advance(by: 1)
            do {
                let item = try await store.writeItem(
                    findingDraft(
                        botId: "bot-a",
                        botName: "Alpha",
                        title: "Finding \(index)",
                        detail: "detail \(index)",
                        origin: .proactive,
                        sourceApp: "mail",
                        sourceRef: "ref-\(index)"
                    )
                )
                if index == 1 {
                    expect(item.id == "finding-1", "injected finding id is used")
                    expect(item.provenance.origin == .proactive, "provenance origin is kept")
                    expect(item.provenance.raisedByBotId == "bot-a", "provenance records raising bot")
                    expect(item.provenance.recordedAt == clock.now, "provenance records write time")
                    expect(item.sourceApp == "mail" && item.sourceRef == "ref-1", "source fields are kept")
                    expect(item.createdAt == clock.now, "createdAt defaults to store time")
                }
            } catch {
                expect(false, "write finding \(index): \(error)")
                return
            }
        }

        let defaultList = await store.listItems(botId: "bot-a")
        expect(defaultList.count == BotFindingsLimits.items, "default list caps at 20 items")
        expect(defaultList.first?.title == "Finding 25", "list is newest first")
        expect(defaultList.last?.title == "Finding 6", "default list keeps the newest 20")
        let limited = await store.listItems(botId: "bot-a", limit: 3)
        expect(limited.map { $0.title } == ["Finding 25", "Finding 24", "Finding 23"], "limit returns newest N")
        let latest = await store.latestItem(botId: "bot-a")
        expect(latest?.title == "Finding 25", "latestItem returns the newest item")
        let missingLatest = await store.latestItem(botId: "bot-unknown")
        expect(missingLatest == nil, "latestItem for unknown bot is nil")

        let initialSummary = await store.summary(botId: "bot-a")
        expect(initialSummary.botId == "bot-a" && initialSummary.botName == "Alpha", "summary carries bot id and name")
        expect(initialSummary.openItems.count == BotFindingsLimits.items, "summary caps open items at 20")
        expect(initialSummary.openItems.first?.title == "Finding 25", "summary open items are newest first")
        expect(initialSummary.lastProactive == nil, "summary starts without proactive run")
        expect(initialSummary.recentRoutines.isEmpty, "summary starts without routines")
        expect(initialSummary.bot.id == "bot-a" && initialSummary.bot.name == "Alpha", "summary bot ref matches")

        // Proactive run + routine results.
        clock.advance(by: 100)
        let proactiveSaved = await store.recordProactiveRun(
            botId: "bot-a",
            botName: "Alpha",
            outcome: .raised,
            itemsRaised: 3,
            at: 500
        )
        expect(proactiveSaved, "recordProactiveRun succeeds")
        for index in 1...7 {
            let saved = await store.recordRoutineResult(
                botId: "bot-a",
                botName: "Alpha",
                routine: "routine-\(index)",
                outcome: index == 7 ? "failed" : "succeeded",
                summary: "Summary \(index)",
                at: 600 + TimeInterval(index)
            )
            expect(saved, "recordRoutineResult \(index) succeeds")
        }
        let withRuns = await store.summary(botId: "bot-a")
        expect(withRuns.lastProactive?.outcome == .raised, "lastProactive outcome kept")
        expect(withRuns.lastProactive?.itemsRaised == 3, "lastProactive itemsRaised kept")
        expect(withRuns.lastProactive?.at == 500, "lastProactive explicit timestamp kept")
        expect(withRuns.recentRoutines.count == BotFindingsLimits.routines, "summary caps routines at 5")
        expect(withRuns.recentRoutines.first?.routine == "routine-7", "routines are newest first")
        expect(withRuns.recentRoutines.first?.outcome == "failed", "routine outcome kept")
        expect(withRuns.recentRoutines.first?.summary == "Summary 7", "routine summary kept")
        expect(withRuns.recentRoutines.first?.at == 607, "routine timestamp kept")
        expect(withRuns.recentRoutines.last?.routine == "routine-3", "oldest of recent five is routine-3")

        // Resolve newest item: open list drops it, full list keeps it.
        let newest = await store.latestItem(botId: "bot-a", includeResolved: false)
        guard let newest else {
            expect(false, "newest open item exists before resolve")
            return
        }
        expect(newest.title == "Finding 25", "newest open item is Finding 25")
        let resolved = await store.resolveItem(botId: "bot-a", itemId: newest.id, resolvedAt: 700)
        expect(resolved, "resolveItem marks stored item resolved")
        let latestOpen = await store.latestItem(botId: "bot-a", includeResolved: false)
        expect(latestOpen?.title == "Finding 24", "latest open item skips the resolved one")
        let latestAny = await store.latestItem(botId: "bot-a", includeResolved: true)
        expect(latestAny?.title == "Finding 25", "includeResolved still returns the resolved newest item")
        expect(latestAny?.isOpen == false, "resolved item is not open")
        expect(latestAny?.status == "resolved", "resolved item status is resolved")
        expect(latestAny?.resolvedAt == 700, "resolved item keeps explicit resolvedAt")
        let openAll = await store.listItems(botId: "bot-a", limit: 100, includeResolved: false)
        expect(openAll.count == 24, "open list excludes the resolved item")
        let allItems = await store.listItems(botId: "bot-a", limit: 100, includeResolved: true)
        expect(allItems.count == 25, "includeResolved keeps all 25 items")
        let summaryAfterResolve = await store.summary(botId: "bot-a")
        expect(summaryAfterResolve.openItems.first?.title == "Finding 24", "summary open items skip resolved item")
        let resolveUnknown = await store.resolveItem(botId: "bot-a", itemId: "no-such-item")
        expect(!resolveUnknown, "resolving unknown item returns false")
        let resolveWrongBot = await store.resolveItem(botId: "bot-other", itemId: newest.id)
        expect(!resolveWrongBot, "resolving under wrong bot returns false")

        // Clipping of item/provenance/routine text and name fallbacks.
        let longTitle = String(repeating: "t", count: BotFindingsLimits.titleMax + 40)
        let longDetail = String(repeating: "d", count: BotFindingsLimits.detailMax + 40)
        let longRef = String(repeating: "r", count: BotFindingsLimits.sourceRefMax + 40)
        let longBotName = String(repeating: "n", count: BotFindingsLimits.botNameMax + 40)
        let clipNow = clock.now
        let clippedItem: BotFindingItem?
        do {
            clippedItem = try await store.writeItem(
                BotFindingDraft(
                    botId: "bot-clip",
                    botName: longBotName,
                    title: "  \(longTitle)  ",
                    detail: longDetail,
                    provenance: BotFindingProvenance(
                        origin: .routine,
                        raisedByBotId: "bot-clip",
                        raisedByBotName: "   ",
                        routineName: String(repeating: "u", count: BotFindingsLimits.routineNameMax + 30),
                        sourceRef: longRef
                    )
                )
            )
        } catch {
            expect(false, "clipped item write failed: \(error)")
            return
        }
        if let clippedItem {
            expect(clippedItem.title.count == BotFindingsLimits.titleMax, "title clipped to 200")
            expect(clippedItem.detail.count == BotFindingsLimits.detailMax, "detail clipped to 2000")
            expect(clippedItem.botName.count == BotFindingsLimits.botNameMax, "bot name clipped to 120")
            expect(clippedItem.provenance.sourceRef?.count == BotFindingsLimits.sourceRefMax, "sourceRef clipped to 500")
            expect(
                clippedItem.provenance.routineName?.count == BotFindingsLimits.routineNameMax,
                "routine name clipped to 200"
            )
            expect(clippedItem.provenance.raisedByBotName == clippedItem.botName, "blank raising-bot name falls back to bot name")
            expect(clippedItem.provenance.recordedAt == clipNow, "missing provenance timestamp defaults to write time")
        } else {
            expect(false, "clipped item returned")
        }
        let clipSummary = await store.summary(botId: "bot-clip")
        expect(clipSummary.botName.count == BotFindingsLimits.botNameMax, "summary bot name respects limit")
        let longRoutineSaved = await store.recordRoutineResult(
            botId: "bot-clip",
            botName: "Clip",
            routine: String(repeating: "v", count: BotFindingsLimits.routineNameMax + 25),
            outcome: String(repeating: "o", count: BotFindingsLimits.statusMax + 20),
            summary: String(repeating: "s", count: BotFindingsLimits.routineSummaryMax + 35)
        )
        expect(longRoutineSaved, "long routine result saves")
        let clipRoutines = await store.summary(botId: "bot-clip")
        if let routine = clipRoutines.recentRoutines.first {
            expect(routine.routine.count == BotFindingsLimits.routineNameMax, "stored routine name clipped to 200")
            expect(routine.outcome.count == BotFindingsLimits.statusMax, "stored routine outcome clipped to 40")
            expect(routine.summary?.count == BotFindingsLimits.routineSummaryMax, "stored routine summary clipped to 500")
        } else {
            expect(false, "clipped routine result is present")
        }

        // Validation errors.
        do {
            _ = try await store.writeItem(findingDraft(botId: "   ", botName: "X", title: "x"))
            expect(false, "empty bot id throws")
        } catch let error as BotFindingsWriteError {
            expect(error == .emptyBotId, "empty bot id maps to emptyBotId")
        } catch {
            expect(false, "empty bot id threw an unexpected error")
        }
        do {
            _ = try await store.writeItem(findingDraft(botId: "bot-a", botName: "Alpha", title: " \n "))
            expect(false, "empty title throws")
        } catch let error as BotFindingsWriteError {
            expect(error == .emptyTitle, "empty title maps to emptyTitle")
        } catch {
            expect(false, "empty title threw an unexpected error")
        }
        let badProactive = await store.recordProactiveRun(botId: "  ", botName: "X", outcome: .quiet, itemsRaised: 0)
        expect(!badProactive, "blank bot id proactive run is rejected")
        let badRoutine = await store.recordRoutineResult(botId: "bot-a", botName: "Alpha", routine: "  ", outcome: "ok")
        expect(!badRoutine, "blank routine name is rejected")

        // Same explicit id overwrites instead of duplicating.
        do {
            let firstDup = try await store.writeItem(
                BotFindingDraft(
                    id: "dup-1",
                    botId: "bot-dup",
                    botName: "Dup",
                    title: "First",
                    detail: "d",
                    provenance: BotFindingProvenance(raisedByBotId: "bot-dup", raisedByBotName: "Dup")
                )
            )
            let secondDup = try await store.writeItem(
                BotFindingDraft(
                    id: "dup-1",
                    botId: "bot-dup",
                    botName: "Dup",
                    title: "Second",
                    detail: "d",
                    provenance: BotFindingProvenance(raisedByBotId: "bot-dup", raisedByBotName: "Dup")
                )
            )
            expect(firstDup.id == "dup-1" && secondDup.id == "dup-1", "explicit id is preserved")
            let dupItems = await store.listItems(botId: "bot-dup", limit: 10)
            expect(dupItems.count == 1, "same id does not duplicate the item")
            expect(dupItems.first?.title == "Second", "same id overwrites the item")
        } catch {
            expect(false, "duplicate id write failed: \(error)")
        }

        // Persistence roundtrip: reload every stored field we assert on.
        let expectedSummary = await store.summary(botId: "bot-a")
        let expectedProactive = expectedSummary.lastProactive
        let storeTwo = BotFindingsStore(
            now: { clock.now },
            idGenerator: { clock.nextId("finding2") },
            fileURL: location.fileURL
        )
        let reloadedSummary = await storeTwo.summary(botId: "bot-a")
        expect(reloadedSummary == expectedSummary, "findings summary roundtrips through file store")
        expect(reloadedSummary.lastProactive == expectedProactive, "lastProactive roundtrips")
        expect(reloadedSummary.recentRoutines.count == BotFindingsLimits.routines, "routine results roundtrip")
        let reloadedLatest = await storeTwo.latestItem(botId: "bot-a", includeResolved: true)
        expect(reloadedLatest?.title == "Finding 25", "resolved item roundtrips")
        expect(reloadedLatest?.resolvedAt == 700, "resolvedAt roundtrips")
        let reloadedRoutines = await storeTwo.summary(botId: "bot-a").recentRoutines
        expect(reloadedRoutines.first?.routine == "routine-7", "routine order roundtrips")
        let reloadedClip = await storeTwo.listItems(botId: "bot-clip", limit: 5)
        expect(reloadedClip.first?.provenance.sourceRef?.count == BotFindingsLimits.sourceRefMax, "provenance clipping roundtrips")
        let persistErrorOne = await store.lastPersistenceError()
        let persistErrorTwo = await storeTwo.lastPersistenceError()
        expect(persistErrorOne == nil && persistErrorTwo == nil, "findings file persistence reports no errors")

        // Snapshot + removeBot.
        let snapshot = await store.recordSnapshot(botId: "bot-a")
        expect(snapshot?.items.count == 25, "snapshot exposes stored items")
        let removed = await store.removeBot(botId: "bot-dup")
        expect(removed, "removeBot drops a stored bot")
        let removedAgain = await store.removeBot(botId: "bot-dup")
        expect(!removedAgain, "removeBot on missing bot returns false")
        let removedSnapshot = await store.recordSnapshot(botId: "bot-dup")
        expect(removedSnapshot == nil, "removed bot has no snapshot")
    }

    // MARK: - 11. Findings: Cross-Bot Read Tool Scoping, Refusals, Caps, JSON

    static func checkFindingsScopingAndCaps() async {
        let clock = BotTickCheckClock(now: 100)
        let store = BotFindingsStore(
            now: { clock.now },
            idGenerator: { clock.nextId("finding") }
        )
        let requester = BotRosterMember(id: "bot-worker", name: "Nib")
        let checker = BotRosterMember(id: "bot-checker", name: "Vera")
        let hidden = BotRosterMember(id: "bot-hidden", name: "Hidden", isHidden: true)
        let secret = BotRosterMember(id: "bot-secret", name: "Vault", isPrivate: true)
        let roster = [requester, checker, hidden, secret]

        let okChecker = await writeFinding(store, botId: "bot-checker", botName: "Vera", title: "Checker bug")
        let okHidden = await writeFinding(store, botId: "bot-hidden", botName: "Hidden", title: "Hidden bug")
        let okSecret = await writeFinding(store, botId: "bot-secret", botName: "Vault", title: "Secret bug")
        let okSelf = await writeFinding(store, botId: "bot-worker", botName: "Nib", title: "Own bug")
        expect(okChecker && okHidden && okSecret && okSelf, "seed findings written")

        // Default read: only reachable peers (not self, hidden, or private).
        let defaultResponse = await BotFindingsTool.readFindings(
            askingBot: requester,
            rosterMembers: roster,
            requestedTargets: nil,
            store: store
        )
        expect(defaultResponse.findings.map { $0.botId } == ["bot-checker"], "default read returns only reachable peers")
        expect(defaultResponse.refused == nil, "default read has no refusals")
        expect(defaultResponse.findings.first?.botName == "Vera", "summary uses roster name")
        expect(defaultResponse.findings.first?.openItems.first?.title == "Checker bug", "summary carries open findings")

        // Explicit targets: reachable read once (id and name dedupe), rest refused.
        let explicitResponse = await BotFindingsTool.readFindings(
            askingBot: requester,
            rosterMembers: roster,
            requestedTargets: ["bot-secret", "bot-hidden", "ghost", "bot-checker", "Vera"],
            store: store
        )
        expect(explicitResponse.findings.map { $0.botId } == ["bot-checker"], "explicit readable target read once by id and name")
        let refusedBots = Set((explicitResponse.refused ?? []).map { $0.bot })
        expect(refusedBots == Set(["bot-secret", "bot-hidden", "ghost"]), "private, hidden, and unknown targets refused")
        expect((explicitResponse.refused ?? []).allSatisfy { !$0.why.isEmpty }, "each refusal explains why")
        let secretRefusal = (explicitResponse.refused ?? []).first { $0.bot == "bot-secret" }
        expect(secretRefusal?.botName == "Vault", "private refusal keeps display name")
        expect(secretRefusal?.why.contains("Private Bot") == true, "private refusal explains isolation")
        let hiddenRefusal = (explicitResponse.refused ?? []).first { $0.bot == "bot-hidden" }
        expect(hiddenRefusal?.why.isEmpty == false, "hidden refusal has a reason")
        let ghostRefusal = (explicitResponse.refused ?? []).first { $0.bot == "ghost" }
        expect(ghostRefusal?.why.isEmpty == false, "unknown bot refusal has a reason")
        expect(secretRefusal != nil && hiddenRefusal != nil && ghostRefusal != nil, "all three refusals present")

        // Private asking bot cannot reach anyone.
        let vault = BotRosterMember(id: "bot-vault", name: "Vault", isPrivate: true)
        let vaultRoster = [vault, checker]
        let privateDefault = await BotFindingsTool.readFindings(
            askingBot: vault,
            rosterMembers: vaultRoster,
            requestedTargets: nil,
            store: store
        )
        expect(privateDefault.findings.isEmpty, "private asking bot reads no peers by default")
        expect(privateDefault.refused == nil, "private default read produces no refusals")
        let privateExplicit = await BotFindingsTool.readFindings(
            askingBot: vault,
            rosterMembers: vaultRoster,
            requestedTargets: ["bot-checker"],
            store: store
        )
        expect(privateExplicit.findings.isEmpty, "private asking bot cannot read explicit target")
        expect(privateExplicit.refused?.count == 1, "private explicit read returns one refusal")
        expect(privateExplicit.refused?.first?.why.contains("Private Bot") == true, "private asking bot refusal explains isolation")

        // Reachability is re-evaluated on every call (target turned private).
        let checkerNowPrivate = BotRosterMember(id: "bot-checker", name: "Vera", isPrivate: true)
        let rechecked = await BotFindingsTool.readFindings(
            askingBot: requester,
            rosterMembers: [requester, checkerNowPrivate],
            requestedTargets: ["bot-checker"],
            store: store
        )
        expect(rechecked.findings.isEmpty, "target turned private is no longer read")
        expect(rechecked.refused?.count == 1, "target turned private becomes a refusal")
        let reverted = await BotFindingsTool.readFindings(
            askingBot: requester,
            rosterMembers: roster,
            requestedTargets: ["Vera"],
            store: store
        )
        expect(reverted.findings.map { $0.botId } == ["bot-checker"], "name resolution still reaches public peer")

        // parseTargets helper.
        expect(BotFindingsTool.parseTargets([:]) == nil, "no target argument means every reachable peer")
        expect(
            BotFindingsTool.parseTargets(["bot_ids": [" bot-a ", "", "bot-b"]]) == ["bot-a", "bot-b"],
            "bot_ids array is trimmed and blanks dropped"
        )
        expect(BotFindingsTool.parseTargets(["bot_ids": "bot-a"]) == ["bot-a"], "bot_ids single string accepted")
        expect(BotFindingsTool.parseTargets(["bot_id": "bot-a"]) == ["bot-a"], "bot_id single string accepted")
        expect(
            BotFindingsTool.parseTargets(["bots": ["bot-a", 3, "bot-b"]]) == ["bot-a", "bot-b"],
            "bots mixed array keeps string entries"
        )
        expect(BotFindingsTool.parseTargets(["bot_ids": ["  ", ""]]) == nil, "blank-only target list means every reachable peer")

        // Tool handler JSON output shape.
        let (output, success) = await BotFindingsTool.handleRead(
            args: ["bot_ids": ["bot-checker"]],
            askingBot: requester,
            rosterMembers: roster,
            store: store
        )
        expect(success, "handleRead reports success")
        if let data = output.data(using: .utf8),
           let raw = try? JSONSerialization.jsonObject(with: data),
           let object = raw as? [String: Any] {
            expect((object["ok"] as? Bool) == true, "handleRead output has ok=true")
            let findings = object["findings"] as? [[String: Any]]
            expect(findings?.count == 1, "handleRead output has one finding")
            if let entry = findings?.first {
                let botObject = entry["bot"] as? [String: Any]
                expect((botObject?["id"] as? String) == "bot-checker", "output bot id matches")
                expect((botObject?["name"] as? String) == "Vera", "output bot name matches")
                let openItems = entry["openItems"] as? [[String: Any]]
                expect(openItems?.count == 1, "output openItems has one item")
                let item = openItems?.first
                expect((item?["title"] as? String) == "Checker bug", "output item title matches")
                expect((item?["botId"] as? String) == "bot-checker", "output item botId matches")
                expect((item?["createdAt"] as? String)?.isEmpty == false, "output item createdAt is ISO string")
                let provenance = item?["provenance"] as? [String: Any]
                expect((provenance?["origin"] as? String) == "manual", "output provenance origin matches")
                expect((provenance?["raisedByBotId"] as? String) == "bot-checker", "output provenance bot matches")
                if let lastProactive = entry["lastProactive"] {
                    expect(lastProactive is NSNull, "output lastProactive is null when absent")
                } else {
                    expect(false, "output lastProactive key is present")
                }
                let routines = entry["recentRoutines"] as? [[String: Any]]
                expect(routines?.isEmpty == true, "output recentRoutines is empty when absent")
            } else {
                expect(false, "handleRead output finding entry present")
            }
            let refused = object["refused"] as? [[String: Any]]
            expect(refused == nil, "no refused key when all targets were readable")
        } else {
            expect(false, "handleRead output is valid JSON")
        }

        // Refusal JSON output shape.
        let (refusedOutput, refusedSuccess) = await BotFindingsTool.handleRead(
            args: ["bot_ids": ["bot-secret"]],
            askingBot: requester,
            rosterMembers: roster,
            store: store
        )
        expect(refusedSuccess, "handleRead with refused target still reports success")
        if let data = refusedOutput.data(using: .utf8),
           let raw = try? JSONSerialization.jsonObject(with: data),
           let object = raw as? [String: Any] {
            let findings = object["findings"] as? [[String: Any]]
            expect(findings?.isEmpty == true, "refused target produces no findings")
            let refused = object["refused"] as? [[String: Any]]
            expect(refused?.count == 1, "refused target produces one refused entry")
            expect((refused?.first?["bot"] as? String) == "Vault", "refused entry uses display name")
            expect((refused?.first?["botId"] as? String) == "bot-secret", "refused entry uses bot id")
            expect((refused?.first?["why"] as? String)?.isEmpty == false, "refused entry has why")
        } else {
            expect(false, "refused handleRead output is valid JSON")
        }

        // Bot cap: 25 reachable peers, findings limited to 20 in roster order.
        let manyRoster = [requester] + (1...25).map { BotRosterMember(id: "bot-p\($0)", name: "Peer \($0)") }
        for index in 1...25 {
            let written = await writeFinding(
                store,
                botId: "bot-p\(index)",
                botName: "Peer \(index)",
                title: "Peer finding \(index)"
            )
            if !written {
                expect(false, "write peer \(index) finding")
                return
            }
        }
        let capped = await BotFindingsTool.readFindings(
            askingBot: requester,
            rosterMembers: manyRoster,
            requestedTargets: nil,
            store: store
        )
        expect(capped.findings.count == BotFindingsLimits.bots, "default read caps at 20 bots")
        expect(capped.findings.first?.botId == "bot-p1", "bot cap preserves roster order (first)")
        expect(capped.findings.last?.botId == "bot-p20", "bot cap preserves roster order (last)")
        expect(capped.findings.first?.openItems.first?.title == "Peer finding 1", "capped summaries carry their findings")

        // Summary-level item/routine caps are visible through the tool too.
        for index in 1...20 {
            let written = await writeFinding(
                store,
                botId: "bot-checker",
                botName: "Vera",
                title: "Checker item \(index)"
            )
            if !written {
                expect(false, "write checker extra item \(index)")
                return
            }
        }
        let checkerResponse = await BotFindingsTool.readFindings(
            askingBot: requester,
            rosterMembers: roster,
            requestedTargets: ["bot-checker"],
            store: store
        )
        expect(checkerResponse.findings.first?.openItems.count == BotFindingsLimits.items, "tool summary caps open items at 20")
    }
}
