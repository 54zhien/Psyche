//
//  SessionsOffloadBridge.swift
//  Psyche
//

import Foundation

private let logger = AppLogger(category: "SessionsOffload")

@objc public class SessionsOffloadBridge: NSObject {

    // MARK: - List / Search Sessions

    /// Query sessions with optional filters.
    @objc public static func querySessions(
        sessionIds: [String]?,
        keywords: [String]?,
        startDate: Date?,
        endDate: Date?,
        limit: Int
    ) -> NSDictionary {
        let sem = DispatchSemaphore(value: 0)
        var result: [[String: Any]] = []

        Task.detached {
            let metas = await ChatStore.shared.querySessionsMeta(
                sessionIds: sessionIds,
                keywords: keywords,
                limit: limit,
                startDate: startDate,
                endDate: endDate
            )

            let dateFmt = DateFormatter()
            dateFmt.dateFormat = "yyyy-MM-dd HH:mm"

            result = metas.map { m in
                var dict: [String: Any] = [
                    "session_id": m.id,
                    "started_at": dateFmt.string(from: m.startedAt),
                    "last_active": dateFmt.string(from: m.lastActive),
                    "message_count": m.messageCount,
                ]
                if let t = m.title { dict["title"] = t }
                if let p = m.preview { dict["preview"] = p }
                if let s = m.source { dict["source"] = s }
                return dict
            }
            sem.signal()
        }
        sem.wait()

        return [
            "count": result.count,
            "sessions": result,
        ] as NSDictionary
    }

    // MARK: - Search Messages

    /// Search messages across sessions by keywords.
    @objc public static func searchMessages(
        sessionIds: [String]?,
        keywords: [String],
        startDate: Date?,
        endDate: Date?,
        limit: Int
    ) -> NSDictionary {
        let sem = DispatchSemaphore(value: 0)
        var result: [[String: Any]] = []

        Task.detached {
            let matches = await ChatStore.shared.searchMessages(
                sessionIds: sessionIds,
                keywords: keywords,
                limit: limit,
                startDate: startDate,
                endDate: endDate
            )

            let dateFmt = DateFormatter()
            dateFmt.dateFormat = "yyyy-MM-dd HH:mm"

            result = matches.map { m in
                [
                    "session_id": m.sessionId,
                    "session_title": m.sessionTitle ?? "Untitled",
                    "message_id": m.messageId,
                    "role": m.role,
                    "created_at": dateFmt.string(from: m.createdAt),
                    "snippet": m.snippet,
                ] as [String: Any]
            }
            sem.signal()
        }
        sem.wait()

        return [
            "count": result.count,
            "messages": result,
        ] as NSDictionary
    }

    // MARK: - Load Messages by Session ID

    /// Load a page of messages for a specific session.
    @objc public static func loadMessages(
        sessionId: String,
        offset: Int,
        limit: Int,
        full: Bool,
        tools: Bool,
        startDate: Date?,
        endDate: Date?
    ) -> NSDictionary {
        let sem = DispatchSemaphore(value: 0)
        var result: [[String: Any]] = []
        var totalCount = 0
        let maxChars = full ? 50_000 : 1_000

        Task.detached {
            let messages = await ChatStore.shared.loadMessagePage(
                sessionId: sessionId,
                offset: offset,
                limit: limit,
                maxChars: maxChars,
                startDate: startDate,
                endDate: endDate,
                includeTools: tools
            )
            totalCount = await ChatStore.shared.messageCount(sessionId: sessionId,
                                                             startDate: startDate,
                                                             endDate: endDate)

            let dateFmt = DateFormatter()
            dateFmt.dateFormat = "yyyy-MM-dd HH:mm"

            result = messages.map { m in
                var dict: [String: Any] = [
                    "message_id": m.messageId,
                    "role": m.role,
                    "created_at": dateFmt.string(from: m.createdAt),
                    "text": m.text,
                ]
                if m.truncated { dict["truncated"] = true }
                if tools {
                    dict["tool_calls"] = m.toolUses.map { tu -> [String: Any] in
                        var call: [String: Any] = [
                            "tool_use_id": tu.toolUseId,
                            "name": tu.name,
                            "input": String(tu.input.prefix(maxChars)),
                        ]
                        if tu.input.count > maxChars { call["input_truncated"] = true }
                        return call
                    }
                    dict["tool_results"] = m.toolResults.map { tr -> [String: Any] in
                        var res: [String: Any] = [
                            "tool_use_id": tr.toolUseId,
                            "success": tr.success,
                            "output": String(tr.output.prefix(maxChars)),
                        ]
                        if let status = tr.status { res["status"] = status }
                        if tr.output.count > maxChars { res["output_truncated"] = true }
                        return res
                    }
                }
                return dict
            }
            sem.signal()
        }
        sem.wait()

        var envelope: [String: Any] = [
            "session_id": sessionId,
            "offset": offset,
            "limit": limit,
            "full": full,
            "max_chars": maxChars,
            "total": totalCount,
            "count": result.count,
            "messages": result,
        ]
        if tools { envelope["tools"] = true }
        return envelope as NSDictionary
    }

    // MARK: - Shared helpers

    /// Resolve a binding source to a readable model display name.
    @MainActor
    private static func resolveBindingModelName(_ binding: SessionModelBinding) -> String? {
        let store = ProviderConfigStore.shared
        switch binding.primarySource {
        case .group(_, let resolvedEntryId):
            return store.entry(for: resolvedEntryId)?.model.displayName
        case .directEntry(let modelEntryId, _):
            return store.entry(for: modelEntryId)?.model.displayName
        }
    }

    /// Wait for `vm.isProcessing` to flip to false OR a timeout to elapse.
    @MainActor
    private static func waitForCompletion(vm: AIChatViewModel, timeoutSeconds: Int) async -> Bool {
        let effective = max(timeoutSeconds > 0 ? timeoutSeconds : 120, 1)
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { @MainActor in
                for await processing in vm.$isProcessing.values {
                    if !processing { return true }
                }
                return true
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(effective) * 1_000_000_000)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    /// Load attachment files from disk and stage them on the VM.
    @MainActor
    private static func stageAttachments(paths: [String], on vm: AIChatViewModel) -> Int {
        var added = 0
        for path in paths {
            guard let data = FileManager.default.contents(atPath: path), !data.isEmpty else {
                logger.info("attachment file unreadable or empty: \(path)")
                continue
            }
            let name = (path as NSString).lastPathComponent
            vm.addDataAttachment(data: data, fileName: name)
            added += 1
        }
        return added
    }

    // MARK: - Send Prompt

    /// Send a prompt to a new or existing session. - Parameters.
    @objc public static func sendPrompt(
        sessionId: String?,
        prompt: String,
        attachmentPaths: [String],
        modelEntryId: String?,
        source: String
    ) -> NSDictionary {
        let sem = DispatchSemaphore(value: 0)
        var output: [String: Any] = [:]

        Task { @MainActor in
            let vm: AIChatViewModel
            let isNew: Bool
            if let sid = sessionId, !sid.isEmpty {
                let (cached, fresh) = ViewModelCache.shared.getOrCreate(for: sid)
                vm = cached
                if fresh { await vm.loadSession() }
                isNew = false
            } else {
                vm = ViewModelCache.shared.createDraft()
                vm.sessionSource = source.isEmpty ? "cli" : source
                _ = await vm.ensureSessionReturningId()
                isNew = true
            }

            guard let sid = vm.sessionId else {
                output = [
                    "ok": false,
                    "error": "session_unavailable",
                ]
                sem.signal()
                return
            }

            if let entryId = modelEntryId, !entryId.isEmpty {
                let store = ProviderConfigStore.shared
                guard store.entry(for: entryId) != nil else {
                    output = [
                        "ok": false,
                        "error": "model_not_found",
                        "model_entry_id": entryId,
                    ]
                    sem.signal()
                    return
                }
                let binding = SessionModelBinding(
                    sessionId: sid,
                    primarySource: .directEntry(modelEntryId: entryId)
                )
                store.setBinding(binding, for: sid)
            }

            _ = stageAttachments(paths: attachmentPaths, on: vm)

            let outcome = vm.submitProgrammaticPrompt(prompt, origin: .cli, silent: true)

            var modelName = vm.selectedModel.displayName
            if let binding = ProviderConfigStore.shared.binding(for: sid),
               let resolved = resolveBindingModelName(binding) {
                modelName = resolved
            }

            switch outcome {
            case .sent, .queued:
                output = [
                    "ok": true,
                    "action": "send",
                    "session_id": sid,
                    "is_new_session": isNew,
                    "model_name": modelName,
                    "status": outcome == .sent ? "Running" : "Queued",
                    "queued": outcome == .queued,
                    "queue_position": outcome == .queued ? vm.promptQueue.count : 0,
                    "prompt": prompt,
                    "response_text": "",
                ]
            case .rejected(let reason):
                output = [
                    "ok": false,
                    "action": "send",
                    "session_id": sid,
                    "is_new_session": isNew,
                    "model_name": modelName,
                    "error": "send_rejected",
                    "reason": reason,
                    "prompt": prompt,
                ]
            }
            sem.signal()
        }
        sem.wait()
        return output as NSDictionary
    }

    // MARK: - Retry Message

    /// Retry (re-run) from a specific user message in an existing session. - Parameters.
    @objc public static func retryMessage(
        sessionId: String,
        messageId: String?,
        attachmentPaths: [String]
    ) -> NSDictionary {
        let sem = DispatchSemaphore(value: 0)
        var output: [String: Any] = [:]

        Task { @MainActor in
            let (vm, fresh) = ViewModelCache.shared.getOrCreate(for: sessionId)
            if fresh { await vm.loadSession() }

            if vm.isProcessing {
                _ = await waitForCompletion(vm: vm, timeoutSeconds: 30)
            }

            let target: ChatMessage?
            if let mid = messageId, !mid.isEmpty {
                target = vm.messages.first { $0.role == .user && $0.id.uuidString == mid }
            } else {
                target = vm.messages.last { $0.role == .user }
            }
            guard let targetMessage = target else {
                output = [
                    "ok": false,
                    "error": "message_not_found",
                    "session_id": sessionId,
                ]
                sem.signal()
                return
            }

            var replacementAttachments: [InputAttachment]? = nil
            if !attachmentPaths.isEmpty {
                let countBefore = vm.attachments.count
                _ = stageAttachments(paths: attachmentPaths, on: vm)
                if vm.attachments.count > countBefore {
                    replacementAttachments = Array(vm.attachments.dropFirst(countBefore))
                    vm.attachments.removeSubrange(countBefore...)
                }
            }

            vm.retryFromMessage(targetMessage.id, replacementAttachments: replacementAttachments)

            var modelName = vm.selectedModel.displayName
            if let binding = ProviderConfigStore.shared.binding(for: sessionId),
               let resolved = resolveBindingModelName(binding) {
                modelName = resolved
            }

            output = [
                "ok": true,
                "action": "retry",
                "session_id": sessionId,
                "message_id": targetMessage.id.uuidString,
                "model_name": modelName,
                "status": "Retrying",
                "prompt": String(targetMessage.content.prefix(100)),
                "response_text": "",
            ]
            sem.signal()
        }
        sem.wait()
        return output as NSDictionary
    }

    // MARK: - Open Session (navigate UI to a given session)

    /// Routes the app UI to the given session, mirroring what `psyche://sessions/<id>` does.
    @objc public static func openSession(sessionId: String) -> NSDictionary {
        let sem = DispatchSemaphore(value: 0)
        var output: [String: Any] = [:]

        Task.detached {
            let session = await ChatStore.shared.getSession(sessionId)
            guard let session else {
                output = [
                    "ok": false,
                    "action": "open",
                    "error": "session_not_found",
                    "session_id": sessionId,
                ]
                sem.signal()
                return
            }
            await MainActor.run {
                NotificationCenter.default.post(
                    name: .openSessionFromIntent,
                    object: nil,
                    userInfo: ["sessionId": session.id]
                )
            }
            output = [
                "ok": true,
                "action": "open",
                "session_id": session.id,
                "title": session.title ?? "",
            ]
            sem.signal()
        }
        sem.wait()
        return output as NSDictionary
    }

    // MARK: - Get Session Status

    /// Last assistant text and last tool call of a stored transcript.
    static func lastActivity(in raws: [RawMessage]) -> (message: String, tool: (name: String, status: String, result: String)?) {
        var message = ""
        for raw in raws.reversed() where raw.role == .assistant && !raw.isInternalBridge {
            let text = raw.parts.compactMap { part -> String? in
                if case .text(let t) = part { return t }
                return nil
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { message = text; break }
        }
        var names: [String: String] = [:]
        for raw in raws where raw.role == .assistant {
            for part in raw.parts {
                if case .toolUse(let tu) = part { names[tu.toolUseId] = tu.name }
            }
        }
        for raw in raws.reversed() {
            guard let tr = raw.parts.reversed().compactMap({ part -> ToolResult? in
                if case .toolResult(let tr) = part { return tr }
                return nil
            }).first else { continue }
            let status = tr.status ?? (tr.success ? "success" : "failed")
            return (message, (names[tr.toolUseId] ?? "tool", status, SubAgentTerminationRules.summarize(tr.output)))
        }
        return (message, nil)
    }

    /// Query session status - works whether or not the VM is in cache.
    @objc public static func getSessionStatus(sessionId: String) -> NSDictionary {
        let sem = DispatchSemaphore(value: 0)
        var output: [String: Any] = [:]

        Task { @MainActor in
            let isRunning = SessionActivityTracker.shared.isActive(sessionId)

            let session = await ChatStore.shared.getSession(sessionId)
            guard let session else {
                output = [
                    "ok": false,
                    "error": "session_not_found",
                    "session_id": sessionId,
                ]
                sem.signal()
                return
            }

            var modelName = session.modelId
            if let binding = ProviderConfigStore.shared.binding(for: sessionId),
               let resolved = resolveBindingModelName(binding) {
                modelName = resolved
            }

            var lastMessage = session.lastMessage ?? ""
            var lastTool = ""
            var lastToolStatus = ""
            var lastToolResult = ""
            if let vm = ViewModelCache.shared.get(for: sessionId) {
                if let lastAssistant = vm.messages.last(where: { $0.role == .assistant }) {
                    let textBlocks = lastAssistant.blocks
                        .filter { $0.kind == .text }
                        .map { $0.content }
                    let joined = textBlocks.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !joined.isEmpty { lastMessage = joined }
                    let toolBlock = lastAssistant.blocks.last { block in
                        switch block.kind {
                        case .text, .thinking, .info: return false
                        default: return true
                        }
                    }
                    if let toolBlock {
                        lastTool = toolBlock.toolSummary ?? toolBlock.toolDescription
                    }
                }
                if let snap = AIChatViewModel.lastToolSnapshot(of: vm) {
                    lastToolStatus = snap.status
                    lastToolResult = snap.summary
                }
            }
            if lastMessage.isEmpty || lastTool.isEmpty {
                let fromDB = Self.lastActivity(in: await ChatStore.shared.loadMessages(sessionId: sessionId))
                if lastMessage.isEmpty { lastMessage = fromDB.message }
                if lastTool.isEmpty, let tool = fromDB.tool {
                    lastTool = tool.name
                    lastToolStatus = tool.status
                    lastToolResult = tool.result
                }
            }

            let jobAlive = AgentJobRegistry.shared.list().contains {
                $0.runSessionId == sessionId && ($0.state == .running || $0.state == .pending)
            }
            let vmBusy = ViewModelCache.shared.get(for: sessionId)?.isProcessing ?? false
            let termination = SubAgentTerminationStore.shared.resolved(
                sessionId: sessionId, isLive: isRunning || jobAlive || vmBusy)

            let dateFmt = DateFormatter()
            dateFmt.dateFormat = "yyyy-MM-dd HH:mm"

            var data: [String: Any] = [
                "session_id": session.id,
                "title": session.title ?? "",
                "model_name": modelName,
                "is_running": isRunning,
                "last_message": lastMessage,
                "last_tool": lastTool,
                "updated_at": dateFmt.string(from: session.updatedAt),
            ]
            if !lastToolStatus.isEmpty { data["last_tool_status"] = lastToolStatus }
            if !lastToolResult.isEmpty { data["last_tool_result"] = lastToolResult }
            if let parent = session.parentSessionId { data["parent_session_id"] = parent }
            if let termination {
                data.merge(termination.payload()) { _, new in new }
            }
            output = [
                "ok": true,
                "action": "status",
                "data": data,
            ]
            sem.signal()
        }
        sem.wait()
        return output as NSDictionary
    }
}
