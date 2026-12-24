//
//  BotHandoffTickRunner.swift
//  Psyche - Adaptive Bot-to-Bot handoff tick scheduler (Agent/Bots)
//
//  Port of `OpenMausBot/server/handoff-ticks.ts` (busy 250ms / parked 10s /
//  idle 1h) generalized with injectable clock/sleep/yield so tests never need
//  a real Timer. Foundation-only on purpose: this file must typecheck on its
//  own via
//    xcrun swiftc src/ios/Agent/Bots/BotPeerRoster.swift \
//      src/ios/Agent/Bots/BotHandoffLedger.swift \
//      src/ios/Agent/Bots/BotHandoffTickRunner.swift \
//      src/ios/PsycheTests/Standalone/BotHandoffTickChecks.swift
//
//  The runner only schedules ticks and reads the ledger pace; the actual
//  coordinator work (advance queued/resume, recheck waiting/running, expire)
//  is injected as `advance`.
//

import Foundation

// MARK: - Timing Primitives

/// Injectable timing primitives. Tests pass a fake `now` and a fake `sleep`
/// (e.g. one that records the requested delay and returns immediately, or
/// suspends on a gate to exercise kick/stop/cancellation).
struct BotHandoffTickClock: Sendable {
    var now: @Sendable () -> TimeInterval
    var sleep: @Sendable (_ milliseconds: Int) async throws -> Void
    var yield: @Sendable () async -> Void

    init(
        now: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 },
        sleep: @escaping @Sendable (_ milliseconds: Int) async throws -> Void = { milliseconds in
            guard milliseconds > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000)
        },
        yield: @escaping @Sendable () async -> Void = { await Task.yield() }
    ) {
        self.now = now
        self.sleep = sleep
        self.yield = yield
    }

    static let live = BotHandoffTickClock()
}

// MARK: - Budget & Reports

/// Limits for one tick session. All timeouts are wall-clock seconds.
struct BotHandoffTickBudget: Equatable, Sendable {
    /// Maximum handoffs the coordinator's advance step may act on in one tick.
    var maxActionsPerTick: Int
    /// Absolute lifetime of a session from `start()`; when elapsed the loop
    /// stops with `.sessionExpired`. `nil` never expires.
    var sessionExpiry: TimeInterval?
    /// While the app is backgrounded, stop ticking once this many seconds
    /// have elapsed since `enterBackground()`. Negative or `nil` = unlimited.
    var backgroundBudget: TimeInterval?
    /// While backgrounded, stop after this many ticks. `nil` = unlimited.
    var maxBackgroundTicks: Int?
    /// Stop once the ledger has been idle for this many seconds. `0` stops
    /// right after the first idle tick; `nil` keeps ticking hourly forever.
    var idleStopAfter: TimeInterval?
    /// Maximum ticks per session (tests use this for deterministic runs).
    /// `nil` = unlimited.
    var maxTicks: Int?

    static let standard = BotHandoffTickBudget()

    init(
        maxActionsPerTick: Int = 8,
        sessionExpiry: TimeInterval? = nil,
        backgroundBudget: TimeInterval? = 15,
        maxBackgroundTicks: Int? = nil,
        idleStopAfter: TimeInterval? = 0,
        maxTicks: Int? = nil
    ) {
        self.maxActionsPerTick = maxActionsPerTick
        self.sessionExpiry = sessionExpiry
        self.backgroundBudget = backgroundBudget
        self.maxBackgroundTicks = maxBackgroundTicks
        self.idleStopAfter = idleStopAfter
        self.maxTicks = maxTicks
    }
}

/// What the coordinator did during one tick (counts only; the record rows are
/// already persisted by the coordinator).
struct BotHandoffTickAdvanceResult: Equatable, Sendable {
    /// Queued/resume handoffs dispatched or re-dispatched.
    var advanced: Int
    /// Waiting parents resumed because their children settled.
    var resumed: Int
    /// Live handoffs rechecked for expiry/access/stall.
    var rechecked: Int
    /// Handoffs expired or failed during the recheck.
    var expired: Int
    /// Handoffs the per-tick action budget skipped.
    var skipped: Int
    /// Handoffs whose advance failed (e.g. unresolvable bot) and will retry.
    var errors: Int

    init(
        advanced: Int = 0,
        resumed: Int = 0,
        rechecked: Int = 0,
        expired: Int = 0,
        skipped: Int = 0,
        errors: Int = 0
    ) {
        self.advanced = advanced
        self.resumed = resumed
        self.rechecked = rechecked
        self.expired = expired
        self.skipped = skipped
        self.errors = errors
    }

    var didWork: Bool {
        advanced > 0 || resumed > 0 || expired > 0
    }
}

struct BotHandoffTickReport: Equatable, Sendable {
    /// 1-based tick number in this runner's lifetime.
    let tick: Int
    let now: TimeInterval
    /// Adaptive pace derived from `BotHandoffLedger.pace(for:)`.
    let pace: BotHandoffPace
    /// Number of non-terminal handoffs seen when the tick started.
    let activeCount: Int
    /// Delay (ms) the loop will wait before the next tick.
    let intervalMs: Int
    let advance: BotHandoffTickAdvanceResult
    /// True when a tick was requested while another tick was still running.
    let skipped: Bool
}

enum BotHandoffTickStopReason: String, Equatable, Sendable {
    case stoppedByCaller
    case sessionExpired
    case idleExpired
    case backgroundBudgetExhausted
    case maxTicksReached
    case cancelled
}

struct BotHandoffTickState: Equatable, Sendable {
    let isRunning: Bool
    let isTicking: Bool
    let tickCount: Int
    let lastPace: BotHandoffPace?
    let lastScheduledDelayMs: Int?
    let lastReport: BotHandoffTickReport?
    let stopReason: BotHandoffTickStopReason?
}

// MARK: - Runner

/// Actor-isolated scheduler. Exposes `start()`, `stop()`, `kick()`, and
/// `tickOnce(now:)` so the coordinator and standalone tests can drive it
/// deterministically. Reentrant `tickOnce` calls are skipped instead of
/// overlapping; `stop()`/`start()` use a generation token so an old loop can
/// never mutate the state of a newer session after resuming from a sleep.
actor BotHandoffTickRunner {
    typealias LoadActive = @Sendable () async -> [BotHandoffRecord]
    typealias Advance = @Sendable (
        _ records: [BotHandoffRecord],
        _ now: TimeInterval,
        _ budget: BotHandoffTickBudget
    ) async -> BotHandoffTickAdvanceResult

    private let clock: BotHandoffTickClock
    private let budget: BotHandoffTickBudget
    private let loadActive: LoadActive
    private let advance: Advance

    private var loopTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var ticking = false
    private var tickCount = 0
    private var lastPace: BotHandoffPace?
    private var lastActiveCount = 0
    private var lastReport: BotHandoffTickReport?
    private var lastScheduledDelayMs: Int?
    private var stopReason: BotHandoffTickStopReason?
    private var sessionStartedAt: TimeInterval?
    private var idleSince: TimeInterval?
    private var backgroundSince: TimeInterval?
    private var backgroundTicks = 0
    private var kickPending = false

    init(
        clock: BotHandoffTickClock = .live,
        budget: BotHandoffTickBudget = .standard,
        loadActive: @escaping LoadActive,
        advance: @escaping Advance
    ) {
        self.clock = clock
        self.budget = budget
        self.loadActive = loadActive
        self.advance = advance
    }

    // MARK: - Public control

    /// Starts the adaptive loop. Idempotent while already running: the first
    /// wait is the busy period (250ms), matching `handoff-ticks.ts start()`.
    func start(now: TimeInterval? = nil) {
        guard loopTask == nil else { return }
        let startedAt = now ?? clock.now()
        generation &+= 1
        let gen = generation
        stopReason = nil
        sessionStartedAt = startedAt
        idleSince = nil
        kickPending = false
        lastPace = nil
        lastReport = nil
        lastScheduledDelayMs = BotHandoffPace.busy.tickIntervalMs
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.runLoop(generation: gen)
        }
        loopTask = task
    }

    /// Stops the loop and cancels any pending sleep. Safe to call repeatedly.
    /// An in-flight tick may finish its awaited work but its result can no
    /// longer write into a new session.
    func stop() {
        generation &+= 1
        kickPending = false
        sleepTask?.cancel()
        sleepTask = nil
        loopTask?.cancel()
        loopTask = nil
        stopReason = .stoppedByCaller
    }

    /// Mirrors `HandoffTicks.kick()`: when the loop is sleeping on a parked or
    /// idle delay, wakes it immediately; during busy (delay <= 250ms) or while
    /// a tick is running, mark a pending wake so writes made after the
    /// snapshot do not get lost to an idle stop. Ignored before `start()`.
    func kick() {
        guard loopTask != nil else { return }
        if ticking {
            kickPending = true
            return
        }
        let delay = lastScheduledDelayMs ?? BotHandoffPace.busy.tickIntervalMs
        guard delay > BotHandoffPace.busy.tickIntervalMs else { return }
        kickPending = true
        sleepTask?.cancel()
    }

    /// Marks the app as backgrounded at `now` and resets the per-background
    /// tick counter.
    func enterBackground(now: TimeInterval? = nil) {
        backgroundSince = now ?? clock.now()
        backgroundTicks = 0
    }

    /// Clears the background budget window (back in foreground).
    func enterForeground() {
        backgroundSince = nil
        backgroundTicks = 0
    }

    /// Runs exactly one tick (tests and manual pumping). Reentrancy-safe: if a
    /// tick is already awaited, returns a skipped report immediately.
    @discardableResult
    func tickOnce(now: TimeInterval? = nil) async -> BotHandoffTickReport {
        await performTick(now: now ?? clock.now())
    }

    /// Snapshot for tests and lifecycle hooks.
    func currentState() -> BotHandoffTickState {
        BotHandoffTickState(
            isRunning: loopTask != nil,
            isTicking: ticking,
            tickCount: tickCount,
            lastPace: lastPace,
            lastScheduledDelayMs: lastScheduledDelayMs,
            lastReport: lastReport,
            stopReason: stopReason
        )
    }

    /// Awaits the current loop task (if any). Tests use this after `start()`
    /// with a bounded budget to wait for a deterministic stop.
    func awaitCompletion() async {
        let task = loopTask
        await task?.value
    }

    // MARK: - Loop

    private func isActiveGeneration(_ gen: UInt64) -> Bool {
        generation == gen && loopTask != nil
    }

    private func runLoop(generation gen: UInt64) async {
        var delayMs = BotHandoffPace.busy.tickIntervalMs
        while isActiveGeneration(gen) && !Task.isCancelled {
            if kickPending {
                kickPending = false
                delayMs = 0
            }
            await sleepInterruptibly(delayMs, generation: gen)
            guard isActiveGeneration(gen), !Task.isCancelled else { break }
            if kickPending {
                kickPending = false
                delayMs = 0
            }
            let now = clock.now()
            if let reason = preTickStopReason(now: now) {
                finishLoop(reason: reason, generation: gen)
                return
            }
            let report = await performTick(now: now)
            guard isActiveGeneration(gen), !Task.isCancelled else { break }
            if let reason = postTickStopReason(report: report, now: now) {
                finishLoop(reason: reason, generation: gen)
                return
            }
            delayMs = report.pace.tickIntervalMs
            if isActiveGeneration(gen) {
                lastScheduledDelayMs = delayMs
            }
        }
        if isActiveGeneration(gen) {
            finishLoop(
                reason: Task.isCancelled ? .cancelled : .stoppedByCaller,
                generation: gen
            )
        }
    }

    private func sleepInterruptibly(_ milliseconds: Int, generation gen: UInt64) async {
        if milliseconds <= 0 {
            await clock.yield()
            return
        }
        let clock = self.clock
        let task = Task<Void, Never> {
            _ = try? await clock.sleep(milliseconds)
        }
        sleepTask = task
        await task.value
        if isActiveGeneration(gen) {
            sleepTask = nil
        }
    }

    private func preTickStopReason(now: TimeInterval) -> BotHandoffTickStopReason? {
        if let maxTicks = budget.maxTicks, tickCount >= maxTicks {
            return .maxTicksReached
        }
        if let expiry = budget.sessionExpiry, let started = sessionStartedAt,
           now - started >= expiry {
            return .sessionExpired
        }
        if let since = backgroundSince {
            if let limit = budget.backgroundBudget, limit >= 0, now - since > limit {
                return .backgroundBudgetExhausted
            }
            if let maxBackgroundTicks = budget.maxBackgroundTicks,
               backgroundTicks >= maxBackgroundTicks {
                return .backgroundBudgetExhausted
            }
        }
        return nil
    }

    private func postTickStopReason(
        report: BotHandoffTickReport,
        now: TimeInterval
    ) -> BotHandoffTickStopReason? {
        if backgroundSince != nil {
            backgroundTicks += 1
        }
        if let reason = preTickStopReason(now: now) {
            return reason
        }
        if report.pace == .idle && !kickPending {
            if let idleStopAfter = budget.idleStopAfter {
                let since = idleSince ?? now
                idleSince = since
                if now - since >= idleStopAfter {
                    return .idleExpired
                }
            }
        } else {
            idleSince = nil
        }
        return nil
    }

    private func finishLoop(reason: BotHandoffTickStopReason, generation gen: UInt64) {
        guard isActiveGeneration(gen) else { return }
        stopReason = reason
        loopTask = nil
        sleepTask = nil
        kickPending = false
    }

    // MARK: - Tick

    private func performTick(now: TimeInterval) async -> BotHandoffTickReport {
        if ticking {
            let pace = lastPace ?? .idle
            return BotHandoffTickReport(
                tick: tickCount,
                now: now,
                pace: pace,
                activeCount: lastActiveCount,
                intervalMs: pace.tickIntervalMs,
                advance: BotHandoffTickAdvanceResult(),
                skipped: true
            )
        }
        let startGeneration = generation
        ticking = true
        defer { ticking = false }

        let loaded = await loadActive()
        let live = loaded.filter { !$0.status.isTerminal }
        let advanceResult = await advance(live, now, budget)
        // A deliverable result waiting for the requester to go idle should
        // retry on the busy cadence, not the parked question interval.
        let pace = advanceResult.rechecked > 0 ? BotHandoffPace.busy : BotHandoffLedger.pace(for: live)

        // `stop()` or a restart bumps the generation: the awaited work may
        // have finished, but its result must not leak into the new session.
        guard generation == startGeneration else {
            return BotHandoffTickReport(
                tick: tickCount,
                now: now,
                pace: pace,
                activeCount: live.count,
                intervalMs: BotHandoffPace.idle.tickIntervalMs,
                advance: BotHandoffTickAdvanceResult(),
                skipped: true
            )
        }

        tickCount += 1
        lastPace = pace
        lastActiveCount = live.count
        lastScheduledDelayMs = pace.tickIntervalMs
        let report = BotHandoffTickReport(
            tick: tickCount,
            now: now,
            pace: pace,
            activeCount: live.count,
            intervalMs: pace.tickIntervalMs,
            advance: advanceResult,
            skipped: false
        )
        lastReport = report
        return report
    }
}
