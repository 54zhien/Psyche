//
//  BotManagementTools.swift
//  Psyche - Bot team awareness & Chief-of-Staff management tools (Agent/Bots)
//
//  Implements `list_bots`, `create_bot`, and `update_bot_profile` on
//  `AIChatViewModel`, enforcing `BotPeerRoster` visibility and Chief authority.
//

import Foundation

@MainActor
extension AIChatViewModel {
    nonisolated static let listBotsToolName = "list_bots"
    nonisolated static let createBotToolName = "create_bot"
    nonisolated static let updateBotProfileToolName = "update_bot_profile"

    /// Tool definitions exposed to a Bot conversation (never to sub-agent helpers).
    /// - Private Bots see ONLY `update_bot_profile` (self-only).
    /// - Non-Private Peers see `list_bots` + `update_bot_profile`.
    /// - Main Bot (Chief of Staff) additionally sees `create_bot`.
    nonisolated static func botManagementToolDefinitions(for bot: BotProfile) -> [AgentToolDefinition] {
        var tools: [AgentToolDefinition] = []

        if !bot.isPrivate {
            tools.append(AgentToolDefinition(
                name: listBotsToolName,
                description: "List every reachable non-private Bot with its exact id, name, role_summary, Main/Chief status, live availability status, and open side-thread count. Private Bots are isolated and excluded.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'List reachable team bots'). Use the same language as the user."
                    ),
                ],
                required: ["tool_title"],
                propertyOrdering: ["tool_title"]
            ))
        }

        if bot.isMain && !bot.isPrivate {
            tools.append(AgentToolDefinition(
                name: createBotToolName,
                description: "Create a new specialized Bot (Main Bot / Chief of Staff only, on a direct person-driven request). Never duplicate an existing teammate's name.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'Create Research Analyst bot'). Use the same language as the user."
                    ),
                    "name": AgentToolParam(
                        type: .string,
                        description: "Unique display name for the new Bot."
                    ),
                    "role_summary": AgentToolParam(
                        type: .string,
                        description: "Optional concise one-line role summary shown in the roster and sidebar."
                    ),
                    "icon": AgentToolParam(
                        type: .string,
                        description: "Optional emoji icon for the Bot."
                    ),
                    "is_private": AgentToolParam(
                        type: .boolean,
                        description: "Whether the Bot is Private (strictly isolated workspace/memory, excluded from peer communication and rooms; default: false)."
                    ),
                    "soul_body": AgentToolParam(
                        type: .string,
                        description: "Optional standing personality instructions written into the Bot's SOUL.md."
                    ),
                    "soul_style": AgentToolParam(
                        type: .string,
                        description: "Optional response style constraint written into SOUL.md frontmatter."
                    ),
                    "shell_enabled": AgentToolParam(
                        type: .boolean,
                        description: "Whether shell_execute is enabled for this Bot (default: true)."
                    ),
                    "browser_enabled": AgentToolParam(
                        type: .boolean,
                        description: "Whether browser_use is enabled for this Bot (default: true)."
                    ),
                    "memory_enabled": AgentToolParam(
                        type: .boolean,
                        description: "Whether memory tools are enabled for this Bot (default: true)."
                    ),
                    "sub_agents_enabled": AgentToolParam(
                        type: .boolean,
                        description: "Whether sub-agent delegation is enabled for this Bot (default: true)."
                    ),
                ],
                required: ["tool_title", "name"],
                propertyOrdering: [
                    "tool_title", "name", "role_summary", "icon", "is_private",
                    "soul_body", "soul_style", "shell_enabled", "browser_enabled",
                    "memory_enabled", "sub_agents_enabled",
                ]
            ))
        }

        let updateDescription = bot.isPrivate
            ? "Update this Private Bot's own profile (name, icon, role_summary, soul_body, soul_style)."
            : (bot.isMain
                ? "Update your own profile or a reachable non-private teammate's profile (name, icon, role_summary, soul_body, soul_style). Omit bot_id to update yourself."
                : "Update this Bot's own profile (name, icon, role_summary, soul_body, soul_style).")

        var updateParams: [String: AgentToolParam] = [
            "tool_title": AgentToolParam(
                type: .string,
                description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'Update bot role summary'). Use the same language as the user."
            ),
            "name": AgentToolParam(
                type: .string,
                description: "Optional new display name."
            ),
            "icon": AgentToolParam(
                type: .string,
                description: "Optional new emoji icon."
            ),
            "role_summary": AgentToolParam(
                type: .string,
                description: "Optional new one-line role summary."
            ),
            "soul_body": AgentToolParam(
                type: .string,
                description: "Optional new SOUL.md standing instructions body."
            ),
            "soul_style": AgentToolParam(
                type: .string,
                description: "Optional new SOUL.md frontmatter style constraint."
            ),
        ]
        var updateOrdering = ["tool_title"]
        if !bot.isPrivate {
            updateParams["bot_id"] = AgentToolParam(
                type: .string,
                description: "Optional target Bot id or name (Chief of Staff only). Defaults to the current Bot."
            )
            updateOrdering.append("bot_id")
        }
        updateOrdering.append(contentsOf: ["name", "icon", "role_summary", "soul_body", "soul_style"])

        tools.append(AgentToolDefinition(
            name: updateBotProfileToolName,
            description: updateDescription,
            parameters: updateParams,
            required: ["tool_title"],
            propertyOrdering: updateOrdering
        ))

        return tools
    }

    // MARK: - Roster Snapshot Helper

    nonisolated static func rosterMember(for bot: BotProfile, busy: Bool = false) -> BotRosterMember {
        BotRosterMember(
            id: bot.id,
            name: bot.name,
            roleSummary: bot.roleSummary,
            isMain: bot.isMain,
            isPrivate: bot.isPrivate,
            isHidden: false,
            busy: busy,
            activity: busy ? .working : .idle,
            lastActivityAt: bot.updatedAt.timeIntervalSince1970
        )
    }

    func currentRosterMembers() -> [BotRosterMember] {
        BotStore.shared.bots.map { bot in
            let busy: Bool = {
                guard let sid = bot.activeSessionId, !sid.isEmpty else { return false }
                return LocalSwiftBotRuntime.shared.isRunning(sessionId: sid)
                    || SessionActivityTracker.shared.isActive(sid)
            }()
            return Self.rosterMember(for: bot, busy: busy)
        }
    }

    // MARK: - Tool Execution

    func executeListBots(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let selfBot = activeBotProfile else {
            return (Self.jsonString(["ok": false, "error": "list_bots is only available in a Bot conversation."]), false)
        }
        if selfBot.isPrivate {
            return (Self.jsonString(["ok": false, "error": "This is a Private Bot, so it cannot view or reach other bots."]), false)
        }

        let members = currentRosterMembers()
        let selfMember = members.first(where: { $0.id == selfBot.id }) ?? Self.rosterMember(for: selfBot)
        let reachable = BotPeerRoster.reachablePeers(members, from: selfMember)

        var botEntries: [[String: Any]] = []
        botEntries.reserveCapacity(reachable.count)
        for peer in reachable {
            let status = BotPeerRoster.peerStatus(activity: peer.activity, busy: peer.busy)
            let statusLabel = BotPeerRoster.peerStatusWords(status)
            let openThreads = await BotStore.shared.listThreads(for: peer.id, includeArchived: false)
            let mainThreadId = BotStore.shared.resolvedMainThreadId(for: peer.id, segments: openThreads)
            let openSideThreads = openThreads.filter { $0.id != mainThreadId }.count
            botEntries.append([
                "id": peer.id,
                "name": peer.name,
                "role_summary": peer.roleSummary,
                "is_main": peer.isMain,
                "status": status.rawValue,
                "status_label": statusLabel,
                "open_side_threads": openSideThreads,
            ])
        }

        return (Self.jsonString([
            "ok": true,
            "self_id": selfBot.id,
            "bots": botEntries,
        ]), true)
    }

    func executeCreateBot(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let selfBot = activeBotProfile else {
            return (Self.jsonString(["ok": false, "error": "create_bot is only available in a Bot conversation."]), false)
        }
        let selfMember = Self.rosterMember(for: selfBot)
        guard BotPeerRoster.chiefLevel(selfMember), !selfBot.isPrivate else {
            return (Self.jsonString(["ok": false, "error": "Only the Main Bot (Chief of Staff) can create new bots."]), false)
        }
        if isHelper
            || sessionSource == "bot-self-thread"
            || sessionSource == "scheduled"
            || sessionSource == "shortcut" {
            return (Self.jsonString([
                "ok": false,
                "error": "Only a direct person-driven Chief of Staff conversation can create new bots.",
            ]), false)
        }

        let name = (args["name"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else {
            return (Self.jsonString(["ok": false, "error": "Missing required 'name' parameter."]), false)
        }

        let foldedName = name.lowercased()
        if let existing = BotStore.shared.bots.first(where: {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == foldedName
        }) {
            return (Self.jsonString([
                "ok": false,
                "error": "A bot named \"\(existing.name)\" already exists (id \(existing.id)). Never duplicate an existing teammate.",
            ]), false)
        }

        let roleSummary = (args["role_summary"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let icon = (args["icon"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isPrivate = (args["is_private"] as? Bool) ?? false
        let soulBody = args["soul_body"] as? String ?? ""
        let soulStyle = (args["soul_style"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if case .overLimit(let count, let cap) = SoulStore.isOverLimit(soulBody) {
            return (Self.jsonString([
                "ok": false,
                "error": "soul_body is over the limit (\(count) / \(cap) tokens). Shorten it and retry.",
            ]), false)
        }

        let toolPolicy = BotToolPolicy(
            shellEnabled: (args["shell_enabled"] as? Bool) ?? true,
            browserEnabled: (args["browser_enabled"] as? Bool) ?? true,
            memoryEnabled: (args["memory_enabled"] as? Bool) ?? true,
            subAgentsEnabled: (args["sub_agents_enabled"] as? Bool) ?? true
        )

        let created = await BotStore.shared.createBot(
            name: name,
            icon: icon,
            roleSummary: roleSummary,
            isPrivate: isPrivate,
            toolPolicy: toolPolicy,
            soulStyle: soulStyle,
            soulBody: soulBody
        )

        return (Self.jsonString([
            "ok": true,
            "bot_id": created.id,
            "name": created.name,
            "role_summary": created.roleSummary,
            "is_private": created.isPrivate,
        ]), true)
    }

    func executeUpdateBotProfile(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let selfBot = activeBotProfile else {
            return (Self.jsonString(["ok": false, "error": "update_bot_profile is only available in a Bot conversation."]), false)
        }

        let members = currentRosterMembers()
        let selfMember = members.first(where: { $0.id == selfBot.id }) ?? Self.rosterMember(for: selfBot)
        let requestedTarget = (args["bot_id"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let targetBot: BotProfile
        if requestedTarget.isEmpty || requestedTarget == selfBot.id {
            targetBot = selfBot
        } else {
            if selfBot.isPrivate {
                return (Self.jsonString(["ok": false, "error": "This is a Private Bot, so it cannot reach other bots."]), false)
            }
            switch BotPeerRoster.resolveTeammate(members, from: selfMember, raw: requestedTarget) {
            case .error(let msg):
                return (Self.jsonString(["ok": false, "error": msg]), false)
            case .resolved(let resolvedId, _):
                guard let found = BotStore.shared.bot(id: resolvedId) else {
                    return (Self.jsonString(["ok": false, "error": "Bot '\(resolvedId)' was not found."]), false)
                }
                targetBot = found
            }
        }

        let targetMember = members.first(where: { $0.id == targetBot.id }) ?? Self.rosterMember(for: targetBot)
        guard BotPeerRoster.canUpdateProfile(from: selfMember, target: targetMember) else {
            let reason = BotPeerRoster.reachRefusal(from: selfMember, target: targetMember)
                ?? "Only the Main Bot (Chief of Staff) can update another bot's profile."
            return (Self.jsonString(["ok": false, "error": reason]), false)
        }

        let hasUpdateField = args["name"] != nil
            || args["icon"] != nil
            || args["role_summary"] != nil
            || args["soul_body"] != nil
            || args["soul_style"] != nil
        guard hasUpdateField else {
            return (Self.jsonString([
                "ok": false,
                "error": "Provide at least one field to update: name, icon, role_summary, soul_body, or soul_style.",
            ]), false)
        }

        var updated = targetBot
        var soulFile = SoulStore.load(botId: targetBot.id) ?? SoulFile(
            metadata: SoulMetadata(
                name: targetBot.name,
                emoji: "",
                style: "",
                lang: "auto",
                icon: targetBot.icon
            ),
            body: ""
        )

        if let rawName = args["name"] as? String {
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return (Self.jsonString(["ok": false, "error": "name cannot be empty."]), false)
            }
            let folded = trimmed.lowercased()
            if let conflict = BotStore.shared.bots.first(where: {
                $0.id != targetBot.id
                    && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == folded
            }) {
                return (Self.jsonString([
                    "ok": false,
                    "error": "Another bot named \"\(conflict.name)\" already exists (id \(conflict.id)).",
                ]), false)
            }
            updated.name = trimmed
            soulFile.metadata.name = trimmed
        }

        if let rawIcon = args["icon"] as? String {
            let trimmed = rawIcon.trimmingCharacters(in: .whitespacesAndNewlines)
            updated.icon = trimmed
            soulFile.metadata.icon = trimmed
        }

        if let rawRole = args["role_summary"] as? String {
            updated.roleSummary = rawRole.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let rawStyle = args["soul_style"] as? String {
            soulFile.metadata.style = rawStyle.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let rawBody = args["soul_body"] as? String {
            if case .overLimit(let count, let cap) = SoulStore.isOverLimit(rawBody) {
                return (Self.jsonString([
                    "ok": false,
                    "error": "soul_body is over the limit (\(count) / \(cap) tokens). Shorten it and retry.",
                ]), false)
            }
            soulFile.body = rawBody
        }

        await BotStore.shared.updateBot(updated, soulFile: soulFile)

        return (Self.jsonString([
            "ok": true,
            "bot_id": updated.id,
            "name": updated.name,
            "role_summary": updated.roleSummary,
            "icon": updated.icon,
        ]), true)
    }
}
