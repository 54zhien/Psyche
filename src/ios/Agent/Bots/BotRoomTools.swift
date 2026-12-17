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
    nonisolated static let roomPlanToolName = "room_plan"
    nonisolated static let roomGoalToolName = "room_goal"
    nonisolated static let roomActivityToolName = "room_activity"
    nonisolated static let roomSettingsToolName = "room_settings"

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

    /// Advanced room tools (plan/goal/activity/settings). Kept separate from
    /// `botRoomToolDefinitions(for:)` so existing tool-list contracts stay
    /// unchanged; the tool registry can merge these when room features are on.
    nonisolated static func botRoomAdvancedToolDefinitions(for bot: BotProfile) -> [AgentToolDefinition] {
        guard !bot.isPrivate else { return [] }

        return [
            AgentToolDefinition(
                name: roomPlanToolName,
                description: "Read or update the shared room plan/goal. Actions: list, read, write, append, summary. Use base_revision from a prior read to avoid overwriting another bot's changes.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user."
                    ),
                    "room_id": AgentToolParam(
                        type: .string,
                        description: "The room id (from list_rooms) or exact room name."
                    ),
                    "action": AgentToolParam(
                        type: .string,
                        description: "One of list, read, write, append, summary. Defaults to list."
                    ),
                    "slug": AgentToolParam(
                        type: .string,
                        description: "Page slug (lowercase letters, digits and hyphens). Required for read/write/append."
                    ),
                    "title": AgentToolParam(
                        type: .string,
                        description: "Page title (1-120 characters)."
                    ),
                    "kind": AgentToolParam(
                        type: .string,
                        description: "Page kind: plan (4096 bytes) or handoff (2048 bytes)."
                    ),
                    "content": AgentToolParam(
                        type: .string,
                        description: "Page content for write/append, or summary text for summary."
                    ),
                    "summary": AgentToolParam(
                        type: .string,
                        description: "One-paragraph room summary for action=summary."
                    ),
                    "base_revision": AgentToolParam(
                        type: .string,
                        description: "Revision you read before editing; write/append/summary fail on conflict."
                    ),
                    "continues_from": AgentToolParam(
                        type: .string,
                        description: "Optional previous page slug this new page continues."
                    ),
                ],
                required: ["tool_title", "room_id"],
                propertyOrdering: [
                    "tool_title", "room_id", "action", "slug", "title", "kind",
                    "content", "summary", "base_revision", "continues_from",
                ]
            ),
            AgentToolDefinition(
                name: roomGoalToolName,
                description: "Get or set the shared room goal.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user."
                    ),
                    "room_id": AgentToolParam(
                        type: .string,
                        description: "The room id (from list_rooms) or exact room name."
                    ),
                    "action": AgentToolParam(
                        type: .string,
                        description: "get, set or clear. Defaults to get."
                    ),
                    "goal": AgentToolParam(
                        type: .string,
                        description: "The room goal text for action=set."
                    ),
                ],
                required: ["tool_title", "room_id"],
                propertyOrdering: ["tool_title", "room_id", "action", "goal"]
            ),
            AgentToolDefinition(
                name: roomActivityToolName,
                description: "Read or record a member's room activity (idle, working, waiting-on-you, no-signal).",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user."
                    ),
                    "room_id": AgentToolParam(
                        type: .string,
                        description: "The room id (from list_rooms) or exact room name."
                    ),
                    "action": AgentToolParam(
                        type: .string,
                        description: "get or set. Defaults to get."
                    ),
                    "bot_id": AgentToolParam(
                        type: .string,
                        description: "Member bot id or name (defaults to yourself)."
                    ),
                    "activity": AgentToolParam(
                        type: .string,
                        description: "Activity value: idle, working, waiting-on-you or no-signal."
                    ),
                    "thread_id": AgentToolParam(
                        type: .string,
                        description: "Optional thread id for the activity."
                    ),
                    "note": AgentToolParam(
                        type: .string,
                        description: "Optional short note stored with the activity entry."
                    ),
                ],
                required: ["tool_title", "room_id"],
                propertyOrdering: ["tool_title", "room_id", "action", "bot_id", "activity", "thread_id", "note"]
            ),
            AgentToolDefinition(
                name: roomSettingsToolName,
                description: "Read or update room settings: context compaction, steer addressee, turn level/budget/timeout, thread close, working folder and feed cursor.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user."
                    ),
                    "room_id": AgentToolParam(
                        type: .string,
                        description: "The room id (from list_rooms) or exact room name."
                    ),
                    "action": AgentToolParam(
                        type: .string,
                        description: "get or set. Defaults to get."
                    ),
                    "auto_compact": AgentToolParam(
                        type: .boolean,
                        description: "Enable or disable automatic context compaction."
                    ),
                    "room_compact_at": AgentToolParam(
                        type: .string,
                        description: "Compaction threshold as a number string: fraction of window (e.g. 0.9) or absolute tokens."
                    ),
                    "room_sessions": AgentToolParam(
                        type: .boolean,
                        description: "Whether bots keep a room-scoped session."
                    ),
                    "steer_addressee": AgentToolParam(
                        type: .string,
                        description: "Bot id/name to aim the next human line at, or 'none' to clear."
                    ),
                    "turn_level": AgentToolParam(
                        type: .string,
                        description: "Turn level label for this room, or empty to clear."
                    ),
                    "turn_budget": AgentToolParam(
                        type: .integer,
                        description: "Max room posts per bot per round (1-50), or null to clear."
                    ),
                    "turn_timeout_minutes": AgentToolParam(
                        type: .integer,
                        description: "Turn timeout in whole minutes (1-1440), or null to clear."
                    ),
                    "thread_closed": AgentToolParam(
                        type: .boolean,
                        description: "Close or reopen the room thread."
                    ),
                    "working_directory": AgentToolParam(
                        type: .string,
                        description: "Pinned room working folder, or empty/null to clear."
                    ),
                    "folder": AgentToolParam(
                        type: .string,
                        description: "Alias for the room folder, or empty/null to clear."
                    ),
                    "feed_since": AgentToolParam(
                        type: .integer,
                        description: "Feed cursor timestamp in epoch seconds, or null to clear."
                    ),
                ],
                required: ["tool_title", "room_id"],
                propertyOrdering: [
                    "tool_title", "room_id", "action", "auto_compact", "room_compact_at",
                    "room_sessions", "steer_addressee", "turn_level", "turn_budget",
                    "turn_timeout_minutes", "thread_closed", "working_directory", "folder", "feed_since",
                ]
            ),
        ]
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

    // MARK: - Advanced Room Tool Execution

    func executeRoomPlanTool(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let selfBot = activeBotProfile else {
            return (Self.jsonString(["ok": false, "error": "room_plan is only available in a Bot conversation."]), false)
        }
        guard !isHelper else {
            return (Self.jsonString(["ok": false, "error": "Sub-agents cannot access room plans."]), false)
        }
        if selfBot.isPrivate {
            return (Self.jsonString(["ok": false, "error": "Private Bots cannot access group rooms."]), false)
        }
        let rawRoom = Self.trimmedString(args["room_id"])
        guard !rawRoom.isEmpty else {
            return (Self.jsonString(["ok": false, "error": "Missing required 'room_id' parameter."]), false)
        }
        let resolution = await resolveAccessibleRoom(rawRoom, selfBot: selfBot)
        guard let room = resolution.room else {
            return (Self.jsonString(["ok": false, "error": resolution.error ?? "Room was not found."]), false)
        }

        let store = BotRoomOrchestrator.shared.planStore
        let action = (Self.trimmedString(args["action"]).lowercased())
        let resolvedAction = action.isEmpty ? "list" : action
        do {
            switch resolvedAction {
            case "list":
                let snapshot = store.snapshot(roomId: room.id)
                return (Self.jsonString([
                    "ok": true,
                    "room_id": room.id,
                    "goal": room.goal,
                    "summary": snapshot.summary?.summary ?? "",
                    "summary_revision": snapshot.summary?.revision ?? "",
                    "pages": snapshot.pages.map { Self.planPagePayload($0) },
                ]), true)
            case "read":
                let slug = Self.trimmedString(args["slug"])
                guard !slug.isEmpty else {
                    return (Self.jsonString(["ok": false, "error": "Missing required 'slug' parameter."]), false)
                }
                let page = try store.read(roomId: room.id, slug: slug)
                return (Self.jsonString([
                    "ok": true,
                    "room_id": room.id,
                    "page": Self.planPagePayload(page),
                ]), true)
            case "write":
                let slug = Self.trimmedString(args["slug"])
                guard !slug.isEmpty else {
                    return (Self.jsonString(["ok": false, "error": "Missing required 'slug' parameter."]), false)
                }
                let page = try store.write(
                    roomId: room.id,
                    slug: slug,
                    title: args["title"] as? String,
                    kind: args["kind"] as? String,
                    content: (args["content"] as? String) ?? "",
                    baseRevision: Self.trimmedString(args["base_revision"]).isEmpty ? nil : Self.trimmedString(args["base_revision"]),
                    botId: selfBot.id,
                    botName: selfBot.name,
                    continuesFrom: Self.trimmedString(args["continues_from"]).isEmpty ? nil : Self.trimmedString(args["continues_from"])
                )
                BotRoomOrchestrator.shared.contextTracker.markPlanHandoffWritten(
                    threadId: room.id,
                    botId: selfBot.id
                )
                _ = await BotRoomStore.shared.recordRoomActivity(
                    roomId: room.id,
                    botId: selfBot.id,
                    activity: .working,
                    note: "Wrote plan page \(page.slug)"
                )
                return (Self.jsonString([
                    "ok": true,
                    "room_id": room.id,
                    "page": Self.planPagePayload(page),
                ]), true)
            case "append":
                let slug = Self.trimmedString(args["slug"])
                guard !slug.isEmpty else {
                    return (Self.jsonString(["ok": false, "error": "Missing required 'slug' parameter."]), false)
                }
                let page = try store.append(
                    roomId: room.id,
                    slug: slug,
                    content: (args["content"] as? String) ?? "",
                    title: args["title"] as? String,
                    kind: args["kind"] as? String,
                    baseRevision: Self.trimmedString(args["base_revision"]).isEmpty ? nil : Self.trimmedString(args["base_revision"]),
                    botId: selfBot.id,
                    botName: selfBot.name
                )
                BotRoomOrchestrator.shared.contextTracker.markPlanHandoffWritten(
                    threadId: room.id,
                    botId: selfBot.id
                )
                return (Self.jsonString([
                    "ok": true,
                    "room_id": room.id,
                    "page": Self.planPagePayload(page),
                ]), true)
            case "summary":
                let rawSummary = (args["summary"] as? String) ?? (args["content"] as? String) ?? ""
                let baseRevision = Self.trimmedString(args["base_revision"])
                let record = try store.writeSummary(
                    roomId: room.id,
                    summary: rawSummary,
                    baseRevision: baseRevision.isEmpty ? nil : baseRevision,
                    botId: selfBot.id,
                    botName: selfBot.name
                )
                _ = await BotRoomStore.shared.updateRoomPlan(
                    roomId: room.id,
                    summary: record.summary,
                    revision: record.revision
                )
                return (Self.jsonString([
                    "ok": true,
                    "room_id": room.id,
                    "summary": record.summary,
                    "summary_revision": record.revision,
                ]), true)
            default:
                throw BotRoomPlanError.invalidAction(resolvedAction)
            }
        } catch let error as BotRoomPlanError {
            return (Self.jsonString([
                "ok": false,
                "room_id": room.id,
                "error": error.localizedDescription,
            ]), false)
        } catch {
            return (Self.jsonString([
                "ok": false,
                "room_id": room.id,
                "error": error.localizedDescription,
            ]), false)
        }
    }

    func executeRoomGoalTool(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let selfBot = activeBotProfile else {
            return (Self.jsonString(["ok": false, "error": "room_goal is only available in a Bot conversation."]), false)
        }
        guard !isHelper else {
            return (Self.jsonString(["ok": false, "error": "Sub-agents cannot change room goals."]), false)
        }
        if selfBot.isPrivate {
            return (Self.jsonString(["ok": false, "error": "Private Bots cannot access group rooms."]), false)
        }
        let rawRoom = Self.trimmedString(args["room_id"])
        guard !rawRoom.isEmpty else {
            return (Self.jsonString(["ok": false, "error": "Missing required 'room_id' parameter."]), false)
        }
        let resolution = await resolveAccessibleRoom(rawRoom, selfBot: selfBot)
        guard let room = resolution.room else {
            return (Self.jsonString(["ok": false, "error": resolution.error ?? "Room was not found."]), false)
        }
        let action = Self.trimmedString(args["action"]).lowercased()
        let resolvedAction = action.isEmpty ? "get" : action

        switch resolvedAction {
        case "get":
            let snapshot = BotRoomOrchestrator.shared.planStore.snapshot(roomId: room.id)
            return (Self.jsonString([
                "ok": true,
                "room_id": room.id,
                "goal": room.goal,
                "plan_summary": room.planSummary,
                "plan_revision": room.planRevision,
                "summary": snapshot.summary?.summary ?? "",
            ]), true)
        case "set", "clear":
            let goalText: String
            if resolvedAction == "clear" {
                goalText = ""
            } else {
                goalText = (args["goal"] as? String) ?? ""
                if goalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return (Self.jsonString(["ok": false, "error": "Missing required 'goal' parameter."]), false)
                }
            }
            let result = await BotRoomStore.shared.updateRoomPlan(roomId: room.id, goal: goalText)
            switch result {
            case .success(let updated):
                _ = await BotRoomStore.shared.recordRoomActivity(
                    roomId: updated.id,
                    botId: selfBot.id,
                    activity: .working,
                    note: goalText.isEmpty ? "Cleared room goal" : "Updated room goal"
                )
                return (Self.jsonString([
                    "ok": true,
                    "room_id": updated.id,
                    "goal": updated.goal,
                    "plan_summary": updated.planSummary,
                    "plan_revision": updated.planRevision,
                ]), true)
            case .failure(let error):
                return (Self.jsonString(["ok": false, "error": error.localizedDescription]), false)
            }
        default:
            return (Self.jsonString(["ok": false, "error": "room_goal action must be get, set or clear."]), false)
        }
    }

    func executeRoomActivityTool(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let selfBot = activeBotProfile else {
            return (Self.jsonString(["ok": false, "error": "room_activity is only available in a Bot conversation."]), false)
        }
        if selfBot.isPrivate {
            return (Self.jsonString(["ok": false, "error": "Private Bots cannot access group rooms."]), false)
        }
        let rawRoom = Self.trimmedString(args["room_id"])
        guard !rawRoom.isEmpty else {
            return (Self.jsonString(["ok": false, "error": "Missing required 'room_id' parameter."]), false)
        }
        let resolution = await resolveAccessibleRoom(rawRoom, selfBot: selfBot)
        guard let room = resolution.room else {
            return (Self.jsonString(["ok": false, "error": resolution.error ?? "Room was not found."]), false)
        }
        let action = Self.trimmedString(args["action"]).lowercased()
        let resolvedAction = action.isEmpty ? "get" : action
        let defaultTargetBotId = resolveMemberBotId(Self.trimmedString(args["bot_id"]), in: room) ?? selfBot.id

        switch resolvedAction {
        case "get":
            let entries = room.activities
                .filter { entry in
                    args["bot_id"] == nil || Self.trimmedString(args["bot_id"]).isEmpty || entry.botId == defaultTargetBotId
                }
                .suffix(20)
                .map { entry -> [String: Any] in
                    var payload: [String: Any] = [
                        "bot_id": entry.botId,
                        "thread_id": entry.threadId,
                        "activity": entry.activity.rawValue,
                        "at": entry.at,
                    ]
                    if let note = entry.note { payload["note"] = note }
                    return payload
                }
            let state = BotRoomOrchestrator.shared.activityLog.of(roomId: room.id, botId: defaultTargetBotId)
            return (Self.jsonString([
                "ok": true,
                "room_id": room.id,
                "bot_id": defaultTargetBotId,
                "activity": state.activity.rawValue,
                "busy": state.busy,
                "entries": Array(entries),
            ]), true)
        case "set":
            let requestedBotId = Self.trimmedString(args["bot_id"])
            let targetBotId: String
            if requestedBotId.isEmpty {
                targetBotId = selfBot.id
            } else if let resolved = resolveMemberBotId(requestedBotId, in: room) {
                targetBotId = resolved
            } else {
                return (Self.jsonString(["ok": false, "error": "Unknown room member."]), false)
            }
            let rawActivity = Self.trimmedString(args["activity"]).lowercased()
            guard let activity = BotRoomActivity(rawValue: rawActivity.isEmpty ? "idle" : rawActivity) else {
                return (Self.jsonString([
                    "ok": false,
                    "error": "activity must be idle, working, waiting-on-you or no-signal.",
                ]), false)
            }
            let threadId = Self.trimmedString(args["thread_id"])
            let note = args["note"] as? String
            _ = BotRoomOrchestrator.shared.activityLog.set(
                roomId: room.id,
                botId: targetBotId,
                threadId: threadId,
                activity: activity
            )
            let result = await BotRoomStore.shared.recordRoomActivity(
                roomId: room.id,
                botId: targetBotId,
                activity: activity,
                threadId: threadId,
                note: note
            )
            switch result {
            case .success(let updated):
                return (Self.jsonString([
                    "ok": true,
                    "room_id": updated.id,
                    "bot_id": targetBotId,
                    "activity": activity.rawValue,
                    "busy": activity.isBusy,
                ]), true)
            case .failure(let error):
                return (Self.jsonString(["ok": false, "error": error.localizedDescription]), false)
            }
        default:
            return (Self.jsonString(["ok": false, "error": "room_activity action must be get or set."]), false)
        }
    }

    func executeRoomSettingsTool(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let selfBot = activeBotProfile else {
            return (Self.jsonString(["ok": false, "error": "room_settings is only available in a Bot conversation."]), false)
        }
        guard !isHelper else {
            return (Self.jsonString(["ok": false, "error": "Sub-agents cannot change room settings."]), false)
        }
        if selfBot.isPrivate {
            return (Self.jsonString(["ok": false, "error": "Private Bots cannot access group rooms."]), false)
        }
        let rawRoom = Self.trimmedString(args["room_id"])
        guard !rawRoom.isEmpty else {
            return (Self.jsonString(["ok": false, "error": "Missing required 'room_id' parameter."]), false)
        }
        let resolution = await resolveAccessibleRoom(rawRoom, selfBot: selfBot)
        guard let room = resolution.room else {
            return (Self.jsonString(["ok": false, "error": resolution.error ?? "Room was not found."]), false)
        }
        let action = Self.trimmedString(args["action"]).lowercased()
        let resolvedAction = action.isEmpty ? "get" : action

        if resolvedAction == "get" {
            return (Self.jsonString([
                "ok": true,
                "room_id": room.id,
                "settings": Self.roomSettingsPayload(room),
            ]), true)
        }
        guard resolvedAction == "set" else {
            return (Self.jsonString(["ok": false, "error": "room_settings action must be get or set."]), false)
        }

        let hasCompactAt = args["room_compact_at"] != nil
        var compactAtValue: Double?
        var compactAtProvided = false
        if hasCompactAt {
            compactAtProvided = true
            let raw = args["room_compact_at"]
            if raw is NSNull {
                compactAtValue = nil
            } else if let value = Self.doubleValue(raw) {
                guard value.isFinite, value > 0, value <= BotRoomContextPreferences.maxCompactAt else {
                    return (Self.jsonString(["ok": false, "error": "room_compact_at must be a positive number up to 10,000,000."]), false)
                }
                compactAtValue = value
            } else {
                return (Self.jsonString(["ok": false, "error": "room_compact_at must be a number."]), false)
            }
        }

        var timeoutProvided = false
        var timeoutValue: Int??
        if args["turn_timeout_minutes"] != nil {
            timeoutProvided = true
            switch BotRoomTurnTimeout.parseConversationTurnTimeout(args["turn_timeout_minutes"]) {
            case .ok(let minutes):
                timeoutValue = .some(minutes)
            case .failure(let message):
                return (Self.jsonString(["ok": false, "error": message]), false)
            }
        }

        var budgetProvided = false
        var budgetValue: Int??
        if args["turn_budget"] != nil {
            budgetProvided = true
            let raw = args["turn_budget"]
            if raw is NSNull {
                budgetValue = .some(nil)
            } else if let intValue = Self.intValue(raw), let sanitized = BotRoom.sanitizedTurnBudget(intValue) {
                budgetValue = .some(sanitized)
            } else {
                return (Self.jsonString([
                    "ok": false,
                    "error": "turn_budget must be a whole number from 1 to 50, or null to clear.",
                ]), false)
            }
        }

        var steerResolved: String???
        if args["steer_addressee"] != nil {
            let raw = args["steer_addressee"]
            if raw is NSNull {
                steerResolved = .some(.some(nil))
            } else {
                let text = Self.trimmedString(raw)
                if text.isEmpty || text.lowercased() == "none" {
                    steerResolved = .some(.some(nil))
                } else if let id = resolveMemberBotId(text, in: room) {
                    steerResolved = .some(.some(id))
                } else {
                    return (Self.jsonString(["ok": false, "error": "steer_addressee must be a member bot id or name."]), false)
                }
            }
        }

        var feedProvided = false
        var feedValue: Double??
        if args["feed_since"] != nil {
            feedProvided = true
            let raw = args["feed_since"]
            if raw is NSNull {
                feedValue = .some(nil)
            } else if let value = Self.doubleValue(raw), value.isFinite, value > 0 {
                feedValue = .some(value)
            } else {
                return (Self.jsonString(["ok": false, "error": "feed_since must be a positive epoch timestamp or null."]), false)
            }
        }

        let result = await BotRoomStore.shared.mutateRoom(roomId: room.id) { target in
            let prefs = target.contextSettings
            let nextAuto = Self.boolValue(args["auto_compact"]) ?? prefs.autoCompact
            let nextSessions = Self.boolValue(args["room_sessions"]) ?? prefs.roomSessions
            let nextCompactAt: Double
            if compactAtProvided {
                nextCompactAt = compactAtValue ?? BotRoomContextPreferences.defaultCompactAt
            } else {
                nextCompactAt = prefs.roomCompactAt
            }
            target.contextSettings = BotRoomContextPreferences(
                autoCompact: nextAuto,
                roomCompactAt: nextCompactAt,
                roomSessions: nextSessions
            )
            if let rawLevel = args["turn_level"] {
                target.turnLevel = BotRoom.normalizedOptional(Self.optionalStringValue(rawLevel))
            }
            if budgetProvided, let value = budgetValue {
                target.turnBudget = value
            }
            if timeoutProvided, let value = timeoutValue {
                target.turnTimeoutMinutes = value
            }
            if let resolved = steerResolved, let value = resolved {
                target.steerAddressee = value
            }
            if let closed = Self.boolValue(args["thread_closed"]) {
                if closed {
                    target.threadClosed = true
                    target.threadClosedAt = Date().timeIntervalSince1970
                    target.threadClosedByBotId = selfBot.id
                    target.threadClosedByName = selfBot.name
                } else {
                    target.threadClosed = false
                    target.threadClosedAt = nil
                    target.threadClosedByBotId = nil
                    target.threadClosedByName = nil
                }
            }
            if let rawDirectory = args["working_directory"] {
                target.workingDirectory = BotRoom.normalizedOptional(Self.optionalStringValue(rawDirectory))
            }
            if let rawFolder = args["folder"] {
                target.folder = BotRoom.normalizedOptional(Self.optionalStringValue(rawFolder))
            }
            if feedProvided, let value = feedValue {
                target.feedSince = value
            }
        }

        switch result {
        case .success(let updated):
            return (Self.jsonString([
                "ok": true,
                "room_id": updated.id,
                "settings": Self.roomSettingsPayload(updated),
            ]), true)
        case .failure(let error):
            return (Self.jsonString(["ok": false, "error": error.localizedDescription]), false)
        }
    }

    // MARK: - Advanced Room Tool Helpers

    private func resolveAccessibleRoom(
        _ rawRoom: String,
        selfBot: BotProfile
    ) async -> (room: BotRoom?, error: String?) {
        await BotRoomStore.shared.reload()
        let rooms = BotRoomStore.shared.rooms
        let resolved: BotRoom? = {
            if let exact = rooms.first(where: { $0.id == rawRoom }) { return exact }
            let folded = rawRoom.lowercased()
            let byName = rooms.filter {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == folded
            }
            return byName.count == 1 ? byName.first : nil
        }()
        guard let room = resolved else {
            return (nil, "No room matching '\(rawRoom)' was found. Call list_rooms first to get the exact room_id.")
        }
        guard selfBot.isMain || room.memberBotIds.contains(selfBot.id) else {
            return (nil, "You are not a member of room \"\(room.name)\".")
        }
        return (room, nil)
    }

    private func resolveMemberBotId(_ raw: String, in room: BotRoom) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if room.memberBotIds.contains(trimmed) { return trimmed }
        if let bot = BotStore.shared.bots.first(where: { $0.id == trimmed || $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }),
           room.memberBotIds.contains(bot.id) {
            return bot.id
        }
        return nil
    }

    private static func trimmedString(_ raw: Any?) -> String {
        guard let raw else { return "" }
        if raw is NSNull { return "" }
        if let string = raw as? String { return string.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let number = raw as? NSNumber { return number.stringValue }
        return ""
    }

    private static func optionalStringValue(_ raw: Any?) -> String? {
        guard let raw else { return nil }
        if raw is NSNull { return nil }
        if let string = raw as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = raw as? NSNumber { return number.stringValue }
        return nil
    }

    private static func boolValue(_ raw: Any?) -> Bool? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let bool = raw as? Bool { return bool }
        if let number = raw as? NSNumber { return number.boolValue }
        if let string = raw as? String {
            switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes", "on": return true
            case "false", "0", "no", "off": return false
            default: return nil
            }
        }
        return nil
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber { return number.doubleValue }
        if let string = raw as? String { return Double(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func intValue(_ raw: Any?) -> Int? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber {
            let d = number.doubleValue
            guard d.isFinite, d.rounded(.towardZero) == d else { return nil }
            return Int(d)
        }
        if let string = raw as? String { return Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func planPagePayload(_ page: BotRoomPlanPage) -> [String: Any] {
        var payload: [String: Any] = [
            "slug": page.slug,
            "title": page.title,
            "kind": page.kind.rawValue,
            "revision": page.revision,
            "content": page.content,
            "bytes": page.byteCount,
            "updated_at": page.updatedAt,
        ]
        if let editor = page.updatedBy {
            payload["updated_by"] = ["bot_id": editor.botId, "name": editor.name]
        }
        if let from = page.continuesFrom { payload["continues_from"] = from }
        if let to = page.continuedBy { payload["continued_by"] = to }
        return payload
    }

    private static func roomSettingsPayload(_ room: BotRoom) -> [String: Any] {
        let context: [String: Any] = [
            "auto_compact": room.contextSettings.autoCompact,
            "room_compact_at": room.contextSettings.roomCompactAt,
            "room_sessions": room.contextSettings.roomSessions,
        ]
        var settings: [String: Any] = [
            "context": context,
            "goal": room.goal,
            "plan_summary": room.planSummary,
            "plan_revision": room.planRevision,
            "thread_closed": room.threadClosed,
        ]
        if let timeout = room.turnTimeoutMinutes { settings["turn_timeout_minutes"] = timeout }
        if let steer = room.steerAddressee { settings["steer_addressee"] = steer }
        if let level = room.turnLevel { settings["turn_level"] = level }
        if let budget = room.turnBudget { settings["turn_budget"] = budget }
        if let cwd = room.workingDirectory { settings["working_directory"] = cwd }
        if let folder = room.folder { settings["folder"] = folder }
        if let since = room.feedSince { settings["feed_since"] = since }
        if let closedAt = room.threadClosedAt { settings["thread_closed_at"] = closedAt }
        return settings
    }
}
