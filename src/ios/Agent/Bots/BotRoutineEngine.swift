//
//  BotRoutineEngine.swift
//  Psyche - pure, injectable routine scheduler & manager (Agent/Bots)
//
//  No UI, no network, no real timers in the testable core. Due computation,
//  catch-up/missed policy, retries/recovery, check gating, waits, pause/resume,
//  remove/undo and room routing all go through injected async closures so the
//  standalone checks can drive time directly. `BotRoutineTickDriver` is the
//  optional real-clock wrapper for the app.
//
//  Adapted from OpenMausBot's routines / routine-schedules / routine-recovery /
//  routine-execution / waits rules and OpenBot's routine-firing frame.
//

import Foundation

// MARK: - Errors

enum BotRoutineEngineError: Error, Equatable, Sendable, LocalizedError {
    case routineNotFound(String)
    case routinePaused(String)
    case scheduleExhausted(String)
    case invalidInput(String)

    var errorDescription: String? {
        switch self {
        case .routineNotFound(let id):
            return "No routine with id '\(id)'."
        case .routinePaused(let id):
            return "Routine '\(id)' is paused. Resume it first."
        case .scheduleExhausted(let reason):
            return reason
        case .invalidInput(let reason):
            return reason
        }
    }
}

/// Errors a fire closure / room poster can throw. Generic errors are classified by text.
enum BotRoutineFireError: Error, Equatable, Sendable, LocalizedError {
    case busy
    case stalled
    case rateLimited
    case provider(String)
    case usageLimit(resetsAt: Date?)
    case signedOut
    case credits
    case setup(String)
    case stopped
    case cancelled
    case refused
    case toolError(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .busy:
            return "The Bot is busy with another run."
        case .stalled:
            return "The run stalled before finishing."
        case .rateLimited:
            return "The model provider rate-limited this run."
        case .provider(let message):
            return "Provider error: \(message)"
        case .usageLimit(let resetsAt):
            if let resetsAt = resetsAt {
                let formatter = ISO8601DateFormatter()
                return "Usage limit reached; resets at \(formatter.string(from: resetsAt))."
            }
            return "Usage limit reached."
        case .signedOut:
            return "The model provider is signed out."
        case .credits:
            return "The model provider account is out of credits."
        case .setup(let message):
            return "Setup error: \(message)"
        case .stopped:
            return "The run was stopped."
        case .cancelled:
            return "The run was cancelled."
        case .refused:
            return "The model refused this run."
        case .toolError(let message):
            return "Tool error: \(message)"
        case .failed(let message):
            return message.isEmpty ? "The Bot did not complete this run." : message
        }
    }
}

// MARK: - Failure classification

enum BotRoutineFailureKind: Equatable, Sendable {
    /// Transient failure: retry once after `delaySeconds` when the run has not retried yet.
    case retry(cause: BotRoutineRetryCause, delaySeconds: Int)
    /// The Bot is busy; keep the same pending run and recheck after the busy delay.
    case busy
    /// Needs the person or account: signed out, credits, usage limit, setup.
    case owner(cause: String, resetsAt: Date?)
    /// Deterministic stop: no automatic retry.
    case final
}

enum BotRoutineFailureClassifier {
    static func classify(_ error: Error) -> BotRoutineFailureKind {
        if let fireError = error as? BotRoutineFireError {
            switch fireError {
            case .busy:
                return .busy
            case .stalled:
                return .retry(cause: .stalled, delaySeconds: BotRoutineLimits.retryDelaySeconds)
            case .rateLimited:
                return .retry(cause: .rateLimited, delaySeconds: BotRoutineLimits.rateLimitRetryDelaySeconds)
            case .provider:
                return .retry(cause: .provider, delaySeconds: BotRoutineLimits.retryDelaySeconds)
            case .usageLimit(let resetsAt):
                return .owner(cause: "usage_limit", resetsAt: resetsAt)
            case .signedOut:
                return .owner(cause: "signed_out", resetsAt: nil)
            case .credits:
                return .owner(cause: "credits", resetsAt: nil)
            case .setup:
                return .owner(cause: "setup", resetsAt: nil)
            case .stopped, .cancelled, .refused, .toolError:
                return .final
            case .failed:
                return .retry(cause: .failed, delaySeconds: BotRoutineLimits.retryDelaySeconds)
            }
        }
        let nsError = error as NSError
        let text = "\(nsError.domain) \(nsError.code) \(nsError.localizedDescription)".lowercased()
        if text.contains("usage limit") || text.contains("quota") {
            return .owner(cause: "usage_limit", resetsAt: nil)
        }
        if text.contains("signed out") || text.contains("unauthorized") || text.contains(" 401") || text.contains("401 ") {
            return .owner(cause: "signed_out", resetsAt: nil)
        }
        if text.contains("credit") {
            return .owner(cause: "credits", resetsAt: nil)
        }
        if text.contains("setup") || text.contains("not configured") {
            return .owner(cause: "setup", resetsAt: nil)
        }
        if text.contains("busy") || text.contains("out of processes") || text.contains("locked") {
            return .busy
        }
        if text.contains("rate limit") || text.contains("rate-limit") || text.contains("ratelimit") || text.contains("429") {
            return .retry(cause: .rateLimited, delaySeconds: BotRoutineLimits.rateLimitRetryDelaySeconds)
        }
        if text.contains("stalled") || text.contains("timeout") || text.contains("timed out") {
            return .retry(cause: .stalled, delaySeconds: BotRoutineLimits.retryDelaySeconds)
        }
        if text.contains("cancel") || text.contains("stopped") || text.contains("refused") {
            return .final
        }
        if text.contains("provider") {
            return .retry(cause: .provider, delaySeconds: BotRoutineLimits.retryDelaySeconds)
        }
        return .retry(cause: .failed, delaySeconds: BotRoutineLimits.retryDelaySeconds)
    }
}

// MARK: - Prompt composition (adapted from routine-execution.ts & routine-firing.ts)

enum BotRoutinePromptComposer {
    static let firingFrameLines: [String] = [
        "One of your routines is firing right now, on its schedule, and this is that firing.",
        "Carry out the instruction below in this turn: do the work now, then say what happened.",
        "Do not create, list or change any routine unless the instruction itself asks you to.",
    ]

    static let firingPrefix: String = firingFrameLines.joined(separator: "\n") + "\n\n"

    /// Wraps an instruction in the sentences that tell the turn it IS a scheduled firing.
    static func frameFiring(_ instruction: String) -> String {
        firingFrameLines.joined(separator: "\n") + "\n\n" + instruction
    }

    /// The instruction back out of a framed firing, or nil when this is not a firing.
    /// The instruction is returned untrimmed; a blank framed instruction still counts.
    static func readFiring(_ text: String) -> String? {
        guard text.hasPrefix(firingPrefix) else { return nil }
        return String(text.dropFirst(firingPrefix.count))
    }

    static func header(name: String, trigger: BotRoutineRunTrigger) -> String {
        switch trigger {
        case .manual:
            return "[Routine \"\(name)\" — do this now:]\n"
        case .schedule, .startup, .retry, .waitFollowUp:
            return "[Scheduled routine \"\(name)\" — do this now:]\n"
        }
    }

    static func continuityCarry(from output: String?, maxChars: Int = BotRoutineLimits.continuityMaxChars) -> String? {
        guard let output = output?.trimmingCharacters(in: .whitespacesAndNewlines), !output.isEmpty else {
            return nil
        }
        guard maxChars > 0 else { return nil }
        if output.count <= maxChars { return output }
        if maxChars == 1 { return "…" }
        return "…" + String(output.suffix(maxChars - 1))
    }

    static func compose(
        routine: BotRoutine,
        run: BotRoutineRun,
        continuity: String?,
        findings: [BotRoutineCheckFinding]
    ) -> String {
        var text = header(name: routine.name, trigger: run.trigger)
        text += "Trigger id: \(run.id)\n"
        let override = run.promptOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let instruction = override.isEmpty ? routine.prompt : (run.promptOverride ?? routine.prompt)
        text += instruction
        if let continuity = continuity, !continuity.isEmpty {
            text += "\n\n[Progress from the previous run]\n\(continuity)"
        }
        if !findings.isEmpty {
            text += "\n\n[New findings from routine checks]\n"
            for finding in findings {
                text += "- \(finding.title)"
                if !finding.detail.isEmpty {
                    text += ": \(finding.detail)"
                }
                if let link = finding.sourceLink, !link.isEmpty {
                    text += " (\(link))"
                }
                text += "\n"
            }
        }
        return text
    }
}

// MARK: - Fire / room / check / wait hooks

struct BotRoutineFireRequest: Sendable, Equatable {
    let routine: BotRoutine
    let run: BotRoutineRun
    let prompt: String
    let target: BotRoutineTarget
    let continuityCarry: String?
    let findings: [BotRoutineCheckFinding]
}

struct BotRoutineRoomPost: Sendable, Equatable {
    let routineId: String
    let runId: String
    let botId: String
    let roomId: String
    let text: String
    let mentions: [String]
}

struct BotRoutineFireResult: Sendable, Equatable {
    var output: String?
    var goalStatus: BotRoutineGoalStatus?
    var attention: String?
    var partial: Bool

    init(
        output: String? = nil,
        goalStatus: BotRoutineGoalStatus? = nil,
        attention: String? = nil,
        partial: Bool = false
    ) {
        self.output = output
        self.goalStatus = goalStatus
        self.attention = attention
        self.partial = partial
    }

    static func succeeded(
        output: String? = nil,
        goalStatus: BotRoutineGoalStatus? = .completed,
        partial: Bool = false
    ) -> BotRoutineFireResult {
        BotRoutineFireResult(output: output, goalStatus: goalStatus, attention: nil, partial: partial)
    }

    static func needsAttention(_ message: String, output: String? = nil) -> BotRoutineFireResult {
        BotRoutineFireResult(output: output, goalStatus: .needsInput, attention: message, partial: false)
    }
}

typealias BotRoutineFireHandler = @Sendable (BotRoutineFireRequest) async throws -> BotRoutineFireResult
typealias BotRoutineRoomPoster = @Sendable (BotRoutineRoomPost) async throws -> BotRoutineFireResult
typealias BotRoutineCheckRunner = @Sendable (BotRoutine, Date) async -> BotRoutineCheckResult
typealias BotRoutineWaitEvaluator = @Sendable (BotRoutineWait, Date) async -> BotRoutineWaitEvaluation

// MARK: - Due computation & tick result

enum BotRoutineDueKind: String, Equatable, Sendable {
    case scheduled
    case catchUp
    case missed
}

struct BotRoutineDueItem: Equatable, Sendable {
    let routineId: String
    let routineName: String
    let routine: BotRoutine
    /// For a firing item: the occurrence time. For a missed row: the first occurrence it covers.
    let scheduledFor: Date
    let kind: BotRoutineDueKind
    let advancedNextRunAt: Date?
    let occurrenceCount: Int
}

struct BotRoutineTickResult: Equatable, Sendable {
    let now: Date
    var firedRuns: [BotRoutineRun] = []
    var enqueuedRuns: [BotRoutineRun] = []
    var missedRuns: [BotRoutineRun] = []
    var recoveredRuns: [BotRoutineRun] = []
    var endedWaits: [BotRoutineWait] = []

    var firedRunIds: [String] { firedRuns.map { $0.id } }
    var enqueuedRunIds: [String] { enqueuedRuns.map { $0.id } }
    var missedRunIds: [String] { missedRuns.map { $0.id } }

    init(now: Date) {
        self.now = now
    }
}

// MARK: - Engine

actor BotRoutineEngine {
    private let store: BotRoutineStore
    private var claimedRuns = Set<String>()
    private var ticking = false
    private var startupScheduled = false
    private let fire: BotRoutineFireHandler
    private let postRoom: BotRoutineRoomPoster?
    private let checkRunner: BotRoutineCheckRunner?
    private let waitEvaluator: BotRoutineWaitEvaluator?
    private let idGenerator: @Sendable () -> String
    private let catchUpGraceSeconds: TimeInterval
    private let onTimeToleranceSeconds: TimeInterval
    private let missedStaggerSeconds: TimeInterval
    private let stallTimeoutSeconds: TimeInterval

    init(
        store: BotRoutineStore,
        fire: @escaping BotRoutineFireHandler,
        postRoom: BotRoutineRoomPoster? = nil,
        checkRunner: BotRoutineCheckRunner? = nil,
        waitEvaluator: BotRoutineWaitEvaluator? = nil,
        idGenerator: @escaping @Sendable () -> String = { UUID().uuidString },
        catchUpGraceSeconds: TimeInterval = BotRoutineLimits.catchUpGraceSeconds,
        onTimeToleranceSeconds: TimeInterval = BotRoutineLimits.onTimeToleranceSeconds,
        missedStaggerSeconds: TimeInterval = BotRoutineLimits.missedStaggerSeconds,
        stallTimeoutSeconds: TimeInterval = BotRoutineLimits.stallTimeoutSeconds
    ) {
        self.store = store
        self.fire = fire
        self.postRoom = postRoom
        self.checkRunner = checkRunner
        self.waitEvaluator = waitEvaluator
        self.idGenerator = idGenerator
        self.catchUpGraceSeconds = catchUpGraceSeconds
        self.onTimeToleranceSeconds = onTimeToleranceSeconds
        self.missedStaggerSeconds = missedStaggerSeconds
        self.stallTimeoutSeconds = stallTimeoutSeconds
    }

    // MARK: Queries

    func routine(id: String) async -> BotRoutine? {
        await store.routine(id: id)
    }

    func listRoutines(botId: String? = nil, roomId: String? = nil) async -> [BotRoutine] {
        var routines = await store.listRoutines()
        if let botId = botId, !botId.isEmpty {
            routines = routines.filter { $0.botId == botId || $0.target.botId == botId }
        }
        if let roomId = roomId, !roomId.isEmpty {
            routines = routines.filter { $0.target.roomId == roomId || $0.deliverToRoomId == roomId }
        }
        return routines
    }

    func runs(routineId: String? = nil, limit: Int = 50) async -> [BotRoutineRun] {
        await store.runs(routineId: routineId, limit: limit)
    }

    func waits() async -> [BotRoutineWait] {
        await store.listWaits()
    }

    // MARK: CRUD / schedule management

    func createRoutine(_ routine: BotRoutine, now: Date = Date()) async throws -> BotRoutine {
        var created = routine
        let trimmedName = created.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = created.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw BotRoutineEngineError.invalidInput("Routine name is required.")
        }
        guard !trimmedPrompt.isEmpty else {
            throw BotRoutineEngineError.invalidInput("Routine prompt is required.")
        }
        let trimmedId = created.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedId.isEmpty {
            created.id = "routine_\(idGenerator())"
        } else {
            created.id = trimmedId
            if await store.routine(id: created.id) != nil {
                throw BotRoutineEngineError.invalidInput("A routine with id '\(created.id)' already exists.")
            }
        }
        created.name = trimmedName
        created.prompt = trimmedPrompt
        created.botId = created.botId.trimmingCharacters(in: .whitespacesAndNewlines)
        created.schedule = try created.schedule.normalized()
        try BotRoutineEngine.validateRoutine(created)
        if let timeZone = created.timeZone, !timeZone.isEmpty, TimeZone(identifier: timeZone) == nil {
            throw BotRoutineEngineError.invalidInput("Unknown time zone '\(timeZone)'.")
        }
        if created.durationMinutes <= 0 {
            created.durationMinutes = BotRoutineLimits.defaultDurationMinutes
        }
        created.createdAt = now
        created.updatedAt = now
        created.failureStreak = 0
        created.skippedRuns = 0
        created.warning = nil
        created.heldFor = nil
        if !created.enabled || created.pause != nil {
            created.nextRunAt = nil
        } else {
            created.nextRunAt = created.schedule.nextOccurrence(
                after: now,
                timeZone: created.resolvedTimeZone
            )
            if created.nextRunAt == nil {
                created.warning = "This schedule has no future run."
            }
        }
        try await store.upsertRoutine(created)
        return created
    }

    func updateRoutine(_ routine: BotRoutine, now: Date = Date()) async throws -> BotRoutine {
        guard let previous = await store.routine(id: routine.id) else {
            throw BotRoutineEngineError.routineNotFound(routine.id)
        }
        var updated = routine
        let trimmedName = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = updated.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw BotRoutineEngineError.invalidInput("Routine name is required.")
        }
        guard !trimmedPrompt.isEmpty else {
            throw BotRoutineEngineError.invalidInput("Routine prompt is required.")
        }
        updated.name = trimmedName
        updated.prompt = trimmedPrompt
        updated.botId = updated.botId.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.schedule = try updated.schedule.normalized()
        try BotRoutineEngine.validateRoutine(updated)
        if let timeZone = updated.timeZone, !timeZone.isEmpty, TimeZone(identifier: timeZone) == nil {
            throw BotRoutineEngineError.invalidInput("Unknown time zone '\(timeZone)'.")
        }
        updated.createdAt = previous.createdAt
        updated.updatedAt = now
        // A time-zone change moves the wall-clock moment a daily/weekly/cron
        // schedule fires, so it must recompute nextRunAt just like a schedule
        // expression change.
        let scheduleChanged = previous.schedule != updated.schedule
            || previous.timeZone != updated.timeZone
        if !updated.enabled || updated.pause != nil {
            updated.nextRunAt = nil
        } else if scheduleChanged || !previous.enabled || previous.pause != nil || previous.nextRunAt == nil {
            updated.nextRunAt = updated.schedule.nextOccurrence(
                after: now,
                timeZone: updated.resolvedTimeZone
            )
        } else {
            updated.nextRunAt = previous.nextRunAt
        }
        guard try await store.replaceRoutine(updated, ifUnchangedFrom: previous,
                                             cancelOutstanding: previous.enabled && !updated.enabled, at: now) else {
            throw BotRoutineEngineError.invalidInput("The routine changed while it was being edited. Reload and try again.")
        }
        return updated
    }

    private static func validateRoutine(_ routine: BotRoutine) throws {
        guard !routine.botId.isEmpty else {
            throw BotRoutineEngineError.invalidInput("Routine needs a bot_id.")
        }
        switch routine.target.kind {
        case .bot:
            let targetBot = routine.target.botId ?? routine.botId
            guard !targetBot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BotRoutineEngineError.invalidInput("Bot routines need a bot_id.")
            }
        case .roomMessage:
            let roomId = routine.target.roomId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !roomId.isEmpty else {
                throw BotRoutineEngineError.invalidInput("Room routines need a room_id.")
            }
        }
    }

    /// Pauses a routine, stores an undo snapshot and returns the paused routine.
    func pause(
        routineId: String,
        at now: Date = Date(),
        by: String = "person",
        reason: String? = nil,
        resumeAt: Date? = nil
    ) async throws -> BotRoutine? {
        guard var routine = await store.routine(id: routineId) else { return nil }
        if routine.pause != nil { return routine }
        let token = "undo_\(idGenerator())"
        let record = BotRoutineUndoRecord(
            token: token,
            action: .pause,
            routine: routine,
            createdAt: now,
            expiresAt: now.addingTimeInterval(BotRoutineLimits.undoTTLSeconds)
        )
        routine.pause = BotRoutinePauseState(
            pausedAt: now,
            pausedBy: by,
            reason: reason,
            resumeAt: resumeAt,
            undoToken: token,
            undoTtlSeconds: Int(BotRoutineLimits.undoTTLSeconds)
        )
        routine.nextRunAt = nil
        routine.updatedAt = now
        _ = try await store.replaceRoutine(routine, at: now)
        try await store.addUndo(record)
        return routine
    }

    /// Resumes a paused routine. Recomputes the next future occurrence; fails when none is left.
    func resume(routineId: String, at now: Date = Date()) async throws -> BotRoutine? {
        guard var routine = await store.routine(id: routineId) else { return nil }
        if routine.pause == nil { return routine }
        let next = routine.schedule.nextOccurrence(after: now, timeZone: routine.resolvedTimeZone)
        if routine.enabled && next == nil {
            throw BotRoutineEngineError.scheduleExhausted(
                "This routine has no future run left to resume. Create a new routine or update its schedule."
            )
        }
        routine.pause = nil
        routine.nextRunAt = routine.enabled ? next : nil
        routine.updatedAt = now
        _ = try await store.replaceRoutine(routine, at: now)
        return routine
    }

    /// Removes a routine, ends its open waits and returns the undo record (nil when not found).
    func removeRoutine(id: String, at now: Date = Date()) async throws -> BotRoutineUndoRecord? {
        guard let existing = await store.routine(id: id) else { return nil }
        let record = BotRoutineUndoRecord(
            token: "undo_\(idGenerator())",
            action: .remove,
            routine: existing,
            createdAt: now,
            expiresAt: now.addingTimeInterval(BotRoutineLimits.undoTTLSeconds)
        )
        guard try await store.removeRoutine(id: id) != nil else { return nil }
        let openWaits = await store.listWaits().filter { $0.routineId == id && $0.endedAt == nil }
        for var wait in openWaits {
            wait.endedAt = now
            wait.ending = .stopped
            try await store.upsertWait(wait)
            try await failPausedRun(wait: wait, message: "Routine was removed.", now: now)
        }
        let pendingRuns = await store.runs(routineId: id, limit: 200).filter { $0.status == .pending }
        for var run in pendingRuns {
            run.status = .cancelled
            run.error = "Routine was removed."
            run.finishedAt = now
            run.updatedAt = now
            try await store.updateRun(run)
        }
        try await store.addUndo(record)
        return record
    }

    /// Restores the routine captured by a pause/remove undo record.
    func undo(token: String, at now: Date = Date()) async throws -> BotRoutine? {
        guard let record = await store.undoRecord(token: token), record.expiresAt > now else {
            return nil
        }
        switch record.action {
        case .pause:
            guard var current = await store.routine(id: record.routine.id) else { return nil }
            current.pause = record.routine.pause
            current.nextRunAt = record.routine.nextRunAt
            current.updatedAt = now
            try await store.upsertRoutine(current)
            try await store.removeUndo(token: token)
            return current
        case .remove:
            var restored = record.routine
            restored.updatedAt = now
            if restored.enabled && restored.pause == nil && restored.nextRunAt == nil {
                restored.nextRunAt = restored.schedule.nextOccurrence(after: now, timeZone: restored.resolvedTimeZone)
            }
            try await store.upsertRoutine(restored)
            try await store.removeUndo(token: token)
            return restored
        }
    }

    // MARK: Due computation

    /// Pure due computation for a set of routines. Does not mutate anything.
    static func computeDueItems(
        routines: [BotRoutine],
        now: Date,
        grace: TimeInterval = BotRoutineLimits.catchUpGraceSeconds,
        tolerance: TimeInterval = BotRoutineLimits.onTimeToleranceSeconds
    ) -> [BotRoutineDueItem] {
        var items: [BotRoutineDueItem] = []
        for routine in routines {
            guard routine.enabled, routine.pause == nil else { continue }
            guard let start = routine.nextRunAt else { continue }
            guard start <= now else { continue }
            let timeZone = routine.resolvedTimeZone
            if case .once = routine.schedule {
                let lateness = now.timeIntervalSince(start)
                if lateness <= grace {
                    let kind: BotRoutineDueKind = lateness > tolerance ? .catchUp : .scheduled
                    items.append(BotRoutineDueItem(
                        routineId: routine.id,
                        routineName: routine.name,
                        routine: routine,
                        scheduledFor: start,
                        kind: kind,
                        advancedNextRunAt: nil,
                        occurrenceCount: 1
                    ))
                } else {
                    items.append(BotRoutineDueItem(
                        routineId: routine.id,
                        routineName: routine.name,
                        routine: routine,
                        scheduledFor: start,
                        kind: .missed,
                        advancedNextRunAt: nil,
                        occurrenceCount: 1
                    ))
                }
                continue
            }
            var latest = start
            var count = 1
            var iterations = 0
            let maxIterations = 10000
            while iterations < maxIterations,
                  let next = routine.schedule.nextOccurrence(after: latest, timeZone: timeZone),
                  next <= now {
                latest = next
                count += 1
                iterations += 1
            }
            let advanced = routine.schedule.nextOccurrence(after: now, timeZone: timeZone)
            let lateness = now.timeIntervalSince(latest)
            if lateness <= grace {
                if count > 1 {
                    items.append(BotRoutineDueItem(
                        routineId: routine.id,
                        routineName: routine.name,
                        routine: routine,
                        scheduledFor: start,
                        kind: .missed,
                        advancedNextRunAt: advanced,
                        occurrenceCount: count - 1
                    ))
                }
                let kind: BotRoutineDueKind = lateness > tolerance ? .catchUp : .scheduled
                items.append(BotRoutineDueItem(
                    routineId: routine.id,
                    routineName: routine.name,
                    routine: routine,
                    scheduledFor: latest,
                    kind: kind,
                    advancedNextRunAt: advanced,
                    occurrenceCount: 1
                ))
            } else {
                items.append(BotRoutineDueItem(
                    routineId: routine.id,
                    routineName: routine.name,
                    routine: routine,
                    scheduledFor: start,
                    kind: .missed,
                    advancedNextRunAt: advanced,
                    occurrenceCount: count
                ))
            }
        }
        return items
    }

    func computeDue(now: Date = Date()) async -> [BotRoutineDueItem] {
        let routines = await store.listRoutines()
        return BotRoutineEngine.computeDueItems(
            routines: routines,
            now: now,
            grace: catchUpGraceSeconds,
            tolerance: onTimeToleranceSeconds
        )
    }

    // MARK: Tick

    func tick(now: Date = Date()) async throws -> BotRoutineTickResult {
        guard !ticking else { return BotRoutineTickResult(now: now) }
        ticking = true
        defer { ticking = false }
        var result = BotRoutineTickResult(now: now)
        result.recoveredRuns = try await recoverInterruptedRuns(now: now)
        result.endedWaits = try await processWaits(now: now)

        let due = await computeDue(now: now)
        let firingItems = due.filter { $0.kind != .missed }.sorted { lhs, rhs in
            if lhs.scheduledFor != rhs.scheduledFor { return lhs.scheduledFor < rhs.scheduledFor }
            return lhs.routineId < rhs.routineId
        }
        let missedItems = due.filter { $0.kind == .missed }.sorted { lhs, rhs in
            if lhs.scheduledFor != rhs.scheduledFor { return lhs.scheduledFor < rhs.scheduledFor }
            return lhs.routineId < rhs.routineId
        }
        var catchUpIndex = 0
        for item in firingItems {
            var offset: TimeInterval = 0
            if item.kind == .catchUp {
                offset = TimeInterval(catchUpIndex) * missedStaggerSeconds
                catchUpIndex += 1
            }
            let processed = try await applyFiringDueItem(item, now: now, catchUpOffsetSeconds: offset)
            if let enqueued = processed.enqueued {
                result.enqueuedRuns.append(enqueued)
            }
            if let skipped = processed.skipped {
                result.missedRuns.append(skipped)
            }
        }
        for item in missedItems {
            if let missed = try await applyMissedDueItem(item, now: now) {
                result.missedRuns.append(missed)
            }
        }
        result.firedRuns = try await drainPendingRuns(now: now)
        // Keep the routine database bounded: run history, ended waits and
        // expired undo records otherwise grow without limit and every mutation
        // re-encodes the whole file.
        try? await store.pruneRuns(keepPerRoutine: 100)
        try? await store.pruneEndedWaits(keepEnded: 100)
        try? await store.pruneUndos(now: now)
        return result
    }

    private struct DueProcessingResult {
        var enqueued: BotRoutineRun?
        var skipped: BotRoutineRun?
    }

    private func applyFiringDueItem(
        _ item: BotRoutineDueItem,
        now: Date,
        catchUpOffsetSeconds: TimeInterval
    ) async throws -> DueProcessingResult {
        guard var routine = await store.routine(id: item.routineId) else {
            return DueProcessingResult()
        }
        guard routine.enabled, routine.pause == nil else {
            return DueProcessingResult()
        }
        let previous = routine
        routine.nextRunAt = item.advancedNextRunAt
        if item.advancedNextRunAt == nil {
            routine.enabled = false
        }
        routine.updatedAt = now
        guard try await store.replaceRoutine(routine, ifUnchangedFrom: previous, at: now) else { return DueProcessingResult() }

        let activeRuns = await store.runs(routineId: routine.id, limit: 200).filter { run in
            run.status == .running || (run.status == .pending && run.scheduledFor <= now)
        }
        if !activeRuns.isEmpty && routine.overlap == .skip {
            let scheduled = routine
            routine.skippedRuns += 1
            routine.updatedAt = now
            guard try await store.replaceRoutine(routine, ifUnchangedFrom: scheduled, at: now) else { return DueProcessingResult() }
            let skipped = BotRoutineRun(
                id: "run_\(idGenerator())",
                routineId: routine.id,
                routineName: routine.name,
                botId: routine.botId,
                target: routine.target,
                scheduledFor: now,
                occurrenceFor: item.scheduledFor,
                trigger: .schedule,
                status: .skipped,
                finishedAt: now,
                error: "Skipped because an earlier run of this routine is still active.",
                createdAt: now,
                updatedAt: now
            )
            guard try await store.recordRun(skipped, ifCurrent: routine) else { return DueProcessingResult() }
            return DueProcessingResult(enqueued: nil, skipped: skipped)
        }

        let fireAt: Date
        if item.kind == .catchUp {
            fireAt = now.addingTimeInterval(catchUpOffsetSeconds)
        } else {
            fireAt = item.scheduledFor
        }
        let run = BotRoutineRun(
            id: "run_\(idGenerator())",
            routineId: routine.id,
            routineName: routine.name,
            botId: routine.botId,
            target: routine.target,
            scheduledFor: fireAt,
            occurrenceFor: item.scheduledFor,
            trigger: .schedule,
            status: .pending,
            createdAt: now,
            updatedAt: now
        )
        guard try await store.recordRun(run, ifCurrent: routine) else { return DueProcessingResult() }
        return DueProcessingResult(enqueued: run, skipped: nil)
    }

    private func applyMissedDueItem(_ item: BotRoutineDueItem, now: Date) async throws -> BotRoutineRun? {
        guard var routine = await store.routine(id: item.routineId) else { return nil }
        let previous = routine
        routine.nextRunAt = item.advancedNextRunAt
        if item.advancedNextRunAt == nil {
            routine.enabled = false
        }
        routine.updatedAt = now
        guard try await store.replaceRoutine(routine, ifUnchangedFrom: previous, at: now) else { return nil }
        let count = max(1, item.occurrenceCount)
        let message = count == 1
            ? "Missed its scheduled time."
            : "Missed \(count) scheduled runs."
        let run = BotRoutineRun(
            id: "run_\(idGenerator())",
            routineId: routine.id,
            routineName: routine.name,
            botId: routine.botId,
            target: routine.target,
            scheduledFor: item.scheduledFor,
            occurrenceFor: item.scheduledFor,
            trigger: .schedule,
            status: .missed,
            missedCount: count,
            finishedAt: now,
            error: message,
            createdAt: now,
            updatedAt: now
        )
        guard try await store.recordRun(run, ifCurrent: routine) else { return nil }
        return run
    }

    // MARK: Manual run

    /// Schedule startup work once per engine lifetime. Normal scheduled
    /// occurrences retain their own nextRunAt and overlap policy.
    func runStartupRoutines(now: Date = Date()) async throws {
        guard !startupScheduled else { return }
        startupScheduled = true
        for routine in await store.listRoutines() where routine.enabled && routine.pause == nil && routine.runOnStartup {
            let running = await store.activeRuns(status: .running)
            let pending = await store.activeRuns(status: .pending, dueBy: now)
            let active = running.contains { $0.routineId == routine.id }
                || pending.contains { $0.routineId == routine.id }
            let run = BotRoutineRun(
                id: "run_\(idGenerator())", routineId: routine.id, routineName: routine.name,
                botId: routine.botId, target: routine.target, scheduledFor: now,
                trigger: .startup, status: active && routine.overlap == .skip ? .skipped : .pending,
                finishedAt: active && routine.overlap == .skip ? now : nil,
                error: active && routine.overlap == .skip ? "An earlier run is still active." : nil,
                createdAt: now, updatedAt: now
            )
            _ = try await store.recordRun(run, ifCurrent: routine)
        }
        _ = try await drainPendingRuns(now: now)
    }

    func runNow(routineId: String, now: Date = Date()) async throws -> BotRoutineRun? {
        guard let routine = await store.routine(id: routineId) else { return nil }
        let run = BotRoutineRun(
            id: "run_\(idGenerator())",
            routineId: routine.id,
            routineName: routine.name,
            botId: routine.botId,
            target: routine.target,
            scheduledFor: now,
            occurrenceFor: nil,
            trigger: .manual,
            status: .pending,
            createdAt: now,
            updatedAt: now
        )
        guard try await store.recordRun(run, ifCurrent: routine) else { return nil }
        _ = try await drainPendingRuns(now: now)
        return await store.run(id: run.id) ?? run
    }

    // MARK: Pending drain

    private func drainPendingRuns(now: Date) async throws -> [BotRoutineRun] {
        let pending = await store.activeRuns(status: .pending, dueBy: now).sorted { lhs, rhs in
            if lhs.scheduledFor != rhs.scheduledFor { return lhs.scheduledFor < rhs.scheduledFor }
            return lhs.createdAt < rhs.createdAt
        }
        var processed: [BotRoutineRun] = []
        for candidate in pending {
            // An actor may re-enter here while another drain is awaiting I/O.
            guard claimedRuns.insert(candidate.id).inserted else { continue }
            defer { claimedRuns.remove(candidate.id) }
            guard let fresh = await store.run(id: candidate.id),
                  fresh.status == .pending,
                  fresh.scheduledFor <= now else { continue }
            var run = fresh
            guard let routine = await store.routine(id: run.routineId) else {
                run.status = .cancelled
                run.error = "Routine was removed."
                run.finishedAt = now
                run.updatedAt = now
                try await store.updateRun(run)
                processed.append(run)
                continue
            }
            if routine.pause != nil && run.trigger != .manual {
                continue
            }
            if !routine.checks.isEmpty,
               let nextAllowed = routine.checkState?.nextAllowedAt,
               nextAllowed > now {
                run.scheduledFor = nextAllowed
                run.updatedAt = now
                _ = try await store.updatePendingRun(run, ifCurrent: routine)
                continue
            }
            run.status = .running
            run.startedAt = now
            run.updatedAt = now
            guard try await store.updatePendingRun(run, ifCurrent: routine) else { continue }

            var findings: [BotRoutineCheckFinding] = []
            if routine.checks.contains(where: { $0.enabled }) && checkRunner == nil {
                try await handleFireFailure(
                    run: run, routine: routine,
                    error: BotRoutineFireError.setup("Routine checks are unavailable. No model call was made."),
                    now: now
                )
                processed.append(await store.run(id: run.id) ?? run)
                continue
            }
            if routine.checks.contains(where: { $0.enabled }), let checkRunner = checkRunner {
                let checkResult = await checkRunner(routine, now)
                guard await store.run(id: run.id)?.status == .running else { continue }
                if checkResult.outcome == .failed {
                    var updatedRoutine = await store.routine(id: routine.id) ?? routine
                    var state = updatedRoutine.checkState ?? BotRoutineCheckState()
                    state.failureStreak += 1
                    let backoff = min(
                        BotRoutineLimits.checkBackoffBaseSeconds * pow(2.0, Double(max(0, state.failureStreak - 1))),
                        BotRoutineLimits.checkBackoffMaxSeconds
                    )
                    state.nextAllowedAt = now.addingTimeInterval(backoff)
                    state.lastCheckedAt = now
                    state.lastOutcome = .failed
                    updatedRoutine.checkState = state
                    updatedRoutine.updatedAt = now
                    try await store.updateRuntimeState(updatedRoutine, for: run.id)
                    let message = checkResult.error ?? "Check failed."
                    try await handleFireFailure(
                        run: run,
                        routine: updatedRoutine,
                        error: BotRoutineFireError.provider(message),
                        now: now
                    )
                    processed.append(await store.run(id: run.id) ?? run)
                    continue
                }
                let seen = Set(routine.checkState?.seenIds ?? [])
                let newFindings = checkResult.findings.filter { !seen.contains($0.id) }
                let quiet = checkResult.outcome == .quiet || newFindings.isEmpty
                var updatedRoutine = await store.routine(id: routine.id) ?? routine
                var state = updatedRoutine.checkState ?? BotRoutineCheckState()
                if !newFindings.isEmpty {
                    var combined = state.seenIds
                    combined.append(contentsOf: newFindings.map { $0.id })
                    if combined.count > BotRoutineLimits.maxSeenCheckIds {
                        combined = Array(combined.suffix(BotRoutineLimits.maxSeenCheckIds))
                    }
                    state.seenIds = combined
                }
                state.lastCheckedAt = now
                state.lastOutcome = checkResult.outcome
                state.failureStreak = 0
                state.nextAllowedAt = nil
                updatedRoutine.checkState = state
                updatedRoutine.updatedAt = now
                try await store.updateRuntimeState(updatedRoutine, for: run.id)
                if quiet {
                    run.status = .succeeded
                    run.goalStatus = .completed
                    run.output = "Checked — nothing new."
                    run.finishedAt = now
                    run.updatedAt = now
                    guard try await store.finishRunningRun(run) else { continue }
                    updatedRoutine.lastRunAt = now
                    updatedRoutine.failureStreak = 0
                    updatedRoutine.warning = nil
                    updatedRoutine.heldFor = nil
                    updatedRoutine.updatedAt = now
                    try await store.updateRuntimeState(updatedRoutine, for: run.id)
                    processed.append(run)
                    continue
                }
                findings = newFindings
            }

            var continuity: String? = nil
            if routine.continuity {
                let history = await store.runs(routineId: routine.id, limit: 30)
                if let prior = history.first(where: { prior in
                    prior.id != run.id && prior.status == .succeeded && prior.output?.isEmpty == false
                }) {
                    continuity = BotRoutinePromptComposer.continuityCarry(from: prior.output)
                }
            }
            let prompt = BotRoutinePromptComposer.compose(
                routine: routine,
                run: run,
                continuity: continuity,
                findings: findings
            )
            let request = BotRoutineFireRequest(
                routine: routine,
                run: run,
                prompt: prompt,
                target: routine.target,
                continuityCarry: continuity,
                findings: findings
            )
            guard await store.run(id: run.id)?.status == .running,
                  await store.routine(id: routine.id) != nil else { continue }
            do {
                let fireResult: BotRoutineFireResult
                switch routine.target.kind {
                case .bot:
                    fireResult = try await fire(request)
                case .roomMessage:
                    let roomId = routine.target.roomId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard !roomId.isEmpty else {
                        throw BotRoutineFireError.setup("Routine target is missing a room id.")
                    }
                    guard let postRoom = postRoom else {
                        throw BotRoutineFireError.setup("No room poster is configured for room routines.")
                    }
                    let post = BotRoutineRoomPost(
                        routineId: routine.id,
                        runId: run.id,
                        botId: routine.botId,
                        roomId: roomId,
                        text: run.promptOverride?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                            ? (run.promptOverride ?? routine.prompt) : routine.prompt,
                        mentions: routine.target.mentions
                    )
                    fireResult = try await postRoom(post)
                }
                var result = fireResult
                if routine.target.kind == .bot, fireResult.attention == nil,
                   fireResult.goalStatus == nil || fireResult.goalStatus == .completed,
                   let roomId = routine.deliverToRoomId?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !roomId.isEmpty {
                    let output = fireResult.output?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard await store.run(id: run.id)?.status == .running else { continue }
                    do {
                        guard !output.isEmpty, let postRoom else {
                            throw BotRoutineFireError.setup("No result or room poster is available.")
                        }
                        _ = try await postRoom(BotRoutineRoomPost(
                            routineId: routine.id, runId: run.id, botId: routine.botId,
                            roomId: roomId, text: output, mentions: routine.target.mentions
                        ))
                    } catch {
                        // The model already ran. Keep its output and require
                        // attention instead of retrying the whole instruction.
                        result = .needsAttention("Room delivery failed: \(BotRoutineEngine.failureMessage(error))",
                                                 output: fireResult.output)
                    }
                }
                try await applyFireSuccess(run: run, routine: routine, result: result, now: now)
                processed.append(await store.run(id: run.id) ?? run)
            } catch {
                try await handleFireFailure(run: run, routine: routine, error: error, now: now)
                processed.append(await store.run(id: run.id) ?? run)
            }
        }
        return processed
    }

    private func applyFireSuccess(
        run: BotRoutineRun,
        routine: BotRoutine,
        result: BotRoutineFireResult,
        now: Date
    ) async throws {
        // A wait registered while the run was executing keeps the run paused; only its
        // partial output is stored and the wait will resume or fail it later.
        if let current = await store.run(id: run.id), current.status == .paused, current.waitId != nil {
            var waiting = current
            waiting.output = result.output ?? current.output
            waiting.partial = true
            waiting.updatedAt = now
            try await store.updateRun(waiting)
            return
        }
        var updatedRun = run
        updatedRun.finishedAt = now
        updatedRun.output = result.output
        updatedRun.goalStatus = result.goalStatus
        updatedRun.attention = result.attention
        updatedRun.partial = result.partial
        updatedRun.updatedAt = now
        if let attention = result.attention, !attention.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updatedRun.status = .needsAttention
        } else if let goalStatus = result.goalStatus {
            switch goalStatus {
            case .completed:
                updatedRun.status = .succeeded
            case .needsInput, .blocked, .paused, .limitReached:
                updatedRun.status = .needsAttention
                updatedRun.attention = updatedRun.attention ?? goalStatus.rawValue
            case .stopped, .failed:
                updatedRun.status = .failed
                if updatedRun.error == nil {
                    updatedRun.error = updatedRun.output ?? goalStatus.rawValue
                }
            }
        } else {
            updatedRun.status = .succeeded
        }
        guard try await store.finishRunningRun(updatedRun) else { return }
        guard var current = await store.routine(id: routine.id) else { return }
        current.lastRunAt = now
        current.updatedAt = now
        switch updatedRun.status {
        case .succeeded:
            current.failureStreak = 0
            current.heldFor = nil
            current.warning = nil
        case .needsAttention, .failed:
            current.failureStreak += 1
            if current.failureStreak >= 3 {
                current.warning = "Failed \(current.failureStreak) times in a row."
            }
        default:
            break
        }
        try await store.updateRuntimeState(current, for: run.id)
    }

    private func handleFireFailure(
        run: BotRoutineRun,
        routine: BotRoutine,
        error: Error,
        now: Date
    ) async throws {
        let message = BotRoutineEngine.failureMessage(error)
        let kind = BotRoutineFailureClassifier.classify(error)
        var failedRun = run
        failedRun.finishedAt = now
        failedRun.error = message
        failedRun.updatedAt = now
        guard var current = await store.routine(id: routine.id),
              await store.run(id: run.id)?.status == .running else { return }
        switch kind {
        case .retry(let cause, let delaySeconds):
            failedRun.retried = cause
            failedRun.status = .failed
            guard try await store.finishRunningRun(failedRun) else { return }
            current.failureStreak += 1
            current.lastRunAt = now
            current.updatedAt = now
            if current.failureStreak >= 3 {
                current.warning = "Failed \(current.failureStreak) times in a row."
            }
            try await store.updateRuntimeState(current, for: run.id)
            if run.attempt < BotRoutineLimits.maxAutomaticRetries {
                let retry = BotRoutineRun(
                    id: "run_\(idGenerator())",
                    routineId: current.id,
                    routineName: current.name,
                    botId: current.botId,
                    target: current.target,
                    scheduledFor: now.addingTimeInterval(TimeInterval(delaySeconds)),
                    occurrenceFor: run.occurrenceFor ?? run.scheduledFor,
                    trigger: .retry,
                    status: .pending,
                    attempt: run.attempt + 1,
                    parentRunId: run.id,
                    promptOverride: run.promptOverride,
                    retried: cause,
                    createdAt: now,
                    updatedAt: now
                )
                try await store.enqueueRetry(retry, after: run.id)
            }
        case .busy:
            if run.busyRetries < BotRoutineLimits.maxBusyRetries
                && now.timeIntervalSince(run.createdAt) < BotRoutineLimits.busyWindowSeconds {
                var waiting = run
                waiting.status = .pending
                waiting.scheduledFor = now.addingTimeInterval(BotRoutineLimits.busyRecheckSeconds)
                waiting.busyRetries += 1
                waiting.startedAt = nil
                waiting.error = nil
                waiting.updatedAt = now
                _ = try await store.finishRunningRun(waiting)
            } else {
                failedRun.status = .needsAttention
                failedRun.attention = message
                guard try await store.finishRunningRun(failedRun) else { return }
                current.failureStreak += 1
                current.lastRunAt = now
                current.updatedAt = now
                try await store.updateRuntimeState(current, for: run.id)
            }
        case .owner(let cause, let resetsAt):
            current.heldFor = cause
            current.updatedAt = now
            try await store.updateRuntimeState(current, for: run.id)
            if let resetsAt = resetsAt, resetsAt > now {
                var waiting = run
                waiting.status = .pending
                waiting.scheduledFor = resetsAt
                waiting.attempt += 1
                waiting.startedAt = nil
                waiting.error = message
                if cause == "usage_limit" {
                    waiting.retried = .usageLimit
                }
                waiting.updatedAt = now
                _ = try await store.finishRunningRun(waiting)
            } else {
                failedRun.status = .needsAttention
                failedRun.attention = message
                guard try await store.finishRunningRun(failedRun) else { return }
                current.lastRunAt = now
                current.updatedAt = now
                try await store.updateRuntimeState(current, for: run.id)
            }
        case .final:
            if let fireError = error as? BotRoutineFireError, fireError == .cancelled {
                failedRun.status = .cancelled
            } else {
                failedRun.status = .failed
            }
            guard try await store.finishRunningRun(failedRun) else { return }
            current.failureStreak += 1
            current.lastRunAt = now
            current.updatedAt = now
            try await store.updateRuntimeState(current, for: run.id)
        }
    }

    // MARK: Recovery

    /// Recovers runs left `.running` past their limit (stalled): marks them failed with the
    /// stalled cause and schedules the routine's single automatic retry when available.
    func recoverInterruptedRuns(now: Date = Date()) async throws -> [BotRoutineRun] {
        let running = await store.activeRuns(status: .running)
        var recovered: [BotRoutineRun] = []
        for var run in running {
            guard claimedRuns.insert(run.id).inserted else { continue }
            defer { claimedRuns.remove(run.id) }
            guard await store.run(id: run.id)?.status == .running else { continue }
            let started = run.startedAt ?? run.createdAt
            let routine = await store.routine(id: run.routineId)
            guard let routine = routine else {
                run.status = .cancelled
                run.error = "Routine was removed."
                run.finishedAt = now
                run.updatedAt = now
                try await store.updateRun(run)
                recovered.append(run)
                continue
            }
            let timeout: TimeInterval
            if let timeoutMinutes = routine.timeoutMinutes, timeoutMinutes > 0 {
                timeout = TimeInterval(timeoutMinutes) * 60
            } else {
                timeout = stallTimeoutSeconds
            }
            guard now.timeIntervalSince(started) >= timeout else { continue }
            try await handleFireFailure(run: run, routine: routine, error: BotRoutineFireError.stalled, now: now)
            if let updated = await store.run(id: run.id) {
                recovered.append(updated)
            }
        }
        return recovered
    }

    // MARK: Waits

    /// Registers a wait condition and pauses the run until the wait fires, expires or stops.
    func registerWait(
        runId: String,
        label: String,
        condition: BotRoutineWaitCondition,
        followUp: String? = nil,
        expiresAt: Date? = nil,
        now: Date = Date()
    ) async throws -> BotRoutineWait? {
        guard var run = await store.run(id: runId) else { return nil }
        switch run.status {
        case .succeeded, .failed, .cancelled, .missed, .skipped:
            return nil
        default:
            break
        }
        let wait = BotRoutineWait(
            id: "wait_\(idGenerator())",
            routineId: run.routineId,
            runId: run.id,
            botId: run.botId,
            label: label,
            condition: condition,
            followUp: followUp,
            createdAt: now,
            expiresAt: expiresAt,
            nextCheckAt: now
        )
        try await store.upsertWait(wait)
        run.status = .paused
        run.waitId = wait.id
        run.updatedAt = now
        try await store.updateRun(run)
        return wait
    }

    private func processWaits(now: Date) async throws -> [BotRoutineWait] {
        let candidates = await store.listWaits().filter { wait in
            wait.endedAt == nil && (wait.nextCheckAt ?? Date.distantPast) <= now
        }
        var ended: [BotRoutineWait] = []
        for var wait in candidates {
            if let expiresAt = wait.expiresAt, expiresAt <= now {
                wait.endedAt = now
                wait.ending = .expired
                try await store.upsertWait(wait)
                try await failPausedRun(wait: wait, message: "Wait expired: \(wait.label)", now: now)
                ended.append(wait)
                continue
            }
            let evaluation: BotRoutineWaitEvaluation
            switch wait.condition {
            case .untilDate(let date):
                evaluation = now >= date ? .satisfied : .pending(nextCheckAt: date)
            case .duration(let seconds):
                let deadline = wait.createdAt.addingTimeInterval(TimeInterval(seconds))
                evaluation = now >= deadline ? .satisfied : .pending(nextCheckAt: deadline)
            case .urlContains, .fileExists, .botIdle:
                if let waitEvaluator = waitEvaluator {
                    evaluation = await waitEvaluator(wait, now)
                } else {
                    evaluation = .pending(nextCheckAt: now.addingTimeInterval(BotRoutineLimits.waitRetrySeconds))
                }
            }
            switch evaluation {
            case .pending(let nextCheckAt):
                wait.nextCheckAt = nextCheckAt ?? now.addingTimeInterval(BotRoutineLimits.waitRetrySeconds)
                wait.tries += 1
                try await store.upsertWait(wait)
            case .satisfied:
                wait.satisfiedAt = now
                wait.endedAt = now
                wait.ending = .fired
                wait.tries += 1
                try await store.upsertWait(wait)
                try await resumePausedRun(wait: wait, now: now)
                ended.append(wait)
            case .expired:
                wait.endedAt = now
                wait.ending = .expired
                try await store.upsertWait(wait)
                try await failPausedRun(wait: wait, message: "Wait expired: \(wait.label)", now: now)
                ended.append(wait)
            case .failed(let message):
                wait.errors += 1
                wait.tries += 1
                if wait.errors >= BotRoutineLimits.maxWaitErrors {
                    wait.endedAt = now
                    wait.ending = .stopped
                    try await store.upsertWait(wait)
                    try await failPausedRun(
                        wait: wait,
                        message: "Wait stopped after repeated failures: \(message)",
                        now: now
                    )
                    ended.append(wait)
                } else {
                    wait.nextCheckAt = now.addingTimeInterval(BotRoutineLimits.waitRetrySeconds)
                    try await store.upsertWait(wait)
                }
            }
        }
        return ended
    }

    private func resumePausedRun(wait: BotRoutineWait, now: Date) async throws {
        guard var run = await store.run(id: wait.runId) else { return }
        guard run.status == .paused else { return }
        run.status = .pending
        run.scheduledFor = now
        run.trigger = .waitFollowUp
        run.updatedAt = now
        if let followUp = wait.followUp?.trimmingCharacters(in: .whitespacesAndNewlines), !followUp.isEmpty {
            run.promptOverride = followUp
        }
        try await store.updateRun(run)
    }

    private func failPausedRun(wait: BotRoutineWait, message: String, now: Date) async throws {
        guard var run = await store.run(id: wait.runId) else { return }
        guard run.status == .paused else { return }
        run.status = .failed
        run.error = message
        run.attention = message
        run.finishedAt = now
        run.updatedAt = now
        try await store.updateRun(run)
    }

    // MARK: Helpers

    static func failureMessage(_ error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }
        let nsError = error as NSError
        if !nsError.localizedDescription.isEmpty {
            return nsError.localizedDescription
        }
        return String(describing: error)
    }
}

// MARK: - Real-clock driver (optional app wrapper)

/// Drives `BotRoutineEngine.tick` on a real timer. Not used by the pure engine checks.
@MainActor
final class BotRoutineTickDriver {
    private let engine: BotRoutineEngine
    private let interval: TimeInterval
    private var task: Task<Void, Never>?
    private(set) var isRunning = false

    init(engine: BotRoutineEngine, interval: TimeInterval = 30) {
        self.engine = engine
        self.interval = interval
    }

    func start(clock: @escaping @Sendable () -> Date = { Date() }) {
        guard task == nil else { return }
        let engine = self.engine
        let interval = max(1, self.interval)
        task = Task { [weak self] in
            while !Task.isCancelled {
                _ = try? await engine.tick(now: clock())
                let nanoseconds = UInt64(interval * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
            }
            self?.isRunning = false
        }
        isRunning = true
    }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    func tickOnce(now: Date = Date()) async {
        _ = try? await engine.tick(now: now)
    }
}
