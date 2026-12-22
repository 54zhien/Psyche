import Foundation

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Session Title Generation

extension AIChatViewModel {

    // MARK: - Session Title Generation

    /// Build a fallback session title from the first user message when LLM title generation fails.
    static func fallbackTitle(fromFirstUserMessage raw: String) -> String? {
        var t = raw
        if let start = t.range(of: "<user-attached-files>") {
            let end = t.range(of: "</user-attached-files>")
            let endBound = end?.upperBound ?? t.endIndex
            t = String(t[t.startIndex..<start.lowerBound] + t[endBound...])
        }
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let maxLen = 30
        if t.count > maxLen {
            return String(t.prefix(maxLen)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return t
    }

    /// Call after each LLM stream completes to asynchronously generate a session title.
    func generateSessionTitleIfNeeded(toolEntries: [(name: String, args: [String: Any])] = []) {
        guard helperConfig == nil else { return }
        guard let sessionId, titleGenAttempts < 3, !isTitleGenerating else { return }

        let userMessages = messages.filter { $0.role == .user }
        let assistantMessages = messages.filter { $0.role == .assistant }
        guard let firstUser = userMessages.first else { return }
        guard !assistantMessages.isEmpty else { return }

        func assistantText(_ msg: ChatMessage) -> String {
            msg.blocks
                .filter { $0.kind == .text }
                .map { $0.content }
                .joined(separator: "\n")
        }

        let firstAssistantWithText = assistantMessages.first {
            !assistantText($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var responseText = firstAssistantWithText.map(assistantText) ?? ""

        if responseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !toolEntries.isEmpty {
            let toolSummaries = toolEntries.prefix(3).map { entry in
                let argsPreview = (try? JSONSerialization.data(withJSONObject: entry.args))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                return "\(entry.name)(\(String(argsPreview.prefix(200))))"
            }
            responseText = "[Tool calls: \(toolSummaries.joined(separator: ", "))]"
        }

        guard !responseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            logger.info("[TitleGen] skip: no assistant text or tool calls to summarise yet (sid=\(sessionId.prefix(8)) msgs=\(messages.count) uiSuspended=\(streamingUIUpdatesSuspended))")
            return
        }

        var summary = "User: \(String(firstUser.content.prefix(200)))\n\nAssistant: \(String(responseText.prefix(200)))"
        if userMessages.count > 1, let lastUser = userMessages.last {
            summary += "\n\n[... middle of conversation omitted ...]\n"
            summary += "\nUser: \(String(lastUser.content.prefix(200)))"
            if let lastAssistant = assistantMessages.last,
               lastAssistant.id != firstAssistantWithText?.id {
                let lastText = assistantText(lastAssistant)
                if !lastText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    summary += "\n\nAssistant: \(String(lastText.prefix(200)))"
                }
            }
        }
        let firstUserRaw = firstUser.content
        let userTurnCount = userMessages.count

        titleGenAttempts += 1
        isTitleGenerating = true

        let attempt = titleGenAttempts
        let subEntry = resolveSubEntry()
        let genEpoch = titleGenEpoch
        logger.info("[TitleGen] Starting title generation attempt \(attempt)/3 for session \(sessionId ?? "nil"), subEntry: \(subEntry?.model.id ?? "nil")")
        Task { [weak self, sessionId, subEntry, firstUserRaw, summary, genEpoch] in
            do {
                /// True once a model switch has superseded this Task.
                @MainActor func superseded() -> Bool {
                    guard let self else { return true }
                    return self.titleGenEpoch != genEpoch
                }
                if await superseded() {
                    logger.info("[TitleGen] attempt \(attempt) abandoned before start — model changed")
                    return
                }
                if let session = await ChatStore.shared.getSession(sessionId), session.title != nil {
                    await MainActor.run {
                        self?.titleGenAttempts = 3
                        self?.isTitleGenerating = false
                    }
                    return
                }

                logger.info("[TitleGen] Summary length: \(summary.count) chars, userTurns=\(userTurnCount)")
                let folderOffer = await Self.buildFolderOfferContext(
                    sessionId: sessionId, requireUnfiled: true)
                let folderNames = folderOffer.folderNames
                let folderContext = folderOffer.folderContext
                var candidates = await Self.regenerateTitleCandidates(sessionId: sessionId)
                if candidates.isEmpty, let subEntry { candidates = [subEntry] }
                let tries = Array(candidates.prefix(6))
                var trimmed = ""
                var category: String? = nil
                var folderName: String? = nil
                for (idx, entry) in tries.enumerated() {
                    if await superseded() {
                        logger.info("[TitleGen] attempt \(attempt) abandoned at candidate \(idx + 1)/\(tries.count) — model changed")
                        return
                    }
                    do {
                        let result = try await Self.callSubModelForTitle(
                            conversationSummary: summary,
                            subEntry: entry,
                            folderNames: folderNames,
                            folderContext: folderContext,
                            sessionId: sessionId
                        )
                        let t = result.0.trimmingCharacters(in: .whitespacesAndNewlines)
                            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                        if t.isEmpty {
                            logger.error("[TitleGen] FAILED attempt \(idx + 1)/\(tries.count) — model=\(entry.model.id) reason=empty-response (raw: \"\(result.0.prefix(80))\")")
                        } else {
                            trimmed = t
                            category = result.1
                            folderName = result.2
                            break
                        }
                    } catch {
                        let reason: String
                        if let urlErr = error as? URLError {
                            reason = urlErr.code == .timedOut ? "timeout" : "request-error(\(urlErr.code.rawValue))"
                        } else if let llmErr = error as? LLMError {
                            reason = "llm-error(\(llmErr.errorDescription ?? "unknown"))"
                        } else {
                            reason = "error(\(error.localizedDescription))"
                        }
                        logger.error("[TitleGen] FAILED attempt \(idx + 1)/\(tries.count) — model=\(entry.model.id) reason=\(reason)")
                    }
                    if idx + 1 < tries.count {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                    }
                }
                guard !trimmed.isEmpty else {
                    logger.error("[TitleGen] All \(tries.count) candidate model(s) failed — applying first-message fallback")
                    await Self.applyFallbackTitle(sessionId: sessionId, firstUserRaw: firstUserRaw, attempt: attempt)
                    await MainActor.run {
                        self?.titleGenAttempts = 3
                        self?.isTitleGenerating = false
                    }
                    return
                }
                await ChatStore.shared.updateSessionTitle(sessionId, title: trimmed, category: category)
                await Self.applyFolderSuggestionIfOffered(
                    folderName: folderName, offering: folderOffer.offering,
                    sessionId: sessionId, logTag: "Auto-group")
                await MainActor.run {
                    self?.titleGenAttempts = 3
                    self?.isTitleGenerating = false
                    SessionActivityTracker.shared.updateSessionTitle(sessionId, title: trimmed)
                }
                logger.info("[TitleGen] Attempt \(attempt): saved session title: \(trimmed), category: \(category ?? "nil")")
            } catch {
                let reason: String
                if let urlErr = error as? URLError {
                    reason = urlErr.code == .timedOut ? "timeout" : "request-error(\(urlErr.code.rawValue))"
                } else if let llmErr = error as? LLMError {
                    reason = "llm-error(\(llmErr.errorDescription ?? "unknown"))"
                } else {
                    reason = "error(\(error.localizedDescription))"
                }
                logger.error("[TitleGen] FAILED attempt \(attempt)/3 — reason=\(reason)")
                await Self.applyFallbackTitle(sessionId: sessionId, firstUserRaw: firstUserRaw, attempt: attempt)
                await MainActor.run {
                    self?.titleGenAttempts = 3
                    self?.isTitleGenerating = false
                }
            }
        }
    }

    // MARK: - [T-titlegen-folder-dedup] Shared folder-suggestion flow

    /// Single source of truth for the folder-OFFER side, shared by every title-generation entry point (auto
    /// after first turn, manual regenerate, any future one).
    static func buildFolderOfferContext(sessionId: String, requireUnfiled: Bool) async
        -> (folderNames: [String], folderContext: [String], offering: Bool) {
        guard UserDefaults.standard.bool(forKey: "autoGroupingEnabled") else { return ([], [], false) }
        if requireUnfiled {
            guard let session = await ChatStore.shared.getSession(sessionId),
                  session.folderId == nil else { return ([], [], false) }
        }
        var names: [String] = []
        var context: [String] = []
        var seen = Set<String>()
        for f in await ChatStore.shared.listFolders() where seen.insert(f.name.lowercased()).inserted {
            names.append(f.name)
            if let d = f.desc, !d.isEmpty {
                context.append("\"\(f.name)\" — \(d)")
            } else {
                context.append("\"\(f.name)\"")
            }
        }
        return (names, context, true)
    }

    /// Single source of truth for the folder-APPLY side: existing folders only (never create one from a
    /// model's answer), unfiled sessions only (SQL-guarded), silent skip on no match.
    static func applyFolderSuggestionIfOffered(
        folderName: String?, offering: Bool, sessionId: String, logTag: String
    ) async {
        guard offering, let folderName, !folderName.isEmpty else { return }
        if let folder = await ChatStore.shared.findFolderByName(folderName) {
            let applied = await ChatStore.shared.setFolderIfUnfiled(folder.id, forSession: sessionId)
            logger.info("[TitleGen] \(logTag): '\(folderName)' -> \(folder.id.prefix(8)) applied=\(applied)")
        } else {
            logger.info("[TitleGen] \(logTag): model offered '\(folderName)' but no folder matches — leaving ungrouped")
        }
    }

    /// Apply a first-user-message fallback title, but only if the session is still untitled (another
    /// attempt / regenerate may have set one in the meantime).
    private static func applyFallbackTitle(sessionId: String, firstUserRaw: String, attempt: Int) async {
        if let session = await ChatStore.shared.getSession(sessionId), session.title != nil {
            logger.info("[TitleGen] Fallback skipped — session already titled: \(session.title ?? "")")
            return
        }
        guard let fallback = fallbackTitle(fromFirstUserMessage: firstUserRaw) else {
            logger.warning("[TitleGen] Fallback unavailable — first user message empty after cleanup; session stays untitled (attempt \(attempt))")
            return
        }
        await ChatStore.shared.updateSessionTitle(sessionId, title: fallback, category: nil)
        logger.info("[TitleGen] Applied fallback title from first user message: \"\(fallback)\" (attempt \(attempt))")
    }

    /// Build a lightweight provider for the sub model and call it to generate a title and category.
    static func regenerateSessionTitle(sessionId: String) async throws {
        let rawMessages = await ChatStore.shared.loadMessages(sessionId: sessionId)

        let userMessages = rawMessages.filter { $0.role == .user }
        let assistantMessages = rawMessages.filter { $0.role == .assistant }
        guard let firstUser = userMessages.first,
              let firstAssistantAny = assistantMessages.first else { return }

        func extractText(_ msg: RawMessage, limit: Int) -> String {
            String(msg.parts.compactMap {
                if case .text(let s) = $0 { return s } else { return nil }
            }.joined(separator: "\n").prefix(limit))
        }
        func hasText(_ msg: RawMessage) -> Bool {
            !extractText(msg, limit: Int.max)
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        let firstAssistant = assistantMessages.first(where: hasText) ?? firstAssistantAny

        var summary = """
        [Start of conversation]
        User: \(extractText(firstUser, limit: 200))

        Assistant: \(extractText(firstAssistant, limit: 200))
        """

        let lastUser = userMessages.last
        let lastAssistant = assistantMessages.last
        if let lastUser, lastUser.id != firstUser.id {
            summary += "\n\n[... middle of conversation omitted ...]\n"
            summary += "\nUser: \(extractText(lastUser, limit: 200))"
            if let lastAssistant, lastAssistant.id != firstAssistant.id, hasText(lastAssistant) {
                summary += "\n\nAssistant: \(extractText(lastAssistant, limit: 200))"
            }
            summary += "\n[End of conversation]"
        }

        guard !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let candidates = await regenerateTitleCandidates(sessionId: sessionId)
        guard !candidates.isEmpty else {
            logger.error("[TitleGen] regenerate: no usable title-eligible model entry (no binding / all providers disabled)")
            throw NSError(domain: "TitleGen", code: -1, userInfo: [NSLocalizedDescriptionKey: "No sub model available"])
        }
        let maxAttempts = 5
        var lastError: Error? = nil
        let folderOffer = await buildFolderOfferContext(
            sessionId: sessionId, requireUnfiled: true)
        for (idx, entry) in candidates.prefix(maxAttempts).enumerated() {
            do {
                let (title, category, folderName) = try await callSubModelForTitle(
                    conversationSummary: summary,
                    subEntry: entry,
                    folderNames: folderOffer.folderNames,
                    folderContext: folderOffer.folderContext,
                    sessionId: sessionId
                )
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                guard !trimmed.isEmpty else {
                    logger.warning("[TitleGen] regenerate candidate \(idx + 1)/\(min(candidates.count, maxAttempts)) (\(entry.model.id)) returned empty title — trying next")
                    continue
                }
                await ChatStore.shared.updateSessionTitle(sessionId, title: trimmed, category: category)
                await applyFolderSuggestionIfOffered(
                    folderName: folderName, offering: folderOffer.offering,
                    sessionId: sessionId, logTag: "Auto-group (regenerate)")
                if idx > 0 {
                    logger.info("[TitleGen] regenerate succeeded on fallback candidate \(idx + 1) (\(entry.model.id))")
                }
                return
            } catch {
                lastError = error
                logger.warning("[TitleGen] regenerate candidate \(idx + 1)/\(min(candidates.count, maxAttempts)) (\(entry.model.id)) failed: \(error.localizedDescription) — trying next")
            }
        }
        if candidates.count > maxAttempts {
            logger.warning("[TitleGen] regenerate exhausted \(maxAttempts) attempts (of \(candidates.count) candidates) without success")
        }
        if let lastError { throw lastError }
    }

    /// Build a lightweight provider for the sub model and call it to generate a title and category.
    // MARK: - Manual "AI Suggest" folder grouping (picker sheet)

    /// Outcome of the manual "✨ AI Suggest" flow.
    enum FolderSuggestion {
        case merge(folderId: String, folderName: String)
        case create(name: String, desc: String?)
    }

    /// Ask the sub model where the given sessions belong.
    static func suggestFolder(forSessionIds sessionIds: [String]) async throws -> FolderSuggestion {
        logger.info("[FolderSuggest] START sessions=\(sessionIds.count)")
        guard !sessionIds.isEmpty else {
            logger.error("[FolderSuggest] FAILED reason=no-sessions-selected")
            throw NSError(domain: "TitleGen", code: -3, userInfo: [NSLocalizedDescriptionKey: "No sessions selected"])
        }
        var entry: ModelEntry?
        for sid in sessionIds.sorted() {
            let candidates = await regenerateTitleCandidates(sessionId: sid)
            if let first = candidates.first {
                entry = first
                logger.info("[FolderSuggest] anchor=\(sid.prefix(8)) model=\(first.model.id) candidates=\(candidates.count)")
                break
            }
            logger.info("[FolderSuggest] anchor=\(sid.prefix(8)) has no candidates — trying next session")
        }
        guard let entry else {
            logger.error("[FolderSuggest] FAILED reason=no-sub-model-available (no enabled+credentialed+title-eligible entry across \(sessionIds.count) selected session(s))")
            throw NSError(domain: "TitleGen", code: -1, userInfo: [NSLocalizedDescriptionKey: "No sub model available"])
        }

        let folders = await ChatStore.shared.listFolders()
        var folderLines: [String] = []
        var seenNames = Set<String>()
        for f in folders where seenNames.insert(f.name.lowercased()).inserted {
            var memberTitles: [String] = []
            for sid in await ChatStore.shared.sessionIdsInFolder(f.id).prefix(3) {
                if let t = await ChatStore.shared.getSession(sid)?.title { memberTitles.append(t) }
            }
            let descPart = (f.desc?.isEmpty == false) ? " (\(f.desc!))" : ""
            folderLines.append("- \"\(f.name)\"\(descPart): \(memberTitles.joined(separator: " / "))")
        }

        var sessionLines: [String] = []
        for sid in sessionIds.sorted().prefix(20) {
            if let sess = await ChatStore.shared.getSession(sid) {
                sessionLines.append("- \(sess.title ?? "Untitled") [\(sess.category ?? "other")]")
            }
        }
        guard !sessionLines.isEmpty else {
            logger.error("[FolderSuggest] FAILED reason=no-sessions-found (\(sessionIds.count) id(s) selected, none resolved in ChatStore)")
            throw NSError(domain: "TitleGen", code: -3, userInfo: [NSLocalizedDescriptionKey: "No sessions found"])
        }

        let foldersBlock = folderLines.isEmpty
            ? "The user has no folders yet."
            : "Existing folders with sample member titles:\n\(folderLines.joined(separator: "\n"))"
        let prompt = """
        The user selected these chat sessions to file into a folder:
        \(sessionLines.joined(separator: "\n"))

        \(foldersBlock)

        Decide: merge them into ONE existing group (only if they clearly fit it), or propose ONE new group name (2-8 characters preferred, in the same language as the session titles). \
        For a new group also write "description": one sentence (under 100 characters, same language as the name) describing what belongs in it — it will guide future automatic grouping.

        You MUST respond with valid JSON only. Examples:
        {"decision": "merge", "folder": "Work"}
        {"decision": "create", "name": "Trip Planning", "description": "Flights, hotels and itineraries for upcoming trips"}
        """

        let provider = await AIChatViewModel.makeAgentProvider(for: entry, sessionId: OpenCodeChannel.oneOffSessionId())
        var text = ""
        do {
            let stream = try await provider.streamAgentMessage(
                messages: [AgentMessage(role: .user, parts: [.text(prompt)])],
                systemPrompt: "You organize chat sessions into folders. Respond with a single valid JSON object only.",
                tools: [],
                maxTokens: 256,
                thinkingLevel: .off
            )
            for try await event in stream {
                if case .textDelta(let d) = event { text += d }
            }
        } catch {
            logger.error("[FolderSuggest] FAILED reason=stream-error model=\(entry.model.id) error=\(error) partial=\"\(text.prefix(80))\"")
            throw error
        }
        logger.info("[FolderSuggest] stream done chars=\(text.count)")
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
              let data = String(text[start...end]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            logger.error("[FolderSuggest] FAILED reason=unparseable model=\(entry.model.id) raw=\"\(text.prefix(160))\"")
            throw NSError(domain: "TitleGen", code: -2, userInfo: [NSLocalizedDescriptionKey: "Unparseable suggestion: \(text.prefix(120))"])
        }

        let decision = (json["decision"] as? String)?.lowercased()
        if decision == "merge", let name = json["folder"] as? String,
           let folder = await ChatStore.shared.findFolderByName(name) {
            logger.info("[FolderSuggest] OK decision=merge folder=\"\(folder.name)\"")
            return .merge(folderId: folder.id, folderName: folder.name)
        }
        let newName = (json["name"] as? String) ?? (json["folder"] as? String) ?? ""
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            logger.error("[FolderSuggest] FAILED reason=no-folder-name json=\(json)")
            throw NSError(domain: "TitleGen", code: -2, userInfo: [NSLocalizedDescriptionKey: "Suggestion carried no folder name"])
        }
        let desc = (json["description"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        logger.info("[FolderSuggest] OK decision=create name=\"\(trimmed)\" hasDesc=\(desc?.isEmpty == false)")
        return .create(name: trimmed, desc: (desc?.isEmpty == false) ? String(desc!.prefix(100)) : nil)
    }

    /// Returns (title, category, folderName). folderName is non-nil only when `folderNames` was non-empty
    /// AND the model chose one of the offered EXISTING folder names - the model interface deals in names.
    private static func callSubModelForTitle(
        conversationSummary: String,
        subEntry: ModelEntry? = nil,
        folderNames: [String] = [],
        folderContext: [String] = [],
        sessionId: String? = nil
    ) async throws -> (String, String?, String?) {
        guard let entry = subEntry else {
            throw NSError(domain: "TitleGen", code: -1, userInfo: [NSLocalizedDescriptionKey: "No sub model available"])
        }

        let provider = await AIChatViewModel.makeAgentProvider(for: entry, sessionId: sessionId)
        logger.info("[TitleGen] Using provider: \(provider.name), model: \(entry.model.id), thinkingLevel=.off")

        let langInjection = titleLanguageInjection()

        let folderSegment: String
        let exampleLine: String
        if folderNames.isEmpty {
            folderSegment = ""
            exampleLine = #"{"title": "Debug Login Page Issue", "category": "code"}"#
        } else {
            let list = (folderContext.isEmpty ? folderNames.map { "\"\($0)\"" } : folderContext)
                .joined(separator: "; ")
            folderSegment = """
            The user organizes chats into groups. Existing groups: [\(list)]. \
            If this conversation clearly belongs to one of these groups, set "folder" to that exact group name. \
            If it does not clearly match any group, or you are unsure, set "folder" to null. \
            Never invent a new group name.

            """
            exampleLine = #"{"title": "Debug Login Page Issue", "category": "code", "folder": null}"#
        }

        let prompt = """
        Based on the following conversation, generate a short title (max 6 words) that captures the topic. \
        Also pick a task category from: code, writing, research, analysis, creative, chat, math, translation, health, finance, travel, education, design, productivity, support, other.

        \(folderSegment)\(langInjection)

        You MUST respond with valid JSON only. Example:
        \(exampleLine)

        Conversation:
        \(conversationSummary)
        """

        let messages = [AgentMessage(role: .user, parts: [.text(prompt)])]
        let stream = try await provider.streamAgentMessage(
            messages: messages,
            systemPrompt: "You generate concise titles for conversations. You MUST respond with a single valid JSON object: {\"title\": \"...\", \"category\": \"...\"}. No other text.",
            tools: [],
            maxTokens: 1024,
            thinkingLevel: .off
        )

        var responseText = ""
        var stopReason: AgentStopReason?
        var usage: LLMUsage?
        var didTag = false
        for try await event in stream {
            #if DEBUG
            if !didTag {
                LastAPIRequestBody.shared.tagLatest("title")
                didTag = true
            }
            #endif
            switch event {
            case .textDelta(let delta):
                responseText += delta
            case .done(let reason):
                stopReason = reason
            case .usage(let u):
                usage = u
            default:
                break
            }
        }

        logger.info("[TitleGen] Raw LLM response (\(responseText.count) chars): \(responseText)")
        let stopStr: String
        switch stopReason {
        case .endTurn?:    stopStr = "endTurn"
        case .toolUse?:    stopStr = "toolUse"
        case .maxTokens?:  stopStr = "maxTokens"
        case .refusal?:    stopStr = "refusal"
        case nil:          stopStr = "nil"
        }
        logger.info("[TitleGen] stopReason: \(stopStr), usage: in=\(usage?.inputTokens ?? -1) out=\(usage?.outputTokens ?? -1)")

        var cleaned = responseText.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
                .drop(while: { $0.hasPrefix("```") })
            cleaned = lines.joined(separator: "\n")
            if cleaned.hasSuffix("```") {
                cleaned = String(cleaned.dropLast(3))
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let jsonString: String
        if let start = cleaned.firstIndex(of: "{"),
           let end = cleaned.lastIndex(of: "}") {
            jsonString = String(cleaned[start...end])
        } else {
            jsonString = cleaned
        }

        if let data = jsonString.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let title = json["title"] as? String, !title.isEmpty {
            let category = json["category"] as? String
            var folder: String? = nil
            if !folderNames.isEmpty, let f = json["folder"] as? String {
                let t = f.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty, folderNames.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) {
                    folder = t
                }
            }
            logger.info("[TitleGen] Parsed JSON — title: \(title), category: \(category ?? "nil"), folder: \(folder ?? "nil")")
            return (title, category, folder)
        }

        logger.warning("[TitleGen] JSON parse failed for extracted: \(jsonString)")

        if let titleMatch = jsonString.range(of: #""title"\s*:\s*"([^"]+)""#, options: .regularExpression) {
            let matchStr = String(jsonString[titleMatch])
            if let valueStart = matchStr.range(of: #":\s*""#, options: .regularExpression)?.upperBound,
               let valueEnd = matchStr.lastIndex(of: "\""), valueStart < valueEnd {
                let title = String(matchStr[valueStart..<valueEnd])
                logger.info("[TitleGen] Regex fallback — title: \(title)")
                return (title, nil, nil)
            }
        }

        let raw = cleaned
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"{}"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty && raw.count < 60 && !raw.contains("{") && !raw.contains("}") {
            logger.info("[TitleGen] Plain text fallback — title: \(raw)")
            return (raw, nil, nil)
        }

        logger.error("[TitleGen] All parsing strategies failed. Response was: \(responseText)")
        throw NSError(domain: "TitleGen", code: -2, userInfo: [NSLocalizedDescriptionKey: "Failed to parse title from response: \(responseText.prefix(200))"])
    }

    /// Build a bilingual instruction asking the title-generation model to use the user's app interface
    /// language.
    private static func titleLanguageInjection() -> String {
        let userSelected = (UserDefaults.standard.string(forKey: "appLanguage") ?? "")
            .trimmingCharacters(in: .whitespaces)
        let preferred: String = !userSelected.isEmpty
            ? userSelected
            : (Bundle.main.preferredLocalizations.first
               ?? Locale.current.language.languageCode?.identifier
               ?? "en")
        let locale = Locale(identifier: preferred)
        let localizedName = locale.localizedString(forIdentifier: preferred)
            ?? Locale(identifier: "en").localizedString(forIdentifier: preferred)
            ?? preferred
        return """
        The user's app interface language is "\(preferred)" (\(localizedName)). Generate the title primarily in this language. If the conversation content is in a different language, you may incorporate proper nouns from it, but the overall title language should match the interface language.
        用户的 App 界面语言是 "\(preferred)"（\(localizedName)）。请优先使用该语言生成标题。如果对话内容是其他语言，可保留专有名词，但标题整体语言应与界面语言一致。
        """
    }

}
