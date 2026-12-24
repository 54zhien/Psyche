//
//  BotRoomOrchestrator.swift
//  Psyche - Multi-Bot Group Room Turn Execution Engine (Agent/Bots)
//
//  Coordinates sequential multi-Bot turns inside group rooms using
//  BotRoomEngine, BotRoomMemberLock, BotRoomContextTracker, and
//  LocalSwiftBotRuntime. Strictly excludes Private Bots.
//

import Combine
import Foundation

@MainActor
final class BotRoomOrchestrator: ObservableObject {
    static let shared = BotRoomOrchestrator()

    @Published private(set) var activeRoundRoomIds: Set<String> = []
    @Published private(set) var activeSpeakerByRoom: [String: String] = [:]
    @Published private(set) var speakerPhaseByRoom: [String: BloubActivity] = [:]

    let memberLock = BotRoomMemberLock()
    let contextTracker = BotRoomContextTracker()
    let activityLog = BotRoomActivityLog()
    let turnLevels = BotRoomTurnLevelTracker()
    let pendingThreadCloses = BotRoomPendingThreadClose()

    private var runningRounds: [String: Task<Void, Never>] = [:]
    /// Generation token of the round task that currently owns each room's
    /// orchestration state. A superseded round's cleanup checks this so it can
    /// never clear `runningRounds` / `activeSpeakerByRoom` / the member lock
    /// that a newer round has already claimed.
    private var roundGenerations: [String: UUID] = [:]
    /// Token of the turn that currently owns `activeSpeakerByRoom` / the member
    /// lock for a room; the turn's `defer` releases them only if it still owns
    /// the token.
    private var activeTurnTokens: [String: UUID] = [:]
    private var activeRuntimeByRoom: [String: (sessionId: String, prompt: String)] = [:]
    private var submissionGates: [String: SubmissionGate] = [:]
    private var stopVersions: [String: UUID] = [:]
    /// Human and bot mentions share one FIFO worker per room. Only an explicit
    /// stop cancels this work.
    private var pendingRoomWork: [String: [RoomWork]] = [:]

    private struct MentionResponderBatch {
        let targets: [BotRosterMember]
        let triggerMessage: BotRoomMessage
    }

    private struct HumanRoundBatch {
        let room: BotRoom
        let members: [BotRosterMember]
        let steps: [BotRoomRoundStep]
        let triggerMessage: BotRoomMessage
        let held: [String]
        let released: [String]
        let completion: CheckedContinuation<RoomRoundSummary, Never>
    }

    private enum RoomWork {
        case human(HumanRoundBatch)
        case mention(MentionResponderBatch)
    }

    /// Serialize the short save and routing steps in submission order. The
    /// gate is released as soon as the batch is queued, before generation.
    @MainActor
    private final class SubmissionGate {
        private var finished = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard !finished else { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func finish() {
            guard !finished else { return }
            finished = true
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.resume() }
        }
    }

    private func finishSubmission(_ gate: SubmissionGate, roomId: String) {
        gate.finish()
        if submissionGates[roomId] === gate {
            submissionGates.removeValue(forKey: roomId)
        }
    }

    private func cancelOwnedRuntime(sessionId: String, prompt: String) {
        guard let vm = ViewModelCache.shared.get(for: sessionId),
              vm.isolatedBotTurn?.prompt.content == prompt.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        LocalSwiftBotRuntime.shared.cancel(sessionId: sessionId)
    }

    private init() {}

    private func resolveRoom(_ roomId: String) async -> BotRoom? {
        if let cached = BotRoomStore.shared.room(id: roomId) { return cached }
        return await ChatStore.shared.getRoom(roomId)
    }

    struct RoomRoundSummary: Equatable, Sendable {
        let roomId: String
        let respondedBotIds: [String]
        let passedBotIds: [String]
        let heldBotIds: [String]
        let releasedBotIds: [String]
        let stopped: Bool
    }

    @MainActor
    private final class RoundAccumulator {
        var respondedBotIds: [String] = []
        var passedBotIds: [String] = []
        var stopped: Bool = false
    }

    // MARK: - Human Message Round Execution

    func sendHumanMessage(
        roomId: String,
        text: String,
        attachments: [BotRoomAttachment] = [],
        senderName: String = "User",
        addressedBotIds: [String]? = nil
    ) async -> RoomRoundSummary? {
        let isStop = BotRoomEngine.isStopCommand(text)
        if isStop { stopRound(roomId: roomId) }
        let stopVersion = stopVersions[roomId]
        let previous = submissionGates[roomId]
        let gate = SubmissionGate()
        submissionGates[roomId] = gate
        if let previous { await previous.wait() }
        defer { finishSubmission(gate, roomId: roomId) }

        guard var room = await resolveRoom(roomId) else {
            return nil
        }

        let allBots = await resolvedBotList()
        let memberRoster = hydratedRoomRoster(for: room, bots: allBots)
        // Resolve mentions through the same routing rules, including @everyone
        // and selected IDs for members with identical names.
        let mentionedBotIds = BotRoomEngine.selectResponders(
            messageText: text, members: memberRoster, heldIds: [], defaultResponder: .none,
            addressedBotIds: addressedBotIds
        ).map(\.id)

        let now = Date()
        let humanMessage = BotRoomMessage(
            roomId: roomId,
            senderKind: .person,
            senderId: "user",
            senderName: senderName,
            text: text,
            mentionedBotIds: mentionedBotIds,
            passIndex: 1,
            createdAt: now,
            attachments: attachments
        )
        await BotRoomStore.shared.appendMessage(humanMessage)

        // A person's line reopens a thread closed by a bot and cancels any
        // pending close requested during the previous turn.
        pendingThreadCloses.cancel(threadId: roomId)
        if var latest = await resolveRoom(roomId) {
            var reopened = false
            if room.threadClosed || latest.threadClosed {
                latest.threadClosed = false
                latest.threadClosedAt = nil
                latest.threadClosedByBotId = nil
                latest.threadClosedByName = nil
                reopened = true
            }
            let since = BotRoomFeedSincePolicy.resolvedSince(existing: latest.feedSince, now: now.timeIntervalSince1970)
            if latest.feedSince != since {
                latest.feedSince = since
                reopened = true
            }
            if reopened {
                latest.updatedAt = Date()
                await ChatStore.shared.upsertRoom(latest)
                await BotRoomStore.shared.reload()
                room = latest
            } else {
                room = latest
            }
        }

        if isStop {
            return RoomRoundSummary(
                roomId: roomId,
                respondedBotIds: [],
                passedBotIds: [],
                heldBotIds: [],
                releasedBotIds: [],
                stopped: true
            )
        }

        guard stopVersions[roomId] == stopVersion else {
            return RoomRoundSummary(
                roomId: roomId, respondedBotIds: [], passedBotIds: [],
                heldBotIds: [], releasedBotIds: [], stopped: true
            )
        }

        let directive = BotRoomEngine.classifyHoldDirective(text, mentioned: mentionedBotIds)
        let holdChange = BotRoomEngine.applyHoldDirective(
            holds: room.holds,
            directive: directive,
            memberIds: memberRoster.map(\.id),
            at: now.timeIntervalSince1970
        )
        if holdChange.holds != room.holds {
            room.holds = holdChange.holds
            room.updatedAt = Date()
            await ChatStore.shared.upsertRoom(room)
            await BotRoomStore.shared.reload()
        }

        let priorMessages = await ChatStore.shared.listRoomMessages(roomId: roomId, limit: 40)
            .filter { $0.id != humanMessage.id }
        let heldIds = Set(room.holds.keys)
        var responders = BotRoomEngine.selectResponders(
            messageText: text,
            members: memberRoster,
            heldIds: heldIds,
            defaultResponder: room.defaultResponder,
            history: priorMessages.map { $0.asHistoryEntry() },
            addressedBotIds: addressedBotIds
        )
        // A steer addressee narrows an unnamed human line to that member and
        // is consumed once the line has been aimed.
        if let steerId = room.steerAddressee,
           let steerMember = memberRoster.first(where: { $0.id == steerId && !$0.isPrivate && !$0.isHidden }),
           !heldIds.contains(steerId) {
            if (addressedBotIds ?? mentionedBotIds).isEmpty || mentionedBotIds.contains(steerId) {
                if mentionedBotIds.isEmpty { responders = [steerMember] }
                var cleared = room
                cleared.steerAddressee = nil
                cleared.updatedAt = Date()
                await ChatStore.shared.upsertRoom(cleared)
                await BotRoomStore.shared.reload()
                room = cleared
            }
        }
        // An attachment-only post still needs an audience even when the room's
        // default responder is `none`: fall back to the auto lead pick.
        if responders.isEmpty,
           text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !attachments.isEmpty {
            responders = BotRoomEngine.selectResponders(
                messageText: "",
                members: memberRoster,
                heldIds: heldIds,
                defaultResponder: .auto(fallbackBotId: nil),
                history: priorMessages.map { $0.asHistoryEntry() }
            )
        }

        let steps = BotRoomEngine.roundSteps(
            responders: responders.map(\.id),
            turnsPerMember: room.turnsPerMember
        )
        guard !steps.isEmpty else {
            return RoomRoundSummary(
                roomId: roomId,
                respondedBotIds: [],
                passedBotIds: [],
                heldBotIds: holdChange.held,
                releasedBotIds: holdChange.released,
                stopped: false
            )
        }

        guard stopVersions[roomId] == stopVersion else {
            return RoomRoundSummary(
                roomId: roomId, respondedBotIds: [], passedBotIds: [],
                heldBotIds: holdChange.held, releasedBotIds: holdChange.released, stopped: true
            )
        }
        return await withCheckedContinuation { completion in
            let batch = HumanRoundBatch(
                room: room, members: memberRoster, steps: steps, triggerMessage: humanMessage,
                held: holdChange.held, released: holdChange.released, completion: completion
            )
            pendingRoomWork[roomId, default: []].append(.human(batch))
            ensureRoomWorker(roomId: roomId)
            finishSubmission(gate, roomId: roomId)
        }
    }

    // MARK: - Bot-Initiated Room Post (`post_to_room`)

    func postFromBot(
        roomId: String,
        fromBot: BotProfile,
        text: String,
        triggerResponders: Bool = true
    ) async -> (ok: Bool, message: String, messageId: String?) {
        if fromBot.isPrivate {
            return (false, "Private Bots cannot post to group rooms.", nil)
        }

        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            return (false, "Message text cannot be empty.", nil)
        }

        guard var room = await resolveRoom(roomId) else {
            return (false, "Room '\(roomId)' was not found.", nil)
        }

        guard room.memberBotIds.contains(fromBot.id) || fromBot.isMain else {
            return (false, "@\(fromBot.name) is not a member of room \"\(room.name)\".", nil)
        }

        let now = Date().timeIntervalSince1970
        // A bot's reply reopens a closed thread, matching upstream
        // room-thread-close semantics.
        if room.threadClosed {
            room.threadClosed = false
            room.threadClosedAt = nil
            room.threadClosedByBotId = nil
            room.threadClosedByName = nil
        }
        let since = BotRoomFeedSincePolicy.resolvedSince(existing: room.feedSince, now: now)
        if room.feedSince != since {
            room.feedSince = since
        }
        let lastHumanAt = await ChatStore.shared.lastHumanMessageTimestamp(roomId: roomId)
        let decision = BotRoomEngine.decideRoomPost(
            budget: room.postBudget,
            attempt: BotRoomPostAttempt(
                botId: fromBot.id,
                botName: fromBot.name,
                text: trimmedText,
                now: now,
                lastHumanAt: lastHumanAt
            )
        )

        room.postBudget = decision.budget
        room.updatedAt = Date()
        await ChatStore.shared.upsertRoom(room)
        await BotRoomStore.shared.reload()

        if case .refused(_, let refusalMsg, _) = decision {
            return (false, refusalMsg, nil)
        }

        let allBots = await resolvedBotList()
        let memberRoster = hydratedRoomRoster(for: room, bots: allBots)
        let mentionedMembers = BotMentionBoundary.extractMentionedBots(
            in: trimmedText,
            members: memberRoster,
            ignoreQuoted: true
        )

        let message = BotRoomMessage(
            roomId: roomId,
            senderKind: .bot,
            senderId: fromBot.id,
            senderName: fromBot.name,
            text: trimmedText,
            mentionedBotIds: mentionedMembers.map(\.id),
            passIndex: 1,
            createdAt: Date(timeIntervalSince1970: now)
        )
        await BotRoomStore.shared.appendMessage(message)
        await recordActivity(roomId: roomId, botId: fromBot.id, activity: .working, note: "Posted to room")

        if triggerResponders {
            let heldIds = Set(room.holds.keys)
            let targets = mentionedMembers.filter {
                $0.id != fromBot.id && !heldIds.contains($0.id) && !$0.isPrivate && !$0.isHidden
            }
            if !targets.isEmpty {
                enqueueMentionBatch(
                    roomId: roomId,
                    targets: targets,
                    triggerMessage: message
                )
            }
        }

        return (true, "Posted to room \"\(room.name)\".", message.id)
    }

    // MARK: - Stop & Cancellation

    func stopRound(roomId: String) {
        // Explicit Stop owns cancellation, including work waiting in the room.
        stopVersions[roomId] = UUID()
        roundGenerations.removeValue(forKey: roomId)
        runningRounds[roomId]?.cancel()
        runningRounds.removeValue(forKey: roomId)
        let pending = pendingRoomWork.removeValue(forKey: roomId) ?? []
        for work in pending {
            if case .human(let batch) = work {
                batch.completion.resume(returning: RoomRoundSummary(
                    roomId: roomId, respondedBotIds: [], passedBotIds: [],
                    heldBotIds: batch.held, releasedBotIds: batch.released, stopped: true
                ))
            }
        }
        if let runtime = activeRuntimeByRoom.removeValue(forKey: roomId) {
            cancelOwnedRuntime(sessionId: runtime.sessionId, prompt: runtime.prompt)
        }
        activeTurnTokens.removeValue(forKey: roomId)
        activeSpeakerByRoom.removeValue(forKey: roomId)
        speakerPhaseByRoom.removeValue(forKey: roomId)
        activeRoundRoomIds.remove(roomId)
        pendingThreadCloses.cancel(threadId: roomId)
        memberLock.releaseThread(roomId)
    }

    // MARK: - Private Turn Execution Helpers

    private struct StepExecutionOutcome {
        let posted: Bool
        let passed: Bool
        let cancelled: Bool
        var terminal = false
    }

    private final class TimeoutFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        func mark() {
            lock.lock()
            value = true
            lock.unlock()
        }

        var fired: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private func contextSettings(for room: BotRoom) -> BotRoomContextSettings {
        let prefs = room.contextSettings
        return BotRoomContextSettings(
            autoCompact: prefs.autoCompact,
            roomCompactAt: prefs.roomCompactAt,
            roomSessions: prefs.roomSessions
        )
    }

    private func recordActivity(
        roomId: String,
        botId: String,
        threadId: String = "",
        activity: BotRoomActivity,
        note: String? = nil
    ) async {
        _ = activityLog.set(roomId: roomId, botId: botId, threadId: threadId, activity: activity)
        _ = await BotRoomStore.shared.recordRoomActivity(
            roomId: roomId,
            botId: botId,
            activity: activity,
            threadId: threadId,
            note: note
        )
    }

    private func consumePointedContext(roomId: String, botId: String) async -> String {
        guard var current = await resolveRoom(roomId) else { return "" }
        guard var pick = current.pointed, !pick.isEmpty else { return "" }
        let text = pick.takeBlock(for: botId)
        current.pointed = pick.isEmpty ? nil : pick
        current.updatedAt = Date()
        await ChatStore.shared.upsertRoom(current)
        await BotRoomStore.shared.reload()
        return text
    }

    /// A room failure is a visible message with a stable, user-facing explanation.
    /// It never starts another bot turn.
    private func appendRoomFeedback(
        roomId: String, botId: String, botName: String, passIndex: Int, text: String
    ) async {
        guard !Task.isCancelled else { return }
        await BotRoomStore.shared.appendMessage(BotRoomMessage(
            roomId: roomId, senderKind: .bot, senderId: botId, senderName: botName,
            text: text, passIndex: passIndex
        ))
    }

    private func executeRoomTurn(
        room: BotRoom,
        bot: BotProfile,
        allBots: [BotProfile],
        passIndex: Int,
        isFinalPass: Bool,
        fallbackTrigger: BotRoomMessage,
        enforcePostBudget: Bool = false,
        deferThreadClose: Bool = false
    ) async -> StepExecutionOutcome {
        guard !bot.isPrivate else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: false)
        }
        // A thread closed by a bot stays silent until a person or another bot
        // reopens it.
        guard !room.threadClosed else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: false)
        }
        if BotRoomFolderPolicy.missingFolderMessage(for: room.workingDirectory ?? room.folder) != nil {
            await appendRoomFeedback(
                roomId: room.id, botId: bot.id, botName: bot.name, passIndex: passIndex,
                text: AppLocalized("I couldn't respond because the room folder is unavailable.")
            )
            return StepExecutionOutcome(posted: !Task.isCancelled, passed: false, cancelled: Task.isCancelled, terminal: true)
        }

        let turnToken = UUID()
        activeTurnTokens[room.id] = turnToken
        activeSpeakerByRoom[room.id] = bot.id
        speakerPhaseByRoom[room.id] = .thinking
        memberLock.claim(botId: bot.id, threadId: room.id)
        let releaseTurnLevel = turnLevels.dispatched(
            threadId: room.id,
            botId: bot.id,
            level: room.turnLevel ?? "default"
        )
        await recordActivity(roomId: room.id, botId: bot.id, activity: .working)
        defer {
            releaseTurnLevel()
            // A stopped turn can unwind after a newer turn has already claimed
            // the room's speaker slot and member lock — only the current owner
            // releases them.
            if activeTurnTokens[room.id] == turnToken {
                activeTurnTokens.removeValue(forKey: room.id)
                activeRuntimeByRoom.removeValue(forKey: room.id)
                speakerPhaseByRoom.removeValue(forKey: room.id)
                memberLock.release(botId: bot.id, threadId: room.id)
                if activeSpeakerByRoom[room.id] == bot.id {
                    activeSpeakerByRoom.removeValue(forKey: room.id)
                }
            }
            Task { @MainActor [weak self] in
                guard let self, self.activeSpeakerByRoom[room.id] != bot.id,
                      self.activityLog.of(roomId: room.id, botId: bot.id).activity == .working else { return }
                await self.recordActivity(roomId: room.id, botId: bot.id, activity: .idle)
            }
        }

        let memberRoster = hydratedRoomRoster(for: room, bots: allBots)
        let memberIdSet = Set(memberRoster.map(\.id))
        let selfMember = memberRoster.first(where: { $0.id == bot.id })
            ?? AIChatViewModel.rosterMember(for: bot)
        let outsidePeers = allBots
            .filter { !$0.isPrivate && !memberIdSet.contains($0.id) }
            .map { AIChatViewModel.rosterMember(for: $0) }

        let storedMessages = await ChatStore.shared.listRoomMessages(roomId: room.id, limit: 40)
        // Later human messages may already be visible while this older batch
        // waits. They belong to their own queued turn.
        let recentMessages = storedMessages.filter {
            $0.senderKind != .person || $0.createdAt <= fallbackTrigger.createdAt
        }
        let directlyAddressed = passIndex == 1 && fallbackTrigger.senderKind == .person
            && fallbackTrigger.mentionedBotIds.contains(bot.id)
        let triggerMsg = passIndex == 1 ? fallbackTrigger : (recentMessages.last ?? fallbackTrigger)

        let finalNotice = BotRoomEngine.finalTurnBlock(
            turnsPerMember: room.turnsPerMember,
            isFinalPass: isFinalPass
        )

        let modelId = BotStore.shared.resolvedDefaultModelId(for: bot)
        let roomSession = await ChatStore.shared.ensureBotRoomSession(
            botId: bot.id,
            roomId: room.id,
            roomName: room.name,
            modelId: modelId
        )

        // Stage every attachment referenced by the transcript into this Bot's
        // `/var/psyche/attachments` directory so file/terminal tools can read it.
        let history = recentMessages.filter { $0.id != triggerMsg.id }
        let transcriptMessages = history + [triggerMsg]
        let stagedAttachmentPaths = await BotRoomAttachmentStaging.stage(
            transcriptMessages.flatMap(\.attachments),
            sessionId: roomSession.id
        )
        let resolveAttachmentPath: (BotRoomAttachment) -> String = { attachment in
            stagedAttachmentPaths[attachment.id]
                ?? BotRoomAttachmentStorage.fileURL(for: attachment).path
        }
        let historyTranscript = history
            .map { $0.asTranscriptMessage(attachmentPathResolver: resolveAttachmentPath) }

        let runtime = LocalSwiftBotRuntime.shared
        let pendingReset = contextTracker.dispatch(
            threadId: room.id,
            botId: bot.id,
            settings: contextSettings(for: room)
        )
        let resetNotice: String = {
            guard let reset = pendingReset else { return "" }
            return "Your room context is being reset (\(reset.reason.rawValue), \(reset.percent)%)."
        }()

        let pickText = await consumePointedContext(roomId: room.id, botId: bot.id)
        var steerNotice = ""
        if let steer = room.steerAddressee {
            steerNotice = steer == bot.id
                ? "The human aimed the current line at you."
                : "The human aimed the current line at @\(steer)."
        }
        if !pickText.isEmpty {
            let pointed = "Pointed context:\n\(pickText)"
            steerNotice = steerNotice.isEmpty ? pointed : steerNotice + "\n\n" + pointed
        }
        if let budget = room.turnBudget {
            let line = "Turn budget: up to \(budget) room post\(budget == 1 ? "" : "s") from you in this round."
            steerNotice = steerNotice.isEmpty ? line : steerNotice + "\n" + line
        }
        if let level = turnLevels.activeLevel(threadId: room.id, botId: bot.id), !level.isEmpty {
            let line = "Turn level: \(level)."
            steerNotice = steerNotice.isEmpty ? line : steerNotice + "\n" + line
        }

        let prompt = BotRoomEngine.formatRoomTurnPrompt(
            roomName: room.name,
            roomTopic: room.topic,
            selfBot: selfMember,
            members: memberRoster,
            outsidePeers: outsidePeers,
            recentMessages: historyTranscript,
            triggeringMessage: triggerMsg.asTranscriptMessage(attachmentPathResolver: resolveAttachmentPath),
            finalTurnNotice: finalNotice,
            steerNotice: [resetNotice, steerNotice].filter { !$0.isEmpty }.joined(separator: "\n"),
            workingDirectory: room.workingDirectory ?? room.folder,
            explicitlyAddressed: directlyAddressed
        )

        let effectiveTimeoutMinutes = BotRoomTurnTimeout.effectiveRoomTurnTimeoutMinutes(
            global: nil,
            override: room.turnTimeoutMinutes
        )
        let timeoutMs = BotRoomTurnTimeout.roomTurnTimeoutMs(minutes: effectiveTimeoutMinutes)
        let timeoutFlag = TimeoutFlag()
        guard !Task.isCancelled, activeTurnTokens[room.id] == turnToken else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
        }
        activeRuntimeByRoom[room.id] = (roomSession.id, prompt)
        let runtimeStartedAt = Date()
        let source = runtime.sendTurn(BotTurnRequest(
            botId: bot.id,
            sessionId: roomSession.id,
            prompt: prompt,
            initiator: .handoff
        ))

        // Finish the consumer stream at the deadline even if the provider takes
        // time to unwind after cancellation.
        let stream = AsyncStream<BotRuntimeEvent> { continuation in
            let relay = Task { @MainActor in
                for await event in source {
                    if Task.isCancelled { break }
                    continuation.yield(event)
                }
                continuation.finish()
            }
            let timer: Task<Void, Never>? = timeoutMs.map { milliseconds in
                Task { @MainActor in
                    do {
                        try await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000)
                        timeoutFlag.mark()
                        self.cancelOwnedRuntime(sessionId: roomSession.id, prompt: prompt)
                        continuation.finish()
                    } catch {
                        // The turn finished before its deadline.
                    }
                }
            }
            continuation.onTermination = { _ in
                relay.cancel()
                timer?.cancel()
            }
        }

        // The isolated runtime currently publishes completion through its stream.
        // Observe the same session's live blocks for tool and text phases.
        let phaseMonitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.activeTurnTokens[room.id] == turnToken else { return }
                if let vm = ViewModelCache.shared.get(for: roomSession.id),
                   let turn = vm.isolatedBotTurn,
                   turn.prompt.content == prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                   let answer = BotReplyBoundary.response(
                    after: turn.prompt.id, in: vm.messages,
                    id: { $0.id },
                    startsAnotherTurn: { $0.role == .user && !$0.isQueued && !$0.isInternalBridge },
                    isAssistant: { $0.role == .assistant && !$0.isInternalBridge }
                   ) {
                    let phase: BloubActivity
                    if BotApprovalCenter.shared.pending.contains(where: { $0.sessionId == roomSession.id })
                        || !UserAskCenter.shared.pendingAsks(inSession: roomSession.id).isEmpty {
                        phase = .notify
                    } else if let block = answer.blocks.last {
                        phase = AIChatViewModel.portraitPhase(kind: block.kind, status: block.toolStatus,
                                                            empty: block.content.isEmpty)
                    } else {
                        phase = .thinking
                    }
                    if self.speakerPhaseByRoom[room.id] != phase {
                        self.speakerPhaseByRoom[room.id] = phase
                    }
                }
                do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return }
            }
        }
        defer { phaseMonitor.cancel() }

        var finalText: String?
        var failed = false
        for await event in stream {
            if Task.isCancelled {
                cancelOwnedRuntime(sessionId: roomSession.id, prompt: prompt)
                return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
            }
            guard activeTurnTokens[room.id] == turnToken else {
                return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
            }
            switch event {
            case .started:
                break
            case .textDelta(let text):
                if !text.isEmpty { speakerPhaseByRoom[room.id] = .play }
            case .toolActivity:
                speakerPhaseByRoom[room.id] = .orbit
            case .completed(let text):
                finalText = text
            case .failed, .cancelled:
                failed = true
            }
        }
        guard !Task.isCancelled, activeTurnTokens[room.id] == turnToken else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
        }

        // A tool may already have posted to this room. Do not duplicate its
        // message or add a failure notice after the bot has delivered an answer.
        let delivered = await ChatStore.shared.listRoomMessages(roomId: room.id, limit: 100).filter {
            $0.senderKind == .bot && $0.senderId == bot.id && $0.createdAt >= runtimeStartedAt
        }
        guard !Task.isCancelled, activeTurnTokens[room.id] == turnToken else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
        }
        let disposition = BotRoomEngine.roomReplyDisposition(finalText, explicitlyAddressed: directlyAddressed)
        if timeoutFlag.fired || failed || disposition == .unanswered {
            if !delivered.isEmpty {
                return StepExecutionOutcome(posted: true, passed: false, cancelled: false)
            }
            let message = timeoutFlag.fired
                ? AppLocalized("I couldn't finish answering before the time limit. Please try again.")
                : AppLocalized("I couldn't answer this message. Please try again.")
            await appendRoomFeedback(
                roomId: room.id, botId: bot.id, botName: bot.name, passIndex: passIndex, text: message
            )
            return StepExecutionOutcome(posted: !Task.isCancelled, passed: false, cancelled: Task.isCancelled, terminal: true)
        }
        if disposition == .pass {
            return StepExecutionOutcome(posted: !delivered.isEmpty, passed: delivered.isEmpty, cancelled: false)
        }
        guard case .reply(let reply) = disposition else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: false)
        }
        if delivered.contains(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == reply }) {
            return StepExecutionOutcome(posted: true, passed: false, cancelled: false)
        }

        let now = Date().timeIntervalSince1970
        if enforcePostBudget {
            var latestRoom = await resolveRoom(room.id) ?? room
            let lastHumanAt = await ChatStore.shared.lastHumanMessageTimestamp(roomId: room.id)
            let decision = BotRoomEngine.decideRoomPost(
                budget: latestRoom.postBudget,
                attempt: BotRoomPostAttempt(
                    botId: bot.id,
                    botName: bot.name,
                    text: reply,
                    now: now,
                    lastHumanAt: lastHumanAt
                )
            )
            latestRoom.postBudget = decision.budget
            latestRoom.updatedAt = Date()
            await ChatStore.shared.upsertRoom(latestRoom)
            await BotRoomStore.shared.reload()
            guard decision.isAllowed else {
                return StepExecutionOutcome(posted: false, passed: false, cancelled: false)
            }
        }

        let mentionedInReply = BotMentionBoundary.extractMentionedBots(
            in: reply,
            members: memberRoster,
            ignoreQuoted: true
        ).map(\.id)

        guard !Task.isCancelled, activeTurnTokens[room.id] == turnToken else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
        }
        let botMessage = BotRoomMessage(
            roomId: room.id,
            senderKind: .bot,
            senderId: bot.id,
            senderName: bot.name,
            text: reply,
            mentionedBotIds: mentionedInReply,
            passIndex: passIndex,
            createdAt: Date(timeIntervalSince1970: now)
        )
        await BotRoomStore.shared.appendMessage(botMessage)

        if !deferThreadClose {
            await applyPendingThreadClose(roomId: room.id, trigger: fallbackTrigger)
        }
        return StepExecutionOutcome(posted: true, passed: false, cancelled: false)
    }

    private func applyPendingThreadClose(roomId: String, trigger: BotRoomMessage) async {
        guard let close = pendingThreadCloses.take(threadId: roomId) else { return }
        let lastHumanAt = await ChatStore.shared.lastHumanMessageTimestamp(roomId: roomId)
        // A newer human message reopens the room and must still be answered.
        guard !Task.isCancelled,
              lastHumanAt == nil || lastHumanAt! <= trigger.createdAt.timeIntervalSince1970 else { return }
        _ = await BotRoomStore.shared.closeRoomThread(
            roomId: roomId, byBotId: close.byBotId, byBotName: close.byBotName
        )
    }

    // MARK: - Serialized Room Work

    private func enqueueMentionBatch(
        roomId: String,
        targets: [BotRosterMember],
        triggerMessage: BotRoomMessage
    ) {
        let batch = MentionResponderBatch(targets: targets, triggerMessage: triggerMessage)
        pendingRoomWork[roomId, default: []].append(.mention(batch))
        ensureRoomWorker(roomId: roomId)
    }

    private func ensureRoomWorker(roomId: String) {
        guard roundGenerations[roomId] == nil else { return }
        let generation = UUID()
        roundGenerations[roomId] = generation
        activeRoundRoomIds.insert(roomId)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.finishRound(roomId: roomId, generation: generation) }
            while !Task.isCancelled, self.roundGenerations[roomId] == generation {
                guard var queue = self.pendingRoomWork[roomId], !queue.isEmpty else { break }
                let work = queue.removeFirst()
                if queue.isEmpty {
                    self.pendingRoomWork.removeValue(forKey: roomId)
                } else {
                    self.pendingRoomWork[roomId] = queue
                }
                switch work {
                case .human(let batch):
                    let summary = await self.runHumanBatch(batch)
                    batch.completion.resume(returning: summary)
                case .mention(let batch):
                    await self.runMentionBatch(roomId: roomId, batch: batch)
                }
            }
        }
        runningRounds[roomId] = task
    }

    private func runHumanBatch(_ batch: HumanRoundBatch) async -> RoomRoundSummary {
        let accumulator = RoundAccumulator()
        var finishedWithoutAnswer = Set<String>()
        // Let every member explicitly named by the human take their turn
        // before honoring a close requested by an earlier member.
        let deferClose = batch.triggerMessage.mentionedBotIds.count > 1
        for step in batch.steps {
            if finishedWithoutAnswer.contains(step.botId) { continue }
            guard !Task.isCancelled else {
                accumulator.stopped = true
                break
            }
            let bots = await resolvedBotList()
            let room = await resolveRoom(batch.room.id) ?? batch.room
            guard !Task.isCancelled else {
                accumulator.stopped = true
                break
            }
            if room.holds[step.botId] != nil || !room.memberBotIds.contains(step.botId) { continue }
            if let budget = room.turnBudget,
               accumulator.respondedBotIds.filter({ $0 == step.botId }).count >= budget { continue }
            guard let bot = bots.first(where: { $0.id == step.botId }), !bot.isPrivate else {
                if let member = batch.members.first(where: { $0.id == step.botId }), step.passIndex == 1 {
                    await appendRoomFeedback(
                        roomId: room.id, botId: member.id, botName: member.name, passIndex: step.passIndex,
                        text: AppLocalized("I couldn't respond because this Bot is unavailable.")
                    )
                    if !Task.isCancelled { accumulator.respondedBotIds.append(step.botId) }
                }
                continue
            }
            let outcome = await executeRoomTurn(
                room: room, bot: bot, allBots: bots, passIndex: step.passIndex,
                isFinalPass: step.isFinalPass, fallbackTrigger: batch.triggerMessage,
                deferThreadClose: deferClose
            )
            if outcome.terminal { finishedWithoutAnswer.insert(bot.id) }
            if outcome.cancelled {
                accumulator.stopped = true
                break
            }
            if outcome.passed {
                accumulator.passedBotIds.append(bot.id)
            } else if outcome.posted {
                accumulator.respondedBotIds.append(bot.id)
            }
        }
        if deferClose, !Task.isCancelled {
            await applyPendingThreadClose(roomId: batch.room.id, trigger: batch.triggerMessage)
        }
        return RoomRoundSummary(
            roomId: batch.room.id, respondedBotIds: accumulator.respondedBotIds,
            passedBotIds: accumulator.passedBotIds, heldBotIds: batch.held,
            releasedBotIds: batch.released, stopped: accumulator.stopped || Task.isCancelled
        )
    }

    private func runMentionBatch(roomId: String, batch: MentionResponderBatch) async {
        for target in batch.targets {
            let targetId = target.id
            guard !Task.isCancelled, let room = await resolveRoom(roomId) else { break }
            if room.holds[targetId] != nil { continue }
            let now = Date().timeIntervalSince1970
            if let trippedAt = room.postBudget.trippedAt,
               now - trippedAt < BotRoomEngine.breakerCooldownSec { break }
            let allBots = await resolvedBotList()
            guard !Task.isCancelled else { break }
            guard let targetBot = allBots.first(where: { $0.id == targetId }),
                  !targetBot.isPrivate else {
                await appendRoomFeedback(
                    roomId: roomId, botId: targetId, botName: target.name, passIndex: 1,
                    text: AppLocalized("I couldn't respond because this Bot is unavailable.")
                )
                continue
            }
            let outcome = await executeRoomTurn(
                room: room, bot: targetBot, allBots: allBots, passIndex: 1, isFinalPass: false,
                fallbackTrigger: batch.triggerMessage, enforcePostBudget: true
            )
            if outcome.cancelled { break }
        }
    }

    private func finishRound(roomId: String, generation: UUID) {
        guard roundGenerations[roomId] == generation else { return }
        roundGenerations.removeValue(forKey: roomId)
        runningRounds.removeValue(forKey: roomId)
        activeTurnTokens.removeValue(forKey: roomId)
        activeRuntimeByRoom.removeValue(forKey: roomId)
        activeSpeakerByRoom.removeValue(forKey: roomId)
        speakerPhaseByRoom.removeValue(forKey: roomId)
        activeRoundRoomIds.remove(roomId)
        memberLock.releaseThread(roomId)
    }

    private func resolvedBotList() async -> [BotProfile] {
        let cached = BotStore.shared.bots
        if !cached.isEmpty {
            return cached
        }
        return await ChatStore.shared.listBots()
    }

    private func hydratedRoomRoster(for room: BotRoom, bots: [BotProfile]) -> [BotRosterMember] {
        let byId = Dictionary(bots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return room.memberBotIds.compactMap { botId in
            guard let bot = byId[botId], !bot.isPrivate else { return nil }
            let busy: Bool = {
                guard let sid = bot.activeSessionId, !sid.isEmpty else { return false }
                return LocalSwiftBotRuntime.shared.isRunning(sessionId: sid)
                    || SessionActivityTracker.shared.isActive(sid)
            }()
            return AIChatViewModel.rosterMember(for: bot, busy: busy)
        }
    }
}
