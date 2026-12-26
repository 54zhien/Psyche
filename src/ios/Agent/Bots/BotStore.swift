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
        get { thinkingLevelOverrideRaw.flatMap(ThinkingLevel.parse) }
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
    @Published private(set) var bots: [BotProfile] = [] {
        didSet {
            // Profiles are read for every visible avatar and room member.
            // Rebuild once per roster change instead of scanning per render.
            botIndices = Dictionary(bots.indices.map { (bots[$0].id, $0) },
                                    uniquingKeysWith: { first, _ in first })
        }
    }
    private var botIndices: [String: Int] = [:]

    /// True once the first list load (and possible default-Main creation) has
    /// completed. Callers use this to distinguish "no bots" from "not loaded".
    @Published private(set) var hasBootstrapped: Bool = false
    @Published private(set) var needsMainBotAccessChoice = UserDefaults.standard.bool(forKey: BotFirstRunAccess.pendingKey)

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

    /// Load existing Bots. Only actual pre-Bot conversations trigger migration.
    func bootstrapIfNeeded() async {
        guard !hasBootstrapped, !isBootstrapping else { return }
        isBootstrapping = true
        defer { isBootstrapping = false }

        let existing = await ChatStore.shared.listBots()
        if existing.isEmpty, await ChatStore.shared.isBotRosterEmpty() != true {
            lastPersistenceError = AppLocalized("Unable to read Bots from local database. Changes may not persist after restart.")
            return
        }
        guard await migrateLegacyOrphanSessions() else { return }
        let loaded = await ChatStore.shared.listBots()
        if loaded.isEmpty, await ChatStore.shared.isBotRosterEmpty() != true {
            lastPersistenceError = AppLocalized("Unable to read Bots from local database. Changes may not persist after restart.")
            return
        }
        bots = loaded
        hasBootstrapped = true
        lastPersistenceError = nil
        botLog.info("[BotStore] bootstrapIfNeeded completed: bots.count=\(bots.count)")
        NotificationCenter.default.post(name: .botsDidChange, object: self)
    }

    /// Upgrade only legacy conversations, optionally limited to rows actually
    /// written by a backup import. An empty installation stays empty.
    @discardableResult
    func migrateLegacyOrphanSessions(only candidates: Set<String>? = nil) async -> Bool {
        guard let ids = await ChatStore.shared.legacyOrphanSessionIDs(among: candidates) else {
            lastPersistenceError = AppLocalized("Unable to read Bots from local database. Changes may not persist after restart.")
            return false
        }
        guard !ids.isEmpty else { return true }

        let legacySoul = SoulStore.load()
        let legacyName = legacySoul?.metadata.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let candidate = BotProfile(
            id: BotProfile.defaultMainId,
            name: legacyName.isEmpty ? "Psyche" : legacyName,
            roleSummary: "Main assistant & coordinator",
            isMain: true,
            isPrivate: false,
            toolPolicy: .default,
            approvalMode: .defaultMode
        )
        guard let main = await ChatStore.shared.ensureLegacyMainBot(candidate, sessionIDs: Set(ids)) else {
            // Another migration may have already attached these rows.
            if let remaining = await ChatStore.shared.legacyOrphanSessionIDs(among: Set(ids)), remaining.isEmpty {
                return true
            }
            lastPersistenceError = AppLocalized("Unable to save Bot data to local database.")
            return false
        }
        if main.created {
            BotDirectoryLayout.ensureDirectories(for: main.bot.id)
            SoulStore.ensureExists(
                for: main.bot.id, defaultName: main.bot.name,
                style: legacySoul?.metadata.style ?? "", lang: legacySoul?.metadata.lang ?? "auto",
                body: legacySoul?.body ?? ""
            )
        }
        let count = await ChatStore.shared.adoptOrphanSessionsIntoMainBot(mainBotId: main.bot.id, only: Set(ids))
        if count < ids.count {
            // Changed ownership is harmless. A remaining row needs a retry.
            guard let remaining = await ChatStore.shared.legacyOrphanSessionIDs(among: Set(ids)),
                  remaining.isEmpty else {
                lastPersistenceError = AppLocalized("Unable to save Bot data to local database.")
                return false
            }
        }
        await reload()
        return true
    }

    /// Clear the pending choice only after the selected profile is durable.
    func confirmMainBotAccess(_ access: BotFirstRunAccess, modelId: String, sessionId: String?,
                              tools: BotToolPolicy) async -> Bool {
        guard needsMainBotAccessChoice, var bot = mainBot else { return false }
        guard ProviderConfigStore.shared.availableEntry(modelId) != nil else { return false }
        bot.approvalMode = access.approvalMode
        bot.modelIdOverride = modelId
        bot.toolPolicy = tools
        await updateBot(bot)
        guard lastPersistenceError == nil, let saved = self.bot(id: bot.id),
              saved.approvalMode == access.approvalMode, saved.modelIdOverride == modelId,
              saved.toolPolicy == tools else { return false }
        if let sessionId, let entry = ProviderConfigStore.shared.availableEntry(modelId) {
            let previous = ProviderConfigStore.shared.binding(for: sessionId)
            ProviderConfigStore.shared.setBinding(SessionModelBinding(
                sessionId: sessionId, primarySource: entry.sessionSource,
                subModelSource: previous?.subModelSource, inheritsPrimary: true
            ), for: sessionId)
        }
        UserDefaults.standard.removeObject(forKey: BotFirstRunAccess.pendingKey)
        needsMainBotAccessChoice = false
        return true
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
        botIndices[id].map { bots[$0] }
    }

    var mainBot: BotProfile? {
        bots.first(where: { $0.isMain })
            ?? bots.first(where: { $0.id == BotProfile.defaultMainId })
    }

    // MARK: - Mutations

    @discardableResult
    func createBot(
        name: String,
        flatColor: String? = nil,
        roleSummary: String = "",
        isPrivate: Bool = false,
        flatShape: BotAvatarShape = .nephele,
        flatExpression: BotAvatarExpression = .curious,
        modelIdOverride: String? = nil,
        thinkingLevelOverride: ThinkingLevel? = nil,
        toolPolicy: BotToolPolicy = .default,
        approvalMode: BotApprovalMode = .defaultMode,
        autoApproveRules: BotAutoApproveRules = .default,
        alwaysAllow: [String] = [],
        soulStyle: String = "",
        soulLang: String = "auto",
        soulBody: String = ""
    ) async -> BotProfile? {
        guard hasBootstrapped, BotCreationRules.canSave(
            isNew: true, selectedID: modelIdOverride, availableIDs: ProviderConfigStore.shared.chatEntries.map(\.id)
        ) else { return nil }
        let first = bots.isEmpty
        guard !first || !isPrivate else { return nil }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let bot = BotProfile(
            id: first ? BotProfile.defaultMainId : UUID().uuidString,
            name: trimmedName.isEmpty ? "Bot" : trimmedName,
            flatColor: flatColor,
            roleSummary: roleSummary,
            isMain: first,
            isPrivate: isPrivate,
            flatShape: flatShape,
            flatExpression: flatExpression,
            modelIdOverride: modelIdOverride,
            thinkingLevelOverrideRaw: thinkingLevelOverride?.rawValue,
            toolPolicy: toolPolicy,
            approvalMode: approvalMode,
            autoApproveRules: autoApproveRules,
            alwaysAllow: alwaysAllow
        )

        guard await ChatStore.shared.insertNewBot(bot) else {
            await reload()
            lastPersistenceError = AppLocalized("Unable to save Bot data to local database.")
            return nil
        }
        BotDirectoryLayout.ensureDirectories(for: bot.id)
        SoulStore.ensureExists(
            for: bot.id,
            defaultName: bot.name,
            style: soulStyle,
            lang: soulLang,
            body: soulBody
        )
        let fetched = await ChatStore.shared.listBots()
        if fetched.contains(where: { $0.id == bot.id }) {
            bots = fetched
            lastPersistenceError = nil
        } else {
            if !bots.contains(where: { $0.id == bot.id }) { bots.append(bot) }
            lastPersistenceError = AppLocalized("Unable to read Bots from local database. Changes may not persist after restart.")
        }
        hasBootstrapped = true
        botLog.info("[BotStore] createBot id=\(bot.id) name=\(bot.name) bots.count=\(bots.count)")
        NotificationCenter.default.post(name: .botsDidChange, object: self)
        return bot
    }

    /// Persist a profile edit, optionally alongside a personality file. The
    /// session already open for this Bot keeps its filesystem binding in sync.
    func updateBot(_ bot: BotProfile, soulFile: SoulFile? = nil) async {
        let previous = self.bot(id: bot.id)
        var updated = bot
        updated.updatedAt = Date()

        guard await ChatStore.shared.upsertBot(updated) else {
            lastPersistenceError = AppLocalized("Unable to save Bot data to local database.")
            return
        }
        if let previous, previous.modelIdOverride != updated.modelIdOverride ||
            previous.thinkingLevelOverride != updated.thinkingLevelOverride {
            let sessions = await ChatStore.shared.listBotSegments(botId: updated.id)
            ProviderConfigStore.shared.markInheritedSelections(
                sessionIds: sessions.filter { !$0.isArchivedBotSegment && ($0.source == "bot" || $0.source == "room") }.map(\.id),
                oldModelId: previous.modelIdOverride,
                oldLevel: previous.thinkingLevelOverride
            )
        }
        var soulError: String?
        if let soulFile {
            do { try SoulStore.save(soulFile, botId: updated.id) }
            catch { soulError = error.localizedDescription }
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
        if let soulError { lastPersistenceError = soulError }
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

    /// Session rows use the wire model ID. Bindings retain the provider identity.
    func resolvedDefaultModelId(for bot: BotProfile) -> String {
        let result = ProviderConfigStore.shared.chatModel(sessionId: nil, botModelId: bot.modelIdOverride)
        return (try? result.get().model.id) ?? "unknown"
    }

    // MARK: - Bot sessions

    /// Return the Bot's current open segment, creating Part 1 when it has none.
    func openOrCreateActiveSession(for botId: String) async -> ChatSession? {
        if bot(id: botId) == nil {
            await reload()
        }
        guard let profile = bot(id: botId) else { return nil }

        BotDirectoryLayout.ensureDirectories(for: profile.id)
        guard let session = await ChatStore.shared.ensureActiveSession(
            forBot: profile.id,
            defaultModelId: resolvedDefaultModelId(for: profile),
            title: profile.name
        ) else {
            lastPersistenceError = AppLocalized("Unable to save Bot data to local database.")
            return nil
        }
        PsycheFsRouter.shared.registerBotBinding(
            sessionId: session.id,
            botId: profile.id,
            isPrivate: profile.isPrivate
        )
        // Pick up the activeSessionId ChatStore just wrote.
        if profile.activeSessionId != session.id { await reload() }
        return session
    }

    /// Start the next continuous segment (Part N+1) for a Bot.
    func startNewSegment(for botId: String) async -> ChatSession? {
        guard let profile = bot(id: botId) else { return nil }

        guard let session = await ChatStore.shared.createBotSegment(
            botId: profile.id,
            modelId: resolvedDefaultModelId(for: profile),
            title: profile.name
        ) else {
            lastPersistenceError = AppLocalized("Unable to save Bot data to local database.")
            return nil
        }
        PsycheFsRouter.shared.registerBotBinding(
            sessionId: session.id,
            botId: profile.id,
            isPrivate: profile.isPrivate
        )
        await reload()
        return session
    }

    func listSegments(for botId: String) async -> [ChatSession] {
        await ChatStore.shared.listBotSegments(botId: botId).filter { $0.source == "bot" }
    }
}
