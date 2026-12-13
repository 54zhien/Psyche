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

@MainActor
final class BotHandoffCoordinator: ObservableObject {
    static let shared = BotHandoffCoordinator()

    @Published private(set) var changeRevision: Int = 0

    /// Tracks the currently running handoff ID per Bot session ID so multi-hop
    /// `coordinate_bots` calls link onto the active parent assignment.
    private(set) var activeHandoffIdBySession: [String: String] = [:]
    private var runningTasks: [String: Task<Void, Never>] = [:]

    private init() {}

    private func notifyHandoffsChanged() {
        changeRevision &+= 1
        NotificationCenter.default.post(name: .botHandoffsDidChange, object: self)
    }

    private func persistHandoff(_ record: BotHandoffRecord) async {
        await ChatStore.shared.upsertHandoff(record)
        notifyHandoffsChanged()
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
                guard let targetProfile = BotStore.shared.bot(id: targetId)
                    ?? await ChatStore.shared.getBot(targetId) else {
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
            if existingParent.status == .waiting,
               LocalSwiftBotRuntime.shared.isRunning(sessionId: req.requesterThreadId) {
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
            let record = entry.record
            let targetBot = entry.target
            let requesterBot = req.requesterBot
            let task = Task { @MainActor in
                await self.dispatchHandoff(record, targetBot: targetBot, requesterBot: requesterBot)
            }
            runningTasks[record.id] = task
        }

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
    }

    // MARK: - Parent Settlement & Resume

    private func maybeResumeParent(after child: BotHandoffRecord) async {
        guard child.reply == .resume,
              let parentId = child.parentId,
              var parent = await ChatStore.shared.getHandoff(parentId),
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
            let name = BotStore.shared.bot(id: finished.assigneeBotId)?.name
                ?? (await ChatStore.shared.getBot(finished.assigneeBotId)?.name)
                ?? finished.assigneeBotId
            reportPairs.append((finished, name))
        }

        var questionPairs: [(record: BotHandoffRecord, assigneeName: String)] = []
        if shouldWakeForQuestion {
            let name = BotStore.shared.bot(id: child.assigneeBotId)?.name
                ?? (await ChatStore.shared.getBot(child.assigneeBotId)?.name)
                ?? child.assigneeBotId
            questionPairs.append((child, name))
        }

        guard let parentBot = BotStore.shared.bot(id: parent.assigneeBotId)
            ?? await ChatStore.shared.getBot(parent.assigneeBotId) else {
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
        guard let targetBot = BotStore.shared.bot(id: record.assigneeBotId)
            ?? await ChatStore.shared.getBot(record.assigneeBotId) else {
            return .error("Target bot '\(record.assigneeBotId)' was not found.")
        }
        guard let requesterBot = BotStore.shared.bot(id: fromBotId)
            ?? await ChatStore.shared.getBot(fromBotId) else {
            return .error("Requester bot '\(fromBotId)' was not found.")
        }

        let now = Date().timeIntervalSince1970
        record.answer = BotHandoffLedger.clipText(answer, max: BotHandoffLimits.defaultLimits.briefMax)
        record.answeredByBotId = fromBotId
        record.status = .queued
        record.outcome = nil
        record.lastActivityAt = now
        await persistHandoff(record)

        let task = Task { @MainActor in
            await self.dispatchHandoff(record, targetBot: targetBot, requesterBot: requesterBot)
        }
        runningTasks[record.id] = task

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

        let bot = BotStore.shared.bot(id: record.assigneeBotId)
            ?? await ChatStore.shared.getBot(record.assigneeBotId)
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
