//
//  BotCoordinationTools.swift
//  Psyche - Bot-to-Bot coordination & handoff status tools (Agent/Bots)
//
//  Implements `coordinate_bots` and `handoff_status` on `AIChatViewModel`,
//  gated by `BotProfile.isPrivate` and backed by `BotHandoffCoordinator`.
//

import Foundation

@MainActor
extension AIChatViewModel {
    nonisolated static let coordinateBotsToolName = "coordinate_bots"
    nonisolated static let handoffStatusToolName = "handoff_status"

    /// Tool definitions exposed to non-Private Bot conversations (never to Private Bots or helpers).
    nonisolated static func botCoordinationToolDefinitions(for bot: BotProfile) -> [AgentToolDefinition] {
        guard !bot.isPrivate else { return [] }

        return [
            AgentToolDefinition(
                name: coordinateBotsToolName,
                description: "Send concrete work, a consultation, or a one-way notice to one or more reachable non-private teammate Bots (no shared group required; share only the brief they need), or answer a teammate's parked NEEDS INPUT question. Returns immediately with receipts; awaited results resume this conversation automatically when teammates finish — do not poll or wait in a loop. Use rework=true only for concrete additional work after an assignment completed, never for acknowledgements.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'Assign code review to Patch bot'). Use the same language as the user."
                    ),
                    "bot_ids": AgentToolParam(
                        type: .array,
                        description: "Array of target teammate Bot IDs or unique names (copy exact IDs from list_bots or your roster).",
                        schema: .array(
                            description: "Non-empty list of teammate Bot IDs or names.",
                            items: .string(description: "Target Bot ID or unique teammate name."),
                            minItems: 1
                        )
                    ),
                    "message": AgentToolParam(
                        type: .string,
                        description: "Self-contained brief for the teammate(s), or your answer text when `answers` is set (max 12,000 characters)."
                    ),
                    "consult": AgentToolParam(
                        type: .boolean,
                        description: "If true, ask for advice/information only (the recipient acts on nothing). Default: false."
                    ),
                    "rework": AgentToolParam(
                        type: .boolean,
                        description: "If true, send concrete follow-up work after an earlier assignment completed. Default: false."
                    ),
                    "reply": AgentToolParam(
                        type: .string,
                        description: "Whether the teammate's result returns to resume you ('resume', default) or is a one-way fire-and-forget notice ('none').",
                        enumValues: ["resume", "none"]
                    ),
                    "done_when": AgentToolParam(
                        type: .string,
                        description: "Optional concise completion criterion (max 1,000 characters)."
                    ),
                    "reason": AgentToolParam(
                        type: .string,
                        description: "Optional short one-line reason for coordinating this teammate (max 500 characters)."
                    ),
                    "answers": AgentToolParam(
                        type: .string,
                        description: "Optional handoff_id of a teammate's parked NEEDS INPUT assignment that `message` answers."
                    ),
                ],
                required: ["tool_title", "bot_ids", "message"],
                propertyOrdering: [
                    "tool_title", "bot_ids", "message", "consult", "rework",
                    "reply", "done_when", "reason", "answers",
                ]
            ),
            AgentToolDefinition(
                name: handoffStatusToolName,
                description: "Inspect Bot-to-Bot handoffs associated with this conversation (or a specific handoff_id). Note: awaited coordinate_bots results resume you automatically — only call this when explicitly checking progress or reading a specific assignment.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'Check status of teammate handoffs'). Use the same language as the user."
                    ),
                    "handoff_id": AgentToolParam(
                        type: .string,
                        description: "Optional handoff_id to inspect a specific assignment; omit to list handoffs in this thread."
                    ),
                ],
                required: ["tool_title"],
                propertyOrdering: ["tool_title", "handoff_id"]
            ),
        ]
    }

    // MARK: - Tool Execution

    func executeCoordinateBots(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let selfBot = activeBotProfile else {
            return (Self.jsonString(["ok": false, "error": "coordinate_bots is only available in a Bot conversation."]), false)
        }
        guard !isHelper else {
            return (Self.jsonString(["ok": false, "error": "Sub-agents cannot coordinate teammate bots."]), false)
        }
        if selfBot.isPrivate {
            return (Self.jsonString(["ok": false, "error": "This is a Private Bot, so it cannot reach other bots."]), false)
        }
        guard let requesterThreadId = sessionId, !requesterThreadId.isEmpty else {
            return (Self.jsonString(["ok": false, "error": "Missing active thread id for this Bot conversation."]), false)
        }

        let rawTargets: [String] = {
            if let arr = args["bot_ids"] as? [String] {
                return arr
            }
            if let arr = args["bot_ids"] as? [Any] {
                return arr.compactMap { $0 as? String }
            }
            if let single = args["bot_ids"] as? String {
                return [single]
            }
            return []
        }()

        let message = (args["message"] as? String) ?? ""
        if message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (Self.jsonString(["ok": false, "error": "Missing required 'message' parameter."]), false)
        }

        let consult = (args["consult"] as? Bool) ?? false
        let rework = (args["rework"] as? Bool) ?? false
        let replyRaw = (args["reply"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? "resume"
        let reply: BotHandoffReply
        switch replyRaw {
        case "", "resume":
            reply = .resume
        case "none":
            reply = .none
        default:
            return (Self.jsonString(["ok": false, "error": "Invalid 'reply' value '\(replyRaw)'. Expected 'resume' or 'none'."]), false)
        }

        let doneWhen = (args["done_when"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = (args["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let answers = (args["answers"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        // A queued draft belongs to a future turn. Never quote it to another
        // Bot or treat a callback as a new instruction from the person.
        let prompt = messages.last(where: { $0.role == .user && !$0.isQueued })
        let requesterBrief = prompt.flatMap { $0.isUserTurnAnchor ? $0.content : nil } ?? ""
        let originKind: BotHandoffOriginKind = sessionSource == "scheduled"
            ? .routine : (requesterBrief.isEmpty ? .outside : .person)

        // Only a coordinator-owned runtime turn may inherit an assignment.
        // A new user turn in that same session always starts a separate tree.
        let parentId: String?
        if case .job(let jobId)? = programmaticTurnOrigin, jobId.hasPrefix("peer-") {
            parentId = String(jobId.dropFirst("peer-".count))
        } else {
            parentId = nil
        }
        let req = BotHandoffCoordinator.CoordinateRequest(
            requesterBot: selfBot,
            requesterThreadId: requesterThreadId,
            requesterBrief: requesterBrief,
            turnId: botHandoffTurnId,
            parentId: parentId,
            rawTargets: rawTargets,
            message: message,
            consult: consult,
            rework: rework,
            reply: reply,
            doneWhen: (doneWhen?.isEmpty == false) ? doneWhen : nil,
            reason: (reason?.isEmpty == false) ? reason : nil,
            answersHandoffId: (answers?.isEmpty == false) ? answers : nil,
            originKind: originKind
        )

        let outcome = await BotHandoffCoordinator.shared.coordinate(req, rosterMembers: currentRosterMembers())
        switch outcome {
        case .error(let reason):
            return (Self.jsonString(["ok": false, "error": reason]), false)
        case .ok(let receipts, let note):
            let receiptDicts: [[String: Any]] = receipts.map { r in
                [
                    "handoff_id": r.handoffId,
                    "bot_id": r.botId,
                    "bot_name": r.botName,
                    "thread_id": r.threadId,
                    "duplicate": r.duplicate,
                    "status": r.status,
                ]
            }
            return (Self.jsonString([
                "ok": true,
                "receipts": receiptDicts,
                "note": note,
            ]), true)
        }
    }

    func executeHandoffStatus(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let selfBot = activeBotProfile else {
            return (Self.jsonString(["ok": false, "error": "handoff_status is only available in a Bot conversation."]), false)
        }
        if selfBot.isPrivate {
            return (Self.jsonString(["ok": false, "error": "This is a Private Bot, so it has no peer handoffs."]), false)
        }
        guard !isHelper, let threadId = sessionId, !threadId.isEmpty else {
            return (Self.jsonString(["ok": false, "error": "Missing Bot conversation."]), false)
        }
        let handoffId = (args["handoff_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let records = await BotHandoffCoordinator.shared.handoffsForThread(threadId, botId: selfBot.id, handoffId: handoffId)
        let pace = BotHandoffLedger.pace(for: records)
        let detailedSingle = (handoffId?.isEmpty == false)

        let entries: [[String: Any]] = records.map { rec in
            var dict: [String: Any] = [
                "id": rec.id,
                "root_id": rec.rootId,
                "depth": rec.depth,
                "requester_bot_id": rec.requesterBotId,
                "assignee_bot_id": rec.assigneeBotId,
                "assignee_thread_id": rec.assigneeThreadId,
                "mode": rec.mode.rawValue,
                "reply": rec.reply.rawValue,
                "status": rec.status.rawValue,
                "executions": rec.executions,
                "created_at": rec.createdAt,
            ]
            if let parentId = rec.parentId { dict["parent_id"] = parentId }
            if let outcome = rec.outcome { dict["outcome"] = outcome.rawValue }
            if let detail = rec.outcomeDetail { dict["outcome_detail"] = detail }
            if let question = rec.question { dict["question"] = question }
            if !rec.result.isEmpty {
                dict["result"] = detailedSingle
                    ? rec.result
                    : BotHandoffLedger.clipText(rec.result, max: 1_000)
            }
            if let finishedAt = rec.finishedAt { dict["finished_at"] = finishedAt }
            return dict
        }

        return (Self.jsonString([
            "ok": true,
            "pace": pace.rawValue,
            "handoffs": entries,
        ]), true)
    }
}
