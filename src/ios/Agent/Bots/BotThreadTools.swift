//
//  BotThreadTools.swift
//  Psyche - Bot autonomous side-thread tools (Agent/Bots)
//
//  1:1 port of OpenMausBot's `start_thread`, `list_threads`, and `close_thread`
//  tools and anti-recursion guard (`server/self-threads.e2e.test.ts`).
//

import Foundation

@MainActor
extension AIChatViewModel {
    nonisolated static let startThreadToolName = "start_thread"
    nonisolated static let listThreadsToolName = "list_threads"
    nonisolated static let closeThreadToolName = "close_thread"
    nonisolated static let readOwnChatToolName = "read_own_chat"

    static var botThreadToolDefinitions: [AgentToolDefinition] {
        [
            AgentToolDefinition(
                name: startThreadToolName,
                description: "Open a parallel side thread on yourself for separate work requested directly by the person. The side thread shares your workspace and memory with its own conversation history and run. Only allowed on a person's own direct request — never recursively from a side thread you opened, a scheduled job, or a sub agent.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'Open side thread for ledger review'). Use the same language as the user."
                    ),
                    "title": AgentToolParam(
                        type: .string,
                        description: "Concise title for the new side thread."
                    ),
                    "message": AgentToolParam(
                        type: .string,
                        description: "Self-contained task or prompt to run in the new side thread."
                    ),
                ],
                required: ["tool_title", "title", "message"],
                propertyOrdering: ["tool_title", "title", "message"]
            ),
            AgentToolDefinition(
                name: listThreadsToolName,
                description: "List this Bot's Main thread and side threads with their status (open, archived, running).",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'List Bot Main and side threads'). Use the same language as the user."
                    ),
                    "include_archived": AgentToolParam(
                        type: .boolean,
                        description: "Whether to include archived side threads (default: false)."
                    ),
                ],
                required: ["tool_title"],
                propertyOrdering: ["tool_title", "include_archived"]
            ),
            AgentToolDefinition(
                name: closeThreadToolName,
                description: "Archive a finished side thread (never closes the Main thread). Omit thread_id to archive the current thread if it is a side thread.",
                parameters: [
                    "tool_title": AgentToolParam(
                        type: .string,
                        description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'Archive finished side thread'). Use the same language as the user."
                    ),
                    "thread_id": AgentToolParam(
                        type: .string,
                        description: "Optional thread_id of the side thread to archive; defaults to the current thread."
                    ),
                ],
                required: ["tool_title"],
                propertyOrdering: ["tool_title", "thread_id"]
            ),
            AgentToolDefinition(
                name: readOwnChatToolName,
                description: "Search this Bot's own earlier parts, side threads, and condensed messages. Use when the person refers to details from an earlier conversation part or another thread that are no longer in your current context.",
                parameters: [
                    "query": AgentToolParam(
                        type: .string,
                        description: "Text to search for in this Bot's own chat history. Leave empty to return the most recent messages."
                    ),
                    "part": AgentToolParam(
                        type: .string,
                        description: "Optional filter: a part index (e.g. \"2\"), a session id, or a title substring. Omit to search all parts and side threads."
                    ),
                    "limit": AgentToolParam(
                        type: .integer,
                        description: "Maximum number of matches to return (default: 20)."
                    ),
                ],
                required: [],
                propertyOrdering: ["query", "part", "limit"]
            ),
        ]
    }

    func executeStartThread(args: [String: Any]) async -> (output: String, success: Bool) {
        if let denial = BotThreadGuard.startThreadDenial(
            isBotSession: activeBotId != nil,
            isHelper: isHelper,
            sessionSource: sessionSource
        ) {
            return (Self.jsonString(["ok": false, "error": denial]), false)
        }

        guard let botId = activeBotId else {
            return (Self.jsonString(["ok": false, "error": "start_thread is only available in a Bot conversation."]), false)
        }

        let title = (args["title"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let message = (args["message"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty, !message.isEmpty else {
            return (Self.jsonString(["ok": false, "error": "Missing required 'title' and 'message' parameters."]), false)
        }

        guard let sideSession = await BotStore.shared.createSideThread(
            for: botId,
            title: title,
            openedByBot: true
        ) else {
            return (Self.jsonString(["ok": false, "error": "Failed to create side thread."]), false)
        }

        Task { @MainActor in
            let (sideVM, isNew) = ViewModelCache.shared.getOrCreate(for: sideSession.id)
            if isNew {
                await sideVM.loadSession()
            }
            _ = sideVM.submitProgrammaticPrompt(
                message,
                origin: .job(jobId: "side-thread-\(sideSession.id.prefix(8))"),
                silent: true,
                bypassContextPrompt: true
            )
        }

        return (
            Self.jsonString([
                "ok": true,
                "thread_id": sideSession.id,
                "title": title,
                "status": "running",
            ]),
            true
        )
    }

    func executeListThreads(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let botId = activeBotId else {
            return (Self.jsonString(["ok": false, "error": "list_threads is only available in a Bot conversation."]), false)
        }

        let includeArchived = (args["include_archived"] as? Bool) ?? false
        let allThreads = await BotStore.shared.listThreads(for: botId, includeArchived: true)
        let mainId = BotStore.shared.resolvedMainThreadId(for: botId, segments: allThreads)
        let visibleThreads = includeArchived
            ? allThreads
            : allThreads.filter { !$0.isArchivedBotSegment }

        let isoFormatter = ISO8601DateFormatter()
        let threadList: [[String: Any]] = visibleThreads.map { thread in
            let isMain = thread.id == mainId
            let rawTitle = thread.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let displayTitle: String
            if isMain && rawTitle.isEmpty {
                displayTitle = BotMainThread.mainThreadTitle
            } else if rawTitle.isEmpty {
                displayTitle = "Side Thread"
            } else {
                displayTitle = rawTitle
            }
            return [
                "thread_id": thread.id,
                "title": displayTitle,
                "is_main": isMain,
                "is_archived": thread.isArchivedBotSegment,
                "is_running": LocalSwiftBotRuntime.shared.isRunning(sessionId: thread.id),
                "opened_by_bot": thread.source == "bot-self-thread",
                "updated_at": isoFormatter.string(from: thread.updatedAt),
            ]
        }

        return (Self.jsonString(["ok": true, "threads": threadList]), true)
    }

    func executeCloseThread(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let botId = activeBotId else {
            return (Self.jsonString(["ok": false, "error": "close_thread is only available in a Bot conversation."]), false)
        }

        let explicitId = (args["thread_id"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let targetId = (explicitId?.isEmpty == false ? explicitId : nil) ?? sessionId
        guard let targetId, !targetId.isEmpty else {
            return (Self.jsonString(["ok": false, "error": "Missing thread_id."]), false)
        }

        let allThreads = await BotStore.shared.listThreads(for: botId, includeArchived: true)
        let mainId = BotStore.shared.resolvedMainThreadId(for: botId, segments: allThreads)
        if let denial = BotThreadGuard.closeThreadDenial(targetThreadId: targetId, mainThreadId: mainId) {
            return (Self.jsonString(["ok": false, "error": denial]), false)
        }

        guard allThreads.contains(where: { $0.id == targetId }) else {
            return (Self.jsonString(["ok": false, "error": "Thread not found for this Bot."]), false)
        }

        let closed = await BotStore.shared.archiveThread(sessionId: targetId, botId: botId)
        guard closed else {
            return (Self.jsonString(["ok": false, "error": "Unable to close thread."]), false)
        }

        return (
            Self.jsonString([
                "ok": true,
                "thread_id": targetId,
                "status": "archived",
            ]),
            true
        )
    }

    func executeReadOwnChat(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let botId = activeBotId else {
            return (Self.botJSONString(["ok": false, "error": "read_own_chat is only available in a Bot conversation."]), false)
        }

        let query = (args["query"] as? String) ?? ""
        let limit: Int = {
            if let value = args["limit"] as? Int { return value }
            if let value = args["limit"] as? Double { return Int(value) }
            if let value = args["limit"] as? String, let parsed = Int(value) { return parsed }
            return 20
        }()

        let partFilter: String? = {
            if let value = args["part"] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if let value = args["part"] as? Int { return String(value) }
            if let value = args["part"] as? Double {
                return value.rounded() == value ? String(Int(value)) : String(value)
            }
            if let value = args["part"] as? NSNumber { return value.stringValue }
            return nil
        }()

        let allThreads = await BotStore.shared.listThreads(for: botId, includeArchived: true)
        let filteredThreads = partFilter.map { filter -> [ChatSession] in
            let lowered = filter.lowercased()
            let numericPart = Int(filter)
            return allThreads.filter { thread in
                if thread.id == filter { return true }
                if let numericPart, thread.effectiveSegmentIndex == numericPart { return true }
                let title = thread.title ?? ""
                return title.lowercased().contains(lowered)
            }
        } ?? allThreads
        let threads = filteredThreads.sorted { $0.updatedAt > $1.updatedAt }

        var parts: [BotChatSearchPart] = []
        parts.reserveCapacity(threads.count)
        for thread in threads {
            let messages = await ChatStore.shared.loadMessages(sessionId: thread.id)
            var searchMessages: [BotChatSearchMessage] = []
            searchMessages.reserveCapacity(messages.count)
            for message in messages {
                var fragments: [String] = []
                for part in message.parts {
                    switch part {
                    case .text(let text):
                        fragments.append(text)
                    case .mediaRef:
                        fragments.append("[Image]")
                    case .toolUse(let tu):
                        fragments.append("[Tool \(tu.name)] \(String(tu.input.prefix(400)))")
                    case .toolResult(let tr):
                        fragments.append("[Result\(tr.success ? "" : " ERROR") \(String(tr.output.prefix(1200)))]")
                    }
                }
                let extracted = fragments.joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !extracted.isEmpty else { continue }
                searchMessages.append(BotChatSearchMessage(
                    id: message.id,
                    role: message.role.rawValue,
                    text: extracted,
                    sortOrder: message.sortOrder
                ))
            }
            parts.append(BotChatSearchPart(
                sessionId: thread.id,
                partIndex: thread.effectiveSegmentIndex,
                title: thread.title ?? "",
                isArchived: thread.isArchivedBotSegment,
                updatedAt: thread.updatedAt.timeIntervalSince1970,
                messages: searchMessages
            ))
        }

        let hits = BotChatSearch.search(parts: parts, query: query, limit: limit)
        let matches: [[String: Any]] = hits.map { hit in
            [
                "part": hit.partIndex,
                "session_id": hit.sessionId,
                "title": hit.title,
                "archived": hit.isArchived,
                "role": hit.role,
                "text": hit.snippet,
                "score": hit.score,
            ]
        }

        return (
            Self.botJSONString([
                "ok": true,
                "query": query,
                "count": matches.count,
                "matches": matches,
                "note": "Search covers all parts and side threads of this Bot, including archived parts. Call again with part: N to read more from one part.",
            ]),
            true
        )
    }
}
