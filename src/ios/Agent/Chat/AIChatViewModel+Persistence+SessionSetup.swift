import Foundation

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    /// Lazily create a session on first message send (draft mode).
    func ensureSession() async {
        guard sessionId == nil else { return }
        await ensureSessionReturningId()
    }

    /// Creates a session if needed and returns its ID.
    @discardableResult
    func ensureSessionReturningId() async -> String {
        if let sid = sessionId {
            logger.info("🔑DRAFT [vm=\(self.vmInstanceId)] ensureSession already has sessionId=\(sid)")
            return sid
        }
        if let creation = draftSessionCreation { return await creation.value }
        let creation = Task { @MainActor in await self.createDraftSession() }
        draftSessionCreation = creation
        defer { draftSessionCreation = nil }
        return await creation.value
    }

    private func createDraftSession() async -> String {
        let model = selectedModel
        let resolvedBotId = activeBotId ?? BotStore.shared.mainBot?.id ?? BotProfile.defaultMainId
        let resolvedSource = sessionSource ?? "external"
        let session = await ChatStore.shared.createSession(
            modelId: model.id,
            source: resolvedSource,
            botId: resolvedBotId
        )
        sessionId = session.id
        if activeBotId == nil {
            activeBotId = resolvedBotId
        }
        let resolvedBot = activeBotProfile ?? BotStore.shared.bot(id: resolvedBotId)
        if activeBotProfile == nil {
            activeBotProfile = resolvedBot
        }
        // [T-psycheurl-wrong-active-session] No Self.activeSessionId write:
        // drafts are also created by non-UI flows (chat.prompt RPC, share
        // extension, App Intents), and stealing the frontmost pointer from
        // here broke psyche:// resolution for the session the user was
        // actually viewing. The on-screen draft case is covered by
        // AIChatView's `.onChange(of: vm.sessionId)`.
        // [T-memory-enabled-new-session-bug] Sync the @Published memoryEnabled
        // to the value createSession just persisted from the global default.
        // A draft VM initializes memoryEnabled = true and never runs
        // loadSession() (it's a fresh session, not a load), so without this
        // the in-memory flag stays true even when the DB row (and the global
        // toggle) say false — the agent loop then injected GLOBAL.md/daily and
        // registered memory_get/memory_write despite the toggle being off.
        // Read it back through getMemoryEnabled so this single source of truth
        // (DB row, which createSession wrote from the global default) drives
        // the flag.
        memoryEnabled = await ChatStore.shared.getMemoryEnabled(sessionId: session.id)
        AppLogger(category: "MemDiag").info("[MemDiag] ensureSession sid=\(session.id.prefix(8)) → vm.memoryEnabled=\(self.memoryEnabled)")
        // Tracker migration: if this vm was marked active under its draftId,
        // swap that entry to the real session id. draftId is kept on the vm
        // itself (sidebar UX still references it until the proxy row is
        // replaced), but the tracker should no longer key off the draftId —
        // otherwise a second send() would re-insert the draftId alongside the
        // real id and setInactive may miss one on the way back.
        //
        // We also register a draftId→realId alias so sidebar rows that still
        // identify themselves by draftId (the `displaySessions` proxy in
        // ContentView+SidebarGrouping.swift keeps the draft tag to preserve List(selection:)
        // across the migration) can still query `isActive(draftId)` and get
        // the current running state of the real session underneath. Alias is
        // cleared in the $isProcessing sink's inactive branch.
        if isProcessing {
            let src = "vm=\(vmInstanceId) ensureSession draft=\(draftId ?? "nil")→real"
            SessionActivityTracker.shared.setActive(session.id, source: src)
            if let did = draftId {
                SessionActivityTracker.shared.setDraftAlias(draft: did, real: session.id)
                SessionActivityTracker.shared.setInactive(did, source: src + " (migrate off draftId)")
            }
        }
        flushPendingThinkingLevel()
        // Cache this draft VM now that it has a session ID
        ViewModelCache.shared.cacheDraft(self, sessionId: session.id)
        logger.info("🔑DRAFT [vm=\(self.vmInstanceId)] ensureSession CREATED sessionId=\(session.id) draftId=\(self.draftId ?? "nil")")
        PsycheFsRouter.shared.registerBotBinding(
            sessionId: session.id,
            botId: resolvedBotId,
            isPrivate: BotStore.shared.bot(id: resolvedBotId)?.isPrivate ?? false
        )
        mountPsyche(for: session.id)

        await applySessionDefaults(for: session.id, savedModelId: session.modelId)

        // Notify sidebar to replace placeholder with the real session.
        // Include draftId so the receiver can verify this came from the active draft.
        var userInfo: [String: String] = [:]
        if let draftId { userInfo["draftId"] = draftId }
        NotificationCenter.default.post(name: .sessionDidCreate, object: session.id, userInfo: userInfo)

        return session.id
    }

    /// [WP-4] Bind this view model to the Bot that owns `sessionId`.
    ///
    /// Runs from `loadSession` before the empty-session early return, so a
    /// fresh segment and a restored conversation use the same defaults.
    func hydrateBotContext(for sessionId: String) async {
        let revision = sessionLoadRevision
        let session = await ChatStore.shared.getSession(sessionId)
        guard sessionLoadRevision == revision, self.sessionId == sessionId, !Task.isCancelled else { return }
        cachedSessionModelId = session?.modelId ?? ""
        if session?.title != nil { titleGenAttempts = 3 }
        if let source = session?.source {
            sessionSource = source
        }
        guard let botId = session?.botId else {
            // Legacy standalone session: clear any Bot state inherited from a
            // previous load of this VM and restore the default filesystem
            // routing. A helper (`helperConfig != nil`) shares its parent's fs
            // session and must never unbind the parent's Bot here.
            activeBotId = nil
            activeBotProfile = nil
            activeBotSegmentIndex = nil
            if helperConfig == nil {
                PsycheFsRouter.shared.registerBotBinding(sessionId: sessionId, botId: nil, isPrivate: false)
                await applySessionDefaults(for: sessionId, savedModelId: session?.modelId)
            }
            return
        }

        var bot = BotStore.shared.bot(id: botId)
        if bot == nil {
            bot = await ChatStore.shared.getBot(botId)
            guard sessionLoadRevision == revision, self.sessionId == sessionId, !Task.isCancelled else { return }
        }
        activeBotId = botId
        activeBotProfile = bot
        activeBotSegmentIndex = session?.effectiveSegmentIndex
        guard let bot else { return }

        PsycheFsRouter.shared.registerBotBinding(
            sessionId: sessionId,
            botId: bot.id,
            isPrivate: bot.isPrivate
        )
        if !bot.toolPolicy.memoryEnabled {
            memoryEnabled = false
        }

        await applySessionDefaults(for: sessionId, savedModelId: session?.modelId)
    }

    /// Keep the per-device snapshot useful for helpers and shortcuts. Sending
    /// still resolves inherited selections against the live Bot and app defaults.
    func applySessionDefaults(for sessionId: String, savedModelId: String?) async {
        let store = ProviderConfigStore.shared
        let bot = activeBotProfile
        let settings = store.inferenceConfig(for: sessionId)
        if settings == nil || settings?.inheritsThinkingLevel == true {
            let level = bot?.thinkingLevelOverride ?? .off
            if settings?.thinkingLevel != level, settings != nil || bot?.thinkingLevelOverride != nil {
                store.setInferenceConfig(SessionInferenceConfig(inheriting: level), for: sessionId)
            }
        }

        let existing = store.binding(for: sessionId)
        guard existing?.inheritsPrimary != false,
              let entry = try? store.chatModel(sessionId: sessionId, botModelId: bot?.modelIdOverride).get()
        else { return }
        if let existing, existing.inheritsPrimary == nil,
           store.entry(for: existing.primarySource.preferredReference)?.id == entry.id {
            // Valid legacy selection. Its origin is unknown until a Bot edit.
            return
        }
        let binding = SessionModelBinding(
            sessionId: sessionId,
            primarySource: entry.sessionSource,
            subModelSource: existing?.subModelSource,
            inheritsPrimary: true
        )
        if existing != binding { store.setBinding(binding, for: sessionId) }
        cachedSessionModelId = entry.model.id
        if savedModelId != entry.model.id {
            await ChatStore.shared.updateSessionModelId(sessionId, modelId: entry.model.id)
        }
    }
}
