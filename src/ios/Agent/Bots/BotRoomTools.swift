//
//  BotRoomTools.swift
//  Psyche - Multi-Bot group room tools (Agent/Bots)
//
//  Implements `list_rooms`, `post_to_room`, and `create_room` on
//  `AIChatViewModel`, strictly excluding Private Bots and enforcing
//  anti-loop post budgets via `BotRoomOrchestrator`.
//

import Foundation

@MainActor
extension AIChatViewModel {
    nonisolated static let listRoomsToolName = "list_rooms"
    nonisolated static let postToRoomToolName = "post_to_room"
    nonisolated static let createRoomToolName = "create_room"

    /// Tool definitions exposed to non-Private Bot conversations.
    /// - Private Bots see `[]`.
    /// - Non-Private Peers see `list_rooms` + `post_to_room`.
    /// - Main Bot (Chief of Staff) additionally sees `create_room`.
    nonisolated static func botRoomToolDefinitions(for bot: BotProfile) -> [AgentToolDefinition] {
        guard !bot.isPrivate else { return [] }

        var tools: [AgentToolDefinition] = [
            AgentToolDefinition(
                name: listRoomsToolName,
                description: "List the group rooms you participate in (or all rooms if you are the Main Bot / Chief of Staff), including room ids, names, topics, member ids, and held member ids.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'List group rooms and members'). Use the same language as the user."
                    ),
                ],
                required: ["tool_title"],
                propertyOrdering: ["tool_title"]
            ),
            AgentToolDefinition(
                name: postToRoomToolName,
                description: "Post a message into a group room. Use @Name to mention specific room members if you want them to respond. Respects room holds and the anti-loop circuit breaker; if refused, do not retry — report the refusal to the user.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'Post update to engineering room'). Use the same language as the user."
                    ),
                    "room_id": AgentToolParam(
                        type: .string,
                        description: "The room id (from list_rooms) or exact room name to post into."
                    ),
                    "message": AgentToolParam(
                        type: .string,
                        description: "The message text to post to the room."
                    ),
                    "trigger_responders": AgentToolParam(
                        type: .boolean,
                        description: "If true (default), explicitly @mentioned non-held room members are triggered to reply in turn."
                    ),
                ],
                required: ["tool_title", "room_id", "message"],
                propertyOrdering: ["tool_title", "room_id", "message", "trigger_responders"]
            ),
        ]

        if bot.isMain && !bot.isPrivate {
            tools.append(AgentToolDefinition(
                name: createRoomToolName,
                description: "Create a new multi-Bot group room (Main Bot / Chief of Staff only, on a direct person-driven request). Private Bots cannot be added to rooms.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'Create design review group room'). Use the same language as the user."
                    ),
                    "name": AgentToolParam(
                        type: .string,
                        description: "Room name (1-80 characters)."
                    ),
                    "member_bot_ids": AgentToolParam(
                        type: .array,
                        description: "Non-empty array of non-Private Bot IDs or unique teammate names to add to the room.",
                        schema: .array(
                            description: "Non-empty list of non-Private Bot IDs or names.",
                            items: .string(description: "Non-Private Bot ID or unique teammate name."),
                            minItems: 1
                        )
                    ),
                    "topic": AgentToolParam(
                        type: .string,
                        description: "Optional room topic or standing bulletin instructions."
                    ),
                    "icon": AgentToolParam(
                        type: .string,
                        description: "Optional emoji icon for the room."
                    ),
                    "turns_per_member": AgentToolParam(
                        type: .integer,
                        description: "Number of turns per responder per round (1-5, default: 1)."
                    ),
                ],
                required: ["tool_title", "name", "member_bot_ids"],
                propertyOrdering: ["tool_title", "name", "member_bot_ids", "topic", "icon", "turns_per_member"]
            ))
        }

        return tools
    }

    // MARK: - Tool Execution

    func executeListRooms(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let selfBot = activeBotProfile else {
            return (Self.jsonString(["ok": false, "error": "list_rooms is only available in a Bot conversation."]), false)
        }
        if selfBot.isPrivate {
            return (Self.jsonString(["ok": false, "error": "This is a Private Bot, so it cannot view or join group rooms."]), false)
        }

        await BotRoomStore.shared.reload()
        let visibleRooms = BotRoomStore.shared.rooms.filter { room in
            selfBot.isMain || room.memberBotIds.contains(selfBot.id)
        }

        let botsById = Dictionary(
            BotStore.shared.bots.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let roomDicts: [[String: Any]] = visibleRooms.map { room in
            let members: [[String: Any]] = room.memberBotIds.compactMap { botId in
                guard let bot = botsById[botId], !bot.isPrivate else { return nil }
                return [
                    "id": bot.id,
                    "name": bot.name,
                    "role_summary": bot.roleSummary,
                    "held": room.holds[bot.id] != nil,
                ]
            }
            return [
                "id": room.id,
                "name": room.name,
                "topic": room.topic,
                "icon": room.icon,
                "turns_per_member": room.turnsPerMember,
                "member_bot_ids": members.compactMap { $0["id"] as? String },
                "members": members,
                "held_bot_ids": Array(room.holds.keys).sorted(),
            ]
        }

        return (Self.jsonString([
            "ok": true,
            "rooms": roomDicts,
        ]), true)
    }

    func executePostToRoom(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let selfBot = activeBotProfile else {
            return (Self.jsonString(["ok": false, "error": "post_to_room is only available in a Bot conversation."]), false)
        }
        guard !isHelper else {
            return (Self.jsonString(["ok": false, "error": "Sub-agents cannot post to group rooms."]), false)
        }
        if selfBot.isPrivate {
            return (Self.jsonString(["ok": false, "error": "This is a Private Bot, so it cannot post to group rooms."]), false)
        }

        let rawRoom = (args["room_id"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawRoom.isEmpty else {
            return (Self.jsonString(["ok": false, "error": "Missing required 'room_id' parameter."]), false)
        }
        let message = (args["message"] as? String) ?? ""
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (Self.jsonString(["ok": false, "error": "Missing required 'message' parameter."]), false)
        }
        let triggerResponders = (args["trigger_responders"] as? Bool) ?? true

        await BotRoomStore.shared.reload()
        let rooms = BotRoomStore.shared.rooms
        let resolvedRoom: BotRoom? = {
            if let exact = rooms.first(where: { $0.id == rawRoom }) {
                return exact
            }
            let folded = rawRoom.lowercased()
            let byName = rooms.filter { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == folded }
            return byName.count == 1 ? byName.first : nil
        }()

        guard let targetRoom = resolvedRoom else {
            return (Self.jsonString([
                "ok": false,
                "error": "No room matching '\(rawRoom)' was found. Call list_rooms first to get the exact room_id.",
            ]), false)
        }

        let outcome = await BotRoomOrchestrator.shared.postFromBot(
            roomId: targetRoom.id,
            fromBot: selfBot,
            text: message,
            triggerResponders: triggerResponders
        )

        if outcome.ok {
            var payload: [String: Any] = [
                "ok": true,
                "room_id": targetRoom.id,
                "room_name": targetRoom.name,
                "message": outcome.message,
            ]
            if let mid = outcome.messageId {
                payload["message_id"] = mid
            }
            return (Self.jsonString(payload), true)
        } else {
            return (Self.jsonString([
                "ok": false,
                "room_id": targetRoom.id,
                "error": outcome.message,
            ]), false)
        }
    }

    func executeCreateRoom(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let selfBot = activeBotProfile else {
            return (Self.jsonString(["ok": false, "error": "create_room is only available in a Bot conversation."]), false)
        }
        let selfMember = Self.rosterMember(for: selfBot)
        guard BotPeerRoster.chiefLevel(selfMember), !selfBot.isPrivate else {
            return (Self.jsonString(["ok": false, "error": "Only the Main Bot (Chief of Staff) can create group rooms."]), false)
        }
        if isHelper
            || sessionSource == "bot-self-thread"
            || sessionSource == "scheduled"
            || sessionSource == "shortcut" {
            return (Self.jsonString([
                "ok": false,
                "error": "Only a direct person-driven Chief of Staff conversation can create group rooms.",
            ]), false)
        }

        let name = (args["name"] as? String) ?? ""
        let topic = (args["topic"] as? String) ?? ""
        let icon = (args["icon"] as? String) ?? ""
        let turnsPerMember = (args["turns_per_member"] as? Int) ?? 1

        let rawMemberInputs: [String] = {
            if let arr = args["member_bot_ids"] as? [String] {
                return arr
            }
            if let arr = args["member_bot_ids"] as? [Any] {
                return arr.compactMap { $0 as? String }
            }
            if let single = args["member_bot_ids"] as? String {
                return [single]
            }
            return []
        }()

        let roster = currentRosterMembers()
        var resolvedIds: [String] = []
        for raw in rawMemberInputs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if BotPeerRoster.namesTeammate(selfMember, raw: trimmed) {
                resolvedIds.append(selfBot.id)
                continue
            }
            switch BotPeerRoster.resolveTeammate(roster, from: selfMember, raw: trimmed) {
            case .resolved(let botId, _):
                resolvedIds.append(botId)
            case .error(let msg):
                return (Self.jsonString(["ok": false, "error": msg]), false)
            }
        }

        let result = await BotRoomStore.shared.createRoom(
            name: name,
            topic: topic,
            icon: icon,
            memberBotIds: resolvedIds,
            turnsPerMember: turnsPerMember
        )

        switch result {
        case .success(let room):
            return (Self.jsonString([
                "ok": true,
                "room_id": room.id,
                "name": room.name,
                "topic": room.topic,
                "member_bot_ids": room.memberBotIds,
                "turns_per_member": room.turnsPerMember,
            ]), true)
        case .failure(let error):
            return (Self.jsonString([
                "ok": false,
                "error": error.localizedDescription,
            ]), false)
        }
    }
}
