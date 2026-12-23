//
//  BotRoomOrchestrator.swift
//  Psyche - Multi-Bot Group Room Turn Execution Engine (Agent/Bots)
//
//  Coordinates sequential multi-Bot turns inside group rooms using
//  BotRoomEngine, BotRoomMemberLock, BotRoomContextTracker, and
//  BotRuntimeRegistry. Strictly excludes Private Bots.
//

import Combine
import Foundation

@MainActor
final class BotRoomOrchestrator: ObservableObject {
    static let shared = BotRoomOrchestrator()

    @Published private(set) var activeRoundRoomIds: Set<String> = []
    @Published private(set) var activeSpeakerByRoom: [String: String] = [:]

    let memberLock = BotRoomMemberLock()
    let contextTracker = BotRoomContextTracker()
    let activityLog = BotRoomActivityLog()
    let turnLevels = BotRoomTurnLevelTracker()
    let pendingThreadCloses = BotRoomPendingThreadClose()
    let planStore = BotRoomPlanStore.shared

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
    /// Mention-triggered responder batches queued while a round is already
    /// running in the room. They drain inside that round's task, so Stop and a
    /// new human message always reach them.
    private var pendingMentionBatches: [String: [MentionResponderBatch]] = [:]

    private struct MentionResponderBatch {
        let targetBotIds: [String]
        let triggerMessage: BotRoomMessage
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
        senderName: String = "User"
    ) async -> RoomRoundSummary? {
        guard var room = await resolveRoom(roomId) else {
            return nil
        }

        let allBots = await resolvedBotList()
        let memberRoster = hydratedRoomRoster(for: room, bots: allBots)
        let mentionedMembers = BotMentionBoundary.extractMentionedBots(in: text, members: memberRoster)
        let mentionedBotIds = mentionedMembers.map(\.id)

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

        if BotRoomEngine.isStopCommand(text) {
            stopRound(roomId: roomId)
            return RoomRoundSummary(
                roomId: roomId,
                respondedBotIds: [],
                passedBotIds: [],
                heldBotIds: [],
                releasedBotIds: [],
                stopped: true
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
            history: priorMessages.map { $0.asHistoryEntry() }
        )
        // A steer addressee narrows an unnamed human line to that member and
        // is consumed once the line has been aimed.
        if let steerId = room.steerAddressee,
           let steerMember = memberRoster.first(where: { $0.id == steerId && !$0.isPrivate && !$0.isHidden }),
           !heldIds.contains(steerId) {
            if mentionedBotIds.isEmpty || mentionedBotIds.contains(steerId) {
                responders = [steerMember]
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

        // Supersede any in-flight round in this room so speakers always execute one at a time.
        stopRound(roomId: roomId)

        let accumulator = RoundAccumulator()
        let generation = UUID()
        roundGenerations[roomId] = generation
        activeRoundRoomIds.insert(roomId)

        let roundTask = Task { @MainActor [weak self] in
            guard let self else {
                accumulator.stopped = true
                return
            }
            defer {
                self.finishRound(roomId: roomId, generation: generation)
            }

            for step in steps {
                if Task.isCancelled {
                    accumulator.stopped = true
                    break
                }

                let currentBots = await self.resolvedBotList()
                guard let bot = currentBots.first(where: { $0.id == step.botId }),
                      !bot.isPrivate else {
                    continue
                }
                let latestRoom = await self.resolveRoom(roomId) ?? room
                if latestRoom.holds[bot.id] != nil {
                    continue
                }
                if let budget = latestRoom.turnBudget {
                    let postedByBot = accumulator.respondedBotIds.filter { $0 == bot.id }.count
                    if postedByBot >= budget { continue }
                }

                let outcome = await self.executeRoomTurn(
                    room: latestRoom,
                    bot: bot,
                    allBots: currentBots,
                    passIndex: step.passIndex,
                    isFinalPass: step.isFinalPass,
                    fallbackTrigger: humanMessage
                )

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

            if !accumulator.stopped {
                await self.drainPendingMentionBatches(roomId: roomId, generation: generation)
            }
        }

        runningRounds[roomId] = roundTask
        await roundTask.value

        return RoomRoundSummary(
            roomId: roomId,
            respondedBotIds: accumulator.respondedBotIds,
            passedBotIds: accumulator.passedBotIds,
            heldBotIds: holdChange.held,
            releasedBotIds: holdChange.released,
            stopped: accumulator.stopped
        )
    }

    // MARK: - Bot-Initiated Room Post (`post_to_room`)

    func postFromBot(
        roomId: String,
        fromBot: BotProfile,
        text: String,
        triggerResponders: Bool = true
    ) async -> (ok: Bool, message: String, messageId: String?) {
        if BotPausePolicy.isPaused(fromBot) { return (false, "Bot is paused.", nil) }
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
                    targetBotIds: targets.map(\.id),
                    triggerMessage: message
                )
            }
        }

        return (true, "Posted to room \"\(room.name)\".", message.id)
    }

    // MARK: - Stop & Cancellation

    func stopRound(roomId: String) {
        // Drop the generation first so the cancelled round's cleanup becomes a
        // no-op against whatever this stop (or the next round) leaves behind.
        roundGenerations.removeValue(forKey: roomId)
        runningRounds[roomId]?.cancel()
        runningRounds.removeValue(forKey: roomId)
        pendingMentionBatches.removeValue(forKey: roomId)

        if let speakerBotId = activeSpeakerByRoom[roomId] {
            let bot = BotStore.shared.bot(id: speakerBotId)
            let runtime = BotRuntimeRegistry.shared.runtime(for: bot?.executionTarget ?? .localIOS)
                ?? LocalSwiftBotRuntime.shared
            runtime.cancel(sessionId: "room-\(roomId)-\(speakerBotId)")
        }

        activeTurnTokens.removeValue(forKey: roomId)
        activeSpeakerByRoom.removeValue(forKey: roomId)
        activeRoundRoomIds.remove(roomId)
        memberLock.releaseThread(roomId)
    }

    // MARK: - Private Turn Execution Helpers

    private struct StepExecutionOutcome {
        let posted: Bool
        let passed: Bool
        let cancelled: Bool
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

    private func executeRoomTurn(
        room: BotRoom,
        bot: BotProfile,
        allBots: [BotProfile],
        passIndex: Int,
        isFinalPass: Bool,
        fallbackTrigger: BotRoomMessage,
        enforcePostBudget: Bool = false
    ) async -> StepExecutionOutcome {
        guard !bot.isPrivate, !BotPausePolicy.isPaused(bot) else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: false)
        }
        // A thread closed by a bot stays silent until a person or another bot
        // reopens it.
        guard !room.threadClosed else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: false)
        }
        if let missingMessage = BotRoomFolderPolicy.missingFolderMessage(for: room.workingDirectory ?? room.folder) {
            await recordActivity(roomId: room.id, botId: bot.id, activity: .noSignal, note: missingMessage)
            return StepExecutionOutcome(posted: false, passed: true, cancelled: false)
        }

        let turnToken = UUID()
        activeTurnTokens[room.id] = turnToken
        activeSpeakerByRoom[room.id] = bot.id
        memberLock.claim(botId: bot.id, threadId: room.id)
        let releaseTurnLevel = turnLevels.dispatched(
            threadId: room.id,
            botId: bot.id,
            level: room.turnLevel ?? "default"
        )
        var preserveFailure = false
        await recordActivity(roomId: room.id, botId: bot.id, activity: .working)
        defer {
            releaseTurnLevel()
            // A stopped turn can unwind after a newer turn has already claimed
            // the room's speaker slot and member lock — only the current owner
            // releases them.
            if activeTurnTokens[room.id] == turnToken {
                activeTurnTokens.removeValue(forKey: room.id)
                memberLock.release(botId: bot.id, threadId: room.id)
                if activeSpeakerByRoom[room.id] == bot.id {
                    activeSpeakerByRoom.removeValue(forKey: room.id)
                }
            }
            if !preserveFailure {
                Task { @MainActor [weak self] in
                    guard let self, self.activeSpeakerByRoom[room.id] != bot.id,
                          self.activityLog.of(roomId: room.id, botId: bot.id).activity == .working else { return }
                    await self.recordActivity(roomId: room.id, botId: bot.id, activity: .idle)
                }
            }
        }

        let memberRoster = hydratedRoomRoster(for: room, bots: allBots)
        let memberIdSet = Set(memberRoster.map(\.id))
        let selfMember = memberRoster.first(where: { $0.id == bot.id })
            ?? AIChatViewModel.rosterMember(for: bot)
        let outsidePeers = allBots
            .filter { !$0.isPrivate && !memberIdSet.contains($0.id) }
            .map { AIChatViewModel.rosterMember(for: $0) }

        let recentMessages = await ChatStore.shared.listRoomMessages(roomId: room.id, limit: 40)
        let triggerMsg = recentMessages.last ?? fallbackTrigger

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
        let transcriptMessages = recentMessages.isEmpty ? [fallbackTrigger] : recentMessages
        let stagedAttachmentPaths = await BotRoomAttachmentStaging.stage(
            transcriptMessages.flatMap(\.attachments),
            sessionId: roomSession.id
        )
        let resolveAttachmentPath: (BotRoomAttachment) -> String = { attachment in
            stagedAttachmentPaths[attachment.id]
                ?? BotRoomAttachmentStorage.fileURL(for: attachment).path
        }
        let historyTranscript = recentMessages
            .dropLast(recentMessages.isEmpty ? 0 : 1)
            .map { $0.asTranscriptMessage(attachmentPathResolver: resolveAttachmentPath) }

        let runtime = BotRuntimeRegistry.shared.runtime(for: bot.executionTarget)
            ?? LocalSwiftBotRuntime.shared
        let dispatch = contextTracker.dispatch(
            threadId: room.id,
            botId: bot.id,
            engineId: runtime.targetKindKey,
            settings: contextSettings(for: room),
            waitForPlanHandoff: true
        )
        let needsPlanHandoff = dispatch.reset?.planHandoff == true
        let resetNotice: String = {
            guard let reset = dispatch.reset, !reset.planHandoff else { return "" }
            return "Your room context is being reset (\(reset.reason.rawValue), \(reset.percent)%)."
        }()

        let planSnapshot = planStore.snapshot(roomId: room.id)
        var planContext = BotRoomPlanPrompt.prompt(
            room: room,
            snapshot: planSnapshot,
            toolGuidance: true,
            handoffReminder: needsPlanHandoff
        )
        if !resetNotice.isEmpty {
            planContext += "\n" + resetNotice
        }
        if needsPlanHandoff {
            planContext += BotRoomPlanPrompt.reminder(room: room, snapshot: planSnapshot, nearReset: true)
        }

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
            roomGoal: room.goal,
            planContext: planContext,
            steerNotice: steerNotice,
            workingDirectory: room.workingDirectory ?? room.folder
        )

        let effectiveTimeoutMinutes = BotRoomTurnTimeout.effectiveRoomTurnTimeoutMinutes(
            global: nil,
            override: room.turnTimeoutMinutes
        )
        let timeoutMs = BotRoomTurnTimeout.roomTurnTimeoutMs(minutes: effectiveTimeoutMinutes)
        let timeoutFlag = TimeoutFlag()
        var timeoutTask: Task<Void, Never>?
        if let timeoutMs {
            timeoutTask = Task { @MainActor in
                do {
                    try await Task.sleep(nanoseconds: UInt64(timeoutMs) * 1_000_000)
                    timeoutFlag.mark()
                    runtime.cancel(sessionId: roomSession.id)
                } catch {
                    // Cancelled because the turn finished first.
                }
            }
        }
        defer { timeoutTask?.cancel() }

        let stream = runtime.sendTurn(BotTurnRequest(
            botId: bot.id,
            sessionId: roomSession.id,
            prompt: prompt,
            initiator: .handoff
        ))

        var finalText = ""
        var failureReason: String? = nil
        var wasCancelled = false

        for await event in stream {
            if Task.isCancelled {
                runtime.cancel(sessionId: roomSession.id)
                wasCancelled = true
                break
            }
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
        timeoutTask?.cancel()

        guard activeTurnTokens[room.id] == turnToken else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
        }
        if timeoutFlag.fired {
            preserveFailure = true
            await recordActivity(
                roomId: room.id,
                botId: bot.id,
                activity: .noSignal,
                note: effectiveTimeoutMinutes.map { BotRoomTurnTimeout.timeoutMessage(botName: bot.name, minutes: $0) } ?? "Timed out"
            )
            return StepExecutionOutcome(posted: false, passed: false, cancelled: false)
        }
        if wasCancelled || Task.isCancelled {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
        }
        if let failureReason {
            preserveFailure = true
            await recordActivity(roomId: room.id, botId: bot.id, activity: .noSignal, note: failureReason)
            return StepExecutionOutcome(posted: false, passed: false, cancelled: false)
        }

        let reply = BotRoomEngine.roomTurnReply([finalText])
        guard !reply.isEmpty else {
            return StepExecutionOutcome(posted: false, passed: true, cancelled: false)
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

        // A thread close requested by a bot takes effect at the end of its turn.
        if let close = pendingThreadCloses.take(threadId: room.id) {
            _ = await BotRoomStore.shared.closeRoomThread(
                roomId: room.id,
                byBotId: close.byBotId,
                byBotName: close.byBotName
            )
        }
        return StepExecutionOutcome(posted: true, passed: false, cancelled: false)
    }

    // MARK: - Mention-Triggered Responders

    /// Queues a responder batch for bots mentioned by a `post_to_room` post.
    /// When a round is already running in the room (including the bot turn
    /// that made the post), the batch is drained by that round's task after
    /// its steps finish, so it stays serialized with the room's speakers and
    /// is cancelled by `stopRound`. With no active round, a dedicated round
    /// task owns the batch.
    private func enqueueMentionBatch(
        roomId: String,
        targetBotIds: [String],
        triggerMessage: BotRoomMessage
    ) {
        let batch = MentionResponderBatch(targetBotIds: targetBotIds, triggerMessage: triggerMessage)
        pendingMentionBatches[roomId, default: []].append(batch)
        if runningRounds[roomId] != nil || roundGenerations[roomId] != nil {
            return
        }
        let generation = UUID()
        roundGenerations[roomId] = generation
        activeRoundRoomIds.insert(roomId)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.finishRound(roomId: roomId, generation: generation)
            }
            await self.drainPendingMentionBatches(roomId: roomId, generation: generation)
        }
        runningRounds[roomId] = task
    }

    private func drainPendingMentionBatches(roomId: String, generation: UUID) async {
        while !Task.isCancelled, roundGenerations[roomId] == generation {
            guard var batches = pendingMentionBatches[roomId], !batches.isEmpty else { break }
            let batch = batches.removeFirst()
            if batches.isEmpty {
                pendingMentionBatches.removeValue(forKey: roomId)
            } else {
                pendingMentionBatches[roomId] = batches
            }
            await runMentionBatch(roomId: roomId, batch: batch)
        }
    }

    private func runMentionBatch(roomId: String, batch: MentionResponderBatch) async {
        for targetId in batch.targetBotIds {
            guard !Task.isCancelled else { break }
            guard let room = await resolveRoom(roomId) else {
                break
            }
            if room.holds[targetId] != nil {
                continue
            }
            let now = Date().timeIntervalSince1970
            if let trippedAt = room.postBudget.trippedAt,
               now - trippedAt < BotRoomEngine.breakerCooldownSec {
                break
            }

            let allBots = await resolvedBotList()
            guard let targetBot = allBots.first(where: { $0.id == targetId }),
                  !targetBot.isPrivate else {
                continue
            }

            let outcome = await executeRoomTurn(
                room: room,
                bot: targetBot,
                allBots: allBots,
                passIndex: 1,
                isFinalPass: false,
                fallbackTrigger: batch.triggerMessage,
                enforcePostBudget: true
            )
            if outcome.cancelled {
                break
            }
        }
    }

    /// Releases the room's round state only if `generation` still owns it —
    /// a superseded round must not clobber the round that replaced it.
    private func finishRound(roomId: String, generation: UUID) {
        guard roundGenerations[roomId] == generation else { return }
        roundGenerations.removeValue(forKey: roomId)
        runningRounds.removeValue(forKey: roomId)
        pendingMentionBatches.removeValue(forKey: roomId)
        activeTurnTokens.removeValue(forKey: roomId)
        activeSpeakerByRoom.removeValue(forKey: roomId)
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
