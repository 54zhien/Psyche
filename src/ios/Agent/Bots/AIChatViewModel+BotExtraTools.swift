//
//  AIChatViewModel+BotExtraTools.swift
//  Psyche - Host wiring for OpenBot-parity tools (routines, proactivity,
//  findings, recall, side questions). Kept in Agent/Bots (synchronized group).
//

import Foundation

@MainActor
extension AIChatViewModel {

    /// Compact JSON string used by Bot tool handlers.
    nonisolated static func botJSONString(_ object: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    // MARK: - Definitions

    nonisolated static func botExtraToolDefinitions(for bot: BotProfile) -> [AgentToolDefinition] {
        var tools: [AgentToolDefinition] = []

        // Routine + proactivity catalog. read_bot_findings is registered
        // separately below together with its upstream alias so the schema can
        // mention both names.
        for spec in BotRoutineToolCatalog.specs where spec.name != BotFindingsTool.readToolName {
            if bot.toolsOff.contains(spec.name) { continue }
            var parameters: [String: AgentToolParam] = [:]
            for p in spec.parameters {
                let type = AgentParamType(rawValue: p.type.rawValue) ?? .string
                if type == .array {
                    parameters[p.name] = AgentToolParam(
                        type: .array,
                        description: p.description,
                        enumValues: p.enumValues,
                        schema: .array(description: p.description, items: .string(description: nil))
                    )
                } else {
                    parameters[p.name] = AgentToolParam(
                        type: type,
                        description: p.description,
                        enumValues: p.enumValues
                    )
                }
            }
            tools.append(AgentToolDefinition(
                name: spec.name,
                description: spec.description,
                parameters: parameters,
                required: spec.requiredParameters,
                propertyOrdering: spec.parameterNames
            ))
        }

        // read_bot_findings (+ upstream alias), only for non-private Bots.
        if !bot.isPrivate {
            let findingsNames = [BotFindingsTool.readToolName, BotFindingsTool.upstreamReadToolName]
            for name in findingsNames where !bot.toolsOff.contains(name) {
                tools.append(AgentToolDefinition(
                    name: name,
                    description: "Read what the person's other Bots found: their open items, last proactive run outcome, and recent routine results.",
                    parameters: [
                        "tool_title": AgentToolParam(
                            type: .string,
                            description: "A concise 5-10 word summary of what this tool call does, shown to the user."
                        ),
                        "bot_ids": AgentToolParam(
                            type: .array,
                            description: "Optional Bot ids to read; defaults to the Bots this Bot may ask.",
                            schema: .array(description: nil, items: .string(description: nil))
                        ),
                    ],
                    required: ["tool_title"],
                    propertyOrdering: ["tool_title", "bot_ids"]
                ))
            }
        }

        // recall_earlier_results
        if !bot.toolsOff.contains(BotRecallTool.name) {
            let def = BotRecallTool.definition
            var parameters: [String: AgentToolParam] = [:]
            for p in def.parameters {
                let type = AgentParamType(rawValue: p.type) ?? .string
                parameters[p.name] = AgentToolParam(type: type, description: p.description)
            }
            parameters["tool_title"] = AgentToolParam(
                type: .string,
                description: "A concise 5-10 word summary of what this tool call does, shown to the user."
            )
            tools.append(AgentToolDefinition(
                name: def.name,
                description: def.description,
                parameters: parameters,
                required: ["tool_title"],
                propertyOrdering: ["tool_title"] + def.parameters.map(\.name)
            ))
        }

        // Advanced room tools (plan / goal / activity / settings). The base
        // room tools are registered by `botRoomToolDefinitions(for:)`; these
        // are additive and only offered when the base room tools are offered.
        if !bot.isPrivate {
            for def in Self.botRoomAdvancedToolDefinitions(for: bot)
            where !bot.toolsOff.contains(def.name) {
                tools.append(def)
            }
        }

        // ask_side_question
        if !bot.toolsOff.contains(BotSideQuestionTool.name) {
            tools.append(AgentToolDefinition(
                name: BotSideQuestionTool.name,
                description: "Ask a focused side question beside this conversation without derailing the main task. The answer is kept in a separate side conversation.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user."
                    ),
                    "question": AgentToolParam(
                        type: .string,
                        description: "The question to ask beside this conversation."
                    ),
                    "side_id": AgentToolParam(
                        type: .string,
                        description: "Optional existing side conversation id for a follow-up."
                    ),
                    "anchor_id": AgentToolParam(
                        type: .string,
                        description: "Optional main-transcript message id this side conversation reads up to."
                    ),
                ],
                required: ["tool_title", "question"],
                propertyOrdering: ["tool_title", "question", "side_id", "anchor_id"]
            ))
        }

        return tools
    }

    // MARK: - Dispatch

    /// Returns nil when `toolName` is not one of the extra Bot tools, so the
    /// caller can fall through to its existing switch.
    func executeBotExtraTool(
        name toolName: String,
        args: [String: Any]
    ) async -> (output: String, success: Bool)? {
        if toolName.hasPrefix("routine_") {
            guard let botId = activeBotId ?? activeBotProfile?.id else {
                return (Self.botJSONString(["ok": false, "error": "Routines are only available in a Bot conversation."]), false)
            }
            let result = await BotRoutineToolHandlers.handle(
                name: toolName,
                args: args,
                engine: BotAppServices.shared.routineEngine,
                defaultBotId: botId
            )
            return (result.output, result.success)
        }

        switch toolName {
        case BotProactivityToolNames.offerCheckIn:
            guard let offer = BotCheckInOffer.parse(args: args) else {
                return (Self.botJSONString(["ok": false, "error": "`subject` is required."]), false)
            }
            var payload = offer.dictionary
            payload["ok"] = true
            return (Self.botJSONString(payload), true)

        case BotProactivityToolNames.updatePlan:
            guard let statuses = BotPlanReminder.statusesOf(args: args), !statuses.isEmpty else {
                return (Self.botJSONString(["ok": false, "error": "`steps` must be a non-empty array."]), false)
            }
            let steps = (args["steps"] as? [Any] ?? []).map { raw -> [String: Any] in
                let dict = raw as? [String: Any] ?? [:]
                return [
                    "text": dict["text"] as? String ?? "",
                    "status": dict["status"] as? String ?? "pending",
                ]
            }
            let payload: [String: Any] = ["ok": true, "steps": steps, "unfinished": BotPlanReminder.unfinished(statuses)]
            return (Self.botJSONString(payload), true)

        case BotFindingsTool.readToolName, BotFindingsTool.upstreamReadToolName:
            guard let bot = activeBotProfile else {
                return (Self.botJSONString(["ok": false, "error": "read_bot_findings is only available in a Bot conversation."]), false)
            }
            let members = currentRosterMembers()
            let selfMember = members.first(where: { $0.id == bot.id }) ?? Self.rosterMember(for: bot)
            let result = await BotFindingsTool.handleRead(
                args: args,
                askingBot: selfMember,
                rosterMembers: members,
                store: BotAppServices.shared.findingsStore
            )
            return (result.output, result.success)

        case BotRecallTool.name:
            let messages = recallMessages()
            let output = BotRecallTool.recall(messages: messages, arguments: args)
            return (output, true)

        case Self.roomPlanToolName:
            return await executeRoomPlanTool(args: args)
        case Self.roomGoalToolName:
            return await executeRoomGoalTool(args: args)
        case Self.roomActivityToolName:
            return await executeRoomActivityTool(args: args)
        case Self.roomSettingsToolName:
            return await executeRoomSettingsTool(args: args)

        case BotSideQuestionTool.name:
            let result = BotSideQuestionToolResult.failure(
                code: BotSideQuestionTool.unavailableCode,
                message: "Side questions are not available from this surface."
            )
            return (BotSideQuestionTool.encode(result), false)

        default:
            return nil
        }
    }

    // MARK: - Recall projection

    private func recallMessages() -> [BotRecallMessage] {
        var result: [BotRecallMessage] = []
        result.reserveCapacity(messages.count * 2)
        for message in messages {
            switch message.role {
            case .user:
                result.append(.user(message.content))
            case .assistant:
                var calls: [BotRecallToolCall] = []
                var toolMessages: [BotRecallMessage] = []
                var text = ""
                for block in message.blocks {
                    if block.kind == .text {
                        text += block.content
                        continue
                    }
                    if block.kind == .thinking { continue }
                    let callId = block.toolUseId ?? ""
                    let toolName = Self.recallToolName(for: block.kind)
                    if !callId.isEmpty {
                        calls.append(BotRecallToolCall(
                            id: callId,
                            name: toolName,
                            arguments: block.toolInputArgs ?? ""
                        ))
                        toolMessages.append(.tool(
                            callId: callId,
                            name: toolName,
                            content: block.content
                        ))
                    }
                }
                result.append(.assistant(content: text, toolCalls: calls))
                result.append(contentsOf: toolMessages)
            case .compactDivider, .systemInfo:
                continue
            }
        }
        return result
    }

    private static func recallToolName(for kind: AssistantBlockKind) -> String {
        switch kind {
        case .text, .thinking, .info:
            return ""
        case .shellTool:
            return "shell_execute"
        case .fileReadTool:
            return "read_file"
        case .fileWriteTool:
            return "file_write"
        case .fileEditTool:
            return "file_edit"
        case .browserTool:
            return "browser_use"
        case .readImageTool:
            return "read_image"
        case .memoryTool:
            return "memory"
        case .delegateTool:
            return SubAgentDefinition.toolName
        case .userAskTool:
            return UserAskTool.name
        }
    }
}
