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
        // [T-first-msg-thinking-level-clobber] The user may have set a temporary
        // per-session thinking level before ever sending (a new, not-yet-
        // persisted session). Flush it into the session config NOW, and remember
        // whether it wrote a real override — createInitialBinding below seeds the
        // group's default thinking level, which would otherwise overwrite the
        // user's pick on the very first send.
        let userSetThinkingLevel = flushPendingThinkingLevel()
        // Cache this draft VM now that it has a session ID
        ViewModelCache.shared.cacheDraft(self, sessionId: session.id)
        logger.info("🔑DRAFT [vm=\(self.vmInstanceId)] ensureSession CREATED sessionId=\(session.id) draftId=\(self.draftId ?? "nil")")
        PsycheFsRouter.shared.registerBotBinding(
            sessionId: session.id,
            botId: resolvedBotId,
            isPrivate: BotStore.shared.bot(id: resolvedBotId)?.isPrivate ?? false
        )
        mountPsyche(for: session.id)

        // Create initial session binding from default group → last-used → latest
        // provider + latest text model. See createInitialBinding doc for the
        // 3-tier fallback chain.
        await createInitialBinding(for: session.id, preserveThinkingLevel: userSetThinkingLevel)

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
    /// fresh segment is fully configured before its first turn. Seeds only
    /// values the user has not set explicitly: an existing SessionModelBinding
    /// or SessionInferenceConfig always wins over the Bot's defaults.
    func hydrateBotContext(for sessionId: String) async {
        let session = await ChatStore.shared.getSession(sessionId)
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
        // Explicit user/model binding wins; seed only when none exists.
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
        // Seed the Bot's thinking level only when this session has no explicit
        // config yet. SessionInferenceConfig has no memberwise init, so build
        // the default and set the level.
        if store.inferenceConfig(for: sessionId) == nil, let level = bot.thinkingLevelOverride {
            var config = SessionInferenceConfig()
            config.thinkingLevel = level
            store.setInferenceConfig(config, for: sessionId)
        }
    }

    /// Ensure a SessionModelBinding exists for an already-persisted session
    /// (typically one loaded via iCloud sync). Idempotent: returns immediately
    /// if a binding is already present in the store. When building a new
    /// binding, prefer routing to the default group's member that matches the
    /// session's cached modelId — that way "open a synced session" converges
    /// to exactly the same routing as "switch model and re-pick the same one"
    /// (which is the user-observed workaround for the OAuth-routing bug).
    func ensureSessionBindingFromDefaults(sessionId: String) {
        let store = ProviderConfigStore.shared
        guard store.binding(for: sessionId) == nil else { return }
        guard let groupId = store.defaultPrimaryGroupId,
              let group = store.group(for: groupId) else {
            logger.info("🔀ENSURE binding skip: no default primary group for session=\(sessionId)")
            return
        }

        // Prefer a group member whose model.id matches the session's cached
        // modelId — this is the "synced session sticks to its model" path.
        // Fall back to the group's normal resolve if no match (rare: the
        // model the synced session used isn't in this device's default
        // group anymore).
        var resolvedEntryId: String? = nil
        if !cachedSessionModelId.isEmpty {
            for eid in group.memberEntryIds {
                guard let entry = store.entry(for: eid), !entry.isHidden,
                      entry.model.id == cachedSessionModelId else { continue }
                // [T-disabled-provider-via-group-ios] Don't stick to the cached
                // model if its provider instance has been disabled (or lost its
                // credential). Skipping it here lets the fallback below pick an
                // available member instead of binding to a disabled provider —
                // matching ModelGroupRouter.availableEntryIds (GitHub #34 / #563).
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
    ///
    /// [T-newchat-default-model-fallback-ios] Three-tier fallback chain so a
    /// fresh session always lands on a sensible, working model entry even
    /// when the user hasn't configured a default group yet (or the configured
    /// default group is empty):
    ///
    ///   1. **Default group** — if `defaultPrimaryGroupId` is set AND the
    ///      group resolves to at least one available (enabled + credentialed,
    ///      non-hidden) member, use it. Existing behaviour — unchanged.
    ///   2. **Last-used model** — read the most recently updated session via
    ///      `ChatStore.listSessions()` (skipping the one we just created and
    ///      any whose modelId no longer maps to a usable entry on this
    ///      device). Bind to that entry as `.directEntry(...)`. Implicit
    ///      "last-used" — no separate persistence column needed because the
    ///      session row's `modelId` already records the user's choice.
    ///   3. **Latest provider + latest text model** — when no usable
    ///      precedent session exists (clean install with one provider just
    ///      added), pick the newest enabled+credentialed `ProviderInstance`
    ///      (last in `store.instances`), then within that instance pick the
    ///      newest non-hidden text-output model (last in its `modelEntries`
    ///      filter). Image / audio / video output models are excluded so
    ///      "send a message" works out of the box.
    ///
    /// Every decision point logs under `[NewSessionDefault]` so a no-binding
    /// regression can be diagnosed from the daily log alone.
    /// - Parameter preserveThinkingLevel: when true, a per-session thinking
    ///   level the user already set (flushed just before this call) is kept —
    ///   the bound group's default thinking level is NOT seeded over it.
    ///   [T-first-msg-thinking-level-clobber]
    func createInitialBinding(for sessionId: String, preserveThinkingLevel: Bool = false) async {
        let store = ProviderConfigStore.shared

        // Tier 0 — explicit group from long-press FAB.
        let overrideGroupId = initialGroupId
        // Tier 1 — default group (current behaviour).
        if let groupId = overrideGroupId ?? store.defaultPrimaryGroupId,
           let group = store.group(for: groupId),
           let entryId = ModelGroupRouter.resolve(group: group, sessionId: sessionId, store: store) {
            let primarySource = SessionModelSource.group(groupId: groupId, resolvedEntryId: entryId)

            // Resolve sub source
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

            // Apply group session defaults (thinking level + context limit).
            // [T-first-msg-thinking-level-clobber] Skip the thinking-level seed
            // when the user already picked one for this session pre-send.
            applyGroupSessionDefaults(group: group, sessionId: sessionId,
                                      preserveThinkingLevel: preserveThinkingLevel)

            // Fix session model_id to match the actually resolved model (not the hardcoded default)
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

        // Tier 2 — last-used model: walk recent sessions, take the first
        // whose modelId still maps to a usable entry on this device. Skip
        // the freshly-created session we're binding for.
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

        // Tier 3 — latest provider + latest text-output model.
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

    /// [T-newchat-default-model-fallback-ios] Tier-2 helper: scan the most
    /// recent sessions and return the first ModelEntry on this device that
    /// matches one of their stored `modelId`s and is currently usable
    /// (enabled instance + credential + not hidden).
    ///
    /// Scans up to 20 sessions — far past the typical "last 1-2" the
    /// fallback usually finds, but cheap and bounded for the edge case
    /// where the few most-recent sessions all used a model the user has
    /// since removed.
    static func resolveLastUsedEntry(excludingSessionId: String, store: ProviderConfigStore) async -> ModelEntry? {
        // [T-child-session-leak] Agent child sessions run on whatever tier the
        // parent chose for them (often the Sub group); they are not a signal
        // for "the model the user last picked".
        let recents = await ChatStore.shared.listSessions().filter { !$0.isChild }
        let scanLimit = 20
        var scanned = 0
        for session in recents {
            if scanned >= scanLimit { break }
            if session.id == excludingSessionId { continue }
            let mid = session.modelId
            scanned += 1
            // Find ALL entries on this device matching the recorded modelId,
            // then prefer one whose instance is currently usable.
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
            // Match existed but isn't usable on this device — keep scanning
            // earlier sessions rather than binding to a disabled provider.
            logger.info("[NewSessionDefault] last-used scan: sourceSession=\(session.id.prefix(8)) modelId=\(mid) matched \(candidates.count) entries but none usable (instance disabled or no credential) — continuing scan")
        }
        logger.info("[NewSessionDefault] last-used scan: exhausted (scanned=\(scanned)/\(recents.count)) — no usable match")
        return nil
    }

    /// [T-newchat-default-model-fallback-ios] Tier-3 helper: pick the newest
    /// enabled+credentialed provider instance and within it the newest
    /// non-hidden text-output model entry.
    ///
    /// "Newest" = last position in the in-memory array (instances/entries
    /// are appended on add, so the tail is the most recent addition).
    /// Text-output is determined by `modalityOverride`: an entry is treated
    /// as text-capable unless its modalityOverride is explicitly one of the
    /// pure non-text output modalities (imageOutput / audioOutput /
    /// videoOutput) — same logic as the picker's `nonTextOutputLabel`. A
    /// nil modalityOverride is assumed text-capable, matching the picker.
    static func resolveLatestProviderTextEntry(store: ProviderConfigStore) -> ModelEntry? {
        // Walk providers newest-first.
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

    /// [T-newchat-default-model-fallback-ios] True when `model` produces text
    /// output — i.e. NOT a pure image / audio / video generation model. Used
    /// by the tier-3 fallback to exclude `gpt-image-2`, TTS models, etc.
    /// from auto-selection on a fresh install. nil modalityOverride = assume
    /// text (most models don't override, and historically text-output is the
    /// default for chat models).
    static func isTextOutputModel(_ model: LLMModel) -> Bool {
        guard let modality = model.modalityOverride else { return true }
        if modality.contains(.imageOutput) { return false }
        if modality.contains(.audioOutput) { return false }
        if modality.contains(.videoOutput) { return false }
        return true
    }

    /// Apply a ModelGroup's session defaults (thinking level) to the given session.
    /// The group's context limit is no longer mirrored here — effectiveContextWindow
    /// reads it live from the bound group on every capacity check, so it stays
    /// current when the group (or the model's context window) is edited mid-session.
    /// - Parameter preserveThinkingLevel: when true, the caller has already
    ///   written a user-chosen thinking level for this session, so don't seed
    ///   the group default over it. [T-first-msg-thinking-level-clobber]
    func applyGroupSessionDefaults(group: ModelGroup, sessionId: String,
                                           preserveThinkingLevel: Bool = false) {
        let store = ProviderConfigStore.shared
        // Apply default thinking level (unless the user set one pre-send).
        if !preserveThinkingLevel, let thinkLevel = group.defaultThinkingLevel {
            var cfg = store.inferenceConfig(for: sessionId) ?? SessionInferenceConfig()
            cfg.thinkingLevel = thinkLevel
            store.setInferenceConfig(cfg, for: sessionId)
        }
    }

}
