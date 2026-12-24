//
//  BotHandoffCoordinator.swift
//  Psyche - Live Bot-to-Bot Call & Return Coordinator (Agent/Bots)
//
//  Drives recipient Bots via `LocalSwiftBotRuntime.shared`, persists lifecycle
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
    // Admission spans several database awaits. Serialize it so two concurrent
    // tool calls cannot both admit the same job or miss a crossed request.
    private var admissionBusy = false
    private var admissionWaiters: [CheckedContinuation<Void, Never>] = []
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

    private func acquireAdmission() async {
        if admissionBusy {
            await withCheckedContinuation { admissionWaiters.append($0) }
        } else {
            admissionBusy = true
        }
    }

    private func releaseAdmission() {
        if admissionWaiters.isEmpty { admissionBusy = false }
        else { admissionWaiters.removeFirst().resume() }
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
                if scheduleTurn(record) {
                    result.advanced += 1
                    actions += 1
                } else {
                    result.skipped += 1
                }
                continue
            }

            switch record.status {
            case .running:
                if runningTasks[record.id] != nil
                    || activeHandoffIdBySession[record.assigneeThreadId] == record.id {
                    result.skipped += 1
                    continue
                }
                if LocalSwiftBotRuntime.shared.isRunning(sessionId: record.assigneeThreadId) {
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
                guard runningTasks[record.id] == nil else {
                    result.skipped += 1
                    continue
                }
                let children = await ChatStore.shared.listChildHandoffs(parentId: record.id)
                if BotHandoffLedger.nextDelivery(for: record.id, in: children) != nil {
                    result.rechecked += 1
                    if scheduleTurn(record) {
                        result.resumed += 1
                        actions += 1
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

    /// Reserve the whole session before suspending. A busy peer stays in the
    /// durable queue, so its existing turn cannot be mistaken for our result.
    @discardableResult
    private func scheduleTurn(_ record: BotHandoffRecord) -> Bool {
        let threadId = record.assigneeThreadId
        guard runningTasks[record.id] == nil,
              activeHandoffIdBySession[threadId] == nil,
              !LocalSwiftBotRuntime.shared.isRunning(sessionId: threadId) else { return false }
        activeHandoffIdBySession[threadId] = record.id
        runningTasks[record.id] = Task { @MainActor in
            await self.runTurn(id: record.id)
            self.activeHandoffIdBySession.removeValue(forKey: threadId)
            self.runningTasks.removeValue(forKey: record.id)
            await self.ensureTicking()
        }
        return true
    }

    private func queueExpiryDetail(for record: BotHandoffRecord, now: TimeInterval) -> String? {
        guard tickPolicy.queueExpiry > 0 else { return nil }
        let since = record.lastActivityAt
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
    }

    // MARK: - Request & Receipt Types

    struct CoordinateRequest: Sendable {
        let requesterBot: BotProfile
        let requesterThreadId: String
        let requesterBrief: String
        let turnId: String
        let parentId: String?
        let rawTargets: [String]
        let message: String
        let consult: Bool
        let rework: Bool
        let reply: BotHandoffReply
        let doneWhen: String?
        let title: String?
        let reason: String?
        let answersHandoffId: String?
        let originKind: BotHandoffOriginKind

        init(
            requesterBot: BotProfile,
            requesterThreadId: String,
            requesterBrief: String,
            turnId: String = UUID().uuidString,
            parentId: String? = nil,
            rawTargets: [String],
            message: String,
            consult: Bool = false,
            rework: Bool = false,
            reply: BotHandoffReply = .resume,
            doneWhen: String? = nil,
            title: String? = nil,
            reason: String? = nil,
            answersHandoffId: String? = nil,
            originKind: BotHandoffOriginKind = .person
        ) {
            self.requesterBot = requesterBot
            self.requesterThreadId = requesterThreadId
            self.requesterBrief = requesterBrief
            self.turnId = turnId
            self.parentId = parentId
            self.rawTargets = rawTargets
            self.message = message
            self.consult = consult
            self.rework = rework
            self.reply = reply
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

        await acquireAdmission()
        defer { releaseAdmission() }
        guard !Task.isCancelled,
              let requester = await ChatStore.shared.handoffEndpoint(
                  botId: req.requesterBot.id, threadId: req.requesterThreadId
              ) else {
            return .error("The requesting Bot conversation is no longer available.")
        }

        // 3. Answering a parked `needs_input` handoff instead of dispatching new work.
        if let answersId = req.answersHandoffId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !answersId.isEmpty {
            return await answerHandoff(
                id: answersId,
                answer: req.message,
                fromBotId: req.requesterBot.id,
                threadId: req.requesterThreadId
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
                guard let targetProfile = await ChatStore.shared.getBot(targetId), !targetProfile.isPrivate else {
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
        if let parentId = req.parentId, activeHandoffIdBySession[req.requesterThreadId] != parentId {
            return .error("The requesting handoff is no longer running.")
        }
        let turnId = req.parentId ?? (req.reply == .none ? UUID().uuidString : req.turnId)
        let existingParent = await ChatStore.shared.getHandoff(turnId)
        var parentRecord: BotHandoffRecord
        if let existingParent {
            guard existingParent.assigneeThreadId == req.requesterThreadId,
                  existingParent.assigneeBotId == req.requesterBot.id,
                  existingParent.status == .waiting || existingParent.status == .running else {
                return .error("The requesting handoff is no longer running.")
            }
            parentRecord = existingParent
            parentRecord.status = .running
        } else {
            guard req.parentId == nil else { return .error("The requesting handoff is unavailable.") }
            let useBrief = requester.roomId != nil ||
                req.requesterBrief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            parentRecord = BotHandoffLedger.makeRoot(
                id: turnId,
                botId: requester.bot.id,
                threadId: req.requesterThreadId,
                isChief: requester.bot.isMain,
                brief: useBrief ? req.message : req.requesterBrief,
                originKind: req.originKind,
                roomId: requester.roomId,
                now: now
            )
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
        var planned: [(target: BotProfile, decision: BotHandoffEnqueueDecision)] = []
        for (targetProfile, targetMember) in resolvedTargets {
            guard let mainSession = await BotStore.shared.openOrCreateActiveSession(for: targetProfile.id) else {
                return .error("Could not open conversation for @\(targetProfile.name).")
            }
            let decision = BotHandoffLedger.admit(
                parent: parentRecord,
                requesterBot: selfMember,
                targetBot: targetMember,
                targetThreadId: mainSession.id,
                destinationKind: .standingThread,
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
                planned.append((targetProfile, decision))
            case .duplicate:
                planned.append((targetProfile, decision))
            }
        }

        // 9. Persist records, update parent state, and dispatch.
        var receipts: [CoordinateReceipt] = []
        var toDispatch: [BotHandoffRecord] = []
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
            case .admit(let rec):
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
                toDispatch.append(rec)
            case .refuse:
                break
            }
        }

        if !toDispatch.isEmpty {
            var batch = toDispatch
            if anyAwaited {
                parentRecord.status = .waiting
                parentRecord.lastActivityAt = now
                batch.insert(parentRecord, at: 0)
            } else if existingParent == nil {
                // A one-way notice owns no continuation.
                parentRecord.status = .completed
                parentRecord.outcome = .done
                parentRecord.finishedAt = now
                batch.insert(parentRecord, at: 0)
            }
            guard !Task.isCancelled, await ChatStore.shared.saveHandoffBatch(batch) else {
                return .error("Could not save the assignment. Nothing was sent.")
            }
            notifyHandoffsChanged()
            for record in toDispatch { scheduleTurn(record) }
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

    /// Both the first delivery and each resume run through the same session
    /// reservation. Children can finish before the requesting turn does.
    private func runTurn(id: String) async {
        let store = ChatStore.shared
        guard var current = await store.getHandoff(id),
              [.queued, .resume, .waiting].contains(current.status),
              !Task.isCancelled else { return }
        let now = Date().timeIntervalSince1970
        guard let target = await store.handoffEndpoint(
                  botId: current.assigneeBotId, threadId: current.assigneeThreadId
              ), target.roomId == current.roomId,
              let source = await store.handoffEndpoint(
                  botId: current.requesterBotId, threadId: current.requesterThreadId
              ) else {
            await expireHandoff(current, detail: "Bot or conversation unavailable.", outcome: .refused, now: now)
            return
        }

        let prompt: String
        var deliveries: [BotHandoffRecord] = []
        if current.status == .waiting {
            let children = await store.listChildHandoffs(parentId: current.id)
            guard BotHandoffLedger.nextDelivery(for: current.id, in: children) != nil else { return }
            var reports: [(BotHandoffRecord, String)] = []
            var questions: [(BotHandoffRecord, String)] = []
            for var child in children where child.reply == .resume && child.reportedAt == nil &&
                (child.status.isTerminal || child.status == .needsInput) {
                let bot = await store.getBot(child.assigneeBotId)
                let name: String
                if let bot, !bot.isPrivate {
                    name = bot.name
                } else {
                    // A peer was removed or made private while the turn ran.
                    // Report the failure without forwarding its text.
                    child.status = .failed
                    child.outcome = .refused
                    child.outcomeDetail = "Teammate unavailable."
                    child.finishedAt = now
                    child.result = ""
                    child.question = nil
                    name = "unavailable"
                }
                child.reportedAt = now
                deliveries.append(child)
                if child.status == .needsInput { questions.append((child, name)) }
                else { reports.append((child, name)) }
            }
            prompt = BotHandoffLedger.composeResume(parent: current, reports: reports, questions: questions)
        } else {
            prompt = BotHandoffLedger.composeEnvelope(
                current, requesterName: source.bot.name, assigneeName: target.bot.name
            )
        }

        let runtime = LocalSwiftBotRuntime.shared
        guard !Task.isCancelled, !runtime.isRunning(sessionId: current.assigneeThreadId) else { return }
        current.status = .running
        current.executions += 1
        current.startedAt = current.startedAt ?? now
        current.lastActivityAt = now
        guard await store.saveHandoffBatch([current] + deliveries), !Task.isCancelled else { return }
        notifyHandoffsChanged()

        let stream = runtime.sendTurn(BotTurnRequest(
            botId: current.assigneeBotId,
            sessionId: current.assigneeThreadId,
            prompt: (current.parentId == nil ? BotPeerPromptKind.resume : .assignment).marker + prompt,
            initiator: .handoff,
            handoffId: id
        ))
        var finalText = ""
        var failureReason: String?
        var wasCancelled = false
        for await event in stream {
            switch event {
            case .started, .textDelta, .toolActivity: break
            case .completed(let text): finalText = text
            case .failed(let reason): failureReason = reason
            case .cancelled: wasCancelled = true
            }
        }

        guard var latest = await store.getHandoff(id), !latest.status.isTerminal, !Task.isCancelled else { return }
        let end = Date().timeIntervalSince1970
        latest.lastActivityAt = end
        if wasCancelled {
            latest.status = .cancelled
            latest.outcome = .stopped
            latest.outcomeDetail = "Stopped by user"
        } else if let failureReason {
            latest.status = .failed
            latest.outcome = .providerError
            latest.outcomeDetail = BotHandoffLedger.clipText(failureReason, max: BotHandoffLimits.defaultLimits.detailMax)
        } else {
            if latest.roomId != nil,
               await store.appendHandoffRoomReply(parent: latest, text: finalText) {
                await BotRoomStore.shared.reload()
            }
            // An intermediate "I asked C" is not B's answer to A. Even when C
            // has already finished we must deliver its unreported result first.
            let children = await store.listChildHandoffs(parentId: id)
            if !BotHandoffLedger.allAwaitedChildrenSettled(of: id, in: children)
                || BotHandoffLedger.nextDelivery(for: id, in: children) != nil {
                latest.status = .waiting
            } else {
                latest.result = BotHandoffLedger.clipText(finalText, max: BotHandoffLimits.defaultLimits.resultMax)
                if latest.parentId != nil, latest.reply == .resume,
                   let question = BotHandoffLedger.needsInputQuestion(finalText) {
                    latest.status = .needsInput
                    latest.outcome = .needsInput
                    let text = BotHandoffLedger.clipText(question, max: BotHandoffLimits.defaultLimits.briefMax)
                    latest.recordClarification(sender: latest.assigneeBotId, text: text, at: end)
                    latest.question = text
                    latest.answer = nil
                    latest.answeredByBotId = nil
                } else {
                    latest.status = .completed
                    latest.outcome = .done
                }
            }
        }
        if latest.status.isTerminal { latest.finishedAt = end }
        guard !Task.isCancelled else { return }
        await persistHandoff(latest)
        if latest.status == .failed, let roomId = latest.roomId,
           await store.appendHandoffRoomFailure(parent: latest) {
            _ = await BotRoomStore.shared.recordRoomActivity(
                roomId: roomId, botId: latest.assigneeBotId, activity: .noSignal
            )
        }
    }

    /// Mirror a delegated Bot's pending card to the originating conversation
    /// only. Never grant access to that conversation through the tool API.
    func approvalOrigin(forSession sessionId: String, botId: String) async -> String? {
        let store = ChatStore.shared
        guard let id = activeHandoffIdBySession[sessionId],
              let record = await store.getHandoff(id), record.parentId != nil,
              record.assigneeBotId == botId, record.assigneeThreadId == sessionId,
              !record.status.isTerminal,
              let root = await store.getHandoff(record.rootId), root.parentId == nil,
              root.requesterThreadId != sessionId,
              await store.handoffEndpoint(botId: botId, threadId: sessionId) != nil,
              await store.handoffEndpoint(botId: root.requesterBotId, threadId: root.requesterThreadId) != nil,
              activeHandoffIdBySession[sessionId] == id else { return nil }
        return root.requesterThreadId
    }

    // MARK: - Answering, Cancellation & Status Queries

    private func answerHandoff(id: String, answer: String, fromBotId: String, threadId: String) async -> CoordinateOutcome {
        guard var record = await ChatStore.shared.getHandoff(id),
              record.requesterBotId == fromBotId, record.requesterThreadId == threadId,
              let parentId = record.parentId, let parent = await ChatStore.shared.getHandoff(parentId),
              !parent.status.isTerminal else {
            return .error("No such request in this conversation.")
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
        guard let targetBot = await ChatStore.shared.getBot(record.assigneeBotId), !targetBot.isPrivate else {
            return .error("Teammate unavailable.")
        }

        let now = Date().timeIntervalSince1970
        let text = BotHandoffLedger.clipText(answer, max: BotHandoffLimits.defaultLimits.briefMax)
        record.recordClarification(sender: fromBotId, text: text, at: now)
        record.answer = text
        record.answeredByBotId = fromBotId
        record.reportedAt = nil
        record.status = .queued
        record.outcome = nil
        record.lastActivityAt = now
        await persistHandoff(record)

        scheduleTurn(record)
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
        // Cancelling a queued request must never stop the unrelated turn
        // that currently owns this teammate's session.
        if activeHandoffIdBySession[record.assigneeThreadId] == id {
            LocalSwiftBotRuntime.shared.cancelHandoff(id: id, sessionId: record.assigneeThreadId)
        }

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

        await kickTickingIfActive()
        return true
    }

    func handoffsForThread(_ threadId: String, botId: String, handoffId: String?) async -> [BotHandoffRecord] {
        guard await ChatStore.shared.handoffEndpoint(botId: botId, threadId: threadId) != nil else { return [] }
        if let hid = handoffId?.trimmingCharacters(in: .whitespacesAndNewlines), !hid.isEmpty {
            if let rec = await ChatStore.shared.getHandoff(hid),
               BotHandoffLedger.belongsToThread(rec, botId: botId, threadId: threadId) {
                return [rec]
            }
            return []
        }
        let records = await ChatStore.shared.listHandoffsInThread(threadId, openOnly: false)
        return records.filter { BotHandoffLedger.belongsToThread($0, botId: botId, threadId: threadId) }
    }
}
