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

    private var runningRounds: [String: Task<Void, Never>] = [:]

    private init() {}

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
        senderName: String = "User"
    ) async -> RoomRoundSummary? {
        guard var room = BotRoomStore.shared.room(id: roomId) ?? (await ChatStore.shared.getRoom(roomId)) else {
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
            createdAt: now
        )
        await BotRoomStore.shared.appendMessage(humanMessage)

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
        let responders = BotRoomEngine.selectResponders(
            messageText: text,
            members: memberRoster,
            heldIds: heldIds,
            defaultResponder: room.defaultResponder,
            history: priorMessages.map { $0.asHistoryEntry() }
        )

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
        activeRoundRoomIds.insert(roomId)

        let roundTask = Task { @MainActor [weak self] in
            guard let self else {
                accumulator.stopped = true
                return
            }
            defer {
                self.activeRoundRoomIds.remove(roomId)
                self.activeSpeakerByRoom.removeValue(forKey: roomId)
                self.runningRounds.removeValue(forKey: roomId)
                self.memberLock.releaseThread(roomId)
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
                let latestRoom = BotRoomStore.shared.room(id: roomId)
                    ?? (await ChatStore.shared.getRoom(roomId))
                    ?? room
                if latestRoom.holds[bot.id] != nil {
                    continue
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
        if fromBot.isPrivate {
            return (false, "Private Bots cannot post to group rooms.", nil)
        }

        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            return (false, "Message text cannot be empty.", nil)
        }

        guard var room = BotRoomStore.shared.room(id: roomId) ?? (await ChatStore.shared.getRoom(roomId)) else {
            return (false, "Room '\(roomId)' was not found.", nil)
        }

        guard room.memberBotIds.contains(fromBot.id) || fromBot.isMain else {
            return (false, "@\(fromBot.name) is not a member of room \"\(room.name)\".", nil)
        }

        let now = Date().timeIntervalSince1970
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

        if triggerResponders {
            let heldIds = Set(room.holds.keys)
            let targets = mentionedMembers.filter {
                $0.id != fromBot.id && !heldIds.contains($0.id) && !$0.isPrivate && !$0.isHidden
            }
            if !targets.isEmpty {
                let targetIds = targets.map(\.id)
                let triggerSnapshot = message
                Task { @MainActor [weak self] in
                    await self?.dispatchMentionedRoomResponders(
                        roomId: roomId,
                        targetBotIds: targetIds,
                        triggerMessage: triggerSnapshot
                    )
                }
            }
        }

        return (true, "Posted to room \"\(room.name)\".", message.id)
    }

    // MARK: - Stop & Cancellation

    func stopRound(roomId: String) {
        runningRounds[roomId]?.cancel()
        runningRounds.removeValue(forKey: roomId)

        if let speakerBotId = activeSpeakerByRoom[roomId] {
            let bot = BotStore.shared.bot(id: speakerBotId)
            let runtime = BotRuntimeRegistry.shared.runtime(for: bot?.executionTarget ?? .localIOS)
                ?? LocalSwiftBotRuntime.shared
            runtime.cancel(sessionId: "room-\(roomId)-\(speakerBotId)")
        }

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

    private func executeRoomTurn(
        room: BotRoom,
        bot: BotProfile,
        allBots: [BotProfile],
        passIndex: Int,
        isFinalPass: Bool,
        fallbackTrigger: BotRoomMessage,
        enforcePostBudget: Bool = false
    ) async -> StepExecutionOutcome {
        guard !bot.isPrivate else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: false)
        }

        activeSpeakerByRoom[room.id] = bot.id
        memberLock.claim(botId: bot.id, threadId: room.id)
        defer {
            memberLock.release(botId: bot.id, threadId: room.id)
            if activeSpeakerByRoom[room.id] == bot.id {
                activeSpeakerByRoom.removeValue(forKey: room.id)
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
        let historyTranscript = recentMessages
            .dropLast(recentMessages.isEmpty ? 0 : 1)
            .map { $0.asTranscriptMessage() }

        let finalNotice = BotRoomEngine.finalTurnBlock(
            turnsPerMember: room.turnsPerMember,
            isFinalPass: isFinalPass
        )
        let prompt = BotRoomEngine.formatRoomTurnPrompt(
            roomName: room.name,
            roomTopic: room.topic,
            selfBot: selfMember,
            members: memberRoster,
            outsidePeers: outsidePeers,
            recentMessages: historyTranscript,
            triggeringMessage: triggerMsg.asTranscriptMessage(),
            finalTurnNotice: finalNotice
        )

        let modelId = BotStore.shared.resolvedDefaultModelId(for: bot)
        let roomSession = await ChatStore.shared.ensureBotRoomSession(
            botId: bot.id,
            roomId: room.id,
            roomName: room.name,
            modelId: modelId
        )

        let runtime = BotRuntimeRegistry.shared.runtime(for: bot.executionTarget)
            ?? LocalSwiftBotRuntime.shared
        _ = contextTracker.dispatch(
            threadId: room.id,
            botId: bot.id,
            engineId: runtime.targetKindKey,
            settings: nil
        )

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

        if wasCancelled || Task.isCancelled {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: true)
        }
        guard failureReason == nil else {
            return StepExecutionOutcome(posted: false, passed: false, cancelled: false)
        }

        let reply = BotRoomEngine.roomTurnReply([finalText])
        guard !reply.isEmpty else {
            return StepExecutionOutcome(posted: false, passed: true, cancelled: false)
        }

        let now = Date().timeIntervalSince1970
        if enforcePostBudget {
            var latestRoom = BotRoomStore.shared.room(id: room.id)
                ?? (await ChatStore.shared.getRoom(room.id))
                ?? room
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
        return StepExecutionOutcome(posted: true, passed: false, cancelled: false)
    }

    private func dispatchMentionedRoomResponders(
        roomId: String,
        targetBotIds: [String],
        triggerMessage: BotRoomMessage
    ) async {
        for targetId in targetBotIds {
            guard !Task.isCancelled else { break }
            guard let room = BotRoomStore.shared.room(id: roomId) ?? (await ChatStore.shared.getRoom(roomId)) else {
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

            _ = await executeRoomTurn(
                room: room,
                bot: targetBot,
                allBots: allBots,
                passIndex: 1,
                isFinalPass: false,
                fallbackTrigger: triggerMessage,
                enforcePostBudget: true
            )
        }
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
