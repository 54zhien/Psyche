//
//  BotHandoffCoordinator.swift
//  Psyche - Live Bot-to-Bot Call & Return Coordinator (Agent/Bots)
//
//  Drives recipient Bots via `BotRuntimeRegistry.shared`, persists lifecycle
//  state into `ChatStore` (`bot_handoffs`), and automatically resumes the
//  requesting Bot when awaited teammates settle or ask a question.
//

import Combine
import Foundation

extension Notification.Name {
    static let botHandoffsDidChange = Notification.Name("PsycheBotHandoffsDidChange")
}

/// Expiry policy applied by the adaptive handoff tick (upstream `runtime.ts`
/// defaults: queue 24h, input wait infinite unless configured, stall 4h).
struct BotHandoffTickPolicy: Equatable, Sendable {
    /// A queued handoff that never started (or a resume never delivered) fails
    /// as expired after this window. `0` disables queue expiry.
    var queueExpiry: TimeInterval = 24 * 60 * 60
    /// A `needs_input` child whose person never answered expires after this
    /// window. `nil` (upstream default: infinite) waits however long it takes.
    var inputExpiry: TimeInterval? = nil
    /// Grace before an orphaned `.running` handoff (no in-flight task, no
    /// active runtime turn, e.g. after the app was killed mid-turn) is failed
    /// as interrupted. `0` checks immediately.
    var orphanGrace: TimeInterval = 5
    /// Grace before a stalled `.running` handoff fails. Currently only orphan
    /// detection is applied; kept for parity with upstream turnStallMs.
    var turnStall: TimeInterval = 20 * 60

    init(
        queueExpiry: TimeInterval = 24 * 60 * 60,
        inputExpiry: TimeInterval? = nil,
        orphanGrace: TimeInterval = 5,
        turnStall: TimeInterval = 20 * 60
    ) {
        self.queueExpiry = queueExpiry
        self.inputExpiry = inputExpiry
        self.orphanGrace = orphanGrace
        self.turnStall = turnStall
    }
}

@MainActor
final class BotHandoffCoordinator: ObservableObject {
    static let shared = BotHandoffCoordinator()

    @Published private(set) var changeRevision: Int = 0

    /// Tracks the currently running handoff ID per Bot session ID so multi-hop
    /// `coordinate_bots` calls link onto the active parent assignment.
    private(set) var activeHandoffIdBySession: [String: String] = [:]
    private var runningTasks: [String: Task<Void, Never>] = [:]
    /// Parents currently being resumed by `maybeResumeParent`, so a concurrent
    /// tick does not compose a second resume for the same parent.
    private var resumingParentIds: Set<String> = []
    private var tickRunner: BotHandoffTickRunner?
    private var tickPolicy = BotHandoffTickPolicy()

    private init() {}

    private func notifyHandoffsChanged() {
        changeRevision &+= 1
        NotificationCenter.default.post(name: .botHandoffsDidChange, object: self)
    }

    private func persistHandoff(_ record: BotHandoffRecord) async {
        await ChatStore.shared.upsertHandoff(record)
        notifyHandoffsChanged()
    }

    private func resolveBot(_ id: String) async -> BotProfile? {
        if let cached = BotStore.shared.bot(id: id) { return cached }
        return await ChatStore.shared.getBot(id)
    }

    // MARK: - Adaptive Tick Driver (handoff-ticks.ts / runtime.ts)

    /// Starts the adaptive tick loop if needed, or kicks it so the next tick
    /// re-evaluates pace after a handoff changed state. Safe to call at any
    /// lifecycle point; a lone idle tick stops itself (`idleStopAfter == 0`).
    func ensureTicking(now: TimeInterval? = nil) async {
        if tickRunner == nil {
            tickRunner = makeTickRunner()
        }
        guard let runner = tickRunner else { return }
        let state = await runner.currentState()
        if state.isRunning {
            await runner.kick()
        } else {
            await runner.start(now: now)
        }
    }

    /// Explicit start hook for the app lifecycle / tests.
    func startTicking(now: TimeInterval? = nil) async {
        await ensureTicking(now: now)
    }

    func stopTicking() async {
        await tickRunner?.stop()
    }

    /// Background: the tick loop keeps running on the platform's background
    /// execution budget (pass the remaining time when known).
    func handleAppDidEnterBackground(now: TimeInterval? = nil) async {
        await tickRunner?.enterBackground(now: now)
    }

    /// Foreground: lift background throttling; the loop resumes its pace on
    /// the next tick (call `ensureTicking()` if the app may have been killed).
    func handleAppWillEnterForeground() async {
        await tickRunner?.enterForeground()
    }

    /// Test seam: the expiry policy applied by the tick.
    func configureTickPolicy(_ policy: BotHandoffTickPolicy) {
        tickPolicy = policy
    }

    func currentTickState() async -> BotHandoffTickState? {
        await tickRunner?.currentState()
    }

    private func makeTickRunner() -> BotHandoffTickRunner {
        BotHandoffTickRunner(
            clock: .live,
            budget: BotHandoffTickBudget(),
            loadActive: {
                await ChatStore.shared.listActiveHandoffs()
            },
            advance: { [weak self] records, now, budget in
                guard let self else { return BotHandoffTickAdvanceResult() }
                return await self.advanceHandoffTick(records: records, now: now, budget: budget)
            }
        )
    }

    private func kickTickingIfActive() async {
        await tickRunner?.kick()
    }

    private func tickPriority(_ status: BotHandoffStatus) -> Int {
        switch status {
        case .queued, .resume:
            return 0
        case .waiting:
            return 1
        case .needsInput:
            return 2
        case .running:
            return 3
        case .completed, .failed, .cancelled:
            return 4
        }
    }

    /// One tick step: advances queued work, rechecks waiting parents, expires
    /// abandoned handoffs, and reports what it did. Bounded by
    /// `budget.maxActionsPerTick` so a ticked turn never runslides forever.
    private func advanceHandoffTick(
        records: [BotHandoffRecord],
        now: TimeInterval,
        budget: BotHandoffTickBudget
    ) async -> BotHandoffTickAdvanceResult {
        var result = BotHandoffTickAdvanceResult()
        let actionLimit = max(0, budget.maxActionsPerTick)
        var actions = 0

        let ordered = records.sorted { lhs, rhs in
            let lp = tickPriority(lhs.status)
            let rp = tickPriority(rhs.status)
            if lp != rp { return lp < rp }
            if lhs.lastActivityAt != rhs.lastActivityAt {
                return lhs.lastActivityAt < rhs.lastActivityAt
            }
            return lhs.id < rhs.id
        }

        for snapshot in ordered {
            if actions >= actionLimit { break }
            guard let record = await ChatStore.shared.getHandoff(snapshot.id),
                  !record.status.isTerminal else {
                continue
            }

            if record.status == .queued || record.status == .resume {
                if let detail = queueExpiryDetail(for: record, now: now) {
                    await expireHandoff(record, detail: detail, outcome: .expired, now: now)
                    result.expired += 1
                    result.advanced += 1
                    actions += 1
                    continue
                }
                if let refusal = await handoffAccessRefusal(for: record) {
                    await expireHandoff(record, detail: refusal, outcome: .refused, now: now)
                    result.expired += 1
                    result.advanced += 1
                    actions += 1
                    continue
                }
                if runningTasks[record.id] != nil
                    || activeHandoffIdBySession[record.assigneeThreadId] == record.id {
                    result.skipped += 1
                    continue
                }
                guard let targetBot = await resolveBot(record.assigneeBotId),
                      let requesterBot = await resolveBot(record.requesterBotId) else {
                    result.skipped += 1
                    continue
                }
                var toDispatch = record
                if toDispatch.status == .resume {
                    toDispatch.status = .queued
                    toDispatch.lastActivityAt = now
                    await persistHandoff(toDispatch)
                    result.resumed += 1
                } else {
                    result.advanced += 1
                }
                scheduleDispatch(toDispatch, targetBot: targetBot, requesterBot: requesterBot)
                actions += 1
                continue
            }

            switch record.status {
            case .running:
                if runningTasks[record.id] != nil
                    || activeHandoffIdBySession[record.assigneeThreadId] == record.id {
                    result.skipped += 1
                    continue
                }
                if await isAssigneeRuntimeRunning(record) {
                    result.skipped += 1
                    continue
                }
                if let detail = orphanDetail(for: record, now: now) {
                    await expireHandoff(record, detail: detail, outcome: .interrupted, now: now)
                    result.expired += 1
                    actions += 1
                } else {
                    result.skipped += 1
                }

            case .waiting:
                guard record.reply == .resume,
                      runningTasks[record.id] == nil,
                      !resumingParentIds.contains(record.id),
                      activeHandoffIdBySession[record.assigneeThreadId] != record.id else {
                    result.skipped += 1
                    continue
                }
                let children = await ChatStore.shared.listChildHandoffs(parentId: record.id)
                let allSettled = BotHandoffLedger.allAwaitedChildrenSettled(of: record.id, in: children)
                if allSettled {
                    let settledChild = children.first {
                        $0.reply == .resume && $0.status.isTerminal
                    }
                    if let settledChild {
                        let hasUnreported = children.contains {
                            $0.reply == .resume && $0.status.isTerminal && $0.reportedAt == nil
                        }
                        if !hasUnreported {
                            // The app may have been interrupted after the children
                            // were marked reported but before the parent resumed.
                            // Clear the markers so `maybeResumeParent` rebuilds the
                            // resume report instead of returning early forever.
                            for var child in children where child.reply == .resume
                                && child.status.isTerminal
                                && child.reportedAt != nil {
                                child.reportedAt = nil
                                await persistHandoff(child)
                            }
                        }
                        result.rechecked += 1
                        result.resumed += 1
                        actions += 1
                        scheduleParentResumeFromTick(after: settledChild)
                    } else {
                        result.skipped += 1
                    }
                } else if let detail = inputExpiryDetail(for: record, children: children, now: now) {
                    await expireHandoff(record, detail: detail, outcome: .expired, now: now)
                    result.expired += 1
                    actions += 1
                } else {
                    result.skipped += 1
                }

            case .needsInput:
                if let detail = inputExpiryDetail(for: record, children: nil, now: now) {
                    await expireHandoff(record, detail: detail, outcome: .expired, now: now)
                    result.expired += 1
                    actions += 1
                } else {
                    result.skipped += 1
                }

            default:
                break
            }
        }
        return result
    }

    private func scheduleDispatch(
        _ record: BotHandoffRecord,
        targetBot: BotProfile,
        requesterBot: BotProfile
    ) {
        let task = Task { @MainActor in
            await self.dispatchHandoff(record, targetBot: targetBot, requesterBot: requesterBot)
        }
        runningTasks[record.id] = task
    }

    private func queueExpiryDetail(for record: BotHandoffRecord, now: TimeInterval) -> String? {
        guard tickPolicy.queueExpiry > 0 else { return nil }
        let since = record.status == .queued ? record.createdAt : record.lastActivityAt
        guard now - since >= tickPolicy.queueExpiry else { return nil }
        return record.status == .queued
            ? "The handoff expired because it never started."
            : "The handoff expired because it was not resumed in time."
    }

    private func inputExpiryDetail(
        for record: BotHandoffRecord,
        children: [BotHandoffRecord]?,
        now: TimeInterval
    ) -> String? {
        guard let window = tickPolicy.inputExpiry, window > 0 else { return nil }
        // Upstream: only a handoff with a parentId waits on the person; a root
        // bot asking the person never expires.
        if record.status == .needsInput {
            guard record.parentId != nil else { return nil }
            let since = record.lastActivityAt
            guard now - since >= window else { return nil }
            return "The handoff expired because the person did not answer."
        }
        guard let children else { return nil }
        let unanswered = children.filter { $0.reply == .resume && $0.status == .needsInput }
        guard !unanswered.isEmpty else { return nil }
        let openAwaited = children.filter { $0.reply == .resume && !$0.status.isTerminal }
        let unansweredIds = Set(unanswered.map { $0.id })
        let openIds = Set(openAwaited.map { $0.id })
        // Only expire when the person's unanswered question is the sole reason
        // the parent is still parked; work still in flight gets its chance.
        guard openIds == unansweredIds else { return nil }
        guard let oldest = unanswered.map({ $0.lastActivityAt }).min() else { return nil }
        guard now - oldest >= window else { return nil }
        return "The handoff expired because the person did not answer."
    }

    private func orphanDetail(for record: BotHandoffRecord, now: TimeInterval) -> String? {
        let since = max(record.startedAt ?? record.lastActivityAt, record.lastActivityAt)
        guard now - since >= max(0, tickPolicy.orphanGrace) else { return nil }
        let prompt = record.brief.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = prompt.isEmpty ? "" : " It was working on: \(BotHandoffLedger.clipText(prompt, max: 160))"
        return "The bot stopped before finishing (app closed or turn interrupted); this handoff did not complete.\(suffix)"
    }

    /// Re-evaluates roster reachability before a queued handoff starts, so a
    /// bot that became private/hidden or was removed is refused at the next tick.
    private func handoffAccessRefusal(for record: BotHandoffRecord) async -> String? {
        guard let requester = await resolveBot(record.requesterBotId),
              let assignee = await resolveBot(record.assigneeBotId) else {
            return nil
        }
        let from = AIChatViewModel.rosterMember(for: requester)
        let target = AIChatViewModel.rosterMember(for: assignee)
        return BotPeerRoster.reachRefusal(from: from, target: target)
    }

    private func isAssigneeRuntimeRunning(_ record: BotHandoffRecord) async -> Bool {
        let bot = await resolveBot(record.assigneeBotId)
        let runtime = BotRuntimeRegistry.shared.runtime(for: bot?.executionTarget ?? .localIOS)
            ?? LocalSwiftBotRuntime.shared
        return runtime.isRunning(sessionId: record.assigneeThreadId)
    }

    private func expireHandoff(
        _ record: BotHandoffRecord,
        detail: String,
        outcome: BotHandoffOutcome,
        now: TimeInterval
    ) async {
        var expired = record
        expired.status = .failed
        expired.outcome = outcome
        expired.outcomeDetail = BotHandoffLedger.clipText(detail, max: BotHandoffLimits.defaultLimits.detailMax)
        expired.lastActivityAt = now
        expired.finishedAt = now
        await persistHandoff(expired)
        runningTasks.removeValue(forKey: record.id)
        if expired.parentId != nil {
            scheduleParentResumeFromTick(after: expired)
        }
    }

    // MARK: - Request & Receipt Types

    struct CoordinateRequest: Sendable {
        let requesterBot: BotProfile
        let requesterThreadId: String
        let requesterBrief: String
        let rawTargets: [String]
        let message: String
        let consult: Bool
        let rework: Bool
        let reply: BotHandoffReply
        let threadMode: String
        let doneWhen: String?
        let title: String?
        let reason: String?
        let answersHandoffId: String?
        let originKind: BotHandoffOriginKind

        init(
            requesterBot: BotProfile,
            requesterThreadId: String,
            requesterBrief: String,
            rawTargets: [String],
            message: String,
            consult: Bool = false,
            rework: Bool = false,
            reply: BotHandoffReply = .resume,
            threadMode: String = "standing",
            doneWhen: String? = nil,
            title: String? = nil,
            reason: String? = nil,
            answersHandoffId: String? = nil,
            originKind: BotHandoffOriginKind = .person
        ) {
            self.requesterBot = requesterBot
            self.requesterThreadId = requesterThreadId
            self.requesterBrief = requesterBrief
            self.rawTargets = rawTargets
            self.message = message
            self.consult = consult
            self.rework = rework
            self.reply = reply
            self.threadMode = threadMode
            self.doneWhen = doneWhen
            self.title = title
            self.reason = reason
            self.answersHandoffId = answersHandoffId
            self.originKind = originKind
        }
    }

    struct CoordinateReceipt: Equatable, Sendable {
        let handoffId: String
        let botId: String
        let botName: String
        let threadId: String
        let duplicate: Bool
        let status: String
    }

    enum CoordinateOutcome: Equatable, Sendable {
        case ok(receipts: [CoordinateReceipt], note: String)
        case error(String)
    }

    // MARK: - Same-Turn Guidance (coordinator.ts:286-289)

    static func sameTurnReturnsNote(for reply: BotHandoffReply) -> String {
        switch reply {
        case .none:
            return "nothing comes back from it"
        case .poll:
            return "read its result with handoff_status"
        case .resume:
            return "its result returns to this conversation and resumes you"
        }
    }

    // MARK: - Coordinate Entry Point

    func coordinate(
        _ req: CoordinateRequest,
        rosterMembers: [BotRosterMember]
    ) async -> CoordinateOutcome {
        // 1. Private Bot isolation.
        if req.requesterBot.isPrivate {
            return .error("This is a Private Bot, so it cannot reach other bots.")
        }

        // 2. Length validation (too-long.ts).
        if let lengthRefusal = BotHandoffLedger.validateLengths(
            message: req.message,
            doneWhen: req.doneWhen,
            title: req.title,
            reason: req.reason
        ) {
            return .error(lengthRefusal)
        }

        // 3. Answering a parked `needs_input` handoff instead of dispatching new work.
        if let answersId = req.answersHandoffId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !answersId.isEmpty {
            return await answerHandoff(
                id: answersId,
                answer: req.message,
                fromBotId: req.requesterBot.id
            )
        }

        // 4. Atomic all-or-nothing target resolution & reachability checks.
        let selfMember = rosterMembers.first(where: { $0.id == req.requesterBot.id })
            ?? AIChatViewModel.rosterMember(for: req.requesterBot)

        var resolvedTargets: [(profile: BotProfile, member: BotRosterMember)] = []
        var seenTargetIds: Set<String> = []
        for raw in req.rawTargets {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            switch BotPeerRoster.resolveTeammate(rosterMembers, from: selfMember, raw: trimmed) {
            case .error(let msg):
                return .error(msg)
            case .resolved(let targetId, _):
                guard seenTargetIds.insert(targetId).inserted else { continue }
                guard let targetProfile = await resolveBot(targetId) else {
                    return .error("Bot '\(targetId)' was not found.")
                }
                let targetMember = rosterMembers.first(where: { $0.id == targetId })
                    ?? AIChatViewModel.rosterMember(for: targetProfile)
                if let refusal = BotPeerRoster.reachRefusal(from: selfMember, target: targetMember) {
                    return .error(refusal)
                }
                resolvedTargets.append((targetProfile, targetMember))
            }
        }

        guard !resolvedTargets.isEmpty else {
            return .error("Missing required 'bot_ids' parameter.")
        }

        // 5. Find or create the active parent record for this requesting turn.
        let now = Date().timeIntervalSince1970
        var parentRecord: BotHandoffRecord
        if let activeId = activeHandoffIdBySession[req.requesterThreadId],
           let existingParent = await ChatStore.shared.getHandoff(activeId),
           !existingParent.status.isTerminal {
            let requesterRuntime = BotRuntimeRegistry.shared.runtime(for: req.requesterBot.executionTarget)
                ?? LocalSwiftBotRuntime.shared
            if existingParent.status == .waiting,
               requesterRuntime.isRunning(sessionId: req.requesterThreadId) {
                var reopened = existingParent
                reopened.status = .running
                reopened.lastActivityAt = now
                parentRecord = reopened
            } else {
                parentRecord = existingParent
            }
        } else {
            let rootBrief = req.requesterBrief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? req.message
                : req.requesterBrief
            let root = BotHandoffLedger.makeRoot(
                id: UUID().uuidString,
                botId: req.requesterBot.id,
                threadId: req.requesterThreadId,
                isChief: req.requesterBot.isMain,
                brief: rootBrief,
                originKind: req.originKind,
                now: now
            )
            await persistHandoff(root)
            activeHandoffIdBySession[req.requesterThreadId] = root.id
            parentRecord = root
        }

        // 6. Load existing records (root tree + all live handoffs for crossed-handoff checks).
        let rootRecords = await ChatStore.shared.listHandoffs(rootId: parentRecord.rootId)
        let activeRecords = await ChatStore.shared.listActiveHandoffs()
        var mergedById: [String: BotHandoffRecord] = [:]
        for r in activeRecords { mergedById[r.id] = r }
        for r in rootRecords { mergedById[r.id] = r }
        mergedById[parentRecord.id] = parentRecord
        var existingRecords = Array(mergedById.values)

        // 7 & 8. Resolve thread strategy and validate admission for ALL targets atomically.
        let mode: BotHandoffMode = req.consult
            ? .consult
            : (req.reply == .none ? .notify : .work)
        let fanOutId: String? = resolvedTargets.count > 1 ? UUID().uuidString : nil
        let normalizedThreadMode = req.threadMode.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerThreadMode = normalizedThreadMode.lowercased()

        enum PlannedTargetThread {
            case existing(threadId: String, destinationKind: BotHandoffDestinationKind)
            case createSideThread(title: String)
        }

        var planned: [(
            target: BotProfile,
            decision: BotHandoffEnqueueDecision,
            threadPlan: PlannedTargetThread
        )] = []

        for (targetProfile, targetMember) in resolvedTargets {
            let candidateThreadId: String
            let destinationKind: BotHandoffDestinationKind
            let threadPlan: PlannedTargetThread

            if lowerThreadMode == "new" {
                candidateThreadId = UUID().uuidString
                destinationKind = .workThread
                let sideTitle = req.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? req.title!
                    : "Handoff from \(req.requesterBot.name)"
                threadPlan = .createSideThread(title: sideTitle)
            } else if lowerThreadMode.isEmpty || lowerThreadMode == "standing" || lowerThreadMode == "main" {
                guard let mainSession = await BotStore.shared.openOrCreateActiveSession(for: targetProfile.id) else {
                    return .error("Could not open conversation for @\(targetProfile.name).")
                }
                let runtime = BotRuntimeRegistry.shared.runtime(for: targetProfile.executionTarget)
                    ?? LocalSwiftBotRuntime.shared
                if runtime.isRunning(sessionId: mainSession.id) {
                    candidateThreadId = UUID().uuidString
                    destinationKind = .workThread
                    let sideTitle = req.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                        ? req.title!
                        : "Handoff from \(req.requesterBot.name)"
                    threadPlan = .createSideThread(title: sideTitle)
                } else {
                    candidateThreadId = mainSession.id
                    destinationKind = .standingThread
                    threadPlan = .existing(threadId: mainSession.id, destinationKind: .standingThread)
                }
            } else {
                let threads = await BotStore.shared.listThreads(for: targetProfile.id, includeArchived: false)
                guard threads.contains(where: { $0.id == normalizedThreadMode }) else {
                    return .error("Open thread \"\(normalizedThreadMode)\" was not found for @\(targetProfile.name).")
                }
                let mainId = BotStore.shared.resolvedMainThreadId(for: targetProfile.id, segments: threads)
                destinationKind = (normalizedThreadMode == mainId) ? .standingThread : .workThread
                candidateThreadId = normalizedThreadMode
                threadPlan = .existing(threadId: normalizedThreadMode, destinationKind: destinationKind)
            }

            let decision = BotHandoffLedger.admit(
                parent: parentRecord,
                requesterBot: selfMember,
                targetBot: targetMember,
                targetThreadId: candidateThreadId,
                destinationKind: destinationKind,
                roomId: nil,
                brief: req.message,
                mode: mode,
                reply: req.reply,
                rework: req.rework,
                doneWhen: req.doneWhen,
                fanOut: fanOutId,
                existingRecords: existingRecords,
                newId: UUID().uuidString,
                now: now
            )

            switch decision {
            case .refuse(let reason, _):
                return .error(reason)
            case .admit(let rec):
                existingRecords.append(rec)
                planned.append((targetProfile, decision, threadPlan))
            case .duplicate:
                planned.append((targetProfile, decision, threadPlan))
            }
        }

        // 9. Materialize threads, persist records, update parent state, and dispatch.
        var receipts: [CoordinateReceipt] = []
        var toDispatch: [(record: BotHandoffRecord, target: BotProfile)] = []
        var anyAwaited = false

        for item in planned {
            switch item.decision {
            case .duplicate(let existing):
                if existing.reply == .resume && !existing.status.isTerminal {
                    anyAwaited = true
                }
                receipts.append(CoordinateReceipt(
                    handoffId: existing.id,
                    botId: item.target.id,
                    botName: item.target.name,
                    threadId: existing.assigneeThreadId,
                    duplicate: true,
                    status: existing.status.rawValue
                ))
            case .admit(var rec):
                switch item.threadPlan {
                case .existing(let threadId, let kind):
                    rec.assigneeThreadId = threadId
                    rec.destinationKind = kind
                case .createSideThread(let title):
                    guard let sideSession = await BotStore.shared.createSideThread(
                        for: item.target.id,
                        title: title,
                        openedByBot: true
                    ) else {
                        return .error("Failed to create side thread for @\(item.target.name).")
                    }
                    rec.assigneeThreadId = sideSession.id
                    rec.destinationKind = .workThread
                }

                await persistHandoff(rec)
                if rec.reply == .resume {
                    anyAwaited = true
                }
                receipts.append(CoordinateReceipt(
                    handoffId: rec.id,
                    botId: item.target.id,
                    botName: item.target.name,
                    threadId: rec.assigneeThreadId,
                    duplicate: false,
                    status: rec.status.rawValue
                ))
                toDispatch.append((rec, item.target))
            case .refuse:
                break
            }
        }

        if anyAwaited {
            parentRecord.status = .waiting
            parentRecord.lastActivityAt = now
            await persistHandoff(parentRecord)
        }

        for entry in toDispatch {
            scheduleDispatch(entry.record, targetBot: entry.target, requesterBot: req.requesterBot)
        }
        await ensureTicking(now: now)

        let effectiveReply: BotHandoffReply = mode == .notify ? .none : req.reply
        let returnClause = Self.sameTurnReturnsNote(for: effectiveReply)
        let note = effectiveReply == .resume
            ? "Assigned; \(returnClause). End your turn when ready — do not poll or wait in a loop."
            : "Sent; \(returnClause)."

        return .ok(receipts: receipts, note: note)
    }

    // MARK: - Dispatch & Turn Execution

    private func dispatchHandoff(
        _ record: BotHandoffRecord,
        targetBot: BotProfile,
        requesterBot: BotProfile
    ) async {
        var current = record
        let startNow = Date().timeIntervalSince1970
        current.status = .running
        current.executions += 1
        current.startedAt = current.startedAt ?? startNow
        current.lastActivityAt = startNow
        await persistHandoff(current)

        activeHandoffIdBySession[current.assigneeThreadId] = current.id
        defer {
            if activeHandoffIdBySession[current.assigneeThreadId] == current.id {
                activeHandoffIdBySession.removeValue(forKey: current.assigneeThreadId)
            }
            runningTasks.removeValue(forKey: current.id)
        }

        let envelope = BotHandoffLedger.composeEnvelope(
            current,
            requesterName: requesterBot.name,
            assigneeName: targetBot.name
        )

        let runtime = BotRuntimeRegistry.shared.runtime(for: targetBot.executionTarget)
            ?? LocalSwiftBotRuntime.shared
        let turnStream = runtime.sendTurn(BotTurnRequest(
            botId: targetBot.id,
            sessionId: current.assigneeThreadId,
            prompt: envelope,
            initiator: .handoff
        ))

        var finalText = ""
        var failureReason: String? = nil
        var wasCancelled = false

        for await event in turnStream {
            switch event {
            case .started:
                break
            case .textDelta, .toolActivity:
                break
            case .completed(let text):
                finalText = text
            case .failed(let reason):
                failureReason = reason
            case .cancelled:
                wasCancelled = true
            }
        }

        // Reload in case cancelHandoff already finalized this row while awaiting.
        if let latest = await ChatStore.shared.getHandoff(current.id) {
            if latest.status.isTerminal {
                return
            }
            current = latest
        }

        let endNow = Date().timeIntervalSince1970
        current.lastActivityAt = endNow

        if wasCancelled || Task.isCancelled {
            current.status = .cancelled
            current.outcome = .stopped
            current.outcomeDetail = "Stopped by user"
            current.finishedAt = endNow
        } else if let err = failureReason {
            current.status = .failed
            current.outcome = .providerError
            current.outcomeDetail = BotHandoffLedger.clipText(err, max: BotHandoffLimits.defaultLimits.detailMax)
            current.finishedAt = endNow
        } else {
            let clippedResult = BotHandoffLedger.clipText(finalText, max: BotHandoffLimits.defaultLimits.resultMax)
            if let question = BotHandoffLedger.needsInputQuestion(finalText) {
                current.status = .needsInput
                current.outcome = .needsInput
                current.question = BotHandoffLedger.clipText(question, max: BotHandoffLimits.defaultLimits.briefMax)
                current.result = clippedResult
            } else {
                current.status = .completed
                current.outcome = .done
                current.result = clippedResult
                current.finishedAt = endNow
            }
        }

        await persistHandoff(current)
        await maybeResumeParent(after: current)
        await ensureTicking()
    }

    // MARK: - Parent Settlement & Resume

    private func maybeResumeParent(after child: BotHandoffRecord) async {
        guard child.reply == .resume,
              let parentId = child.parentId,
              !resumingParentIds.contains(parentId) else {
            return
        }
        resumingParentIds.insert(parentId)
        defer { resumingParentIds.remove(parentId) }
        await resumeParent(after: child, parentId: parentId)
    }

    /// Tick path: resume the parent on its own task so a long parent turn does
    /// not hold the adaptive tick runner. The marker is set synchronously so
    /// a following tick cannot compose a second resume for the same parent.
    private func scheduleParentResumeFromTick(after child: BotHandoffRecord) {
        guard child.reply == .resume,
              let parentId = child.parentId,
              !resumingParentIds.contains(parentId) else {
            return
        }
        resumingParentIds.insert(parentId)
        Task { @MainActor in
            defer { resumingParentIds.remove(parentId) }
            await self.resumeParent(after: child, parentId: parentId)
        }
    }

    private func resumeParent(after child: BotHandoffRecord, parentId: String) async {
        guard var parent = await ChatStore.shared.getHandoff(parentId),
              !parent.status.isTerminal else {
            return
        }

        let siblings = await ChatStore.shared.listChildHandoffs(parentId: parentId)
        let shouldWakeForQuestion = child.status == .needsInput
        let allSettled = BotHandoffLedger.allAwaitedChildrenSettled(of: parentId, in: siblings)

        guard shouldWakeForQuestion || allSettled else {
            return
        }

        let unreportedTerminal = siblings.filter {
            $0.reply == .resume && $0.status.isTerminal && $0.reportedAt == nil
        }

        guard shouldWakeForQuestion || !unreportedTerminal.isEmpty else {
            return
        }

        let now = Date().timeIntervalSince1970
        var reportPairs: [(record: BotHandoffRecord, assigneeName: String)] = []
        for var finished in unreportedTerminal {
            finished.reportedAt = now
            await persistHandoff(finished)
            let finishedBot = await resolveBot(finished.assigneeBotId)
            let name = finishedBot?.name ?? finished.assigneeBotId
            reportPairs.append((finished, name))
        }

        var questionPairs: [(record: BotHandoffRecord, assigneeName: String)] = []
        if shouldWakeForQuestion {
            let childBot = await resolveBot(child.assigneeBotId)
            let name = childBot?.name ?? child.assigneeBotId
            questionPairs.append((child, name))
        }

        guard let parentBot = await resolveBot(parent.assigneeBotId) else {
            return
        }

        parent.status = .running
        parent.executions += 1
        parent.lastActivityAt = now
        await persistHandoff(parent)

        let resumePrompt = BotHandoffLedger.composeResume(
            parent: parent,
            reports: reportPairs,
            questions: questionPairs
        )

        activeHandoffIdBySession[parent.assigneeThreadId] = parent.id
        defer {
            if activeHandoffIdBySession[parent.assigneeThreadId] == parent.id {
                activeHandoffIdBySession.removeValue(forKey: parent.assigneeThreadId)
            }
        }

        let runtime = BotRuntimeRegistry.shared.runtime(for: parentBot.executionTarget)
            ?? LocalSwiftBotRuntime.shared
        let stream = runtime.sendTurn(BotTurnRequest(
            botId: parent.assigneeBotId,
            sessionId: parent.assigneeThreadId,
            prompt: resumePrompt,
            initiator: .handoff
        ))

        var finalText = ""
        var failureReason: String? = nil
        var wasCancelled = false

        for await event in stream {
            switch event {
            case .started, .textDelta, .toolActivity:
                break
            case .completed(let text):
                finalText = text
            case .failed(let reason):
                failureReason = reason
            case .cancelled:
                wasCancelled = true
            }
        }

        if let latestParent = await ChatStore.shared.getHandoff(parent.id) {
            if latestParent.status.isTerminal {
                return
            }
            parent = latestParent
        }

        let latestChildren = await ChatStore.shared.listChildHandoffs(parentId: parent.id)
        if !BotHandoffLedger.allAwaitedChildrenSettled(of: parent.id, in: latestChildren) {
            parent.status = .waiting
            parent.lastActivityAt = Date().timeIntervalSince1970
            await persistHandoff(parent)
            return
        }

        let doneNow = Date().timeIntervalSince1970
        parent.lastActivityAt = doneNow

        if wasCancelled {
            parent.status = .cancelled
            parent.outcome = .stopped
            parent.outcomeDetail = "Stopped by user"
            parent.finishedAt = doneNow
        } else if let err = failureReason {
            parent.status = .failed
            parent.outcome = .providerError
            parent.outcomeDetail = BotHandoffLedger.clipText(err, max: BotHandoffLimits.defaultLimits.detailMax)
            parent.finishedAt = doneNow
        } else {
            let clipped = BotHandoffLedger.clipText(finalText, max: BotHandoffLimits.defaultLimits.resultMax)
            if parent.parentId != nil, let question = BotHandoffLedger.needsInputQuestion(finalText) {
                parent.status = .needsInput
                parent.outcome = .needsInput
                parent.question = BotHandoffLedger.clipText(question, max: BotHandoffLimits.defaultLimits.briefMax)
                parent.result = clipped
            } else {
                parent.status = .completed
                parent.outcome = .done
                parent.result = clipped
                parent.finishedAt = doneNow
            }
        }

        await persistHandoff(parent)
        if parent.parentId != nil {
            await maybeResumeParent(after: parent)
        }
    }

    // MARK: - Answering, Cancellation & Status Queries

    func answerHandoff(id: String, answer: String, fromBotId: String) async -> CoordinateOutcome {
        guard var record = await ChatStore.shared.getHandoff(id) else {
            return .error("No handoff with id \"\(id)\" was found.")
        }
        guard record.status == .needsInput else {
            return .error("Handoff \(id) is not waiting for an answer (status: \(record.status.rawValue)).")
        }
        if let q = record.question {
            let cleanQ = BotHandoffLedger.splitDefault(q).question
            if BotHandoffLedger.isPersonOnlyQuestion(cleanQ) {
                return .error("This question asks for something only the user can provide (sign-in, payment, secret, or personal account), so another bot cannot answer it.")
            }
        }
        guard let targetBot = await resolveBot(record.assigneeBotId) else {
            return .error("Target bot '\(record.assigneeBotId)' was not found.")
        }
        guard let requesterBot = await resolveBot(fromBotId) else {
            return .error("Requester bot '\(fromBotId)' was not found.")
        }

        let now = Date().timeIntervalSince1970
        record.answer = BotHandoffLedger.clipText(answer, max: BotHandoffLimits.defaultLimits.briefMax)
        record.answeredByBotId = fromBotId
        record.status = .queued
        record.outcome = nil
        record.lastActivityAt = now
        await persistHandoff(record)

        scheduleDispatch(record, targetBot: targetBot, requesterBot: requesterBot)
        await ensureTicking()

        let receipt = CoordinateReceipt(
            handoffId: record.id,
            botId: targetBot.id,
            botName: targetBot.name,
            threadId: record.assigneeThreadId,
            duplicate: false,
            status: record.status.rawValue
        )
        return .ok(
            receipts: [receipt],
            note: "Answer sent to @\(targetBot.name); its result returns to this conversation and resumes you."
        )
    }

    @discardableResult
    func cancelHandoff(id: String, reason: String = "Stopped by user") async -> Bool {
        guard var record = await ChatStore.shared.getHandoff(id) else {
            return false
        }
        guard !record.status.isTerminal else {
            return false
        }

        runningTasks[id]?.cancel()
        runningTasks.removeValue(forKey: id)

        let bot = await resolveBot(record.assigneeBotId)
        let runtime = BotRuntimeRegistry.shared.runtime(for: bot?.executionTarget ?? .localIOS)
            ?? LocalSwiftBotRuntime.shared
        runtime.cancel(sessionId: record.assigneeThreadId)

        let now = Date().timeIntervalSince1970
        record.status = .cancelled
        record.outcome = .stopped
        record.outcomeDetail = BotHandoffLedger.clipText(reason, max: BotHandoffLimits.defaultLimits.detailMax)
        record.lastActivityAt = now
        record.finishedAt = now
        await persistHandoff(record)

        let children = await ChatStore.shared.listChildHandoffs(parentId: id)
        for child in children where !child.status.isTerminal {
            _ = await cancelHandoff(id: child.id, reason: "Stopped with the request it was for")
        }

        if record.parentId != nil {
            await maybeResumeParent(after: record)
        }
        await kickTickingIfActive()
        return true
    }

    func handoffsForThread(_ threadId: String, handoffId: String?) async -> [BotHandoffRecord] {
        if let hid = handoffId?.trimmingCharacters(in: .whitespacesAndNewlines), !hid.isEmpty {
            if let rec = await ChatStore.shared.getHandoff(hid) {
                return [rec]
            }
            return []
        }
        return await ChatStore.shared.listHandoffsInThread(threadId, openOnly: false)
    }
}
