//
//  BotStore.swift
//  Psyche - bot roster manager (Agent/Bots)
//
//  The app-level owner of the Bot list. ChatStore remains the SQLite authority
//  for rows; BotStore mirrors them into an ObservableObject, bootstraps the
//  default Main Bot on first run, and owns the filesystem/soul setup that must
//  happen alongside a profile write.
//
//  `BotModels.swift` stays Foundation-only, so the `ThinkingLevel` bridge lives
//  here, next to the manager that consumes it.
//

import Combine
import Foundation

extension BotProfile {
    /// Typed view of `thinkingLevelOverrideRaw`. The raw string is what gets
    /// persisted; `ThinkingLevel` lives in Providers/LLMTypes and must not leak
    /// into BotModels.
    var thinkingLevelOverride: ThinkingLevel? {
        get { thinkingLevelOverrideRaw.flatMap(ThinkingLevel.init(rawValue:)) }
        set { thinkingLevelOverrideRaw = newValue?.rawValue }
    }
}

extension Notification.Name {
    /// Posted after `bots` has been refreshed from ChatStore (bootstrap,
    /// reload, create, update, pin, delete).
    static let botsDidChange = Notification.Name("PsycheBotsDidChange")
}

private let botLog = AppLogger(category: "Bots")

@MainActor
final class BotStore: ObservableObject {
    static let shared = BotStore()

    /// Main Bot first, then pinned, then most recently updated — the order
    /// ChatStore.listBots() returns.
    @Published private(set) var bots: [BotProfile] = []

    /// True once the first list load (and possible default-Main creation) has
    /// completed. Callers use this to distinguish "no bots" from "not loaded".
    @Published private(set) var hasBootstrapped: Bool = false

    /// Surfaced on Home when a SQLite Bot read/write fails so persistence
    /// regressions are never silently masked by in-memory state.
    @Published private(set) var lastPersistenceError: String? = nil

    /// Re-entrancy guard: bootstrap awaits ChatStore, so a second caller can
    /// arrive while the first is suspended.
    private var isBootstrapping = false

    private init() {}

    func clearPersistenceError() {
        lastPersistenceError = nil
    }

    // MARK: - Bootstrap / reload

    /// Load the roster, seeding the permanent Main Bot on a fresh install.
    /// The legacy global SOUL.md is read only — it is copied into the Main
    /// Bot's own SOUL.md and never modified.
    func bootstrapIfNeeded() async {
        guard !hasBootstrapped, !isBootstrapping else { return }
        isBootstrapping = true
        defer { isBootstrapping = false }

        let existing = await ChatStore.shared.listBots()
        var seededMainBot: BotProfile?
        var persisted = true
        if existing.isEmpty {
            let legacySoul = SoulStore.load()
            let legacyName = legacySoul?.metadata.name
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let defaultName = legacyName.isEmpty ? "Psyche" : legacyName

            let mainBot = BotProfile(
                id: BotProfile.defaultMainId,
                name: defaultName,
                icon: legacySoul?.metadata.icon ?? "",
                roleSummary: "Main assistant & coordinator",
                isMain: true,
                isPrivate: false,
                executionTarget: .localIOS,
                toolPolicy: .default
            )
            seededMainBot = mainBot

            BotDirectoryLayout.ensureDirectories(for: mainBot.id)
            SoulStore.ensureExists(
                for: mainBot.id,
                defaultName: mainBot.name,
                icon: mainBot.icon,
                style: legacySoul?.metadata.style ?? "",
                lang: legacySoul?.metadata.lang ?? "auto",
                body: legacySoul?.body ?? ""
            )
            persisted = await ChatStore.shared.upsertBot(mainBot)
            if !persisted {
                lastPersistenceError = AppLocalized("Unable to save Bot data to local database.")
                botLog.error("[BotStore] bootstrapIfNeeded: upsertBot failed for Main Bot")
            }

            // Seed Part 1 and a single non-duplicating intro assistant message
            // on first-time Main Bot creation (mirrors OpenMausBot default-bot.ts).
            let mainSession = await ChatStore.shared.ensureActiveSession(
                forBot: mainBot.id,
                defaultModelId: resolvedDefaultModelId(for: mainBot),
                title: mainBot.name
            )
            PsycheFsRouter.shared.registerBotBinding(
                sessionId: mainSession.id,
                botId: mainBot.id,
                isPrivate: mainBot.isPrivate
            )
            let existingMessages = await ChatStore.shared.loadMessages(sessionId: mainSession.id)
            if existingMessages.isEmpty {
                let introMessage = RawMessage(
                    id: UUID().uuidString,
                    sessionId: mainSession.id,
                    role: .assistant,
                    parts: [.text(BotMainThread.defaultBotIntroText(name: mainBot.name, isMain: true))],
                    createdAt: Date()
                )
                await ChatStore.shared.appendMessage(introMessage)
            }
        }

        _ = await ChatStore.shared.adoptOrphanSessionsIntoMainBot(mainBotId: BotProfile.defaultMainId)

        var loaded = await ChatStore.shared.listBots()
        if loaded.isEmpty {
            let fallbackMain = seededMainBot ?? existing.first ?? BotProfile(
                id: BotProfile.defaultMainId,
                name: "Psyche",
                icon: "",
                roleSummary: "Main assistant & coordinator",
                isMain: true,
                isPrivate: false,
                executionTarget: .localIOS,
                toolPolicy: .default
            )
            if persisted {
                lastPersistenceError = AppLocalized("Unable to read Bots from local database. Changes may not persist after restart.")
            }
            botLog.error("[BotStore] bootstrapIfNeeded: listBots() returned 0 rows after upsert; seeding Main Bot in memory")
            loaded = [fallbackMain]
        } else if persisted {
            lastPersistenceError = nil
        }
        bots = loaded
        hasBootstrapped = true
        botLog.info("[BotStore] bootstrapIfNeeded completed: bots.count=\(bots.count)")
        NotificationCenter.default.post(name: .botsDidChange, object: self)
    }

    /// Re-read the roster after any mutation, including one made by another
    /// surface (sidebar, CLI, sync).
    func reload() async {
        let fetched = await ChatStore.shared.listBots()
        if fetched.isEmpty && !bots.isEmpty {
            lastPersistenceError = AppLocalized("Local Bot database returned empty unexpectedly.")
            botLog.error("[BotStore] reload returned 0 rows while \(bots.count) bots exist in memory; keeping in-memory roster")
        } else {
            bots = fetched
            if !fetched.isEmpty {
                lastPersistenceError = nil
            }
        }
        botLog.info("[BotStore] reload: bots.count=\(bots.count)")
        NotificationCenter.default.post(name: .botsDidChange, object: self)
    }

    /// Re-run bootstrap if the in-memory roster is empty (e.g., DB reopened or
    /// recovered after a protected-data / unlock race).
    func rebootstrapIfEmpty() async {
        guard bots.isEmpty else { return }
        hasBootstrapped = false
        await bootstrapIfNeeded()
    }

    // MARK: - Lookups

    func bot(id: String) -> BotProfile? {
        bots.first { $0.id == id }
    }

    var mainBot: BotProfile? {
        bots.first(where: { $0.isMain })
            ?? bots.first(where: { $0.id == BotProfile.defaultMainId })
    }

    // MARK: - Mutations

    @discardableResult
    func createBot(
        name: String,
        icon: String = "",
        accentHex: String? = nil,
        roleSummary: String = "",
        isPrivate: Bool = false,
        executionTarget: BotExecutionTarget = .localIOS,
        modelGroupId: String? = nil,
        modelIdOverride: String? = nil,
        thinkingLevelOverride: ThinkingLevel? = nil,
        toolPolicy: BotToolPolicy = .default,
        soulStyle: String = "",
        soulLang: String = "auto",
        soulBody: String = ""
    ) async -> BotProfile {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let bot = BotProfile(
            name: trimmedName.isEmpty ? "Bot" : trimmedName,
            icon: icon,
            accentHex: accentHex,
            roleSummary: roleSummary,
            isPrivate: isPrivate,
            executionTarget: executionTarget,
            modelGroupId: modelGroupId,
            modelIdOverride: modelIdOverride,
            thinkingLevelOverrideRaw: thinkingLevelOverride?.rawValue,
            toolPolicy: toolPolicy
        )

        BotDirectoryLayout.ensureDirectories(for: bot.id)
        SoulStore.ensureExists(
            for: bot.id,
            defaultName: bot.name,
            icon: bot.icon,
            style: soulStyle,
            lang: soulLang,
            body: soulBody
        )
        let persisted = await ChatStore.shared.upsertBot(bot)
        var merged = bots
        if !merged.contains(where: { $0.id == bot.id }) {
            let insertIndex = merged.firstIndex(where: { !$0.isMain && !$0.isPinned }) ?? merged.endIndex
            merged.insert(bot, at: insertIndex)
            bots = merged
        }
        let fetched = await ChatStore.shared.listBots()
        if !persisted || !fetched.contains(where: { $0.id == bot.id }) {
            lastPersistenceError = AppLocalized("Bot created in memory, but failed to persist to local database.")
            botLog.error("[BotStore] createBot persistence check failed for id=\(bot.id) persisted=\(persisted) fetchedCount=\(fetched.count)")
        } else {
            lastPersistenceError = nil
        }
        if !fetched.isEmpty {
            var next = fetched
            if !next.contains(where: { $0.id == bot.id }) {
                let insertIndex = next.firstIndex(where: { !$0.isMain && !$0.isPinned }) ?? next.endIndex
                next.insert(bot, at: insertIndex)
            }
            bots = next
        }
        hasBootstrapped = true
        botLog.info("[BotStore] createBot id=\(bot.id) name=\(bot.name) bots.count=\(bots.count)")
        NotificationCenter.default.post(name: .botsDidChange, object: self)
        return bot
    }

    /// Persist a profile edit, optionally alongside a personality file. The
    /// session already open for this Bot keeps its filesystem binding in sync.
    func updateBot(_ bot: BotProfile, soulFile: SoulFile? = nil) async {
        var updated = bot
        updated.updatedAt = Date()

        await ChatStore.shared.upsertBot(updated)
        if let soulFile {
            try? SoulStore.save(soulFile, botId: updated.id)
        }
        if let activeSid = updated.activeSessionId {
            PsycheFsRouter.shared.registerBotBinding(
                sessionId: activeSid,
                botId: updated.id,
                isPrivate: updated.isPrivate
            )
        }
        if updated.isPrivate {
            await ChatStore.shared.removeBotFromAllRooms(updated.id)
            await BotRoomStore.shared.reload()
        }
        await reload()
    }

    func togglePin(botId: String) async {
        guard let profile = bot(id: botId) else { return }
        await ChatStore.shared.setBotPinned(botId, pinnedAt: profile.isPinned ? nil : Date())
        await reload()
    }

    /// Delete a Bot and (by default) its segment sessions. The Main Bot is
    /// permanent; ChatStore enforces the same rule, this guard avoids the
    /// filesystem/VM work for a request that cannot succeed.
    func deleteBot(id: String, deleteSessions: Bool = true) async {
        guard id != BotProfile.defaultMainId, bot(id: id)?.isMain != true else { return }

        if deleteSessions {
            let segments = await ChatStore.shared.listBotSegments(botId: id)
            for segment in segments {
                ViewModelCache.shared.remove(sessionId: segment.id)
            }
        }

        await ChatStore.shared.deleteBot(id, deleteSessions: deleteSessions)
        await ChatStore.shared.removeBotFromAllRooms(id)
        await BotRoomStore.shared.reload()
        if deleteSessions {
            BotDirectoryLayout.removeDirectories(for: id)
        }
        await reload()
    }

    // MARK: - Model resolution

    /// The model id a new Bot session should be created with:
    /// explicit per-Bot override → first usable member of the Bot's group →
    /// first agent-loop entry → "unknown".
    ///
    /// Group membership is `ModelGroup.memberEntryIds`; an entry counts as
    /// usable only when it exists, is visible, and its provider instance is
    /// enabled with a credential — the same rule ModelGroupRouter applies.
    func resolvedDefaultModelId(for bot: BotProfile) -> String {
        if let override = bot.modelIdOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }

        let store = ProviderConfigStore.shared
        if let groupId = bot.modelGroupId, let group = store.group(for: groupId) {
            for entryId in group.memberEntryIds {
                guard let entry = store.entry(for: entryId), !entry.isHidden else { continue }
                guard let instance = store.instance(for: entry.providerInstanceId),
                      instance.isEnabled,
                      instance.hasAnyCredential else { continue }
                return entry.model.id
            }
        }

        return store.resolvedAgentLoopEntries.first?.model.id ?? "unknown"
    }

    // MARK: - Bot sessions

    /// Resolve a Bot's deterministic main thread ID from its stored segments.
    func resolvedMainThreadId(for botId: String, segments: [ChatSession]) -> String? {
        let candidates = segments.map { s in
            BotThreadCandidate(
                threadId: s.id,
                createdAt: s.createdAt.timeIntervalSince1970,
                archivedAt: s.isArchivedBotSegment ? s.updatedAt.timeIntervalSince1970 : nil,
                routineRunId: (s.source == "scheduled" || s.source == "room") ? s.id : nil,
                askedAt: s.lastMessage != nil ? s.updatedAt.timeIntervalSince1970 : nil,
                openedByBot: s.source == "bot-self-thread"
            )
        }
        return BotMainThread.mainThread(candidates, chosenId: bot(id: botId)?.activeSessionId)
    }

    /// Return the Bot's current open segment, creating Part 1 when it has none.
    func openOrCreateActiveSession(for botId: String) async -> ChatSession? {
        if bot(id: botId) == nil {
            await reload()
        }
        guard let profile = bot(id: botId) else { return nil }

        BotDirectoryLayout.ensureDirectories(for: profile.id)
        let segments = await ChatStore.shared.listBotSegments(botId: profile.id)
        if let resolvedId = resolvedMainThreadId(for: profile.id, segments: segments),
           let target = segments.first(where: { $0.id == resolvedId }),
           !target.isArchivedBotSegment {
            if profile.activeSessionId != target.id {
                await ChatStore.shared.updateBotActiveSession(
                    botId: profile.id,
                    sessionId: target.id,
                    updatedAt: target.updatedAt
                )
                await reload()
            }
            PsycheFsRouter.shared.registerBotBinding(
                sessionId: target.id,
                botId: profile.id,
                isPrivate: profile.isPrivate
            )
            return target
        }

        let session = await ChatStore.shared.ensureActiveSession(
            forBot: profile.id,
            defaultModelId: resolvedDefaultModelId(for: profile),
            title: profile.name
        )
        PsycheFsRouter.shared.registerBotBinding(
            sessionId: session.id,
            botId: profile.id,
            isPrivate: profile.isPrivate
        )
        // Pick up the activeSessionId ChatStore just wrote.
        await reload()
        return session
    }

    /// Start the next continuous segment (Part N+1) for a Bot.
    func startNewSegment(for botId: String) async -> ChatSession? {
        guard let profile = bot(id: botId) else { return nil }

        let session = await ChatStore.shared.createBotSegment(
            botId: profile.id,
            modelId: resolvedDefaultModelId(for: profile),
            title: profile.name
        )
        PsycheFsRouter.shared.registerBotBinding(
            sessionId: session.id,
            botId: profile.id,
            isPrivate: profile.isPrivate
        )
        await reload()
        return session
    }

    func listSegments(for botId: String) async -> [ChatSession] {
        await ChatStore.shared.listBotSegments(botId: botId)
    }

    // MARK: - Side Threads (WP-6D)

    /// Create a parallel open side thread under `botId` without archiving Main
    /// or overwriting `activeSessionId`.
    func createSideThread(
        for botId: String,
        title: String? = nil,
        openedByBot: Bool = false
    ) async -> ChatSession? {
        if bot(id: botId) == nil {
            await reload()
        }
        guard let profile = bot(id: botId) else { return nil }

        BotDirectoryLayout.ensureDirectories(for: profile.id)
        let session = await ChatStore.shared.createBotSideThread(
            botId: profile.id,
            modelId: resolvedDefaultModelId(for: profile),
            title: title,
            openedByBot: openedByBot
        )
        PsycheFsRouter.shared.registerBotBinding(
            sessionId: session.id,
            botId: profile.id,
            isPrivate: profile.isPrivate
        )
        await reload()
        return session
    }

    func listThreads(for botId: String, includeArchived: Bool = true) async -> [ChatSession] {
        await ChatStore.shared.listBotThreads(botId: botId, includeArchived: includeArchived)
    }

    @discardableResult
    func archiveThread(sessionId: String, botId: String) async -> Bool {
        let archived = await ChatStore.shared.archiveBotThread(sessionId: sessionId, botId: botId)
        if archived {
            await reload()
        }
        return archived
    }

    func renameThread(sessionId: String, title: String) async {
        await ChatStore.shared.updateSessionTitle(sessionId, title: title, category: nil)
        await reload()
    }
}
