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
    // A room worker has one public answer per turn, even when the model also
    // calls post_to_room. Unrelated routines and cross-room posts are separate.
    private var toolPostsByTurn: [UUID: BotRoomMessage] = [:]
    private var triggersByTurn: [UUID: BotRoomMessage] = [:]
    private var completedReplies: [String: [(triggerId: String, message: BotRoomMessage)]] = [:]
    private var postingTurns = Set<UUID>()
    private var humanRespondersByTurn: [UUID: Set<String>] = [:]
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
        let steps: [BotRoomRoundStep]
        let triggerMessage: BotRoomMessage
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
        return await ChatStore.shared.getRoom(roomId)
    }

    // MARK: - Human Message Round Execution

    func sendHumanMessage(
        roomId: String,
        text: String,
        attachments: [BotRoomAttachment] = [],
        senderName: String = "User",
        addressedBotIds: [String]? = nil,
        messageID: String = UUID().uuidString
    ) async -> Bool {
        let isStop = BotRoomEngine.isStopCommand(text)
        if isStop { stopRound(roomId: roomId) }
        let stopVersion = stopVersions[roomId]
        let previous = submissionGates[roomId]
        let gate = SubmissionGate()
        submissionGates[roomId] = gate
        if let previous { await previous.wait() }
        defer { finishSubmission(gate, roomId: roomId) }

        guard var room = await resolveRoom(roomId) else { return false }

        let allBots = await resolvedBotList()
        let memberRoster = hydratedRoomRoster(for: room, bots: allBots)
        // Resolve mentions through the same routing rules, including @everyone
        // and selected IDs for members with identical names.
        var mentionedBotIds = BotRoomEngine.selectResponders(
            messageText: text, members: memberRoster, heldIds: [], defaultResponder: .none,
            addressedBotIds: addressedBotIds, recognizeGroupRequests: false
        ).map(\.id)
        // A conversational broadcast must not release an explicitly paused Bot.
        let broadcast = mentionedBotIds.isEmpty && (addressedBotIds ?? []).isEmpty
            && BotRoomEngine.requestsGroupAnswers(text)
        if broadcast {
            mentionedBotIds = BotRoomEngine.selectResponders(
                messageText: text, members: memberRoster, heldIds: Set(room.holds.keys),
                defaultResponder: .none
            ).map(\.id)
        }

        let now = Date()
        let humanMessage = BotRoomMessage(
            id: messageID,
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
        guard stopVersions[roomId] == stopVersion else { return false }
        if isStop {
            return await BotRoomStore.shared.appendMessage(humanMessage)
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
                room.steerAddressee = nil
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
            turnsPerMember: BotRoomEngine.turnLimit(for: text, configured: room.turnsPerMember)
        )
        guard stopVersions[roomId] == stopVersion,
              await ChatStore.shared.commitRoomPost(humanMessage, in: room, targets: responders.map(\.id)) else {
            return false
        }
        pendingThreadCloses.cancel(threadId: roomId)
        if !steps.isEmpty, stopVersions[roomId] == stopVersion {
            let batch = HumanRoundBatch(steps: steps, triggerMessage: humanMessage)
            pendingRoomWork[roomId, default: []].append(.human(batch))
            ensureRoomWorker(roomId: roomId)
        } else if !steps.isEmpty {
            await ChatStore.shared.cancelRoomDeliveries(roomId: roomId, before: now)
        }
        await BotRoomStore.shared.reload()
        return true
    }

    /// A retry keeps the original trigger. It never resends the person's message
    /// or re-runs other members who have already completed their work.
    func retry(_ item: RoomDelivery) async {
        let version = stopVersions[item.roomId]
        guard let room = await resolveRoom(item.roomId) else { return }
        let roster = hydratedRoomRoster(for: room, bots: await resolvedBotList())
        guard let member = roster.first(where: { $0.id == item.botId }),
              let trigger = await ChatStore.shared.retryRoomDelivery(item) else { return }
        guard version == stopVersions[item.roomId] else {
            await ChatStore.shared.finishRoomDelivery(messageId: item.messageId, botId: item.botId)
            await BotRoomStore.shared.reload()
            return
        }
        if trigger.senderKind == .person {
            let batch = HumanRoundBatch(steps: BotRoomEngine.roundSteps(responders: [member.id], turnsPerMember: 1),
                triggerMessage: trigger)
            pendingRoomWork[item.roomId, default: []].append(.human(batch))
            ensureRoomWorker(roomId: item.roomId)
        } else {
            enqueueMentionBatch(roomId: item.roomId, targets: [member], triggerMessage: trigger)
        }
        await BotRoomStore.shared.reload()
    }

    // MARK: - Bot-Initiated Room Post (`post_to_room`)

    func postFromBot(
        roomId: String,
        fromBot: BotProfile,
        text: String,
        triggerResponders: Bool = true,
        sourceSessionId: String? = nil,
        explicitMentionIds: [String]? = nil
    ) async -> (ok: Bool, message: String, messageId: String?) {
        let version = stopVersions[roomId]
        let sameWorker = sourceSessionId == BotRoom.sessionId(roomId: roomId, botId: fromBot.id)
        let turn = sameWorker ? activeTurnTokens[roomId] : nil
        if sameWorker && (turn == nil || activeSpeakerByRoom[roomId] != fromBot.id) {
            return (false, "This room turn has ended.", nil)
        }
        if fromBot.isPrivate {
            return (false, "Private Bots cannot post to group rooms.", nil)
        }

        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            return (false, "Message text cannot be empty.", nil)
        }

        if let turn {
            if let existing = toolPostsByTurn[turn] {
                return (true, "Your reply was already delivered. Do not send a receipt.", existing.id)
            }
            guard !BotRoomEngine.isPassText(trimmedText) else {
                return (false, "Nothing was posted. Finish with (pass) only.", nil)
            }
            guard postingTurns.insert(turn).inserted else {
                return (false, "Another post is already in progress. Do not retry.", nil)
            }
        }
        defer { if let turn { postingTurns.remove(turn) } }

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
        let scheduledResponders = turn.flatMap { humanRespondersByTurn[$0] }
        // Human-requested answers are not autonomous Bot-to-Bot posts. A
        // five-member roll call should never exhaust the bot loop breaker.
        let decision: BotRoomPostDecision = scheduledResponders != nil
            ? .allowed(budget: room.postBudget)
            : BotRoomEngine.decideRoomPost(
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
        if case .refused(_, let refusalMsg, _) = decision {
            await ChatStore.shared.updateLiveRoom(room)
            await BotRoomStore.shared.reload()
            return (false, refusalMsg, nil)
        }

        let allBots = await resolvedBotList()
        let memberRoster = hydratedRoomRoster(for: room, bots: allBots)
        let mentionedMembers: [BotRosterMember]
        if let explicitMentionIds {
            let ids = Set(explicitMentionIds)
            guard ids.allSatisfy({ id in
                memberRoster.contains(where: { $0.id == id && !$0.isPrivate && !$0.isHidden })
                    && id != fromBot.id && room.holds[id] == nil
            }) else {
                return (false, "A mentioned Bot is unavailable in this room.", nil)
            }
            mentionedMembers = memberRoster.filter { ids.contains($0.id) }
        } else {
            mentionedMembers = BotMentionBoundary.extractMentionedBots(
                in: trimmedText, members: memberRoster, ignoreQuoted: true
            )
        }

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
        let targets = mentionedMembers.filter {
            // External posts can initiate a mention. Within a human turn do
            // not requeue a scheduled peer, or bounce a peer's answer back.
            triggerResponders && (!sameWorker || scheduledResponders?.contains($0.id) == false)
                && $0.id != fromBot.id && room.holds[$0.id] == nil && !$0.isPrivate && !$0.isHidden
        }
        guard version == stopVersions[roomId], !Task.isCancelled,
              !sameWorker || activeTurnTokens[roomId] == turn,
              await ChatStore.shared.commitRoomPost(message, in: room, targets: targets.map(\.id), allowingMain: !sameWorker)
        else { return (false, "Could not save the room message.", nil) }
        if let turn, activeTurnTokens[roomId] == turn {
            toolPostsByTurn[turn] = message
            if let trigger = triggersByTurn[turn] {
                completedReplies[roomId, default: []].append((trigger.id, message))
            }
        }
        if !targets.isEmpty, version == stopVersions[roomId] {
            enqueueMentionBatch(roomId: roomId, targets: targets, triggerMessage: message)
        } else if !targets.isEmpty {
            await ChatStore.shared.cancelRoomDeliveries(roomId: roomId, before: message.createdAt)
        }
        await BotRoomStore.shared.reload()
        if sameWorker { return (true, "Reply delivered. Finish with (pass) only. No receipt.", message.id) }
        return (true, "Posted to room \"\(room.name)\".", message.id)
    }

    // MARK: - Stop & Cancellation

    func stopRound(roomId: String) {
        // Explicit Stop owns cancellation, including work waiting in the room.
        stopVersions[roomId] = UUID()
        roundGenerations.removeValue(forKey: roomId)
        runningRounds[roomId]?.cancel()
        runningRounds.removeValue(forKey: roomId)
        pendingRoomWork.removeValue(forKey: roomId)
        completedReplies.removeValue(forKey: roomId)
        let stoppedAt = Date()
        Task {
            await ChatStore.shared.cancelRoomDeliveries(roomId: roomId, before: stoppedAt)
            await BotRoomStore.shared.reload()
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
        var failure: String? = nil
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
        await ChatStore.shared.updateLiveRoom(current)
        await BotRoomStore.shared.reload()
        return text
    }

    /// Failures are local delivery records, never authored text in future model prompts.
    private func failure(_ message: String) -> StepExecutionOutcome {
        StepExecutionOutcome(posted: false, passed: false, cancelled: Task.isCancelled, failure: message)
    }

    private func executeRoomTurn(
        room: BotRoom,
        bot: BotProfile,
        allBots: [BotProfile],
        passIndex: Int,
        isFinalPass: Bool,
        fallbackTrigger: BotRoomMessage,
        scheduledResponders: Set<String>? = nil,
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
            return failure(AppLocalized("I couldn't respond because the room folder is unavailable."))
        }

        let turnToken = UUID()
        activeTurnTokens[room.id] = turnToken
        triggersByTurn[turnToken] = fallbackTrigger
        humanRespondersByTurn[turnToken] = scheduledResponders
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
            toolPostsByTurn.removeValue(forKey: turnToken)
            triggersByTurn.removeValue(forKey: turnToken)
            humanRespondersByTurn.removeValue(forKey: turnToken)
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

        // Everyone on pass one sees the same history ending at the person's
        // message. Earlier answers are not new prompts for the next Bot.
        let recentMessages: [BotRoomMessage]
        if passIndex == 1 {
            let prior = await ChatStore.shared.roomHistoryPage(
                roomId: room.id, before: fallbackTrigger.id, limit: 40) ?? []
            recentMessages = BotRoomContext.includingEarlierReplies(
                in: prior, replies: completedReplies[room.id] ?? [], id: { $0.id }
            )
        } else {
            recentMessages = await ChatStore.shared.listRoomMessages(roomId: room.id, limit: 40).filter {
                $0.senderKind != .person || $0.createdAt <= fallbackTrigger.createdAt
            }
        }
        // The recipients were resolved when the person sent the message.
        // A room setting can change while the other members are answering.
        let directlyAddressed = passIndex == 1 && fallbackTrigger.senderKind == .person
            && (fallbackTrigger.mentionedBotIds.contains(bot.id) || room.defaultResponder == .all
                || (scheduledResponders?.count ?? 0) > 1)
        let triggerMsg = passIndex == 1 ? fallbackTrigger : (recentMessages.last ?? fallbackTrigger)

        let finalNotice = BotRoomEngine.finalTurnBlock(
            turnsPerMember: room.turnsPerMember,
            isFinalPass: isFinalPass
        )

        let modelId = BotStore.shared.resolvedDefaultModelId(for: bot)
        guard !Task.isCancelled, await ChatStore.shared.canRunRoomTurn(roomId: room.id, botId: bot.id) else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
        }
        guard let roomSession = await ChatStore.shared.liveRoomSession(
            botId: bot.id, roomId: room.id, roomName: room.name, modelId: modelId
        ) else {
            return failure(AppLocalized("Couldn’t save the group chat. Check its members and try again."))
        }

        // Stage every attachment referenced by the transcript into this Bot's
        // `/var/psyche/attachments` directory so file/terminal tools can read it.
        let history = recentMessages.filter { $0.id != triggerMsg.id }
        let transcriptMessages = history + [triggerMsg]
        let stagedAttachmentPaths = await BotRoomAttachmentStaging.stage(
            transcriptMessages.flatMap(\.attachments),
            sessionId: roomSession.id
        )
        guard triggerMsg.attachments.allSatisfy({ stagedAttachmentPaths[$0.id] != nil }) else {
            return failure(AppLocalized("A required attachment is unavailable."))
        }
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
        guard await ChatStore.shared.canRunRoomTurn(roomId: room.id, botId: bot.id),
              !Task.isCancelled, activeTurnTokens[room.id] == turnToken else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
        }
        activeRuntimeByRoom[room.id] = (roomSession.id, prompt)
        let source = runtime.sendTurn(BotTurnRequest(
            botId: bot.id,
            sessionId: roomSession.id,
            prompt: prompt,
            initiator: .handoff,
            resetRoomContext: !BotRoomContextSettings.roomSessionsEnabled(contextSettings(for: room))
                || pendingReset != nil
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
        var runtimeFailure: String?
        var runtimeCancelled = false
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
                if let vm = ViewModelCache.shared.get(for: roomSession.id),
                   let message = vm.messages.last(where: { $0.role == .assistant }),
                   let usage = message.usage, usage.latestContextTokens > 0,
                   let window = vm.currentModelContextWindow, window > 0 {
                    contextTracker.record(threadId: room.id, botId: bot.id,
                                          tokens: usage.latestContextTokens, window: window)
                }
            case .failed(let reason):
                runtimeFailure = reason
            case .cancelled:
                runtimeCancelled = true
            }
        }
        guard !Task.isCancelled, activeTurnTokens[room.id] == turnToken else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
        }

        // A tool may already have posted to this room. Do not duplicate its
        // message or add a failure notice after the bot has delivered an answer.
        // A scheduled routine from this Bot is unrelated to this turn.
        let delivered = toolPostsByTurn[turnToken] != nil
        if delivered {
            return StepExecutionOutcome(posted: true, passed: false, cancelled: false)
        }
        if timeoutFlag.fired {
            return failure(AppLocalized("I couldn't finish answering before the time limit. Please try again."))
        }
        if let runtimeFailure {
            return failure(roomRuntimeFailureMessage(runtimeFailure))
        }
        if runtimeCancelled {
            return failure(AppLocalized("Interrupted. Check what was completed before retrying."))
        }
        guard let finalText else {
            return failure(AppLocalized("The Bot turn ended unexpectedly. Check what was completed before retrying."))
        }
        let disposition = BotRoomEngine.roomReplyDisposition(finalText, explicitlyAddressed: directlyAddressed)
        if disposition == .unanswered {
            if finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return failure(AppLocalized("The Bot finished without a reply. Try again."))
            }
            return failure(AppLocalized("The Bot chose to stay silent. Try again."))
        }
        guard case .reply(let reply) = disposition else {
            return StepExecutionOutcome(posted: false, passed: true, cancelled: false)
        }

        let now = Date().timeIntervalSince1970
        if enforcePostBudget {
            guard var latestRoom = await resolveRoom(room.id), latestRoom.memberBotIds.contains(bot.id) else {
                return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
            }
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
            guard await ChatStore.shared.updateLiveRoom(latestRoom) else {
                return failure(AppLocalized("Couldn't save the reply."))
            }
            await BotRoomStore.shared.reload()
            guard decision.isAllowed else {
                return failure(AppLocalized("The room posting limit was reached."))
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
        guard await BotRoomStore.shared.appendMessage(botMessage) else {
            return failure(AppLocalized("Couldn't save the reply."))
        }
        completedReplies[room.id, default: []].append((fallbackTrigger.id, botMessage))

        if !deferThreadClose {
            await applyPendingThreadClose(roomId: room.id, trigger: fallbackTrigger)
        }
        return StepExecutionOutcome(posted: true, passed: false, cancelled: false)
    }

    /// Provider errors may include request bodies or credentials. Persist only
    /// the category so room banners and backups never expose those details.
    private func roomRuntimeFailureMessage(_ reason: String) -> String {
        let lower = reason.lowercased()
        switch lower {
        case "context_exhausted":
            return AppLocalized("Context full. Start a new session to continue.")
        case "conversation unavailable", "bot unavailable", "bot or conversation unavailable":
            return AppLocalized("I couldn't respond because this Bot is unavailable.")
        case "bot turn ended without a response.":
            return AppLocalized("The Bot turn ended unexpectedly. Check what was completed before retrying.")
        case "request was cancelled":
            return AppLocalized("Interrupted. Check what was completed before retrying.")
        default:
            break
        }
        if lower.contains("empty response") || lower.contains("returned no response") {
            return AppLocalized("The Bot finished without a reply. Try again.")
        }
        if lower.contains("rate limit") || lower.contains("rate_limited")
            || lower.contains("ratelimited") || lower.contains("429") {
            return AppLocalized("The provider rate limited this request. Try again later.")
        }
        if lower.contains("invalid api key") || lower.contains("unauthorized") || lower.contains("401") {
            return AppLocalized("The provider rejected the credentials. Check the provider settings.")
        }
        if lower.contains("network") || lower.contains("timed out") || lower.contains("connection") {
            return AppLocalized("The provider could not be reached. Check your connection.")
        }
        if lower.contains("busy") || lower.contains("compacting") {
            return AppLocalized("The Bot conversation is busy. Try again shortly.")
        }
        if lower.contains("unavailable") || lower.contains("not found") || lower.contains("noinstance")
            || lower.contains("nocredentials") {
            return AppLocalized("The model or provider is unavailable. Check the model settings.")
        }
        return AppLocalized("The Bot runtime reported an error. Check the model settings or try again.")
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
                    await self.runHumanBatch(batch)
                case .mention(let batch):
                    await self.runMentionBatch(roomId: roomId, batch: batch)
                }
            }
        }
        runningRounds[roomId] = task
    }

    private func settle(_ trigger: BotRoomMessage, botId: String, failure: String? = nil) async {
        await ChatStore.shared.finishRoomDelivery(messageId: trigger.id, botId: botId, failure: failure)
        await BotRoomStore.shared.reload()
    }

    private func runHumanBatch(_ batch: HumanRoundBatch) async {
        var claimed = Set<String>()
        var finished = Set<String>()
        var posts = [String: Int]()
        let trigger = batch.triggerMessage
        let scheduled = Set(batch.steps.map(\.botId))
        let deferClose = scheduled.count > 1
        for step in batch.steps {
            guard !Task.isCancelled else { return }
            let id = step.botId
            if finished.contains(id) { continue }
            let bots = await resolvedBotList()
            guard let room = await resolveRoom(trigger.roomId), !Task.isCancelled else { return }
            guard room.memberBotIds.contains(id), room.holds[id] == nil, !room.threadClosed,
                  posts[id, default: 0] < (room.turnBudget ?? Int.max) else {
                await settle(trigger, botId: id)
                finished.insert(id)
                continue
            }
            if claimed.insert(id).inserted {
                guard await ChatStore.shared.claimRoomDelivery(messageId: trigger.id, botId: id) else {
                    finished.insert(id)
                    continue
                }
            }
            guard let bot = bots.first(where: { $0.id == id }), !bot.isPrivate else {
                await settle(trigger, botId: id, failure: AppLocalized("I couldn't respond because this Bot is unavailable."))
                finished.insert(id)
                continue
            }
            guard !Task.isCancelled else { return }
            let outcome = await executeRoomTurn(
                room: room, bot: bot, allBots: bots, passIndex: step.passIndex,
                isFinalPass: step.isFinalPass, fallbackTrigger: trigger,
                scheduledResponders: scheduled, deferThreadClose: deferClose
            )
            guard !Task.isCancelled else { return }
            if outcome.posted { posts[id, default: 0] += 1 }
            if outcome.failure != nil || outcome.cancelled || outcome.passed || step.passIndex == step.totalPasses {
                finished.insert(id)
                await settle(trigger, botId: id, failure: outcome.failure)
            }
        }
        if deferClose, !Task.isCancelled {
            await applyPendingThreadClose(roomId: trigger.roomId, trigger: trigger)
        }
    }

    private func runMentionBatch(roomId: String, batch: MentionResponderBatch) async {
        for target in batch.targets {
            let id = target.id
            let trigger = batch.triggerMessage
            let allBots = await resolvedBotList()
            guard !Task.isCancelled, let room = await resolveRoom(roomId) else { return }
            guard room.memberBotIds.contains(id), room.holds[id] == nil, !room.threadClosed,
                  let bot = allBots.first(where: { $0.id == id }), !bot.isPrivate else {
                await settle(trigger, botId: id)
                continue
            }
            if let trippedAt = room.postBudget.trippedAt,
               Date().timeIntervalSince1970 - trippedAt < BotRoomEngine.breakerCooldownSec {
                await settle(trigger, botId: id, failure: AppLocalized("The room posting limit was reached."))
                continue
            }
            guard await ChatStore.shared.claimRoomDelivery(messageId: trigger.id, botId: id),
                  !Task.isCancelled else { continue }
            let outcome = await executeRoomTurn(
                room: room, bot: bot, allBots: allBots, passIndex: 1, isFinalPass: false,
                fallbackTrigger: trigger, enforcePostBudget: true
            )
            guard !Task.isCancelled else { return }
            await settle(trigger, botId: id, failure: outcome.failure)
        }
    }

    private func finishRound(roomId: String, generation: UUID) {
        guard roundGenerations[roomId] == generation else { return }
        completedReplies.removeValue(forKey: roomId)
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
