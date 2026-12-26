import Foundation
import UIKit

/// Device-local schedules. A fire is recorded before control is handed to a
/// chat or a tool. A process death never automatically repeats an in-flight
/// fire, since the tool may already have changed external state.
@MainActor
final class ScheduledJobPersistence {
    static let shared = ScheduledJobPersistence()

    private struct Archive: Codable {
        var version = 1
        var jobs: [Record]
        // Older archives contain only the resumable jobs array.
        var results: [ResultRecord]?
    }

    enum TerminalState: String, Codable {
        case done, cancelled, failed, timeout
    }

    /// Read-only history. This contains no prompt, target or scheduling data
    /// and is never passed to restoreScheduled.
    struct ResultRecord: Codable {
        var jobId: String
        var state: TerminalState
        var finishedAt: Date
        var fired: Int
        var remaining: Int?
        var log: [AgentJob.FireLogEntry]
    }

    private static let resultLimit = 100
    private static let resultLogLimit = 100
    private var results: [String: ResultRecord] = [:]

    func result(jobId: String) -> ResultRecord? { results[jobId] }

    private func boundedResults(_ entries: [ResultRecord]) -> [String: ResultRecord] {
        var kept: [String: ResultRecord] = [:]
        for var entry in entries.sorted(by: { $0.finishedAt > $1.finishedAt }) {
            guard !entry.jobId.isEmpty, kept[entry.jobId] == nil else { continue }
            entry.log = Array(entry.log.suffix(Self.resultLogLimit))
            // No fire can still be running once a terminal result is restored.
            for i in entry.log.indices where entry.log[i].phase.isPending {
                entry.log[i].phase = .interrupted
                entry.log[i].finishedAt = entry.log[i].finishedAt ?? entry.finishedAt
            }
            kept[entry.jobId] = entry
            if kept.count == Self.resultLimit { break }
        }
        return kept
    }

    private struct Record: Codable {
        var id: String
        var label: String?
        var title: String
        var origin: AgentJobOrigin
        var trigger: AgentJobTrigger
        var target: AgentJobTarget
        var prompt: String?
        var then: AgentJobThen
        var createdAt: Date
        var enabled: Bool
        var nextFireAt: Date?
        var dispatchStartedAt: Date?
        var fired: Int
        var remaining: Int?
        var skipped: Int
        var lastOk: Bool?
        var log: [AgentJob.FireLogEntry]
        var modelEntryId: String?
        var thinkingLevel: ThinkingLevel?
        var presetToolCall: ScheduledPresetToolCall?
        var creatorSessionId: String?
        var scheduledBotId: String?

        @MainActor init(_ job: AgentJob) {
            id = job.id; label = job.label; title = job.title; origin = job.origin
            trigger = job.trigger; target = job.target; prompt = job.prompt; then = job.then
            createdAt = job.createdAt; enabled = job.isEnabled; nextFireAt = job.nextFireAt
            dispatchStartedAt = job.dispatchStartedAt
            fired = job.firedCount; remaining = job.remaining; skipped = job.skippedCount
            lastOk = job.lastFireOk; log = job.fireLog
            modelEntryId = job.modelEntryId; thinkingLevel = job.thinkingLevel
            presetToolCall = job.presetToolCall; creatorSessionId = job.creatorSessionId
            scheduledBotId = job.scheduledBotId
        }
    }

    private let logger = AppLogger(category: "ScheduledJobPersistence")
    private var restored = false
    private var saveTask: Task<Void, Never>?
    private var unlockObserver: NSObjectProtocol?

    private var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Psyche", isDirectory: true)
            .appendingPathComponent("scheduled-jobs-v1.json")
    }

    private init() {
        unlockObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.restoreAtLaunch() }
        }
    }

    /// Call after the chat store has initialized. Until protected data is
    /// available, no writes are permitted to avoid replacing unread schedules.
    func restoreAtLaunch() {
        guard !restored, UIApplication.shared.isProtectedDataAvailable else { return }
        let fm = FileManager.default
        var records: [Record] = []
        if fm.fileExists(atPath: url.path) {
            do {
                let archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: url))
                guard archive.version == 1 else {
                    logger.error("Scheduled jobs have an unsupported version; leaving the archive untouched")
                    return
                }
                records = archive.jobs
                results = boundedResults(archive.results ?? [])
            } catch {
                // Preserve the original on any read/decode failure. A
                // temporarily inaccessible file must never be treated as empty.
                logger.error("Could not read scheduled jobs: \(error.localizedDescription)")
                return
            }
        }
        let registry = AgentJobRegistry.shared
        var restoredJobs: [(AgentJob, Date?)] = []
        let now = Date()
        for var record in records where record.origin != .tool && record.trigger != .immediate {
            let wasInFlight = record.dispatchStartedAt != nil || record.log.contains { $0.phase.isPending }
            for i in record.log.indices where record.log[i].phase.isPending {
                record.log[i].phase = .interrupted
                record.log[i].finishedAt = now
                record.lastOk = false
            }
            if record.dispatchStartedAt != nil && !record.log.contains(where: { $0.at >= record.dispatchStartedAt! }) {
                record.fired += 1
                record.remaining = record.remaining.map { max(0, $0 - 1) }
                record.log.append(.init(index: record.fired, at: record.dispatchStartedAt!,
                                        sessionId: nil, phase: .interrupted, finishedAt: now))
                record.lastOk = false
            }
            guard let job = registry.restoreScheduled(
                id: record.id, label: record.label, title: record.title, origin: record.origin,
                trigger: record.trigger, target: record.target, prompt: record.prompt,
                then: record.then, createdAt: record.createdAt, fired: record.fired,
                remaining: record.remaining, skipped: record.skipped, log: record.log, lastOk: record.lastOk
            ) else { continue }
            job.modelEntryId = record.modelEntryId
            job.thinkingLevel = record.thinkingLevel
            job.presetToolCall = record.presetToolCall
            job.creatorSessionId = record.creatorSessionId
            job.scheduledBotId = record.scheduledBotId
            job.isEnabled = record.enabled
            job.nextFireAt = record.nextFireAt
            var first = record.nextFireAt
            if wasInFlight {
                switch record.trigger {
                case .once, .onCompletion, .immediate: job.isEnabled = false
                case .loop(let interval, _):
                    first = now.addingTimeInterval(max(1, interval))
                case .cron(let h, let m, let days, let start, let end):
                    first = ScheduledJobRunner.nextCronDate(hour: h, minute: m, days: days,
                                                            start: start, end: end, from: now)
                    if first == nil { job.isEnabled = false }
                }
            }
            if let remaining = job.remaining, remaining <= 0 { job.isEnabled = false }
            restoredJobs.append((job, first))
        }
        restored = true
        let restoredIds = Set(restoredJobs.map { $0.0.id })
        for (job, storedDate) in restoredJobs where job.isEnabled {
            if case .onCompletion(let upstream) = job.trigger, !restoredIds.contains(upstream) {
                job.isEnabled = false
                continue
            }
            var first = storedDate
            if let date = first, date < now {
                if case .cron(let h, let m, let days, let start, let end) = job.trigger,
                   now.timeIntervalSince(date) > 30 * 60 {
                    first = ScheduledJobRunner.nextCronDate(hour: h, minute: m, days: days,
                                                            start: start, end: end, from: now)
                    if first == nil { job.isEnabled = false; continue }
                } else {
                    // At most one catch-up after launch, with time for chat
                    // storage and the UI to finish opening.
                    first = now.addingTimeInterval(10)
                }
            }
            ScheduledJobRunner.arm(job, firstFireAt: first)
        }
        saveNow()
        registry.jobsDidChange()
    }

    func scheduleSave() {
        guard restored else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            self?.saveNow()
        }
    }

    /// Used synchronously before dispatch and after recording an outcome.
    @discardableResult
    func saveNow() -> Bool {
        guard restored else { return false }
        saveTask?.cancel()
        saveTask = nil
        let scheduled = AgentJobRegistry.shared.list().filter { job in
            job.origin != .tool && job.trigger != .immediate
        }
        let jobs = scheduled.filter { job in
            job.state == .pending || job.state == .running
        }.map { Record($0) }
        var summaries = results
        for job in scheduled {
            if job.state == .pending || job.state == .running {
                summaries.removeValue(forKey: job.id)
            } else if let state = TerminalState(rawValue: job.state.rawValue) {
                summaries[job.id] = ResultRecord(jobId: job.id, state: state,
                    finishedAt: job.finishedAt ?? Date(), fired: job.firedCount,
                    remaining: job.remaining, log: Array(job.fireLog.suffix(Self.resultLogLimit)))
            }
        }
        let bounded = boundedResults(Array(summaries.values))
        do {
            let data = try JSONEncoder().encode(Archive(jobs: jobs, results: Array(bounded.values)))
            let fm = FileManager.default
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            results = bounded
            return true
        } catch {
            logger.error("Could not save scheduled jobs: \(error.localizedDescription)")
            return false
        }
    }
}

/// A particular fire of a task, independent of the session's other turns.
struct ScheduledExecutionIdentity: Equatable {
    let jobId: String
    let index: Int
    let sessionId: String
}

extension AIChatViewModel {
    @MainActor
    func trackScheduledSubmission(jobId: String, index: Int, sessionId: String) {
        guard self.sessionId == sessionId else { return }
        activeScheduledExecution = ScheduledExecutionIdentity(jobId: jobId, index: index, sessionId: sessionId)
    }

    @MainActor
    func beginScheduledExecutionFromHistory() {
        guard let sid = sessionId else { return }
        if let execution = activeScheduledExecution, execution.sessionId == sid {
            AgentJobRegistry.shared.updateScheduledFire(execution.jobId, index: execution.index,
                                                       sessionId: sid, phase: .running)
            return
        }
        let start = Self.currentTurnStartIndex(in: agentHistory)
        guard start > 0, start <= agentHistory.count else { return }
        let callback = agentHistory[start - 1].parts.compactMap { part -> AgentCallback? in
            guard case .text(let text) = part else { return nil }
            return Self.scheduledCallback(inQueuedText: text)
        }.first
        guard let callback, let index = callback.fireIndex,
              let job = AgentJobRegistry.shared.job(id: callback.jobId),
              job.fireLog.contains(where: { $0.index == index && $0.sessionId == sid && $0.phase == .queued })
        else { return }
        if !job.target.isChildOfCurrent {
            activeScheduledExecution = ScheduledExecutionIdentity(jobId: callback.jobId, index: index, sessionId: sid)
        }
        AgentJobRegistry.shared.updateScheduledFire(callback.jobId, index: index, sessionId: sid, phase: .running)
    }

    /// A final, persisted assistant reply belongs to the current user turn.
    @MainActor
    func hasFinalScheduledAnswer() -> Bool {
        guard let execution = activeScheduledExecution,
              AgentJobRegistry.shared.job(id: execution.jobId)?.fireLog.contains(where: {
                  $0.index == execution.index && $0.sessionId == execution.sessionId && $0.phase == .running
              }) == true, let last = agentHistory.last,
              last.role == .assistant, last.dbMessageId != nil, !last.isInterrupted,
              !last.parts.contains(where: { if case .toolUse = $0 { return true }; return false })
        else { return false }
        let text = last.parts.compactMap { part -> String? in
            if case .text(let text) = part { return text }
            return nil
        }.joined(separator: "\n")
        return Self.isFinalAnswer(text)
    }

    @MainActor
    func finishScheduledExecutionFromHistory() {
        finishScheduledExecution(phase: Task.isCancelled || turnWasStopped
            ? .cancelled : (hasFinalScheduledAnswer() ? .succeeded : .failed))
    }

    @MainActor
    func finishScheduledExecution(phase: AgentJob.FirePhase) {
        guard let execution = activeScheduledExecution else { return }
        activeScheduledExecution = nil
        AgentJobRegistry.shared.updateScheduledFire(execution.jobId, index: execution.index,
                                                   sessionId: execution.sessionId, phase: phase)
    }

    @MainActor
    func closeQueuedScheduledExecution(_ text: String, phase: AgentJob.FirePhase) {
        guard let sid = sessionId, let callback = Self.scheduledCallback(inQueuedText: text),
              let index = callback.fireIndex else { return }
        AgentJobRegistry.shared.updateScheduledFire(callback.jobId, index: index, sessionId: sid, phase: phase)
    }
}
