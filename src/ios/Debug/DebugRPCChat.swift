#if DEBUG
import Foundation
import UIKit

// MARK: - Chat Methods

@MainActor
enum DebugRPCChat {

    /// `chat.debugRemoveMessages` - TEST HOOK.
    static func debugRemoveMessages(params: [String: Any]) async throws -> [String: Any] {
        guard let sid = params["sessionId"] as? String, !sid.isEmpty else {
            throw DebugRPCErr(-32602, "Missing required param: sessionId")
        }
        let count = max(1, min((params["count"] as? Int) ?? 2, 10))
        return await MainActor.run {
            let (vm, _) = ViewModelCache.shared.getOrCreate(for: sid)
            let before = vm.messages.count
            var removed = 0
            while removed < count, vm.messages.count > 1 {
                vm.messages.remove(at: 0)
                removed += 1
            }
            AppLogger(category: "DebugRPC").warning("[MsgIdxRepro] removed \(removed) leading UI rows (\(before) → \(vm.messages.count)) sid=\(sid.prefix(8))")
            return ["before": before, "removed": removed, "after": vm.messages.count]
        }
    }

    /// `chat.deleteFromMessage` - TEST HOOK.
    static func deleteFromMessage(params: [String: Any]) async throws -> [String: Any] {
        guard let sid = params["sessionId"] as? String, !sid.isEmpty else {
            throw DebugRPCErr(-32602, "Missing required param: sessionId")
        }
        let userIndex = (params["index"] as? Int) ?? 0
        let (vm, _) = await MainActor.run { ViewModelCache.shared.getOrCreate(for: sid) }
        await vm.loadSession()
        return await MainActor.run {
            let userIds = vm.messages.filter { $0.role == .user }.map(\.id)
            guard userIndex >= 0, userIndex < userIds.count else {
                return ["error": "index \(userIndex) out of range (userBubbles=\(userIds.count))"]
            }
            let beforeMsgs = vm.messages.count
            let beforeHistory = vm.agentHistory.count
            vm.deleteFromMessage(userIds[userIndex])
            return [
                "userBubblesBefore": userIds.count,
                "messagesBefore": beforeMsgs,
                "messagesAfter": vm.messages.count,
                "historyBefore": beforeHistory,
                "historyAfter": vm.agentHistory.count,
                "trailingHistoryRole": vm.agentHistory.last.map { "\($0.role)" } ?? "none",
                "trailingHasToolUse": vm.agentHistory.last.map { entry in
                    entry.parts.contains { if case .toolUse = $0 { return true }; return false }
                } ?? false,
            ]
        }
    }

    static func modelsList(params: [String: Any]) throws -> [String: Any] {
        let includeHidden = (params["includeHidden"] as? Bool) ?? false
        let includeDisabled = (params["includeDisabled"] as? Bool) ?? false
        let store = ProviderConfigStore.shared
        let allEntries = store.modelEntries.filter { entry in
            if !includeHidden && entry.isHidden { return false }
            if !includeDisabled, store.instance(for: entry.providerInstanceId)?.isEnabled != true { return false }
            return true
        }
        let entryDicts = allEntries.map { entry -> [String: Any] in
            let inst = store.instance(for: entry.providerInstanceId)
            let modality = entry.model.capabilities.supportedModalities
            return [
                "id": entry.id,
                "modelId": entry.model.id,
                "modelName": entry.model.displayName,
                "providerInstanceId": entry.providerInstanceId,
                "providerInstanceName": inst?.label ?? "",
                "providerType": inst?.providerType.rawValue ?? "",
                "supportsReasoning": entry.model.supportsReasoning ?? NSNull(),
                "supportsImages": modality.contains(.imageInput),
                "contextWindow": entry.model.contextWindow ?? NSNull(),
                "maxOutputTokens": entry.model.maxOutputTokens ?? NSNull(),
                "hidden": entry.isHidden,
            ]
        }
        let groups = store.modelGroups.map { group -> [String: Any] in
            [
                "id": group.id,
                "name": group.name,
                "strategy": group.strategy.rawValue,
                "isDefault": group.id == store.config.defaultPrimaryGroupId,
                "memberEntryIds": group.memberEntryIds,
                "defaultThinkingLevel": group.defaultThinkingLevel?.rawValue ?? NSNull(),
            ]
        }
        return [
            "defaultGroupId": store.config.defaultPrimaryGroupId ?? NSNull(),
            "groupCount": groups.count,
            "entryCount": entryDicts.count,
            "groups": groups,
            "entries": entryDicts,
        ]
    }

    static func sessionsList(params: [String: Any]) async -> [String: Any] {
        let limit = clamp((params["limit"] as? Int) ?? 50, min: 1, max: 500)
        let includeEmpty = (params["includeEmpty"] as? Bool) ?? false
        let sessions = await ChatStore.shared.listSessions()
        var dicts: [[String: Any]] = []
        for session in sessions.prefix(limit) {
            if !includeEmpty, session.lastMessage == nil || session.lastMessage?.isEmpty == true { continue }
            dicts.append([
                "id": session.id,
                "title": session.title ?? NSNull(),
                "modelId": session.modelId,
                "modelName": modelDisplayName(forModelId: session.modelId),
                "source": session.source ?? NSNull(),
                "lastMessagePreview": session.lastMessage ?? NSNull(),
                "createdAt": iso8601(session.createdAt),
                "updatedAt": iso8601(session.updatedAt),
            ])
        }
        return ["count": dicts.count, "sessions": dicts]
    }

    static func sessionsGet(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["sessionId"] as? String, "sessionId")
        let sessions = await ChatStore.shared.listSessions()
        guard let session = sessions.first(where: { $0.id == id }) else {
            throw DebugRPCErr(-32602, "Session not found")
        }
        var dict: [String: Any] = [
            "id": session.id,
            "title": session.title ?? NSNull(),
            "modelId": session.modelId,
            "modelName": modelDisplayName(forModelId: session.modelId),
            "source": session.source ?? NSNull(),
            "createdAt": iso8601(session.createdAt),
            "updatedAt": iso8601(session.updatedAt),
        ]
        if let cfg = ProviderConfigStore.shared.inferenceConfig(for: id) {
            dict["thinkingLevel"] = cfg.thinkingLevel.rawValue
        }
        return dict
    }

    static func messagesList(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["sessionId"] as? String, "sessionId")
        let limit = clamp((params["limit"] as? Int) ?? 200, min: 1, max: 1000)
        let offset = max(0, (params["offset"] as? Int) ?? 0)
        let rolesFilter = params["roles"] as? [String]
        let includeReasoning = (params["includeReasoning"] as? Bool) ?? false
        let includeTools = (params["includeTools"] as? Bool) ?? true

        let raws = await ChatStore.shared.loadMessages(sessionId: id)
        var dicts: [[String: Any]] = []
        var skipped = 0
        for raw in raws {
            let roleStr = raw.role.rawValue
            if let rolesFilter, !rolesFilter.contains(roleStr) { continue }
            if skipped < offset { skipped += 1; continue }
            if dicts.count >= limit { break }

            var content = ""
            var toolCalls: [[String: Any]] = []
            var attachments: [[String: Any]] = []
            for part in raw.parts {
                switch part {
                case .text(let s):
                    content += s
                case .mediaRef(let ref):
                    attachments.append([
                        "name": ref.originalFileName ?? ref.relativePath,
                        "mime": ref.mimeType,
                        "id": ref.id,
                    ])
                case .toolUse(let use):
                    if includeTools {
                        toolCalls.append([
                            "id": use.toolUseId,
                            "name": use.name,
                            "input": use.input,
                        ])
                    }
                case .toolResult(let result):
                    if includeTools {
                        toolCalls.append([
                            "id": result.toolUseId,
                            "result": String(result.output.prefix(2000)),
                            "success": result.success,
                            "status": result.status ?? (result.success ? "success" : "failed"),
                        ])
                    }
                }
            }
            var dict: [String: Any] = [
                "id": raw.id,
                "role": roleStr,
                "createdAt": iso8601(raw.createdAt),
                "content": content,
            ]
            if !attachments.isEmpty {
                dict["attachments"] = attachments
            }
            if includeTools, !toolCalls.isEmpty {
                dict["toolCalls"] = toolCalls
            }
            _ = includeReasoning
            dicts.append(dict)
        }
        return ["sessionId": id, "count": dicts.count, "messages": dicts]
    }

    static func prompt(params: [String: Any]) async throws -> [String: Any] {
        let prompt = try require(params["prompt"] as? String, "prompt")
        let modelEntryId = params["modelEntryId"] as? String
        let modelGroupId = params["modelGroupId"] as? String
        if modelEntryId != nil && modelGroupId != nil {
            throw DebugRPCErr(-32602, "modelEntryId and modelGroupId are mutually exclusive")
        }
        let store = ProviderConfigStore.shared
        if let entryId = modelEntryId, store.entry(for: entryId) == nil {
            throw DebugRPCErr(-32602, "Unknown modelEntryId: \(entryId)")
        }
        if let groupId = modelGroupId, store.group(for: groupId) == nil {
            throw DebugRPCErr(-32602, "Unknown modelGroupId: \(groupId)")
        }
        let attachments = (params["attachments"] as? [[String: Any]]) ?? []
        let waitFlag = (params["wait"] as? Bool) ?? false
        let waitTimeout = clamp((params["waitTimeout"] as? Int) ?? 600, min: 1, max: 1800)

        let existingSessionId = params["sessionId"] as? String
        let isNewSession = existingSessionId == nil

        let vm: AIChatViewModel
        if let sid = existingSessionId {
            let (cached, _) = ViewModelCache.shared.getOrCreate(for: sid)
            vm = cached
            await vm.loadSession()
        } else {
            vm = ViewModelCache.shared.createDraft()
            vm.sessionSource = "debug"
        }

        if isNewSession {
            await vm.ensureSessionReturningId()
        }

        if let sid = vm.sessionId {
            if let entryId = modelEntryId {
                store.setBinding(SessionModelBinding(
                    sessionId: sid,
                    primarySource: .directEntry(modelEntryId: entryId)
                ), for: sid)
            } else if let groupId = modelGroupId,
                      let group = store.group(for: groupId),
                      let firstMember = group.memberEntryIds.first {
                store.setBinding(SessionModelBinding(
                    sessionId: sid,
                    primarySource: .group(groupId: groupId, resolvedEntryId: firstMember)
                ), for: sid)
            }
        }

        for att in attachments {
            guard let name = att["name"] as? String,
                  let b64 = att["data"] as? String,
                  let data = Data(base64Encoded: b64) else { continue }
            vm.addDataAttachment(data: data, fileName: name)
        }

        if let levelRaw = params["thinkingLevel"] as? String,
           let level = ThinkingLevel(rawValue: levelRaw),
           let sid = vm.sessionId {
            var cfg = store.inferenceConfig(for: sid) ?? SessionInferenceConfig()
            cfg.thinkingLevel = level
            store.setInferenceConfig(cfg, for: sid)
        }

        var effectivePrompt = prompt
        if let pastes = params["pastedTexts"] as? [String] {
            for (i, pasteText) in pastes.enumerated() {
                guard let literal = vm.stashPastedText(pasteText) else { continue }
                let token = "{{PASTE\(i)}}"
                if effectivePrompt.contains(token) {
                    effectivePrompt = effectivePrompt.replacingOccurrences(of: token, with: literal)
                } else {
                    effectivePrompt += " \(literal)"
                }
            }
        }
        vm.inputText = effectivePrompt
        if vm.isProcessing {
            vm.enqueuePrompt()
        } else {
            vm.send()
        }

        let sid = vm.sessionId ?? "unknown"
        let userMessageId = vm.messages.last(where: { $0.role == .user })?.id.uuidString ?? ""
        let modelName = resolveModelName(forSession: sid, fallback: vm.selectedModel.displayName)

        if waitFlag {
            let didFinish = await waitForCompletion(vm: vm, timeout: waitTimeout)
            let responseText = lastAssistantText(vm: vm)
            let usage = lastTokenUsageDict(vm: vm)
            return [
                "sessionId": sid,
                "isNewSession": isNewSession,
                "modelName": modelName,
                "status": didFinish ? "Completed" : "Timeout",
                "prompt": prompt,
                "responseText": responseText,
                "userMessageId": userMessageId,
                "tokenUsage": usage as Any,
            ]
        } else {
            return [
                "sessionId": sid,
                "isNewSession": isNewSession,
                "modelName": modelName,
                "status": "Running",
                "prompt": prompt,
                "responseText": NSNull(),
                "userMessageId": userMessageId,
            ]
        }
    }

    static func sessionStatus(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["sessionId"] as? String, "sessionId")
        let sessions = await ChatStore.shared.listSessions()
        guard let session = sessions.first(where: { $0.id == id }) else {
            throw DebugRPCErr(-32602, "Session not found")
        }
        let cachedVM = ViewModelCache.shared.get(for: id)
        let isRunning = cachedVM?.isProcessing ?? false
        let lastAssistant = cachedVM?.messages.last(where: { $0.role == .assistant })
        let lastText = lastAssistant?.blocks
            .filter { $0.kind == .text }
            .map(\.content)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var result: [String: Any] = [
            "sessionId": id,
            "title": session.title ?? NSNull(),
            "modelName": modelDisplayName(forModelId: session.modelId),
            "isRunning": isRunning,
            "lastMessage": String(lastText.prefix(280)),
            "updatedAt": iso8601(session.updatedAt),
        ]

        if let lastAssistant {
            var blockDiag: [[String: Any]] = []
            for (i, block) in lastAssistant.blocks.enumerated() {
                var bd: [String: Any] = [
                    "index": i,
                    "kind": "\(block.kind)",
                    "contentLen": block.content.count,
                ]
                if block.kind == .text {
                    bd["head"] = String(block.content.prefix(40))
                    bd["tail"] = String(block.content.suffix(40))
                    bd["hasCachedMarkdown"] = block.cachedMarkdown != nil
                    bd["hasCachedAttrStr"] = block.cachedAttributedString != nil
                }
                blockDiag.append(bd)
            }
            result["vmBlocks"] = blockDiag
            result["vmMsgCount"] = cachedVM?.messages.count ?? 0
        }

        return result
    }

    static func blocksDiff(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["sessionId"] as? String, "sessionId")

        let raws = await ChatStore.shared.loadMessages(sessionId: id)
        var lastAssistantRaws: [RawMessage] = []
        for raw in raws.reversed() {
            if raw.role == .assistant {
                lastAssistantRaws.insert(raw, at: 0)
            } else if raw.role == .user && raw.isToolResultOnly {
                continue
            } else {
                break
            }
        }

        var dbBlocks: [[String: Any]] = []
        for raw in lastAssistantRaws {
            for part in raw.parts {
                if case .text(let s) = part {
                    let stripped = RawMessage.stripSystemReminders(s)
                    if !stripped.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty {
                        dbBlocks.append([
                            "rawId": raw.id,
                            "sortOrder": raw.sortOrder,
                            "contentLen": stripped.count,
                            "rawLen": s.count,
                            "head": String(stripped.prefix(40)),
                            "tail": String(stripped.suffix(40)),
                        ])
                    }
                } else if case .toolUse(let tu) = part {
                    dbBlocks.append([
                        "rawId": raw.id,
                        "sortOrder": raw.sortOrder,
                        "kind": "toolUse",
                        "name": tu.name,
                    ])
                }
            }
        }

        let cachedVM = ViewModelCache.shared.get(for: id)
        var vmBlocks: [[String: Any]] = []
        if let lastAssistant = cachedVM?.messages.last(where: { $0.role == .assistant }) {
            for (i, block) in lastAssistant.blocks.enumerated() {
                var bd: [String: Any] = ["index": i, "kind": "\(block.kind)"]
                if block.kind == .text {
                    bd["contentLen"] = block.content.count
                    bd["head"] = String(block.content.prefix(40))
                    bd["tail"] = String(block.content.suffix(40))
                } else {
                    bd["toolUseId"] = block.toolUseId ?? ""
                }
                vmBlocks.append(bd)
            }
        }

        let showThinking = ProviderConfigStore.shared.inferenceConfig(for: id)?.thinkingLevel.isEnabled ?? false
        let vmMsgCount = cachedVM?.messages.count ?? -1
        let vmAssistantCount = cachedVM?.messages.filter({ $0.role == .assistant }).count ?? -1
        var vmAllBlocks: [[String: Any]] = []
        if let cachedVM {
            for (i, block) in (cachedVM.messages.last(where: { $0.role == .assistant })?.blocks ?? []).enumerated() {
                vmAllBlocks.append([
                    "index": i, "kind": "\(block.kind)",
                    "contentLen": block.content.count,
                    "id": block.id.uuidString.prefix(8),
                ])
            }
        }
        return [
            "sessionId": id,
            "dbTextBlocks": dbBlocks,
            "vmTextBlocks": vmBlocks,
            "vmCached": cachedVM != nil,
            "showThinking": showThinking,
            "vmMsgCount": vmMsgCount,
            "vmAssistantCount": vmAssistantCount,
            "vmLastAssistantAllBlocks": vmAllBlocks,
        ]
    }

    /// Ground-truth height comparison: for every text block in the cached VM, measure the same
    /// cachedAttributedString with (A) the precalc engine (bare NSLayoutManager usedRect + 8) and (B) the
    /// real render engine.
    @MainActor
    static func measureCompare(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["sessionId"] as? String, "sessionId")
        let width = CGFloat(params["width"] as? Double ?? 370)
        guard let vm = ViewModelCache.shared.get(for: id) else {
            throw DebugRPCErr(-32602, "no cached VM for session (open it in the UI first)")
        }
        let tv = SelectableMarkdownTextView()
        var rows: [[String: Any]] = []
        for msg in vm.messages where msg.role == .assistant {
            for block in msg.blocks {
                guard block.kind == .text, let attr = block.cachedAttributedString else { continue }
                let tA0 = CACurrentMediaTime()
                let storage = NSTextStorage(attributedString: attr)
                let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                let lm = NSLayoutManager()
                lm.addTextContainer(container)
                storage.addLayoutManager(lm)
                lm.ensureLayout(for: container)
                let hA = ceil(lm.usedRect(for: container).height) + 8
                let tA = (CACurrentMediaTime() - tA0) * 1000
                let storage2 = NSTextStorage(attributedString: attr)
                let container2 = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
                container2.lineFragmentPadding = 0
                let lm2 = NSLayoutManager()
                lm2.usesFontLeading = false
                lm2.addTextContainer(container2)
                storage2.addLayoutManager(lm2)
                lm2.ensureLayout(for: container2)
                let hA2 = ceil(lm2.usedRect(for: container2).height) + 8
                let tB0 = CACurrentMediaTime()
                tv.attributedText = attr
                let hB = ceil(tv.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
                let tB = (CACurrentMediaTime() - tB0) * 1000
                let c = block.content
                rows.append([
                    "n": c.count,
                    "nl": c.filter { $0 == "\n" }.count,
                    "code": c.contains("```") ? 1 : 0,
                    "hA": hA, "hA2": hA2, "hB": hB, "d": hB - hA, "d2": hB - hA2,
                    "tA": (tA * 10).rounded() / 10, "tB": (tB * 10).rounded() / 10,
                    "head": String(c.prefix(30)),
                ])
            }
        }
        return ["width": width, "count": rows.count, "rows": rows]
    }

    static func sessionCancel(params: [String: Any]) throws -> [String: Any] {
        let id = try require(params["sessionId"] as? String, "sessionId")
        let cachedVM = ViewModelCache.shared.get(for: id)
        let wasRunning = cachedVM?.isProcessing ?? false
        cachedVM?.stopByUser()
        return ["sessionId": id, "wasRunning": wasRunning, "cancelled": wasRunning]
    }

    /// Set the last thinking block's expansion state on the session's cached VM.
    static func thinkingSetExpanded(params: [String: Any]) throws -> [String: Any] {
        let id = try require(params["sessionId"] as? String, "sessionId")
        let expanded = (params["expanded"] as? Bool) ?? true
        guard let vm = ViewModelCache.shared.get(for: id) else {
            throw DebugRPCErr(-32602, "No cached VM for session \(id) — open it in the UI first")
        }
        for msg in vm.messages.reversed() {
            guard let block = msg.blocks.last(where: { $0.kind == .thinking }) else { continue }
            block.thinkingUserToggled = true
            if expanded { block.flushThinkingBuffer() }
            block.isThinkingExpanded = expanded
            return ["sessionId": id,
                    "blockId": String(block.id.uuidString.prefix(8)),
                    "contentLen": block.content.count,
                    "expanded": expanded]
        }
        throw DebugRPCErr(-32602, "No thinking block found in session \(id)")
    }

    static func sessionDelete(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["sessionId"] as? String, "sessionId")
        let confirm = (params["confirm"] as? Bool) ?? false
        guard confirm else { throw DebugRPCErr(-32602, "confirm=true required") }
        let all = await ChatStore.shared.sessionIdsWithDescendants([id])
        await MainActor.run {
            for sid in all {
                AgentJobRegistry.shared.cancelAll(parent: sid, reason: "sessionDeleted")
                AgentJobRegistry.shared.cancelAll(session: sid, reason: "sessionDeleted")
                ViewModelCache.shared.remove(sessionId: sid)
                BrowserUseOffloadBridge.releasePool(forSession: sid)
            }
        }
        await ChatStore.shared.deleteSession(id)
        ProviderConfigStore.shared.removeBinding(for: id)
        ProviderConfigStore.shared.removeInferenceConfig(for: id)
        return ["sessionId": id, "deleted": true]
    }

    // MARK: - Folders (test/automation API)

    /// List folders with member counts and last member activity, so tests can assert grouping/ordering
    /// without scraping the UI.
    static func foldersList(params: [String: Any]) async throws -> [String: Any] {
        let folders = await ChatStore.shared.listFolders()
        let activity = await ChatStore.shared.folderLastActivity()
        var rows: [[String: Any]] = []
        for f in folders {
            let memberIds = await ChatStore.shared.sessionIdsInFolder(f.id)
            rows.append([
                "id": f.id,
                "name": f.name,
                "origin": f.origin,
                "pinned": f.isPinned,
                "desc": f.desc ?? NSNull(),
                "memberCount": memberIds.count,
                "lastActivity": activity[f.id].map { $0.timeIntervalSince1970 } ?? NSNull(),
            ])
        }
        return ["count": rows.count, "folders": rows]
    }

    static func foldersCreate(params: [String: Any]) async throws -> [String: Any] {
        let name = try require(params["name"] as? String, "name")
        let desc = params["desc"] as? String
        let folder = await ChatStore.shared.createFolder(name: name, desc: desc)
        await Self.notifySessionListChanged()
        return ["id": folder.id, "name": folder.name, "desc": folder.desc ?? NSNull()]
    }

    /// Move sessions into a folder (or out of any folder when folderId is absent).
    static func foldersMove(params: [String: Any]) async throws -> [String: Any] {
        let ids = try require(params["sessionIds"] as? [String], "sessionIds")
        let folderId = params["folderId"] as? String
        await ChatStore.shared.setFolder(folderId, forSessions: ids)
        await Self.notifySessionListChanged()
        return ["moved": ids.count, "folderId": folderId ?? NSNull()]
    }

    /// Dissolve a folder (clear members, delete folder - deletes no session).
    static func foldersDissolve(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["folderId"] as? String, "folderId")
        let freed = await ChatStore.shared.dissolveFolder(id)
        await Self.notifySessionListChanged()
        return ["folderId": id, "freedSessions": freed.count]
    }

    /// One folder in full: metadata + member sessions (id/title/category/ updatedAt), newest first.
    static func foldersGet(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["folderId"] as? String, "folderId")
        guard let folder = await ChatStore.shared.getFolder(id) else {
            throw DebugRPCErr(-32602, "Unknown folderId '\(id)'. Use debug.folders.list.")
        }
        var members: [[String: Any]] = []
        for sid in await ChatStore.shared.sessionIdsInFolder(id) {
            if let sess = await ChatStore.shared.getSession(sid) {
                members.append([
                    "id": sess.id,
                    "title": sess.title ?? NSNull(),
                    "category": sess.category ?? NSNull(),
                    "updatedAt": sess.updatedAt.timeIntervalSince1970,
                ])
            }
        }
        return [
            "id": folder.id,
            "name": folder.name,
            "desc": folder.desc ?? NSNull(),
            "icon": folder.icon ?? NSNull(),
            "color": folder.color ?? NSNull(),
            "origin": folder.origin,
            "pinned": folder.isPinned,
            "createdAt": folder.createdAt.timeIntervalSince1970,
            "updatedAt": folder.updatedAt.timeIntervalSince1970,
            "memberCount": members.count,
            "members": members,
        ]
    }

    /// Rename a folder (same ChatStore call as the header menu's Rename).
    static func foldersRename(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["folderId"] as? String, "folderId")
        let name = try require(params["name"] as? String, "name")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw DebugRPCErr(-32602, "name must be non-empty")
        }
        guard await ChatStore.shared.getFolder(id) != nil else {
            throw DebugRPCErr(-32602, "Unknown folderId '\(id)'. Use debug.folders.list.")
        }
        let desc = params["desc"] as? String
        await ChatStore.shared.renameFolder(id, name: name, desc: desc)
        await Self.notifySessionListChanged()
        return ["folderId": id, "name": name]
    }

    /// Inject a session badge with a back-dated entry stamp - exercises the group-card 24h freshness filter
    /// from tests (real paused states need a genuine interruption, unreachable headlessly).
    static func sessionsBadge(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["sessionId"] as? String, "sessionId")
        let raw = try require(params["state"] as? String, "state")
        guard let state = SessionBadgeState(rawValue: raw) else {
            throw DebugRPCErr(-32602, "Unknown state '\(raw)'. Known: paused, iCloudSyncing, unread")
        }
        let ageHours = (params["ageHours"] as? Double) ?? 0
        let enteredAt = Date().addingTimeInterval(-ageHours * 3600)
        await MainActor.run {
            SessionBadgeStore.shared.debugSetBadge(state, for: id, enteredAt: enteredAt)
        }
        await Self.notifySessionListChanged()
        return ["sessionId": id, "state": raw, "ageHours": ageHours]
    }

    /// Set the app's Theme override (mirrors Settings → Appearance → Theme: 0 system / 1 light / 2 dark) -
    /// test hook so appearance-dependent rendering.
    static func appearanceSet(params: [String: Any]) async throws -> [String: Any] {
        let mode = try require(params["mode"] as? Int, "mode")
        guard (0...2).contains(mode) else { throw DebugRPCErr(-32602, "mode must be 0(system)/1(light)/2(dark)") }
        await MainActor.run {
            UserDefaults.standard.set(mode, forKey: "appearanceMode")
            for scene in UIApplication.shared.connectedScenes {
                guard let ws = scene as? UIWindowScene else { continue }
                for window in ws.windows {
                    window.overrideUserInterfaceStyle = mode == 1 ? .light : mode == 2 ? .dark : .unspecified
                }
            }
        }
        return ["mode": mode]
    }

    /// Toggle a SESSION's pin (same ChatStore call as the row menu) - test hook for pin-related list states
    /// the tap synthesizer cannot reach.
    static func sessionsPin(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["sessionId"] as? String, "sessionId")
        let pinned = await ChatStore.shared.toggleSessionPin(id)
        await Self.notifySessionListChanged()
        return ["sessionId": id, "pinned": pinned]
    }

    /// Toggle a folder's pin (same ChatStore call as the header menu).
    static func foldersPin(params: [String: Any]) async throws -> [String: Any] {
        let id = try require(params["folderId"] as? String, "folderId")
        let pinned = await ChatStore.shared.toggleFolderPin(id)
        await Self.notifySessionListChanged()
        return ["folderId": id, "pinned": pinned]
    }

    /// Drive the manual "regenerate title" action for tests - the real entry point is a session-row
    /// long-press menu the tap synthesizer cannot reach.
    static func titleRegenerate(params: [String: Any]) async throws -> [String: Any] {
        let sessionId = try require(params["sessionId"] as? String, "sessionId")
        try await AIChatViewModel.regenerateSessionTitle(sessionId: sessionId)
        guard let session = await ChatStore.shared.getSession(sessionId) else {
            throw DebugRPCErr(-32602, "Session not found after regenerate")
        }
        await notifySessionListChanged()
        return [
            "sessionId": sessionId,
            "title": session.title ?? NSNull(),
            "folderId": session.folderId ?? NSNull(),
        ]
    }

    /// Toggle the auto-grouping setting (Settings → Appearance → Grouping) for tests - the toggle lives in
    /// a sheet the tap synthesizer cannot reach, and title-generation reads this defaults key directly.
    static func foldersSetAutoGrouping(params: [String: Any]) async throws -> [String: Any] {
        let enabled = try require(params["enabled"] as? Bool, "enabled")
        UserDefaults.standard.set(enabled, forKey: "autoGroupingEnabled")
        return ["enabled": enabled]
    }

    /// Kick the sidebar's existing external-mutation refresh channel - the same notification cloud-sync
    /// fetch uses - so an RPC mutation shows up without waiting for an unrelated refresh trigger.
    private static func notifySessionListChanged() async {
        await MainActor.run {
            NotificationCenter.default.post(name: .cloudSyncDidFetchChanges, object: nil)
        }
    }

    // MARK: - Compact (test/automation API)

    /// List all compact markers on a session, oldest → newest.
    static func compactMarkersList(params: [String: Any]) async throws -> [String: Any] {
        let sid = try require(params["sessionId"] as? String, "sessionId")
        let includeFullSummary = (params["includeFullSummary"] as? Bool) ?? false
        let markers = await ChatStore.shared.compactMarkers(sessionId: sid)
        let dicts: [[String: Any]] = markers.map { m in
            var dict: [String: Any] = [
                "id": m.id,
                "version": m.version,
                "anchorMessageId": m.lastCompactedMessageId ?? NSNull(),
                "firstKeptMessageId": m.firstKeptMessageId ?? NSNull(),
                "summaryLength": m.summary.count,
                "summaryPreview": String(m.summary.prefix(120)),
                "compactedCount": m.compactedCount,
                "createdAt": iso8601(m.createdAt),
            ]
            if includeFullSummary {
                dict["summary"] = m.summary
            }
            return dict
        }
        return [
            "sessionId": sid,
            "count": dicts.count,
            "markers": dicts,
        ]
    }

    /// Trigger compactBefore on the given message. `messageId` is the **DB row id** (string, same id
    /// `chat.messages.list` returns), not the transient ChatMessage UUID.
    static func compactBefore(params: [String: Any]) async throws -> [String: Any] {
        let sid = try require(params["sessionId"] as? String, "sessionId")
        let dbMsgId = try require(params["messageId"] as? String, "messageId")
        let includesBoundary = (params["includesBoundary"] as? Bool) ?? false
        let waitTimeout = clamp((params["waitTimeout"] as? Int) ?? 120, min: 1, max: 600)

        let (vm, _) = await MainActor.run { ViewModelCache.shared.getOrCreate(for: sid) }
        await vm.loadSession()

        let raws = await ChatStore.shared.loadMessages(sessionId: sid)
        guard let raw = raws.first(where: { $0.id == dbMsgId }) else {
            throw DebugRPCErr(-32602, "messageId '\(dbMsgId)' not found in session")
        }
        var msgUUID: UUID? = nil
        for _ in 0..<20 {
            msgUUID = await MainActor.run {
                vm.messages.first(where: { $0.sourceSortOrder == raw.sortOrder })?.id
            }
            if msgUUID != nil { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let msgUUID else {
            let uiCount = await MainActor.run { vm.messages.count }
            let withSO = await MainActor.run { vm.messages.filter { $0.sourceSortOrder != nil }.count }
            throw DebugRPCErr(-32602, "ChatMessage with sortOrder=\(raw.sortOrder) not found in loaded UI after polling (vm.messages.count=\(uiCount), withSortOrder=\(withSO))")
        }

        let beforeMarkers = await ChatStore.shared.compactMarkers(sessionId: sid).count

        await MainActor.run { vm.compactOrigin = .debugRPC }
        await vm.compactBefore(msgUUID, includesBoundary: includesBoundary)
        await MainActor.run { vm.compactOrigin = nil }

        let deadline = Date().addingTimeInterval(TimeInterval(waitTimeout))
        while Date() < deadline {
            let busy = await MainActor.run { vm.isCompacting || vm.isProcessing }
            if !busy { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }

        let afterMarkers = await ChatStore.shared.compactMarkers(sessionId: sid)
        let latest = afterMarkers.last
        return [
            "sessionId": sid,
            "messageId": dbMsgId,
            "includesBoundary": includesBoundary,
            "beforeMarkerCount": beforeMarkers,
            "afterMarkerCount": afterMarkers.count,
            "wrote": afterMarkers.count > beforeMarkers,
            "latestMarker": latest.map { m -> [String: Any] in
                [
                    "id": m.id,
                    "version": m.version,
                    "anchorMessageId": m.lastCompactedMessageId ?? NSNull(),
                    "summaryLength": m.summary.count,
                    "compactedCount": m.compactedCount,
                ]
            } ?? NSNull(),
        ]
    }

    // MARK: - Long-message simulator (watchdog repro tool)

    /// Inject a large synthetic assistant (or user) markdown message into a session via the normal
    /// ChatStore.appendMessage path, so sort_order / dbMessageId / loadSession() all behave exactly like a
    /// real assistant turn.
    static func simulateLongMessage(params: [String: Any]) async throws -> [String: Any] {
        let sid = try require(params["sessionId"] as? String, "sessionId")
        let charCount = max(1, (params["charCount"] as? Int) ?? 200_000)
        let blockChars = max(16, (params["blockChars"] as? Int) ?? 800)
        let roleRaw = (params["role"] as? String) ?? "assistant"
        guard let role = MessageRole(rawValue: roleRaw) else {
            throw DebugRPCErr(-32602, "Unknown role: \(roleRaw) (expected 'assistant' or 'user')")
        }

        let sessions = await ChatStore.shared.listSessions()
        guard sessions.contains(where: { $0.id == sid }) else {
            throw DebugRPCErr(-32602, "Session not found: \(sid)")
        }

        let (markdown, blockCount): (String, Int) = {
            if let verbatim = params["text"] as? String, !verbatim.isEmpty {
                return (verbatim, verbatim.components(separatedBy: "\n\n").count)
            }
            return buildSyntheticMarkdown(targetChars: charCount, blockChars: blockChars)
        }()

        let msgId = UUID().uuidString.lowercased()
        let raw = RawMessage(
            id: msgId,
            sessionId: sid,
            role: role,
            parts: [.text(markdown)],
            createdAt: Date(),
            tokenUsage: nil,
            reasoningContent: nil,
            streamInterruptCount: 0,
            sortOrder: 0
        )
        await ChatStore.shared.appendMessage(raw)

        let after = await ChatStore.shared.loadMessages(sessionId: sid)
        let assignedSortOrder = after.first(where: { $0.id == msgId })?.sortOrder ?? -1

        return [
            "messageId": msgId,
            "sortOrder": assignedSortOrder,
            "totalChars": markdown.count,
            "blockCount": blockCount,
            "role": role.rawValue,
        ]
    }

    /// Build a markdown blob whose total length is roughly `targetChars`, composed of a realistic mix of
    /// "heavy" BlockNodes.
    private static func buildSyntheticMarkdown(targetChars: Int, blockChars: Int) -> (String, Int) {
        let vocab = [
            "lorem", "ipsum", "dolor", "sit", "amet", "consectetur",
            "adipiscing", "elit", "sed", "do", "eiusmod", "tempor",
            "incididunt", "ut", "labore", "et", "dolore", "magna",
            "aliqua", "enim", "minim", "veniam", "quis", "nostrud",
            "exercitation", "ullamco", "laboris", "nisi", "aliquip",
            "ex", "ea", "commodo", "consequat", "duis", "aute", "irure",
            "reprehenderit", "voluptate", "velit", "esse", "cillum",
            "fugiat", "nulla", "pariatur", "excepteur", "sint", "occaecat",
            "cupidatat", "proident", "culpa",
        ]
        var rng = SeededLCG(seed: 0xC0FFEE_BEEF)
        func pickWord() -> String { vocab[Int(rng.next()) % vocab.count] }
        func rint(_ upper: Int) -> Int { Int(rng.next()) % max(1, upper) }

        func makeParagraph(targetLen: Int) -> String {
            var s = ""
            var capitalize = true
            while s.count < targetLen {
                let r = rint(20)
                if r == 0 {
                    let code = "`\(pickWord())_\(rint(1000)).\(pickWord())()`"
                    s += (s.isEmpty ? "" : " ") + code
                } else if r == 1 {
                    s += (s.isEmpty ? "" : " ") + "[\(pickWord()) \(pickWord())](https://example.com/\(pickWord())/\(rint(10000)))"
                } else if r == 2 {
                    s += (s.isEmpty ? "" : " ") + "**\(pickWord()) \(pickWord())**"
                } else if r == 3 {
                    s += (s.isEmpty ? "" : " ") + "*\(pickWord())*"
                } else if r == 4 {
                    s += (s.isEmpty ? "" : " ") + "$\\sum_{i=0}^{n} x_i^2$"
                } else {
                    var w = pickWord()
                    if capitalize { w = w.prefix(1).uppercased() + w.dropFirst() }
                    s += (s.isEmpty ? "" : " ") + w
                    capitalize = false
                }
                if s.count > 0, rint(18) == 0 {
                    s += "."
                    capitalize = true
                }
            }
            if !s.hasSuffix(".") { s += "." }
            return s
        }

        func makeCodeBlock() -> String {
            let lineCount = 10 + rint(31)
            let langs = ["swift", "kotlin", "python", "rust", "typescript", "go"]
            var lines: [String] = ["```\(langs[rint(langs.count)])"]
            for i in 0..<lineCount {
                lines.append("    let \(pickWord())_\(i) = \(rint(10_000)) // \(pickWord()) \(pickWord()) \(pickWord())")
            }
            lines.append("```")
            return lines.joined(separator: "\n")
        }

        func makeNestedList() -> String {
            let top = 4 + rint(3)
            var lines: [String] = []
            for i in 0..<top {
                lines.append("\(i + 1). **\(pickWord())** \(pickWord()) \(pickWord())")
                let mid = 2 + rint(3)
                for j in 0..<mid {
                    lines.append("   - \(pickWord()) `\(pickWord())_\(j)` \(pickWord()) \(pickWord())")
                    if rint(2) == 0 {
                        let leaf = 2 + rint(2)
                        for k in 0..<leaf {
                            lines.append("     - \(pickWord()) \(pickWord()) [\(pickWord())](https://example.com/\(k))")
                        }
                    }
                }
            }
            return lines.joined(separator: "\n")
        }

        func makeNestedQuote() -> String {
            var lines: [String] = []
            let depth = 2 + rint(2)
            for d in 0..<depth {
                let prefix = String(repeating: "> ", count: d + 1)
                let bodyLines = 2 + rint(3)
                for _ in 0..<bodyLines {
                    let body = "\(pickWord()) **\(pickWord())** `\(pickWord())()` \(pickWord()) \(pickWord()) [\(pickWord())](https://x.io/\(pickWord())) \(pickWord())."
                    lines.append("\(prefix)\(body)")
                }
                lines.append(prefix.trimmingCharacters(in: .whitespaces))
            }
            return lines.joined(separator: "\n")
        }

        func makeTable() -> String {
            let cols = 6 + rint(3)
            let rows = 8 + rint(8)
            let header = "| " + (0..<cols).map { i in "Col\(i + 1) **\(pickWord())**" }.joined(separator: " | ") + " |"
            let sep = "|" + String(repeating: "---|", count: cols)
            var lines: [String] = [header, sep]
            for r in 0..<rows {
                let cells = (0..<cols).map { c -> String in
                    switch (r + c) % 4 {
                    case 0: return "`\(pickWord())_\(r * cols + c)`"
                    case 1: return "[\(pickWord())](https://x.io/\(c))"
                    case 2: return "**\(pickWord()) \(pickWord())**"
                    default: return "\(pickWord()) \(pickWord())"
                    }
                }
                lines.append("| " + cells.joined(separator: " | ") + " |")
            }
            return lines.joined(separator: "\n")
        }

        func makeBlockMath() -> String {
            "$$\n\\sum_{i=0}^{n} \\left( \\frac{x_i^2 + y_i^2}{\\sqrt{1 + \\beta_\(rint(10))^2}} \\right) = \\int_{0}^{\\infty} e^{-\\lambda t} \\, dt\n$$"
        }

        var pieces: [String] = []
        var totalLen = 0
        var paragraphIdx = 0
        var blockCount = 0

        while totalLen < targetChars {
            if paragraphIdx > 0, paragraphIdx % 5 == 0 {
                let heading = "## Section \(paragraphIdx / 5) — \(pickWord()) \(pickWord()) \(pickWord())"
                pieces.append(heading); blockCount += 1
                totalLen += heading.count + 2
            }
            if paragraphIdx > 0, paragraphIdx % 4 == 0 {
                let table = makeTable()
                pieces.append(table); blockCount += 1
                totalLen += table.count + 2
            }
            if paragraphIdx > 0, paragraphIdx % 6 == 0 {
                let list = makeNestedList()
                pieces.append(list); blockCount += 1
                totalLen += list.count + 2
            }
            if paragraphIdx > 0, paragraphIdx % 7 == 0 {
                let code = makeCodeBlock()
                pieces.append(code); blockCount += 1
                totalLen += code.count + 2
            }
            if paragraphIdx > 0, paragraphIdx % 8 == 0 {
                let quote = makeNestedQuote()
                pieces.append(quote); blockCount += 1
                totalLen += quote.count + 2
            }
            if paragraphIdx > 0, paragraphIdx % 11 == 0 {
                let math = makeBlockMath()
                pieces.append(math); blockCount += 1
                totalLen += math.count + 2
            }
            let p = makeParagraph(targetLen: blockChars)
            pieces.append(p); blockCount += 1
            totalLen += p.count + 2
            paragraphIdx += 1
        }

        return (pieces.joined(separator: "\n\n"), blockCount)
    }

    /// Tiny seeded LCG - deterministic across runs so the same params produce the same payload (helps when
    /// comparing repro behavior).
    private struct SeededLCG {
        private var state: UInt64
        init(seed: UInt64) { self.state = seed == 0 ? 0xDEAD_BEEF : seed }
        mutating func next() -> UInt32 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt32(truncatingIfNeeded: state >> 33)
        }
    }

    /// Trigger revertCompact on the session - drops the latest marker.
    static func compactRevert(params: [String: Any]) async throws -> [String: Any] {
        let sid = try require(params["sessionId"] as? String, "sessionId")

        let (vm, _) = await MainActor.run { ViewModelCache.shared.getOrCreate(for: sid) }
        await vm.loadSession()

        let beforeMarkers = await ChatStore.shared.compactMarkers(sessionId: sid)
        let beforeLatestId = beforeMarkers.last?.id
        await vm.revertCompact()
        let afterMarkers = await ChatStore.shared.compactMarkers(sessionId: sid)

        return [
            "sessionId": sid,
            "beforeMarkerCount": beforeMarkers.count,
            "afterMarkerCount": afterMarkers.count,
            "removedMarkerId": beforeLatestId ?? NSNull(),
            "newLatestMarkerId": afterMarkers.last?.id ?? NSNull(),
        ]
    }

    // MARK: - Helpers

    private static func clamp(_ v: Int, min lo: Int, max hi: Int) -> Int {
        min(max(v, lo), hi)
    }

    private static func waitForCompletion(vm: AIChatViewModel, timeout: Int) async -> Bool {
        let deadline = Date().addingTimeInterval(TimeInterval(timeout))
        while Date() < deadline {
            if !vm.isProcessing { return true }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return false
    }

    private static func lastAssistantText(vm: AIChatViewModel) -> String {
        guard let lastAssistant = vm.messages.last(where: { $0.role == .assistant }) else {
            return ""
        }
        return lastAssistant.blocks
            .filter { $0.kind == .text }
            .map(\.content)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func lastTokenUsageDict(vm: AIChatViewModel) -> [String: Any]? {
        guard let usage = vm.messages.last(where: { $0.role == .assistant })?.usage else { return nil }
        return [
            "inputTokens": usage.inputTokens,
            "outputTokens": usage.outputTokens,
            "cacheReadTokens": usage.cacheReadTokens,
            "cacheCreationTokens": usage.cacheCreationTokens,
        ]
    }

    private static func modelDisplayName(forModelId modelId: String?) -> Any {
        guard let mid = modelId, !mid.isEmpty else { return NSNull() }
        let store = ProviderConfigStore.shared
        if let entry = store.modelEntries.first(where: { $0.model.id == mid || $0.id == mid }) {
            return entry.model.displayName
        }
        return mid
    }

    private static func resolveModelName(forSession sessionId: String, fallback: String) -> String {
        let store = ProviderConfigStore.shared
        guard let binding = store.binding(for: sessionId) else { return fallback }
        switch binding.primarySource {
        case .group(_, let resolvedEntryId):
            return store.entry(for: resolvedEntryId)?.model.displayName ?? fallback
        case .directEntry(let entryId, _):
            return store.entry(for: entryId)?.model.displayName ?? fallback
        }
    }
}


#endif
