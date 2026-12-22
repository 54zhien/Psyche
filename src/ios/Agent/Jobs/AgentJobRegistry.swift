import Foundation


/// Who created the job.
enum AgentJobOrigin: String {
    /// The model called a tool (`delegate_task`).
    case tool
    /// The sandbox CLI (`psyche-scheduled`).
    case cli
    /// An App Intent.
    case shortcut
}

/// When the job fires.
enum AgentJobTrigger: Equatable {
    /// Run now (helper runs; `psyche-scheduled run --id`).
    case immediate
    /// Once, after a delay from registration.
    case once(after: TimeInterval)
    /// Repeatedly, every `interval`; `count == nil` means until cancelled.
    case loop(interval: TimeInterval, count: Int?)
    /// Calendar time. iOS P2 keeps it in-process (best effort); the fields mirror Android's `ScheduledTask`
    /// so the CLI contract stays identical.
    case cron(hour: Int, minute: Int, days: Set<Int>, start: Date?, end: Date?)
    /// When another job finishes.
    case onCompletion(ofJobId: String)

    var logLabel: String {
        switch self {
        case .immediate: return "immediate"
        case .once(let after): return "once(+\(Int(after))s)"
        case .loop(let interval, let count): return "loop(\(Int(interval))s×\(count.map(String.init) ?? "∞"))"
        case .cron(let h, let m, let days, _, _): return "cron(\(h):\(String(format: "%02d", m)) days=\(days.sorted()))"
        case .onCompletion(let id): return "onCompletion(\(id.prefix(8)))"
        }
    }
}

/// Where the job's prompt lands.
enum AgentJobTarget: Equatable {
    /// A brand-new top-level session (visible in the home list).
    case new
    /// Appended as a new turn to an existing session.
    case followUp(sessionId: String)
    /// Re-run an existing session from a given user message.
    case rerun(sessionId: String, messageId: String)
    /// A hidden child session of `parentSessionId` (`parent_session_id` set). `parentToolUseId` is the
    /// `delegate_task` block that spawned it, or nil for a CLI `--target child-of-current`.
    case childOfCurrent(parentSessionId: String, parentToolUseId: String?)

    var isChildOfCurrent: Bool {
        if case .childOfCurrent = self { return true }
        return false
    }

    var parentSessionId: String? {
        if case .childOfCurrent(let parent, _) = self { return parent }
        return nil
    }

    var logLabel: String {
        switch self {
        case .new: return "new"
        case .followUp(let sid): return "followUp(\(sid.prefix(8)))"
        case .rerun(let sid, let mid): return "rerun(\(sid.prefix(8))/\(mid.prefix(8)))"
        case .childOfCurrent(let p, let t): return "childOfCurrent(\(p.prefix(8)) tool=\(t?.prefix(8) ?? "-"))"
        }
    }
}

/// What happens when the job's run finishes.
enum AgentJobThen: Equatable {
    /// Nothing - the producer is awaiting the run in-process (wait-mode `delegate_task`) or nobody cares.
    case none
    /// Inject a structured result message into the parent session through component A. `template` may
    /// contain `{{result}}`; when nil the registry builds the default header + result body.
    case followUpParent(template: String?)
}

enum SubAgentActivity: Int {
    case unread, failed, running

    var title: String {
        switch self {
        case .unread: AppLocalized("Unread result")
        case .failed: AppLocalized("Failed")
        case .running: AppLocalized("Running")
        }
    }
}

enum AgentJobState: String {
    case pending, running, done, cancelled, failed
    /// The wall-clock budget elapsed and the run was cut short.
    case timeout
}

/// One registered job.
@MainActor
final class AgentJob: Identifiable {
    let id: String
    let label: String?
    let origin: AgentJobOrigin
    let trigger: AgentJobTrigger
    let target: AgentJobTarget
    /// The prompt text for prompt-carrying targets (nil for `.rerun`).
    let prompt: String?
    /// Mutable: a wait-mode helper converts to `.followUpParent` when the user sends a follow-up while it
    /// is still running.
    var then: AgentJobThen
    /// User-facing title (helper `tool_title`, scheduled `--label`); shows on the capsule and in the
    /// completion header.
    let title: String

    private(set) var state: AgentJobState = .pending
    private(set) var firedCount = 0
    /// Remaining fires for `.loop(count:)`; nil = unbounded / not a loop.
    var remaining: Int?
    /// Runs dropped with "Skip next run".
    var skippedCount = 0
    /// The Swift task driving the trigger (timer sleep) or awaiting the run.
    var task: Task<Void, Never>?
    /// Identifier of the insurance notification (P2), for cancellation.
    var notifId: String?
    /// The session the run executes in once known (the child session for `.childOfCurrent`, the target
    /// session otherwise).
    var runSessionId: String?
    /// Which model tier actually ran (helper jobs). "pinned" or "inherited" - where this job's model came
    /// from.
    var modelOrigin: String?
    /// Display name of the sub agent definition this job runs under.
    var subAgentName: String?
    /// Course corrections that were queued but never read, because the run ended first.
    var missedSteers: [String] = []
    /// True when this job is a resumed run of a sub agent that was interrupted.
    var wasResumed = false
    /// tier / resolved / effective model of a child job.
    var modelIdentity: HelperModelIdentity?
    /// `psyche-scheduled disable`: an armed job that must not fire.
    var isEnabled = true
    /// Next planned fire for timer triggers; nil for event triggers.
    var nextFireAt: Date?
    /// A fire of this job has been claimed and has not returned yet.
    var fireInFlight = false
    /// The cron slot the current fire consumes.
    var firingSlot: Date?
    /// `--model <entry_id>` override for `.new` targets.
    var modelEntryId: String?
    /// `--command` / `--tool-args`: a tool call run as the first step of every fire, so the model only has
    /// to read its output. nil for every job without the flag - those fire exactly as before.
    var presetToolCall: ScheduledPresetToolCall?
    /// The conversation this job was CREATED from - distinct from `target.parentSessionId`, which only
    /// exists for `.childOfCurrent` and means "the parent of the child session".
    var creatorSessionId: String?
    /// `--thinking off|low|medium|high|xhigh`.
    var thinkingLevel: ThinkingLevel?
    /// Producer hook run by `finish` before `then` (background helpers use it to write the final JSON into
    /// the parent's tool block).
    var completionHook: ((AgentJob) -> Void)?
    /// "none" | "frequent" (every 15s when something changed) | "moderate" (every 60s).
    var progressLevel: String = "none"
    /// The reporter task; cancelled with the job.
    var progressTask: Task<Void, Never>?
    /// The queued (not yet consumed) progress prompt in the parent, so a newer report replaces it instead
    /// of stacking up while the parent is busy.
    var pendingProgressPromptId: UUID?
    /// Signature of the last report sent (frequent mode skips unchanged ones).
    var lastProgressSignature: String?
    /// "Tools · turns · tokens" line maintained by the producer; appended to progress reports and to the
    /// completion header.
    var summaryLine: String?
    /// Session the most recent fire landed in / last fire outcome.
    private(set) var lastFireOk: Bool?
    let createdAt = Date()
    private(set) var startedAt: Date?
    private(set) var finishedAt: Date?
    /// Final result text (last assistant message), filled by `finish`.
    private(set) var resultText: String?

    fileprivate init(id: String, label: String?, title: String, origin: AgentJobOrigin,
                     trigger: AgentJobTrigger, target: AgentJobTarget, prompt: String?, then: AgentJobThen) {
        self.id = id
        self.label = label
        self.title = title
        self.origin = origin
        self.trigger = trigger
        self.target = target
        self.prompt = prompt
        self.then = then
        if case .loop(_, let count) = trigger { self.remaining = count }
    }

    fileprivate func markRunning(sessionId: String?) {
        state = .running
        startedAt = startedAt ?? Date()
        firedCount += 1
        if let sessionId { runSessionId = sessionId }
        if let r = remaining { remaining = max(0, r - 1) }
        appendFireLog(sessionId: sessionId, ok: nil)
    }

    fileprivate func recordFire(sessionId: String?, ok: Bool) {
        firedCount += 1
        lastFireOk = ok
        if let sessionId { runSessionId = sessionId }
        if let r = remaining { remaining = max(0, r - 1) }
        startedAt = startedAt ?? Date()
        appendFireLog(sessionId: sessionId, ok: ok)
    }

    /// One entry per fire, for the task's detail page.
    struct FireLogEntry: Equatable {
        let index: Int
        let at: Date
        let sessionId: String?
        /// nil = handed to a child run whose outcome is not known yet.
        let ok: Bool?
    }
    private(set) var fireLog: [FireLogEntry] = []
    static let fireLogLimit = 500

    private func appendFireLog(sessionId: String?, ok: Bool?) {
        fireLog.append(FireLogEntry(index: firedCount, at: Date(), sessionId: sessionId, ok: ok))
        if fireLog.count > Self.fireLogLimit { fireLog.removeFirst(fireLog.count - Self.fireLogLimit) }
    }

    fileprivate func markFinished(_ final: AgentJobState, result: String?) {
        state = final
        finishedAt = Date()
        resultText = result
        task?.cancel()
        task = nil
        progressTask?.cancel()
        progressTask = nil
    }

    /// Running far past any budget it could have been given.
    var looksStuck: Bool {
        guard state == .running || state == .pending else { return false }
        return Date().timeIntervalSince(startedAt ?? createdAt) > AgentJobRegistry.stuckAfter
    }

    var elapsed: TimeInterval? {
        guard let s = startedAt else { return nil }
        return (finishedAt ?? Date()).timeIntervalSince(s)
    }

    /// Identity and shape, never the title.
    var logLabel: String {
        "job \(id.prefix(8)) origin=\(origin.rawValue) trigger=\(trigger.logLabel) target=\(target.logLabel) state=\(state.rawValue)"
    }
}

@MainActor
final class AgentJobRegistry: ObservableObject {
    static let shared = AgentJobRegistry()

    /// Cap on child-session jobs (sub agents: delegate_task runs and scheduled child-of-current fires)
    /// running at once, PER PARENT conversation (design §4.3; the value lives in `ConcurrencyLimits`).
    static var maxChildJobsPerParent: Int { ConcurrencyLimits.childJobsPerParent }

    /// Delegations that arrived while all slots were busy.
    // BEGIN PerParentQueue
    struct QueuedDelegation {
        let parentSessionId: String
        let args: [String: Any]
        let toolUseId: String
        let queuedAt = Date()
    }

    private(set) var queuedDelegations: [QueuedDelegation] = [] {
        didSet { jobsDidChange() }
    }

    /// Is this tool call still in the queue?
    func childSessionId(forToolUseId toolUseId: String) -> String? {
        jobs.values
            .filter { if case .childOfCurrent(_, let t) = $0.target { return t == toolUseId }; return false }
            .filter { $0.state == .running || $0.state == .pending }
            .compactMap(\.runSessionId).first
    }

    func isQueued(toolUseId: String) -> Bool {
        queuedDelegations.contains { $0.toolUseId == toolUseId }
    }

    /// How many are waiting for a slot in `parent`.
    func queuedCount(parent parentSessionId: String) -> Int {
        queuedDelegations.filter { $0.parentSessionId == parentSessionId }.count
    }

    /// Cap on the backlog, so a model that fires off a dozen delegations in one turn cannot leave a queue
    /// that outlives the user's interest in it.
    static var maxQueuedDelegationsPerParent: Int { ConcurrencyLimits.queuedDelegationsPerParent }

    func enqueueDelegation(_ item: QueuedDelegation) -> Bool {
        let waiting = queuedCount(parent: item.parentSessionId)
        guard waiting < Self.maxQueuedDelegationsPerParent else {
            logger.warning("[Jobs] delegation queue full for parent \(item.parentSessionId.prefix(8)) (\(Self.maxQueuedDelegationsPerParent)) — refusing \(item.toolUseId.prefix(12))")
            return false
        }
        queuedDelegations.append(item)
        logger.info("[Jobs] QUEUED delegation tool=\(item.toolUseId.prefix(12)) parent=\(item.parentSessionId.prefix(8)) depth=\(waiting + 1) total=\(self.queuedDelegations.count)")
        return true
    }
    // END PerParentQueue

    /// Drop anything queued for `parentSessionId` (session deleted, user stop).
    func dropQueuedDelegations(parent parentSessionId: String, reason: String) {
        let before = queuedDelegations.count
        queuedDelegations.removeAll { $0.parentSessionId == parentSessionId }
        if before != queuedDelegations.count {
            logger.info("[Jobs] dropped \(before - self.queuedDelegations.count) queued delegation(s) for \(parentSessionId.prefix(8)) — \(reason)")
        }
    }

    @Published private(set) var jobs: [String: AgentJob] = [:]
    @Published private(set) var subAgentActivities: [String: SubAgentActivity] = [:]
    private var viewedSubAgentJobs: Set<String> = []

    func markSubAgentResultViewed(sessionId: String) {
        guard let job = jobs.values.first(where: {
            $0.runSessionId == sessionId && $0.target.isChildOfCurrent && $0.origin == .tool
        }), job.state == .done || job.state == .failed || job.state == .timeout else { return }
        guard viewedSubAgentJobs.insert(job.id).inserted else { return }
        updateSubAgentActivities()
    }

    private func updateSubAgentActivities() {
        viewedSubAgentJobs.formIntersection(jobs.keys)
        var activities: [String: SubAgentActivity] = [:]
        for job in jobs.values where job.target.isChildOfCurrent && job.origin == .tool {
            guard let sessionId = job.runSessionId else { continue }
            switch job.state {
            case .running:
                activities[sessionId] = .running
            case .failed where !viewedSubAgentJobs.contains(job.id),
                 .timeout where !viewedSubAgentJobs.contains(job.id):
                activities[sessionId] = .failed
            case .done where !viewedSubAgentJobs.contains(job.id) && job.resultText?.isEmpty == false:
                activities[sessionId] = .unread
            default:
                break
            }
        }
        if activities != subAgentActivities { subAgentActivities = activities }
    }
    /// runSessionId → jobId, for closing jobs from the loop-end notification.
    private var jobBySession: [String: String] = [:]
    private var loopEndObserver: Any?
    private var activityObserver: Any?

    private init() {
        loopEndObserver = NotificationCenter.default.addObserver(
            forName: .sessionAgentLoopDidEnd, object: nil, queue: .main
        ) { [weak self] note in
            guard let sid = note.object as? String else { return }
            Task { @MainActor [weak self] in self?.sessionLoopDidEnd(sid) }
        }
        activityObserver = NotificationCenter.default.addObserver(
            forName: .sessionDidUpdate, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.drainIfStalled()
                self?.jobsDidChange()
            }
        }
    }

    // MARK: - Register / query

    @discardableResult
    func register(title: String,
                  label: String? = nil,
                  origin: AgentJobOrigin,
                  trigger: AgentJobTrigger,
                  target: AgentJobTarget,
                  prompt: String?,
                  then: AgentJobThen? = nil) -> AgentJob {
        let resolvedThen: AgentJobThen = then ?? (target.isChildOfCurrent ? .followUpParent(template: nil) : .none)
        let job = AgentJob(id: UUID().uuidString, label: label, title: title, origin: origin,
                           trigger: trigger, target: target, prompt: prompt, then: resolvedThen)
        jobs[job.id] = job
        logger.info("[Jobs] REGISTER \(job.logLabel) then=\(String(describing: resolvedThen))")
        jobsDidChange()
        return job
    }

    func job(id: String) -> AgentJob? { jobs[id] }

    func job(label: String) -> AgentJob? {
        jobs.values
            .filter { $0.label == label && ($0.state == .pending || $0.state == .running) }
            .sorted { $0.createdAt > $1.createdAt }
            .first
    }

    /// A timer fired (schedule jobs): bump counters without changing state.
    func recordFire(_ jobId: String, sessionId: String?, ok: Bool) {
        guard let job = jobs[jobId] else { return }
        job.recordFire(sessionId: sessionId, ok: ok)
        logger.info("[Jobs] FIRED \(job.logLabel) session=\(sessionId?.prefix(8) ?? "nil") ok=\(ok) fired=\(job.firedCount) remaining=\(job.remaining.map(String.init) ?? "∞")")
    }

    /// `psyche-scheduled enable|disable` - re-arms or disarms the trigger.
    func setEnabled(jobId: String, enabled: Bool) {
        guard let job = jobs[jobId] else { return }
        job.isEnabled = enabled
        if enabled {
            ScheduledJobRunner.arm(job)
        } else {
            job.task?.cancel()
            job.task = nil
            job.nextFireAt = nil
            JobInsuranceNotification.cancel(jobId: jobId)
        }
        logger.info("[Jobs] \(enabled ? "ENABLE" : "DISABLE") \(job.logLabel)")
        jobsDidChange()
    }

    /// Drop a job entirely (after cancel).
    func remove(jobId: String) {
        jobs[jobId]?.task?.cancel()
        jobs[jobId] = nil
        JobInsuranceNotification.cancel(jobId: jobId)
        jobsDidChange()
    }

    /// CLI / RPC projection of a job - field names match Android's `taskJson` where the concept exists
    /// there.
    func jobDict(_ job: AgentJob) -> [String: Any] {
        var d: [String: Any] = [
            "id": job.id,
            "label": job.label ?? NSNull(),
            "title": job.title,
            "origin": job.origin.rawValue,
            "trigger": job.trigger.logLabel,
            "target": job.target.logLabel,
            "state": job.state.rawValue,
            "enabled": job.isEnabled,
            "firedCount": job.firedCount,
            "remaining": job.remaining ?? NSNull(),
            "createdAt": ScheduledJobRunner.iso(job.createdAt),
        ]
        if let n = job.nextFireAt { d["nextFireAt"] = ScheduledJobRunner.iso(n) }
        if let s = job.runSessionId { d["sessionId"] = s }
        if let p = job.target.parentSessionId { d["parentSessionId"] = p }
        if let t = job.modelOrigin { d["modelOrigin"] = t }
        if let lvl = job.thinkingLevel { d["thinking"] = lvl.rawValue }
        if let c = job.creatorSessionId { d["creatorSessionId"] = c }
        if let id = job.modelIdentity { d["modelIdentity"] = id.payload() }
        if let ok = job.lastFireOk { d["lastFireOk"] = ok }
        if let p = job.prompt { d["prompt"] = String(p.prefix(200)) }
        if let preset = job.presetToolCall { d["prefillTool"] = preset.summary }
        return d
    }

    /// Every job, newest first.
    func list() -> [AgentJob] {
        jobs.values.sorted { $0.createdAt > $1.createdAt }
    }

    /// Running/pending child-session jobs of `parent` - the capsule's data.
    func activeChildren(parent parentSessionId: String) -> [AgentJob] {
        jobs.values.filter {
            $0.target.parentSessionId == parentSessionId && ($0.state == .running || $0.state == .pending)
        }.sorted { $0.createdAt < $1.createdAt }
    }

    /// True while `parent` still has a sub agent working.
    var parentsWithActiveChildren: Set<String> {
        var out = Set(queuedDelegations.map(\.parentSessionId))
        for job in jobs.values where job.state == .running || job.state == .pending {
            guard !job.looksStuck, let parent = job.target.parentSessionId else { continue }
            out.insert(parent)
        }
        return out
    }

    func hasActiveChildren(parent parentSessionId: String) -> Bool {
        if queuedCount(parent: parentSessionId) > 0 { return true }
        return jobs.values.contains {
            $0.target.parentSessionId == parentSessionId
                && ($0.state == .running || $0.state == .pending)
                && !$0.looksStuck
        }
    }

    /// Belt and braces for the composer: a job that has outlived the largest budget any delegation can ask
    /// for, plus the wrap-up grace and a wide margin, is treated as no longer active for UI purposes.
    static let stuckAfter: TimeInterval =
        TimeInterval(AIChatViewModel.helperMaxMinutes * 60) + AIChatViewModel.helperWrapUpGraceSeconds + 300

    // BEGIN PerParentAdmission
    /// Child jobs running across every parent - diagnostics only; admission is per parent.
    var runningChildJobCount: Int {
        jobs.values.filter { $0.target.isChildOfCurrent && $0.state == .running }.count
    }

    /// Child jobs running for one parent.
    func runningChildJobCount(parent parentSessionId: String) -> Int {
        jobs.values.filter { $0.target.parentSessionId == parentSessionId && $0.state == .running }.count
    }

    /// Starts that have been admitted but are not `.running` yet, keyed by a caller token (the delegation's
    /// tool_use id, or `sched:<jobId>` for a scheduled fire) -> parent session id.
    private(set) var childStartReservations: [String: String] = [:]

    func reserveChildStart(key: String, parent parentSessionId: String) {
        childStartReservations[key] = parentSessionId
    }

    /// Release a reservation; a freed reservation may let a queued delegation start, so the queue is
    /// drained after it.
    func releaseChildStart(key: String) {
        guard childStartReservations.removeValue(forKey: key) != nil else { return }
        drainQueuedDelegations()
    }

    /// Free child slots of `parent`, not counting the reservation `key` holds (the caller's own, when it is
    /// the start that reservation was made for).
    func freeChildSlots(parent parentSessionId: String, excludingReservation key: String? = nil) -> Int {
        let reserved = childStartReservations.filter { $0.value == parentSessionId && $0.key != key }.count
        return Self.maxChildJobsPerParent - runningChildJobCount(parent: parentSessionId) - reserved
    }

    func canStartChildJob(parent parentSessionId: String, excludingReservation key: String? = nil) -> Bool {
        freeChildSlots(parent: parentSessionId, excludingReservation: key) > 0
    }
    // END PerParentAdmission

    // MARK: - Lifecycle

    /// The producer has started the run (loop launched in `sessionId`).
    func markRunning(_ jobId: String, sessionId: String?) {
        guard let job = jobs[jobId] else { return }
        job.markRunning(sessionId: sessionId)
        if let sid = sessionId { jobBySession[sid] = jobId }
        logger.info("[Jobs] RUNNING \(job.logLabel) session=\(sessionId?.prefix(8) ?? "nil") fired=\(job.firedCount)")
        jobsDidChange()
    }

    /// Close a job with its final state.
    func finish(_ jobId: String, state final: AgentJobState, result: String?,
                keepIfChildRunning: Bool = false) {
        guard let job = jobs[jobId], job.state == .running || job.state == .pending else { return }
        if keepIfChildRunning, job.state == .running, let sid = job.runSessionId,
           ViewModelCache.shared.get(for: sid)?.isProcessing == true {
            logger.info("[Jobs] finish deferred — child \(sid.prefix(8)) still running for \(job.id.prefix(8))")
            return
        }
        if let sid = job.runSessionId, let child = ViewModelCache.shared.get(for: sid),
           !child.pendingSteerMessages.isEmpty {
            let missed = child.pendingSteerMessages
            child.pendingSteerMessages.removeAll()
            job.missedSteers = missed
            logger.info("[Jobs] \(job.id.prefix(8)) finished with \(missed.count) unconsumed steer(s)")
        }
        PerfProbe.subAgentEnd(job: job.id, agent: job.subAgentName,
                              outcome: final.rawValue, started: job.startedAt)
        job.markFinished(final, result: result)
        if let sid = job.runSessionId, let vm = ViewModelCache.shared.get(for: sid) {
            job.modelIdentity?.merge(vm.lastEffectiveModel)
        }
        if let sid = job.runSessionId { jobBySession[sid] = nil }
        JobInsuranceNotification.cancel(jobId: jobId)
        logger.info("[Jobs] FINISH \(job.logLabel) elapsed=\(Int(job.elapsed ?? 0))s result=\(result?.count ?? 0)ch")
        if job.target.isChildOfCurrent, let sid = job.runSessionId,
           let vm = ViewModelCache.shared.get(for: sid) {
            vm.browserTabPool.releaseTabs(owner: sid)
        }
        job.completionHook?(job)
        job.completionHook = nil
        runThen(for: job)
        let dependents = jobs.values.filter { dep in
            guard dep.state == .pending, case .onCompletion(let of) = dep.trigger else { return false }
            return of == jobId
        }.map(\.id)
        if !dependents.isEmpty {
            logger.info("[Jobs] onCompletion dependents \(dependents.map { $0.prefix(8) }) armed by \(jobId.prefix(8)) — producer runs them")
        }
        NotificationCenter.default.post(name: .agentJobDidFinish, object: jobId,
                                        userInfo: ["state": final.rawValue, "dependentJobIds": dependents])
        drainQueuedDelegations()
        // Terminal jobs stay listable until the parent is gone; a loop job
        // with fires left is re-armed by its producer, not here.
        jobsDidChange()
    }

    /// Start queued delegations while slots are free.
    // BEGIN PerParentDrain
    func drainIfStalled() {
        guard queuedDelegations.contains(where: { canStartChildJob(parent: $0.parentSessionId) }) else { return }
        logger.warning("[Jobs] queue stalled with a free slot (\(self.queuedDelegations.count) waiting) — draining")
        drainQueuedDelegations()
    }

    /// Start every queued delegation whose parent has a free slot, oldest first.
    func drainQueuedDelegations() {
        var remaining: [QueuedDelegation] = []
        var started: [(QueuedDelegation, AIChatViewModel)] = []
        for item in queuedDelegations {
            guard canStartChildJob(parent: item.parentSessionId) else {
                remaining.append(item)
                continue
            }
            guard let parent = ViewModelCache.shared.get(for: item.parentSessionId) else {
                logger.warning("[Jobs] queued delegation dropped — parent \(item.parentSessionId.prefix(8)) is gone")
                continue
            }
            reserveChildStart(key: item.toolUseId, parent: item.parentSessionId)
            started.append((item, parent))
        }
        guard !started.isEmpty || remaining.count != queuedDelegations.count else { return }
        queuedDelegations = remaining
        for (item, parent) in started {
            var args = item.args
            args["wait"] = false
            logger.info("[Jobs] STARTING queued delegation tool=\(item.toolUseId.prefix(12)) parent=\(item.parentSessionId.prefix(8)) waited=\(Int(Date().timeIntervalSince(item.queuedAt)))s")
            Task { @MainActor in
                defer { self.releaseChildStart(key: item.toolUseId) }
                guard await ChatStore.shared.sessionExists(id: item.parentSessionId) else {
                    logger.warning("[Jobs] queued delegation dropped — session \(item.parentSessionId.prefix(8)) no longer exists")
                    return
                }
                _ = await parent.executeDelegateTaskQueued(args: args, toolUseId: item.toolUseId)
            }
        }
    }
    // END PerParentDrain

    /// Cancel one job (by id) - cancels its task and, for a running child session, the child's loop. -
    /// `silent`: skip the parent callback.
    func cancel(jobId: String, reason: String, silent: Bool = false) {
        guard let job = jobs[jobId], job.state == .running || job.state == .pending else { return }
        logger.info("[Jobs] CANCEL \(job.logLabel) reason=\(reason)\(silent ? " (silent)" : "")")
        if job.state == .running, let sid = job.runSessionId,
           let vm = ViewModelCache.shared.get(for: sid), vm.isProcessing {
            vm.cancel()
        }
        if silent { job.then = AgentJobThen.none }
        finish(jobId, state: .cancelled, result: nil)
    }

    // MARK: - Scheduled jobs owned by a session

    /// Scheduled jobs created from `sessionId` that will still fire again.
    func liveScheduledJobs(createdBy sessionId: String) -> [AgentJob] {
        jobs.values.filter {
            $0.creatorSessionId == sessionId
                && $0.trigger != .immediate
                && ($0.state == .pending || $0.state == .running)
                && $0.isEnabled
        }.sorted { $0.createdAt < $1.createdAt }
    }

    func hasLiveScheduledJobs(createdBy sessionId: String) -> Bool {
        !liveScheduledJobs(createdBy: sessionId).isEmpty
    }

    /// Conversations a scheduled job keeps ACTIVE between its fires: they are not finished, they are
    /// waiting to be woken.
    // BEGIN sessionsKeptActiveBySchedule
    /// The conversation `job` keeps active, or nil - THE rule, used for both the tracker's
    /// `scheduledSessions` and the chat banner's jobs (), so the two can never disagree.
    func sessionKeptActive(by job: AgentJob) -> String? {
        guard job.isEnabled, job.state == .pending || job.state == .running,
              case .followUp(let sid) = job.target, job.creatorSessionId == sid else { return nil }
        switch job.trigger {
        case .immediate:
            return nil
        case .onCompletion(let upstreamId):
            guard let up = jobs[upstreamId], up.state == .pending || up.state == .running else { return nil }
        case .once, .loop, .cron:
            break
        }
        return sid
    }

    var sessionsKeptActiveBySchedule: Set<String> {
        Set(jobs.values.compactMap { sessionKeptActive(by: $0) })
    }
    // END sessionsKeptActiveBySchedule

    /// Push the job-derived active sessions to the tracker.
    func jobsDidChange() {
        updateSubAgentActivities()
        SessionActivityTracker.shared.setJobSessions(scheduled: sessionsKeptActiveBySchedule,
                                                     delegating: parentsWithActiveChildren)
        let byChat = activeScheduleJobIdsByChat
        if byChat != activeScheduleJobIdsBySession { activeScheduleJobIdsBySession = byChat }
    }

    /// The jobs keeping each conversation active (`sessionKeptActive(by:)` - the very jobs behind
    /// `scheduledSessions`), grouped by that conversation.
    @Published private(set) var activeScheduleJobIdsBySession: [String: Set<String>] = [:]

    private var activeScheduleJobIdsByChat: [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for job in jobs.values {
            if let sid = sessionKeptActive(by: job) { out[sid, default: []].insert(job.id) }
        }
        return out
    }

    /// Is this specific job a timer that will still fire?
    func isLiveScheduled(jobId: String) -> Bool {
        guard let job = jobs[jobId] else { return false }
        return job.trigger != .immediate
            && (job.state == .pending || job.state == .running)
            && job.isEnabled
    }

    /// Cancel every still-live scheduled job this session created.
    @discardableResult
    func cancelScheduled(createdBy sessionId: String, reason: String, silent: Bool = false) -> Int {
        let live = liveScheduledJobs(createdBy: sessionId)
        for job in live { cancel(jobId: job.id, reason: reason, silent: silent) }
        if !live.isEmpty {
            logger.info("[Jobs] cancelled \(live.count) scheduled job(s) created by \(sessionId.prefix(8)): \(reason)")
        }
        return live.count
    }

    func cancel(label: String, reason: String) {
        for job in jobs.values where job.label == label { cancel(jobId: job.id, reason: reason) }
    }

    /// Cascade: the parent session stopped or was deleted.
    func cancelAll(parent parentSessionId: String, reason: String, silent: Bool = false) {
        for job in activeChildren(parent: parentSessionId) {
            cancel(jobId: job.id, reason: reason, silent: silent)
        }
    }

    /// Which sessions a card's Stop must reach.
    static func siblingSessions(ofChild stopped: String,
                                children: [(child: String, parent: String)]) -> [String] {
        guard let parent = children.first(where: { $0.child == stopped })?.parent else {
            return [stopped]
        }
        return children.filter { $0.parent == parent }.map(\.child)
    }

    /// The parent session that `childSessionId` was delegated from, if a live job still knows about it.
    func parentSession(ofChild childSessionId: String) -> String? {
        for job in jobs.values where job.runSessionId == childSessionId {
            if let parent = job.target.parentSessionId { return parent }
        }
        return nil
    }

    /// The user's Stop on a sub agent, from its card in the parent OR its own page.
    @discardableResult
    func stopSubAgentByUser(childSessionId: String, reason: String) -> Int {
        if let parent = parentSession(ofChild: childSessionId),
           let parentVM = ViewModelCache.shared.get(for: parent) {
            parentVM.muteDelegationResults(reason: reason)
        }
        return cancelSiblings(ofChild: childSessionId, reason: reason)
    }

    /// Stop every sub agent of the turn that `childSessionId` belongs to, not just that one child.
    @discardableResult
    func cancelSiblings(ofChild childSessionId: String, reason: String) -> Int {
        let live: [(child: String, parent: String)] = jobs.values.compactMap { job in
            guard job.state == .running || job.state == .pending,
                  let child = job.runSessionId,
                  let parent = job.target.parentSessionId else { return nil }
            return (child: child, parent: parent)
        }
        let targets = Set(Self.siblingSessions(ofChild: childSessionId, children: live))
        guard let parent = parentSession(ofChild: childSessionId) else {
            return cancelAll(session: childSessionId, reason: reason, silent: true) ? 1 : 0
        }
        logger.info("[Jobs] STOP SIBLINGS parent=\(parent.prefix(8)) via child=\(childSessionId.prefix(8)) targets=\(targets.count) — \(reason)")
        dropQueuedDelegations(parent: parent, reason: reason)
        var cancelled = 0
        for job in activeChildren(parent: parent) where targets.contains(job.runSessionId ?? "") {
            cancel(jobId: job.id, reason: reason, silent: true)
            cancelled += 1
        }
        return cancelled
    }

    /// The job whose child session IS `sessionId` (the session being deleted directly, e.g. a child row
    /// removed by an iCloud tombstone).
    @discardableResult
    func cancelAll(session sessionId: String, reason: String, silent: Bool = false) -> Bool {
        var found = false
        for job in jobs.values where job.runSessionId == sessionId && (job.state == .running || job.state == .pending) {
            cancel(jobId: job.id, reason: reason, silent: silent)
            found = true
        }
        return found
    }

    /// Drop terminal jobs so the map does not grow without bound.
    func pruneFinished(olderThan age: TimeInterval = 3600) {
        let cutoff = Date().addingTimeInterval(-age)
        for (id, job) in jobs where job.state != .running && job.state != .pending {
            if (job.finishedAt ?? job.createdAt) < cutoff { jobs[id] = nil }
        }
        jobsDidChange()
    }

    // MARK: - Loop end → job end

    private func sessionLoopDidEnd(_ sessionId: String) {
        guard let jobId = jobBySession[sessionId], let job = jobs[jobId], job.state == .running else { return }
        Task { @MainActor [weak self] in
            let text = await Self.lastAssistantText(sessionId: sessionId)
            guard let self, let job = self.jobs[jobId], job.state == .running else { return }
            let vm = ViewModelCache.shared.get(for: sessionId)
            let cancelled = vm?.userDidCancel ?? false
            let state: AgentJobState = vm?.helperStoppedForTimeout == true ? .timeout
                : (cancelled ? .cancelled : .done)
            self.finish(jobId, state: state, result: text)
        }
    }

    /// Last assistant text from the DB - the flushed truth, not the vm's in-memory list (same reasoning as
    /// Android's HeadlessChatRunner).
    static func lastAssistantText(sessionId: String) async -> String? {
        let raws = await ChatStore.shared.loadMessages(sessionId: sessionId)
        func text(of raw: RawMessage) -> String {
            raw.parts.compactMap { part -> String? in
                if case .text(let t) = part { return t }
                return nil
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let assistants = raws.filter { $0.role == .assistant }
        guard let last = assistants.last else { return nil }
        let final = text(of: last)
        if !final.isEmpty { return final }
        guard let earlier = assistants.dropLast().reversed().map(text(of:)).first(where: { !$0.isEmpty }) else { return nil }
        return noFinalAnswerLabel + "\n" + earlier
    }

    /// The label `lastAssistantText` puts in front of an earlier line when the run left no final answer.
    nonisolated static let noFinalAnswerLabel =
        "(The agent did not write a final answer; this is its last message before the run ended.)"

    // MARK: - then

    private func runThen(for job: AgentJob) {
        switch job.then {
        case .none:
            if let sid = job.runSessionId,
               let t = SubAgentTerminationStore.shared.record(for: sid),
               t.jobId == job.id, t.delivery == .pending {
                SubAgentTerminationStore.shared.setDelivery(
                    sessionId: sid, .failed, detail: "withheld: the user stopped the parent's agents")
            }
            return
        case .followUpParent(let template):
            guard let parent = job.target.parentSessionId else { return }
            let termination = job.runSessionId
                .flatMap { SubAgentTerminationStore.shared.record(for: $0) }
                .flatMap { $0.jobId == job.id ? $0 : nil }
            let childSid = termination?.sessionId
            let result: String = {
                let r = job.resultText ?? ""
                if let termination, termination.isTerminal {
                    return AIChatViewModel.helperResultText(r, termination: termination)
                }
                return r.isEmpty ? AIChatViewModel.emptyResultNote(status: job.state.rawValue) : r
            }()
            let text: String
            if let template, !template.isEmpty {
                text = template.replacingOccurrences(of: "{{result}}", with: result)
            } else {
                text = Self.completionCallback(for: job, result: result).xml
            }
            let payload = text
            Task { @MainActor in
                guard await ChatStore.shared.sessionExists(id: parent) else {
                    logger.warning("[Jobs] then.followUpParent \(job.id.prefix(8)) dropped — parent \(parent.prefix(8)) no longer exists")
                    if let childSid {
                        SubAgentTerminationStore.shared.setDelivery(sessionId: childSid, .failed, detail: "parent session no longer exists")
                    }
                    return
                }
                let (vm, fresh) = ViewModelCache.shared.getOrCreate(for: parent)
                if fresh { await vm.loadSession() }
                guard !vm.delegationResultsAreMuted else {
                    logger.info("[Jobs] then.followUpParent \(job.id.prefix(8)) dropped — parent \(parent.prefix(8)) was stopped by the user")
                    if let childSid {
                        SubAgentTerminationStore.shared.setDelivery(sessionId: childSid, .failed, detail: "parent was stopped by the user")
                    }
                    return
                }
                let outcome = vm.submitProgrammaticPrompt(payload, origin: .job(jobId: job.id), silent: true)
                if let childSid {
                    switch outcome {
                    case .sent: SubAgentTerminationStore.shared.setDelivery(sessionId: childSid, .delivered)
                    case .queued: SubAgentTerminationStore.shared.setDelivery(sessionId: childSid, .queued,
                                                                             detail: "waiting behind the parent's running turn")
                    case .rejected(let reason): SubAgentTerminationStore.shared.setDelivery(sessionId: childSid, .failed, detail: reason)
                    }
                }
                logger.info("[Jobs] then.followUpParent \(job.id.prefix(8)) → parent \(parent.prefix(8)) outcome=\(String(describing: outcome))")
            }
        }
    }

    /// One sentence about the OTHER sub agents of `parentSessionId`, or nil when this one is alone.
    static func siblingSummary(parentSessionId: String, excluding jobId: String) -> String? {
        var running = 0, queued = 0
        for j in AgentJobRegistry.shared.jobs.values
        where j.id != jobId && j.target.parentSessionId == parentSessionId {
            switch j.state {
            case .running: running += 1
            case .pending: queued += 1
            default: break
            }
        }
        queued += AgentJobRegistry.shared.queuedCount(parent: parentSessionId)

        var interrupted = 0
        if let vm = ViewModelCache.shared.get(for: parentSessionId) {
            for msg in vm.messages {
                for b in msg.blocks {
                    guard case .delegateTool = b.kind else { continue }
                    guard let obj = AIChatViewModel.parseDelegateResult(b.content),
                          (obj["status"] as? String) == "running",
                          let child = obj["child_session_id"] as? String else { continue }
                    let alive = AgentJobRegistry.shared.jobs.values.contains {
                        $0.runSessionId == child && ($0.state == .running || $0.state == .pending)
                    }
                    if !alive { interrupted += 1 }
                }
            }
        }

        var parts: [String] = []
        if running > 0 { parts.append("\(running) still running") }
        if queued > 0 { parts.append("\(queued) queued") }
        if interrupted > 0 {
            parts.append("\(interrupted) interrupted (the app was restarted; resume with action=resume, or leave them)")
        }
        guard !parts.isEmpty else { return nil }
        return "Other sub agents in this conversation: " + parts.joined(separator: ", ") + "."
    }

    static func completionCallback(for job: AgentJob, result: String) -> AgentCallback {
        AgentCallback(kind: .finished,
                      jobId: job.id,
                      childSessionId: job.runSessionId,
                      title: job.title,
                      status: job.state.rawValue,
                      tier: job.modelOrigin,
                      elapsed: Self.elapsedClock(job.elapsed),
                      tool: nil, activity: nil, turn: nil,
                      summary: job.summaryLine.flatMap { $0.hasPrefix("Summary: ") ? String($0.dropFirst(9)) : $0 },
                      body: result,
                      siblings: job.target.parentSessionId.flatMap {
                          siblingSummary(parentSessionId: $0, excluding: job.id)
                      },
                      modelIdentity: job.modelIdentity,
                      agent: job.subAgentName)
    }

    static func elapsedClock(_ e: TimeInterval?) -> String? {
        guard let e else { return nil }
        let s = Int(e)
        return s >= 60 ? "\(s / 60)m\(String(format: "%02d", s % 60))s" : "\(s)s"
    }

}

extension AgentJobRegistry {
    /// The one place that spells the child-session title prefix.
    nonisolated static func childSessionTitle(_ title: String, subAgentName: String? = nil) -> String {
        if let name = subAgentName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return "\(AppLocalized("Agent")) · \(name) · \(title)"
        }
        return "\(AppLocalized("Agent")) · \(title)"
    }

    /// Strip the (current-locale or legacy) prefix back off a stored title.
    nonisolated static func stripChildSessionTitlePrefix(_ title: String) -> String {
        var t = title
        for prefix in ["\(AppLocalized("Agent")) · ", "Agent · ", "Helper · "] where t.hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
        }
        return t
    }
}

extension Notification.Name {
    /// Posted ONCE by `AgentJobRegistry.finish`.
    static let agentJobDidFinish = Notification.Name("agentJobDidFinish")
}

private let logger = AppLogger(category: "AgentJobRegistry")
