//
//  BotThreadTools.swift
//  Psyche - Bot self-history search tool (`read_own_chat`) (Agent/Bots)
//

import Foundation

@MainActor
extension AIChatViewModel {
    nonisolated static let readOwnChatToolName = "read_own_chat"

    static var botThreadToolDefinitions: [AgentToolDefinition] {
        [
            AgentToolDefinition(
                name: readOwnChatToolName,
                description: "Search this Bot's own earlier parts and condensed messages. Use when the person refers to details from an earlier conversation part that are no longer in your current context.",
                parameters: [
                    "query": AgentToolParam(
                        type: .string,
                        description: "Text to search for in this Bot's own chat history. Leave empty to return the most recent messages."
                    ),
                    "part": AgentToolParam(
                        type: .string,
                        description: "Optional filter: a part index (e.g. \"2\"), a session id, or a title substring. Omit to search all parts."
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
                "note": "Search covers all parts of this Bot, including archived parts. Call again with part: N to read more from one part.",
            ]),
            true
        )
    }
}
