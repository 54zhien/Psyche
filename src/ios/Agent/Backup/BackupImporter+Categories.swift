import Foundation

private let logger = AppLogger(category: "Backup")

/// What was captured before a category was touched, so it can be undone.
struct BackupRollbackSnapshot {
    let category: BackupCategory
    /// live directory → saved copy.
    var directories: [(live: URL, saved: URL)] = []
    /// live file → saved copy, for categories backed by a single file rather than a tree
    /// (provider-config.json).
    var files: [(live: URL, saved: URL)] = []
}

extension BackupImporter {

    // MARK: - File index

    func readFileIndex(at root: URL) -> [BackupFileIndexEntry] {
        let url = root.appendingPathComponent("files.index.jsonl")
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        var out: [BackupFileIndexEntry] = []
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            if let e = try? decoder.decode(BackupFileIndexEntry.self, from: Data(line)) {
                out.append(e)
            }
        }
        return out
    }

    // MARK: - Rollback

    func snapshotForRollback(category: BackupCategory, staging: URL) throws -> BackupRollbackSnapshot {
        var snap = BackupRollbackSnapshot(category: category)
        let fm = FileManager.default

        let liveDirs: [URL]
        switch category {
        case .sharedFiles: liveDirs = [AIChatViewModel.psycheSharedPersistentDir]
        case .memory: liveDirs = [AIChatViewModel.psycheMemoryPersistentDir]
        case .bots: liveDirs = [BotDirectoryLayout.botsRootURL]
        case .mcpServers: liveDirs = [MCPStore.syncFileURL.deletingLastPathComponent()]
        case .providers: liveDirs = []
        case .chats, .skills, .voiceCorrections, .environmentVariables:
            liveDirs = []
        }

        if category == .providers {
            let live = ProviderConfigStore.configFileURLForBackup
            if fm.fileExists(atPath: live.path) {
                let saved = staging.appendingPathComponent("providers-provider-config.json")
                try? fm.removeItem(at: saved)
                try fm.copyItem(at: live, to: saved)
                try? Data(live.path.utf8).write(
                    to: staging.appendingPathComponent(
                        "providers-provider-config.json"
                        + BackupRestoreJournal.fileSnapshotSidecarSuffix),
                    options: .atomic)
                snap.files.append((live: live, saved: saved))
            }
        }

        for live in liveDirs where fm.fileExists(atPath: live.path) {
            let saved = staging.appendingPathComponent(
                "\(category.rawValue)-\(live.lastPathComponent)", isDirectory: true)
            try? fm.removeItem(at: saved)
            try fm.copyItem(at: live, to: saved)
            try? Data(live.path.utf8).write(
                to: saved.appendingPathComponent(".live-path"), options: .atomic)
            snap.directories.append((live: live, saved: saved))
        }
        return snap
    }

    func rollback(_ snapshot: BackupRollbackSnapshot) throws {
        let fm = FileManager.default
        for pair in snapshot.directories {
            try fm.createDirectory(at: pair.live.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try BackupRestoreJournal.atomicReplace(directory: pair.saved, onto: pair.live)
        }
        for pair in snapshot.files {
            _ = try? FileManager.default.replaceItemAt(pair.live, withItemAt: pair.saved)
        }
        if !snapshot.files.isEmpty {
            Task { @MainActor in await ProviderConfigStore.shared.reloadFromDisk() }
        }
        logger.info("[Restore] rolled back \(snapshot.category.rawValue) (\(snapshot.directories.count) dir(s))")
    }

    // MARK: - Dispatch

    func importCategory(_ category: BackupCategory,
                        root: URL,
                        fileIndex: [BackupFileIndexEntry],
                        options: Options) async throws -> CategoryReport {
        switch category {
        case .chats: return try await importChats(root: root, fileIndex: fileIndex, options: options)
        case .sharedFiles: return try importSharedFiles(root: root, fileIndex: fileIndex)
        case .skills: return try await importSkills(root: root, fileIndex: fileIndex)
        case .memory: return try await importMemory(root: root)
        case .bots: return try await importBots(root: root, fileIndex: fileIndex)
        case .providers: return try await importProviders(root: root)
        case .mcpServers: return try await importMCPServers(root: root)
        case .voiceCorrections: return try await importVoiceCorrections(root: root)
        case .environmentVariables:
            return try await importEnvironmentVariables(root: root)
        }
    }

    // MARK: - Chats

    private func importChats(root: URL, fileIndex: [BackupFileIndexEntry],
                             options: Options) async throws -> CategoryReport {
        var report = CategoryReport(category: BackupCategory.chats.rawValue)
        let store = ChatStore.shared
        let dataDir = root.appendingPathComponent("data", isDirectory: true)

        for env in readJSONL(dataDir, base: "folders", as: ChatFolder.self) {
            await store.applyRemoteFolder(env)
        }

        var restoredSessionIds: [String] = []
        struct SessionRecord: Codable {
            let session: ChatSession
            let memoryEnabled: Bool
            let modelBinding: String?
        }
        for rec in readJSONL(dataDir, base: "sessions", as: SessionRecord.self) {
            var session = rec.session
            let sid = session.id
            if let botId = session.botId, await store.getBot(botId) == nil {
                session.botId = nil
                session.segmentIndex = nil
                session.isArchivedSegment = nil
            }
            if await store.isSessionRunning(sid) {
                report.skipped += 1
                continue
            }
            await store.clearRestoreTombstone(sessionId: sid)
            let outcome = await store.restoreSession(session,
                                                     memoryEnabled: rec.memoryEnabled,
                                                     modelBinding: rec.modelBinding)
            switch outcome {
            case .inserted: report.imported += 1; restoredSessionIds.append(sid)
            case .updated: report.updated += 1; restoredSessionIds.append(sid)
            case .skippedLocalNewer: report.skipped += 1; restoredSessionIds.append(sid)
            case .skippedNoParent: report.skipped += 1
            }
        }

        var restoredMessageIds: [String] = []
        for msg in readJSONL(dataDir, base: "messages", as: RawMessage.self) {
            guard let partsJson = encodeParts(msg.parts) else {
                report.unreadable += 1
                continue
            }
            let outcome = await store.restoreMessage(
                id: msg.id, sessionId: msg.sessionId, role: msg.role.rawValue,
                partsJson: partsJson, createdAt: msg.createdAt,
                tokenUsageJson: encodeTokenUsage(msg.tokenUsage), sortOrder: msg.sortOrder,
                reasoningContent: msg.reasoningContent,
                streamInterruptCount: msg.streamInterruptCount,
                updatedAt: msg.createdAt,
                modelId: msg.modelId, modelDisplayName: msg.modelDisplayName,
                providerType: msg.providerType,
                providerInstanceId: msg.providerInstanceId)
            switch outcome {
            case .inserted: report.imported += 1; restoredMessageIds.append(msg.id)
            case .updated: report.updated += 1; restoredMessageIds.append(msg.id)
            case .skippedLocalNewer, .skippedNoParent: report.skipped += 1
            }
        }

        for marker in readJSONL(dataDir, base: "compact_markers", as: CompactMarker.self) {
            switch await store.restoreCompactMarker(marker) {
            case .inserted: report.imported += 1
            case .updated: report.updated += 1
            case .skippedLocalNewer, .skippedNoParent: report.skipped += 1
            }
        }

        let files = try restoreFileTree(
            root: root, fileIndex: fileIndex, category: .chats,
            destinationFor: { path in
                let parts = path.split(separator: "/", maxSplits: 2).map(String.init)
                guard parts.count >= 3, parts[0] == "chats" else { return nil }
                return AIChatViewModel.psychePersistentBase
                    .appendingPathComponent(parts[1], isDirectory: true)
                    .appendingPathComponent(parts[2])
            })
        report.filesWritten = files.written
        report.bytesWritten = files.bytes
        report.missingBlobs = files.missingBlobs

        for sid in restoredSessionIds {
            await store.markDirty(recordType: "Session", recordId: sid)
        }
        for mid in restoredMessageIds {
            await store.markDirty(recordType: "Message", recordId: mid)
        }
        return report
    }

    // MARK: - Bots

    /// Merge Bot profiles (last-writer-wins on `updated_at`) and rebuild each restored Bot's `bots/<id>/`
    /// directory.
    private func importBots(root: URL, fileIndex: [BackupFileIndexEntry]) async throws
        -> CategoryReport {
        var report = CategoryReport(category: BackupCategory.bots.rawValue)
        let store = ChatStore.shared
        let dataDir = root.appendingPathComponent("data", isDirectory: true)

        var restoredIds = Set<String>()
        for rec in readJSONL(dataDir, base: "bots", as: BackupBotRecord.self) {
            guard BotDirectoryLayout.isValidBotId(rec.id) else {
                logger.error("[Restore] REJECTED Bot with unsafe id in package")
                report.unreadable += 1
                continue
            }
            let incoming = rec.makeProfile()

            if let local = await store.getBot(rec.id) {
                if let active = local.activeSessionId, await store.isSessionRunning(active) {
                    report.skipped += 1
                    continue
                }
                let isPlaceholder = local.activeSessionId == nil
                    && abs(local.updatedAt.timeIntervalSince(local.createdAt)) < 1
                guard isPlaceholder || incoming.updatedAt > local.updatedAt else {
                    report.skipped += 1
                    continue
                }
                await store.upsertBot(incoming)
                report.updated += 1
            } else {
                await store.upsertBot(incoming)
                report.imported += 1
            }
            restoredIds.insert(rec.id)
        }

        let wanted = restoredIds
        let files = try restoreFileTree(
            root: root, fileIndex: fileIndex, category: .bots,
            destinationFor: { path in
                let parts = path.split(separator: "/", maxSplits: 2,
                                       omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 3, parts[0] == "bots",
                      !parts[2].isEmpty,
                      wanted.contains(parts[1]),
                      BotDirectoryLayout.isValidBotId(parts[1]) else { return nil }
                guard !parts[2].split(separator: "/").contains("..") else { return nil }
                return BotDirectoryLayout.botRoot(for: parts[1])
                    .appendingPathComponent(parts[2])
            })
        report.filesWritten = files.written
        report.bytesWritten = files.bytes
        report.missingBlobs = files.missingBlobs

        for id in restoredIds {
            BotDirectoryLayout.ensureDirectories(for: id)
            if let bot = await store.getBot(id) {
                await MainActor.run {
                    SoulStore.ensureExists(for: bot.id, defaultName: bot.name,
                                           style: "", lang: "auto", body: "")
                }
            }
        }
        return report
    }

    // MARK: - Shared files

    private func importSharedFiles(root: URL, fileIndex: [BackupFileIndexEntry]) throws
        -> CategoryReport {
        var report = CategoryReport(category: BackupCategory.sharedFiles.rawValue)
        let base = AIChatViewModel.psycheSharedPersistentDir
        let files = try restoreFileTree(
            root: root, fileIndex: fileIndex, category: .sharedFiles,
            destinationFor: { path in
                guard path.hasPrefix("shared/") else { return nil }
                return base.appendingPathComponent(String(path.dropFirst("shared/".count)))
            })
        report.filesWritten = files.written
        report.bytesWritten = files.bytes
        report.missingBlobs = files.missingBlobs
        return report
    }

    // MARK: - Skills

    private func importSkills(root: URL, fileIndex: [BackupFileIndexEntry]) async throws
        -> CategoryReport {
        var report = CategoryReport(category: BackupCategory.skills.rawValue)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)

        struct SkillRecord: Codable {
            let id: String, name: String, description: String, version: String
            let isEnabled: Bool, installedAt: Date, updatedAt: Date, body: String
            let sourceURL: String?
        }
        for rec in readJSONL(dataDir, base: "skills", as: SkillRecord.self) {
            let applied = await MainActor.run {
                SkillStore.shared.importSkillFromSync(
                    skillId: rec.id, content: rec.body, source: .file,
                    isEnabled: rec.isEnabled, installedAt: rec.installedAt,
                    updatedAt: rec.updatedAt, fallbackName: rec.name)
            }
            if applied { report.imported += 1 } else { report.skipped += 1 }
        }

        let files = try restoreFileTree(
            root: root, fileIndex: fileIndex, category: .skills,
            destinationFor: { path in
                let parts = path.split(separator: "/", maxSplits: 2).map(String.init)
                guard parts.count >= 3, parts[0] == "skills" else { return nil }
                return AIChatViewModel.psycheSkillsPersistentDir
                    .appendingPathComponent(parts[1], isDirectory: true)
                    .appendingPathComponent(parts[2])
            })
        report.filesWritten = files.written
        report.bytesWritten = files.bytes
        report.missingBlobs = files.missingBlobs

        if files.written > 0 {
            let restoredSkillIds = Set(fileIndex.lazy
                .filter { $0.category == BackupCategory.skills.rawValue }
                .compactMap { entry -> String? in
                    let parts = entry.path.split(separator: "/", maxSplits: 2).map(String.init)
                    guard parts.count >= 3, parts[0] == "skills" else { return nil }
                    return parts[1]
                })
            var registered = 0
            for skillId in restoredSkillIds.sorted() {
                let hostDir = AIChatViewModel.psycheSkillsPersistentDir
                    .appendingPathComponent(skillId, isDirectory: true)
                guard FileManager.default.fileExists(atPath: hostDir.path) else { continue }
                registered += await ISHExecutionCoordinator.shared.registerFakefsMetadataRecursively(
                    for: hostDir,
                    linuxPrefix: "\(AIChatViewModel.psycheSkillsLinuxDir)/\(skillId)")
            }
            logger.info("[Backup] skills: registered \(registered) meta.db entries for \(restoredSkillIds.count) restored skill dir(s)")
        }
        return report
    }

    // MARK: - Memory & Soul

    private func importMemory(root: URL) async throws -> CategoryReport {
        var report = CategoryReport(category: BackupCategory.memory.rawValue)
        let fm = FileManager.default
        let src = root.appendingPathComponent("data/memory", isDirectory: true)
        guard fm.fileExists(atPath: src.path) else { return report }
        let dst = AIChatViewModel.psycheMemoryPersistentDir
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)

        for name in (try? fm.contentsOfDirectory(atPath: src.path)) ?? []
        where name.hasSuffix(".md") {
            let from = src.appendingPathComponent(name)
            let to = dst.appendingPathComponent(name)

            if let localData = try? Data(contentsOf: to),
               let pkgData = try? Data(contentsOf: from),
               localData == pkgData {
                report.skipped += 1
                continue
            }
            try? fm.removeItem(at: to)
            do {
                try fm.copyItem(at: from, to: to)
                report.imported += 1
            } catch {
                report.unreadable += 1
            }
        }

        await MainActor.run { SoulStore.refreshCache() }
        return report
    }

    // MARK: - Providers

    private func importProviders(root: URL) async throws -> CategoryReport {
        var report = CategoryReport(category: BackupCategory.providers.rawValue)
        let url = root.appendingPathComponent("data/provider_config.json")
        guard let data = try? Data(contentsOf: url) else { return report }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let config = try? decoder.decode(ProviderConfig.self, from: data) else {
            report.unreadable += 1
            return report
        }
        let merged = await MainActor.run { Self.disambiguateGroupNames(config) }

        let before = await MainActor.run { ProviderConfigStore.shared.config.instances.count }
        let groupsBefore = await MainActor.run { Set(ProviderConfigStore.shared.config.modelGroups.map(\.id)) }
        if #available(iOS 17.0, *) {
            await CloudSyncEngine.mergeProviderConfigForRestore(merged)
        } else {
            await MainActor.run { Self.mergeProviderConfigFallback(merged) }
        }
        let after = await MainActor.run { ProviderConfigStore.shared.config.instances.count }
        let groupsRestored = await MainActor.run {
            Set(ProviderConfigStore.shared.config.modelGroups.map(\.id)).subtracting(groupsBefore).count
        }

        report.imported = max(0, after - before)
        report.skipped = max(0, config.instances.count - report.imported)
        report.imported += groupsRestored

        let rules = readJSONL(root.appendingPathComponent("data", isDirectory: true),
                              base: "thinking_rules", as: BackupThinkingRuleRecord.self)
        if !rules.isEmpty {
            let outcome = await Self.importThinkingRules(rules)
            report.imported += outcome.written
            report.skipped += outcome.skipped
        }

        let agents = readJSONL(root.appendingPathComponent("data", isDirectory: true),
                               base: "sub_agents", as: BackupSubAgentRecord.self)
        if !agents.isEmpty {
            let outcome = await Self.importSubAgents(agents)
            report.imported += outcome.written
            report.skipped += outcome.skipped
        }

        if let creds = await MainActor.run(body: { BackupSecretsImporter.restore(from: root) }) {
            report.credentialsRestored = creds.providersRestored
            report.credentialsKept = creds.providersSkippedExisting
                + creds.envVarsSkippedExisting + creds.mcpOAuthSkippedExisting
        }
        return report
    }

    /// Merge restored sub agents into SubAgentStore.
    @MainActor
    private static func importSubAgents(
        _ agents: [BackupSubAgentRecord]
    ) async -> (written: Int, skipped: Int) {
        let store = SubAgentStore.shared
        let before = store.subAgents
        let incoming = agents.map { r in
            SubAgentDefinition(
                id: r.id,
                name: r.name,
                description: r.subAgentDescription,
                instructions: r.instructions,
                modelGroupId: r.modelGroupId,
                thinkingLevelOverride: r.thinkingLevelOverride
                    .flatMap { ThinkingLevel.parse($0) },
                isBuiltIn: false,
                sortOrder: r.sortOrder,
                updatedAt: r.updatedAt
            )
        }
        let merged = SubAgentRoster.merge(local: before, remote: incoming) {
            logger.info("[Restore] sub agents: \($0)")
        }
        let beforeIds = Set(before.map(\.id))
        let written = merged.filter { !beforeIds.contains($0.id) }.count
        let skipped = max(0, agents.count - written)
        if merged != before {
            store.applyMergedFromSync(merged)
            store.markAllDirty()
        }
        logger.info("[Restore] sub agents: \(written) applied, \(skipped) skipped (local newer or unchanged)")
        return (written, skipped)
    }

    /// Merge restored thinking rules into the provider DB.
    @MainActor
    private static func importThinkingRules(
        _ rules: [BackupThinkingRuleRecord]
    ) async -> (written: Int, skipped: Int) {
        guard let db = ProviderConfigStore.shared.db else { return (0, 0) }
        var written = 0
        var skipped = 0
        for r in rules {
            let applied = await db.upsertThinkingRuleFromInbound(
                id: r.id,
                instanceId: r.instanceId,
                sortOrder: r.sortOrder,
                scopeKind: r.scopeKind,
                scopePattern: r.scopePattern,
                wireFormatJson: r.wireFormatJson,
                echoField: r.echoField,
                echoTiming: r.echoTiming,
                label: r.label,
                createdAt: r.createdAt.timeIntervalSince1970,
                updatedAt: r.updatedAt.timeIntervalSince1970
            )
            if applied { written += 1 } else { skipped += 1 }
        }
        await ProviderConfigStore.shared.reloadThinkingRuleCache()
        logger.info("[Restore] thinking rules: \(written) applied, \(skipped) skipped (local newer or unchanged)")
        return (written, skipped)
    }

    /// Union-by-id provider merge for iOS 16, where `CloudSyncEngine` (iOS 17+, CloudKit-backed) is
    /// unavailable.
    @MainActor
    static func disambiguateGroupNames(_ remote: ProviderConfig) -> ProviderConfig {
        let local = ProviderConfigStore.shared.config
        let localIds = Set(local.modelGroups.map(\.id))
        var takenNames = Set(local.modelGroups.map(\.name))
        guard !takenNames.isEmpty else { return remote }

        var copy = remote
        var renamed = 0
        for i in copy.modelGroups.indices {
            let group = copy.modelGroups[i]
            guard !localIds.contains(group.id) else { continue }
            guard takenNames.contains(group.name) else {
                takenNames.insert(group.name)
                continue
            }
            let base = AppLocalized("\(group.name) (from backup)")
            var candidate = base
            var n = 2
            while takenNames.contains(candidate) {
                candidate = "\(base) \(n)"
                n += 1
            }
            copy.modelGroups[i].name = candidate
            takenNames.insert(candidate)
            renamed += 1
        }
        if renamed > 0 {
            logger.info("[Restore] renamed \(renamed) model group(s) whose names collided with local ones")
        }
        return copy
    }

    /// model-entry overlay or tombstone reconciliation - those matter for device-to-device convergence, not
    /// for "put my backup back" - but it must never delete, which is the property that was broken.
    @MainActor
    static func mergeProviderConfigFallback(_ remote: ProviderConfig) {
        let store = ProviderConfigStore.shared
        var local = store.config

        var instanceIds = Set(local.instances.map(\.id))
        var orderedInstances: [ProviderInstance] = []
        var placedInstances = Set<String>()
        for ri in remote.instances {
            if let existing = local.instances.first(where: { $0.id == ri.id }) {
                orderedInstances.append(existing)
            } else {
                orderedInstances.append(ri)
                instanceIds.insert(ri.id)
            }
            placedInstances.insert(ri.id)
        }
        for li in local.instances where !placedInstances.contains(li.id) {
            orderedInstances.append(li)
        }
        local.instances = orderedInstances
        var entryIds = Set(local.modelEntries.map(\.id))
        for entry in remote.modelEntries where !entryIds.contains(entry.id) {
            local.modelEntries.append(entry)
            entryIds.insert(entry.id)
        }
        var orderedGroups: [ModelGroup] = []
        var placedGroups = Set<String>()
        for rg in remote.modelGroups {
            if let existing = local.modelGroups.first(where: { $0.id == rg.id }) {
                orderedGroups.append(existing)
            } else {
                orderedGroups.append(rg)
            }
            placedGroups.insert(rg.id)
        }
        for lg in local.modelGroups where !placedGroups.contains(lg.id) {
            orderedGroups.append(lg)
        }
        local.modelGroups = orderedGroups
        local.agentLoopModelEntryIds = Array(
            Set(local.agentLoopModelEntryIds).union(remote.agentLoopModelEntryIds))
        local.agentLoopGroupIds = Array(
            Set(local.agentLoopGroupIds).union(remote.agentLoopGroupIds))

        local.deletedInstances = ProviderConfigTombstone.survivingRestore(
            local.deletedInstances, restoring: Set(remote.instances.map(\.id)))
        local.deletedModelEntries = ProviderConfigTombstone.survivingRestore(
            local.deletedModelEntries, restoring: Set(remote.modelEntries.map(\.id)))
        local.deletedModelGroups = ProviderConfigTombstone.survivingRestore(
            local.deletedModelGroups, restoring: Set(remote.modelGroups.map(\.id)))

        store.applyConfig(local, orderReason: "restore-merge")
        logger.info("[Restore] provider merge (iOS16 path): instances=\(local.instances.count) entries=\(local.modelEntries.count) groups=\(local.modelGroups.count)")
    }

    // MARK: - MCP servers

    private func importMCPServers(root: URL) async throws -> CategoryReport {
        var report = CategoryReport(category: BackupCategory.mcpServers.rawValue)
        let src = root.appendingPathComponent("data/mcp_servers.json")
        guard FileManager.default.fileExists(atPath: src.path) else { return report }
        let dst = MCPStore.syncFileURL
        try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dst)
        try FileManager.default.copyItem(at: src, to: dst)
        await MainActor.run { MCPStore.shared.scanExternalChanges() }
        report.imported = 1
        return report
    }

    // MARK: - Environment variables

    /// MERGE, never replace.
    private func importEnvironmentVariables(root: URL) async throws -> CategoryReport {
        var report = CategoryReport(category: BackupCategory.environmentVariables.rawValue)
        let src = root.appendingPathComponent("data/env_vars.json")
        guard FileManager.default.fileExists(atPath: src.path) else { return report }

        let data = try Data(contentsOf: src)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let incoming = try decoder.decode([EnvVarBackupEntry].self, from: data)

        await MainActor.run { _ = BackupSecretsImporter.restoreEnvVarValues(from: root) }

        let (importedCount, skippedCount) = await MainActor.run { () -> (imported: Int, skipped: Int) in
            var imported = 0
            var skipped = 0
            let store = EnvVarStore.shared
            let existing = Set(store.entries.map(\.key))
            for entry in incoming {
                guard !existing.contains(entry.key) else {
                    skipped += 1
                    continue
                }
                let value = EnvVarStore.loadValueSync(forKey: entry.key) ?? ""
                store.add(key: entry.key, value: value, note: entry.note)
                if !entry.enabled,
                   let created = store.entries.first(where: { $0.key == entry.key.uppercased() }) {
                    store.setEnabled(id: created.id, false)
                }
                imported += 1
            }
            return (imported, skipped)
        }
        report.imported += importedCount
        report.skipped += skippedCount
        return report
    }

    // MARK: - Voice corrections

    private func importVoiceCorrections(root: URL) async throws -> CategoryReport {
        var report = CategoryReport(category: BackupCategory.voiceCorrections.rawValue)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        guard let db = VoiceCorrectionDB.shared else {
            report.failed = "voice-correction DB unavailable"
            return report
        }

        struct ConfusionRecord: Codable {
            let id: String, phoneticKey: String, variants: [String], correctedTerm: String
            let locale: String, frequency: Int, negativeFeedbackCount: Int
            let confidence: Double, lastSeen: Double, source: String
        }
        struct VocabularyRecord: Codable {
            let id: String, term: String, phoneticKey: String, locale: String
            let posTag: String?, frequency: Int, distinctDays: Int
            let backgroundRank: Int?, lastSeen: Double, source: String
        }

        for rec in readJSONL(dataDir, base: "voice_correction", as: ConfusionRecord.self)
        where !rec.correctedTerm.isEmpty {
            await db.upsertConfusion(
                phoneticKey: rec.phoneticKey,
                originalVariant: rec.variants.first ?? rec.correctedTerm,
                correctedTerm: rec.correctedTerm, locale: rec.locale,
                contextSample: nil, asrProvider: "restore", source: rec.source)
            report.imported += 1
        }
        for rec in readJSONL(dataDir, base: "voice_correction", as: VocabularyRecord.self)
        where !rec.term.isEmpty {
            await db.upsertVocabulary(
                term: rec.term, phoneticKey: rec.phoneticKey, locale: rec.locale,
                posTag: rec.posTag, backgroundRank: rec.backgroundRank,
                occurrences: max(rec.frequency, 1),
                day: Self.dayKey(from: rec.lastSeen))
            report.imported += 1
        }
        return report
    }

    private static func dayKey(from epoch: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date(timeIntervalSince1970: epoch))
    }

    // MARK: - Shared helpers

    /// The directory a category's restored files must stay inside.
    func containmentRoot(for category: BackupCategory) -> URL {
        switch category {
        case .chats: return AIChatViewModel.psychePersistentBase
        case .sharedFiles: return AIChatViewModel.psycheSharedPersistentDir
        case .skills: return AIChatViewModel.psycheSkillsPersistentDir
        case .memory: return AIChatViewModel.psycheMemoryPersistentDir
        case .bots: return BotDirectoryLayout.botsRootURL
        case .providers, .mcpServers, .voiceCorrections, .environmentVariables:
            return AIChatViewModel.psycheAppGroupRoot
        }
    }

    /// True when `url` really resolves inside `root`.
    func isContained(_ url: URL, within root: URL) -> Bool {
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        let target = url.standardizedFileURL.resolvingSymlinksInPath().path
        return target == base || target.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    /// Write a category's files back out of `blobs/` using the index. - Parameter containmentRootOverride:
    /// the root that destinations must stay inside.
    func restoreFileTree(root: URL,
                         fileIndex: [BackupFileIndexEntry],
                         category: BackupCategory,
                         containmentRootOverride: URL? = nil,
                         destinationFor: (String) -> URL?)
        throws -> (written: Int, bytes: Int64, missingBlobs: Int) {
        let fm = FileManager.default
        var written = 0
        var bytes: Int64 = 0
        var rejectedPaths = 0
        var missingBlobs = 0

        for entry in fileIndex where entry.category == category.rawValue {
            if entry.skipped != nil { continue }
            guard let dest = destinationFor(entry.path) else { continue }

            guard isContained(dest, within: containmentRootOverride ?? containmentRoot(for: category)) else {
                logger.error("[Restore] REJECTED path escaping its category root: \(entry.path)")
                rejectedPaths += 1
                continue
            }

            if entry.isDirectory == true {
                try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
                continue
            }
            guard let sha = entry.sha256 else { continue }
            let blob = root.appendingPathComponent("blobs")
                .appendingPathComponent(String(sha.prefix(2)))
                .appendingPathComponent(sha)
            guard fm.fileExists(atPath: blob.path) else {
                logger.warning("[Restore] index references a blob that is not in the package: \(entry.path) sha=\(sha.prefix(12))")
                missingBlobs += 1
                continue
            }

            try? fm.createDirectory(at: dest.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            do {
                let staged = dest.deletingLastPathComponent()
                    .appendingPathComponent(".restore-\(UUID().uuidString).tmp")
                try? fm.removeItem(at: staged)
                try fm.copyItem(at: blob, to: staged)
                if fm.fileExists(atPath: dest.path) {
                    _ = try fm.replaceItemAt(dest, withItemAt: staged)
                } else {
                    try fm.moveItem(at: staged, to: dest)
                }
                written += 1
                bytes += entry.size
            } catch {
                logger.warning("[Restore] write failed \(entry.path): \(error.localizedDescription)")
            }
        }
        if rejectedPaths > 0 {
            logger.error("[Restore] \(rejectedPaths) path(s) in \(category.rawValue) were rejected for escaping their root")
        }
        if missingBlobs > 0 {
            logger.error("[Restore] \(category.rawValue): \(missingBlobs) file(s) referenced by the index are MISSING from the package")
        }
        return (written, bytes, missingBlobs)
    }

    /// Read every shard of a JSONL stream, unwrapping the `t`/`v`/`d` envelope.
    func readJSONL<T: Codable>(_ dir: URL, base: String, as type: T.Type) -> [T] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0 == "\(base).jsonl" || ($0.hasPrefix("\(base)-") && $0.hasSuffix(".jsonl")) }
            .sorted()

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var out: [T] = []
        for name in names {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { continue }
            for line in data.split(separator: 0x0A) where !line.isEmpty {
                if let env = try? decoder.decode(BackupRecordEnvelope<T>.self, from: Data(line)) {
                    out.append(env.d)
                }
            }
        }
        return out
    }

    private func encodeParts(_ parts: [ContentPart]) -> String? {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        guard let d = try? e.encode(parts) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private func encodeTokenUsage(_ usage: StoredTokenUsage?) -> String? {
        guard let usage else { return nil }
        let e = JSONEncoder()
        guard let d = try? e.encode(usage) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    // MARK: - Store reloads (§8.1)

    func reloadStores(for categories: Set<BackupCategory>) async {
        if categories.contains(.skills) {
            await MainActor.run { SkillStore.shared.reload() }
        }
        if categories.contains(.bots) {
            await BotStore.shared.reload()
        }
        if categories.contains(.chats) {
            await MainActor.run {
                NotificationCenter.default.post(name: .cloudSyncDidFetchChanges, object: nil)
            }
        }
    }
}
