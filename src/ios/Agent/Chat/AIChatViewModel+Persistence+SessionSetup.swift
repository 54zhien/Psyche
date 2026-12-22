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
        let model = selectedModel
        let resolvedBotId = activeBotId ?? BotStore.shared.mainBot?.id ?? BotProfile.defaultMainId
        let resolvedSource = sessionSource ?? "bot"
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
        memoryEnabled = await ChatStore.shared.getMemoryEnabled(sessionId: session.id)
        AppLogger(category: "MemDiag").info("[MemDiag] ensureSession sid=\(session.id.prefix(8)) → vm.memoryEnabled=\(self.memoryEnabled)")
        if isProcessing {
            let src = "vm=\(vmInstanceId) ensureSession draft=\(draftId ?? "nil")→real"
            SessionActivityTracker.shared.setActive(session.id, source: src)
            if let did = draftId {
                SessionActivityTracker.shared.setDraftAlias(draft: did, real: session.id)
                SessionActivityTracker.shared.setInactive(did, source: src + " (migrate off draftId)")
            }
        }
        let userSetThinkingLevel = flushPendingThinkingLevel()
        ViewModelCache.shared.cacheDraft(self, sessionId: session.id)
        logger.info("🔑DRAFT [vm=\(self.vmInstanceId)] ensureSession CREATED sessionId=\(session.id) draftId=\(self.draftId ?? "nil")")
        PsycheFsRouter.shared.registerBotBinding(
            sessionId: session.id,
            botId: resolvedBotId,
            isPrivate: BotStore.shared.bot(id: resolvedBotId)?.isPrivate ?? false
        )
        mountPsyche(for: session.id)

        await createInitialBinding(for: session.id, preserveThinkingLevel: userSetThinkingLevel)

        var userInfo: [String: String] = [:]
        if let draftId { userInfo["draftId"] = draftId }
        NotificationCenter.default.post(name: .sessionDidCreate, object: session.id, userInfo: userInfo)

        return session.id
    }

    /// [WP-4] Bind this view model to the Bot that owns `sessionId`.
    func hydrateBotContext(for sessionId: String) async {
        let session = await ChatStore.shared.getSession(sessionId)
        if let source = session?.source {
            sessionSource = source
        }
        guard let botId = session?.botId else {
            activeBotId = nil
            activeBotProfile = nil
            activeBotSegmentIndex = nil
            if helperConfig == nil {
                PsycheFsRouter.shared.registerBotBinding(sessionId: sessionId, botId: nil, isPrivate: false)
            }
            return
        }

        var bot = BotStore.shared.bot(id: botId)
        if bot == nil {
            bot = await ChatStore.shared.getBot(botId)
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

        let store = ProviderConfigStore.shared
        if store.binding(for: sessionId) == nil {
            if let groupId = bot.modelGroupId,
               let group = store.group(for: groupId),
               let entryId = ModelGroupRouter.resolve(group: group, sessionId: sessionId, store: store) {
                store.setBinding(
                    SessionModelBinding(
                        sessionId: sessionId,
                        primarySource: .group(groupId: groupId, resolvedEntryId: entryId)
                    ),
                    for: sessionId
                )
            } else if let modelId = bot.modelIdOverride, !modelId.isEmpty {
                cachedSessionModelId = modelId
            }
        }
        if store.inferenceConfig(for: sessionId) == nil, let level = bot.thinkingLevelOverride {
            var config = SessionInferenceConfig()
            config.thinkingLevel = level
            store.setInferenceConfig(config, for: sessionId)
        }
    }

    /// Ensure a SessionModelBinding exists for an already-persisted session (typically one loaded via
    /// iCloud sync).
    func ensureSessionBindingFromDefaults(sessionId: String) {
        let store = ProviderConfigStore.shared
        guard store.binding(for: sessionId) == nil else { return }
        guard let groupId = store.defaultPrimaryGroupId,
              let group = store.group(for: groupId) else {
            logger.info("🔀ENSURE binding skip: no default primary group for session=\(sessionId)")
            return
        }

        var resolvedEntryId: String? = nil
        if !cachedSessionModelId.isEmpty {
            for eid in group.memberEntryIds {
                guard let entry = store.entry(for: eid), !entry.isHidden,
                      entry.model.id == cachedSessionModelId else { continue }
                guard let instance = store.instance(for: entry.providerInstanceId),
                      instance.isEnabled, instance.hasAnyCredential else { continue }
                resolvedEntryId = eid
                break
            }
        }
        if resolvedEntryId == nil {
            resolvedEntryId = ModelGroupRouter.resolve(group: group, sessionId: sessionId, store: store)
        }
        guard let entryId = resolvedEntryId else {
            logger.info("🔀ENSURE binding skip: no resolvable entry in default group for session=\(sessionId)")
            return
        }

        let primarySource = SessionModelSource.group(groupId: groupId, resolvedEntryId: entryId)

        var subSource: SessionModelSource? = nil
        if let subGroupId = store.defaultSubGroupId,
           let subGroup = store.group(for: subGroupId),
           let subEntryId = ModelGroupRouter.resolve(group: subGroup, sessionId: sessionId, store: store) {
            subSource = .group(groupId: subGroupId, resolvedEntryId: subEntryId)
        }

        let binding = SessionModelBinding(
            sessionId: sessionId,
            primarySource: primarySource,
            subModelSource: subSource
        )
        store.setBinding(binding, for: sessionId)
        applyGroupSessionDefaults(group: group, sessionId: sessionId)
        logger.info("🔀ENSURE binding created for synced session=\(sessionId): group=\(groupId) entry=\(entryId) (cachedModelId=\(self.cachedSessionModelId))")
    }

    /// Create a SessionModelBinding for a newly created session.
    func createInitialBinding(for sessionId: String, preserveThinkingLevel: Bool = false) async {
        let store = ProviderConfigStore.shared

        let overrideGroupId = initialGroupId
        if let groupId = overrideGroupId ?? store.defaultPrimaryGroupId,
           let group = store.group(for: groupId),
           let entryId = ModelGroupRouter.resolve(group: group, sessionId: sessionId, store: store) {
            let primarySource = SessionModelSource.group(groupId: groupId, resolvedEntryId: entryId)

            var subSource: SessionModelSource? = nil
            if let subGroupId = store.defaultSubGroupId,
               let subGroup = store.group(for: subGroupId),
               let subEntryId = ModelGroupRouter.resolve(group: subGroup, sessionId: sessionId, store: store) {
                subSource = .group(groupId: subGroupId, resolvedEntryId: subEntryId)
            }

            let binding = SessionModelBinding(
                sessionId: sessionId,
                primarySource: primarySource,
                subModelSource: subSource
            )
            store.setBinding(binding, for: sessionId)

            applyGroupSessionDefaults(group: group, sessionId: sessionId,
                                      preserveThinkingLevel: preserveThinkingLevel)

            if let entry = store.entry(for: entryId) {
                Task { await ChatStore.shared.updateSessionModelId(sessionId, modelId: entry.model.id) }
                let tierTag = overrideGroupId != nil ? "tier=0 longpress-group" : "tier=1 default-group"
                logger.info("[NewSessionDefault] \(tierTag) sid=\(sessionId.prefix(8)) groupId=\(groupId.prefix(8)) entry=\(entryId.prefix(8)) modelId=\(entry.model.id)")
            } else {
                let tierTag = overrideGroupId != nil ? "tier=0 longpress-group" : "tier=1 default-group"
                logger.info("[NewSessionDefault] \(tierTag) sid=\(sessionId.prefix(8)) groupId=\(groupId.prefix(8)) entry=\(entryId.prefix(8)) (entry missing in store)")
            }
            return
        }

        logger.info("[NewSessionDefault] tier=1 default-group MISS sid=\(sessionId.prefix(8)) defaultGroupId=\(store.defaultPrimaryGroupId?.prefix(8) ?? "nil") — falling through to tier=2 last-used")

        if let entry = await Self.resolveLastUsedEntry(excludingSessionId: sessionId, store: store) {
            let source = SessionModelSource.directEntry(modelEntryId: entry.id)
            let binding = SessionModelBinding(
                sessionId: sessionId,
                primarySource: source,
                subModelSource: nil
            )
            store.setBinding(binding, for: sessionId)
            Task { await ChatStore.shared.updateSessionModelId(sessionId, modelId: entry.model.id) }
            logger.info("[NewSessionDefault] tier=2 last-used sid=\(sessionId.prefix(8)) entry=\(entry.id.prefix(8)) modelId=\(entry.model.id) provider=\(entry.providerInstanceId.prefix(8))")
            return
        }

        logger.info("[NewSessionDefault] tier=2 last-used MISS sid=\(sessionId.prefix(8)) — no recent session whose modelId still resolves to a usable entry; falling through to tier=3 latest-provider")

        if let entry = Self.resolveLatestProviderTextEntry(store: store) {
            let source = SessionModelSource.directEntry(modelEntryId: entry.id)
            let binding = SessionModelBinding(
                sessionId: sessionId,
                primarySource: source,
                subModelSource: nil
            )
            store.setBinding(binding, for: sessionId)
            Task { await ChatStore.shared.updateSessionModelId(sessionId, modelId: entry.model.id) }
            logger.info("[NewSessionDefault] tier=3 latest-provider sid=\(sessionId.prefix(8)) entry=\(entry.id.prefix(8)) modelId=\(entry.model.id) provider=\(entry.providerInstanceId.prefix(8))")
            return
        }

        logger.warning("[NewSessionDefault] tier=3 latest-provider MISS sid=\(sessionId.prefix(8)) — no enabled+credentialed provider with a usable text model; session left without binding (resolveCurrentEntry will fall back to global config)")
    }

    /// Tier-2 helper: scan the most recent sessions and return the first ModelEntry on this device that
    /// matches one of their stored `modelId`s and is currently usable (enabled instance + credential + not
    /// hidden).
    static func resolveLastUsedEntry(excludingSessionId: String, store: ProviderConfigStore) async -> ModelEntry? {
        let recents = await ChatStore.shared.listSessions().filter { !$0.isChild }
        let scanLimit = 20
        var scanned = 0
        for session in recents {
            if scanned >= scanLimit { break }
            if session.id == excludingSessionId { continue }
            let mid = session.modelId
            scanned += 1
            let candidates = store.modelEntries.filter { entry in
                entry.model.id == mid && !entry.isHidden
            }
            if candidates.isEmpty { continue }
            if let usable = candidates.first(where: { entry in
                guard let inst = store.instance(for: entry.providerInstanceId) else { return false }
                return inst.isEnabled && inst.hasAnyCredential
            }) {
                logger.info("[NewSessionDefault] last-used scan: sourceSession=\(session.id.prefix(8)) modelId=\(mid) → entry=\(usable.id.prefix(8)) provider=\(usable.providerInstanceId.prefix(8)) (scanned=\(scanned))")
                return usable
            }
            logger.info("[NewSessionDefault] last-used scan: sourceSession=\(session.id.prefix(8)) modelId=\(mid) matched \(candidates.count) entries but none usable (instance disabled or no credential) — continuing scan")
        }
        logger.info("[NewSessionDefault] last-used scan: exhausted (scanned=\(scanned)/\(recents.count)) — no usable match")
        return nil
    }

    /// Tier-3 helper: pick the newest enabled+credentialed provider instance and within it the newest
    /// non-hidden text-output model entry.
    static func resolveLatestProviderTextEntry(store: ProviderConfigStore) -> ModelEntry? {
        for instance in store.instances.reversed() {
            guard instance.isEnabled, instance.hasAnyCredential else {
                logger.info("[NewSessionDefault] latest-provider scan: skip instance=\(instance.label) (enabled=\(instance.isEnabled) hasCredential=\(instance.hasAnyCredential))")
                continue
            }
            let entries = store.modelEntries.filter { e in
                e.providerInstanceId == instance.id && !e.isHidden && isTextOutputModel(e.model)
            }
            guard let chosen = entries.last else {
                logger.info("[NewSessionDefault] latest-provider scan: instance=\(instance.label) has no usable text-output entries")
                continue
            }
            logger.info("[NewSessionDefault] latest-provider scan: picked instance=\(instance.label) entry=\(chosen.id.prefix(8)) modelId=\(chosen.model.id) (textEntriesInInstance=\(entries.count))")
            return chosen
        }
        return nil
    }

    /// True when `model` produces text output - i.e.
    static func isTextOutputModel(_ model: LLMModel) -> Bool {
        guard let modality = model.modalityOverride else { return true }
        if modality.contains(.imageOutput) { return false }
        if modality.contains(.audioOutput) { return false }
        if modality.contains(.videoOutput) { return false }
        return true
    }

    /// Apply a ModelGroup's session defaults (thinking level) to the given session.
    func applyGroupSessionDefaults(group: ModelGroup, sessionId: String,
                                           preserveThinkingLevel: Bool = false) {
        let store = ProviderConfigStore.shared
        if !preserveThinkingLevel, let thinkLevel = group.defaultThinkingLevel {
            var cfg = store.inferenceConfig(for: sessionId) ?? SessionInferenceConfig()
            cfg.thinkingLevel = thinkLevel
            store.setInferenceConfig(cfg, for: sessionId)
        }
    }

}
