import Foundation
import UIKit

private let logger = AppLogger(category: "Backup")

/// Builds a `.psychebak` package (docs/backup-restore-design.md §2, §9 stage 1).
actor BackupExporter {

    struct Options {
        var categories: Set<BackupCategory> = Set(BackupCategory.backupable)
        /// §3.4 - nil means unlimited, which is the DEFAULT.
        var maxFileBytes: Int64?
        /// §3.3: credentials ship WITH the Providers category by default, so a restored provider actually
        /// works.
        var includeCredentials = true
        /// nil / empty = unencrypted package (§5 not applied).
        var passphrase: String?
        /// Data cut-off for this export (review S7 / snapshot task).
        var snapshotAt: Date = Date()

        /// Whether this run may adopt an interrupted previous attempt.
        var allowResume = false

        init(categories: Set<BackupCategory> = Set(BackupCategory.backupable),
             maxFileBytes: Int64? = nil,
             includeCredentials: Bool = true,
             passphrase: String? = nil,
             snapshotAt: Date = Date(),
             allowResume: Bool = false) {
            self.categories = categories
            self.maxFileBytes = maxFileBytes
            self.includeCredentials = includeCredentials
            self.passphrase = passphrase
            self.snapshotAt = snapshotAt
            self.allowResume = allowResume
        }
    }

    struct Summary {
        var packageURL: URL
        var backupId: String
        /// Categories taken from an interrupted previous attempt instead of being re-exported. >0 means this
        /// run was a resume.
        var resumedCategories = 0
        var totalBytes: Int64
        var categories: [String: BackupManifest.CategoryStat]
        var skippedFiles: Int
        var skippedBytes: Int64
        var skippedPaths: [(path: String, size: Int64)]
        /// Session id → title, for turning a skipped file's path into something a user recognises.
        var sessionTitles: [String: String] = [:]
        var duration: TimeInterval
    }

    private let fm = FileManager.default

    /// Session summaries gathered during the chats export, for `rescue.json`.
    private var rescueSessions: [BackupRescueIndex.SessionSummary] = []

    // MARK: - Entry point

    /// [review I3] Serialised process-wide: a second export (or an export racing a restore) is refused
    /// rather than run concurrently.
    func export(options: Options = Options(),
                onBackupId: (@Sendable (String) -> Void)? = nil,
                progress: (@Sendable (String) -> Void)? = nil,
                progressDetailed: (@Sendable (String, Bool) -> Void)? = nil) async throws -> Summary {
        try await BackupActivityLock.shared.withLock(.export) {
            try await exportBody(options: options, onBackupId: onBackupId,
                                 progress: progress, progressDetailed: progressDetailed)
        }
    }

    private func exportBody(options: Options,
                            onBackupId: (@Sendable (String) -> Void)? = nil,
                            progress: (@Sendable (String) -> Void)?,
                            progressDetailed: (@Sendable (String, Bool) -> Void)? = nil) async throws -> Summary {
        let hasPassphrase = !(options.passphrase ?? "").isEmpty

        let started = Date()

        let say: @Sendable (String) -> Void = { text in
            if let progressDetailed { progressDetailed(text, false) }
            else { progress?(text) }
        }

        var options = options
        let resumed = options.allowResume ? Self.resumableRun(for: options) : nil
        let backupId: String
        if let resumed {
            backupId = resumed.backupId
            options.snapshotAt = resumed.snapshotAt
            logger.info("[Backup] resuming interrupted export id=\(backupId) snapshotAt=\(resumed.snapshotAt)")
        } else {
            backupId = UUID().uuidString
            BackupExportJournal.begin(.init(
                backupId: backupId, startedAt: started, snapshotAt: options.snapshotAt,
                categories: options.categories.map(\.rawValue).sorted(),
                includeCredentials: options.includeCredentials,
                maxFileBytes: options.maxFileBytes,
                encrypted: hasPassphrase))
        }
        onBackupId?(backupId)

        let categoryCount = options.categories.count
        say(resumed == nil
                  ? AppLocalized("Starting backup — \(categoryCount) categor(ies)")
                  : AppLocalized("Resuming previous backup — \(categoryCount) categor(ies)"))

        let staging = BackupExportJournal.stagingRoot(backupId: backupId)

        var completed = false
        defer { if completed { BackupExportJournal.finish(backupId: backupId) } }

        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let dataDir = staging.appendingPathComponent("data", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)

        let blobStore = BackupBlobStore(stagingRoot: staging, maxFileBytes: options.maxFileBytes)

        let streaming = !hasPassphrase && resumed == nil
        let deviceName = await MainActor.run { DeviceIdentity.displayName }
        let packageURLInProgress = fm.temporaryDirectory
            .appendingPathComponent(Self.packageFileName(
                backupId: backupId, at: options.snapshotAt, deviceName: deviceName,
                encrypted: hasPassphrase))
        var writer: BackupZipWriter?
        if streaming {
            writer = try BackupZipWriter(url: packageURLInProgress)
            blobStore.packageSink = writer
        }

        let fileIndexURL = staging.appendingPathComponent("files.index.jsonl")
        if resumed != nil {
            blobStore.rehydrate(fromFileIndexAt: fileIndexURL)
        }
        let fileIndex = BackupFileIndexWriter(url: fileIndexURL)
        let trees = BackupFileTreeExporter(blobStore: blobStore, fileIndex: fileIndex,
                                           snapshotAt: options.snapshotAt)

        var stats: [String: BackupManifest.CategoryStat] = [:]
        var resumedCategories = 0

        /// Run one category, unless a previous attempt already finished it.
        func run(_ category: BackupCategory, _ label: String,
                 announces: Bool = false,
                 _ body: () async throws -> BackupManifest.CategoryStat?) async throws {
            guard options.categories.contains(category) else { return }
            if resumed != nil,
               let done = BackupExportJournal.completedStat(category, in: staging) {
                stats[category.rawValue] = done
                resumedCategories += 1
                logger.info("[Backup] resume: skipping \(category.rawValue) — already complete")
                return
            }
            try Task.checkCancellation()
            if !announces { say(label) }
            guard let stat = try await body() else { return }
            stats[category.rawValue] = stat
            BackupExportJournal.markDone(category, stat: stat, in: staging)
        }

        try await run(.chats, AppLocalized("Exporting chats…"), announces: true) {
            try await exportChats(dataDir: dataDir, trees: trees,
                                  snapshotAt: options.snapshotAt,
                                  progress: { text, transient in
                if let progressDetailed {
                    progressDetailed(text, transient)
                } else {
                    progress?(text)
                }
            })
        }
        try await run(.sharedFiles, AppLocalized("Exporting shared files…")) {
            try exportSharedFiles(trees: trees)
        }
        try await run(.skills, AppLocalized("Exporting skills…")) {
            try await exportSkills(dataDir: dataDir, trees: trees)
        }
        try await run(.memory, AppLocalized("Exporting memory…")) {
            try exportMemory(dataDir: dataDir)
        }
        try await run(.bots, AppLocalized("Exporting bots…")) {
            try await exportBots(dataDir: dataDir, trees: trees)
        }
        try await run(.providers, AppLocalized("Exporting providers…")) {
            try await exportProviders(dataDir: dataDir, staging: staging,
                                      includeCredentials: options.includeCredentials)
        }
        try await run(.mcpServers, AppLocalized("Exporting MCP servers…")) {
            try exportMCPServers(dataDir: dataDir)
        }
        try await run(.environmentVariables,
                      AppLocalized("Exporting environment variables…")) {
            try await exportEnvironmentVariables(dataDir: dataDir)
        }
        if options.includeCredentials,
           !options.categories.contains(.providers),
           options.categories.contains(where: Self.credentialBearingCategories.contains) {
            try await writeSecrets(staging: staging)
        }
        try await run(.voiceCorrections, AppLocalized("Exporting voice corrections…")) {
            try await exportVoiceCorrections(dataDir: dataDir)
        }

        BackupExportJournal.clearDoneMarkers(in: staging)

        BackupRescueIndex.build(
            backupId: backupId,
            snapshotAt: options.snapshotAt,
            blobIndex: blobStore.blobIndex,
            fileIndexURL: fileIndexURL,
            sessions: rescueSessions
        ).writeIgnoringFailure(to: staging)

        fileIndex.close()
        try writeBlobIndex(blobStore.blobIndex, to: staging)

        var encryption: BackupManifest.Encryption?
        var keys: BackupCrypto.Keys?
        if let passphrase = options.passphrase, !passphrase.isEmpty {
            say("Encrypting…")
            let salt = BackupCrypto.makeSalt()
            let kdf = BackupCrypto.currentKDF(salt: salt)
            let derived = try BackupCrypto.deriveKeys(passphrase: passphrase, kdf: kdf)
            try encryptStagedMembers(in: staging, keys: derived)
            encryption = BackupManifest.Encryption(
                scheme: BackupCrypto.scheme, kdf: kdf, verifier: derived.verifier)
            keys = derived
            for key in stats.keys { stats[key]?.encrypted = true }
        }

        say("Writing manifest…")
        var manifest = try await buildManifest(
            backupId: backupId, categories: stats, blobStore: blobStore,
            staging: staging, encryption: encryption,
            snapshotAt: options.snapshotAt)
        if let keys {
            manifest.manifestMac = try BackupCrypto.manifestMAC(manifest, key: keys.macKey)
        }
        let manifestURL = staging.appendingPathComponent("manifest.json")
        try BackupJSONFile.write(manifest, to: manifestURL)
        if let keys {
            let raw = try Data(contentsOf: manifestURL)
            try BackupCrypto.manifestMAC(rawBytes: raw, key: keys.macKey)
                .write(to: staging.appendingPathComponent("manifest.mac"),
                       atomically: true, encoding: .utf8)
        }
        try? BackupJSONFile.write(
            manifest, to: staging.appendingPathComponent(BackupRescueIndex.manifestCopyFilename))

        try Task.checkCancellation()
        say("Packaging…")
        let packageURL: URL
        if let writer {
            try appendStagedMembers(from: staging, to: writer)
            try writer.close()
            packageURL = writer.url
        } else {
            packageURL = try await archive(staging: staging, backupId: backupId,
                                           at: options.snapshotAt, deviceName: deviceName,
                                           encrypted: hasPassphrase)
        }

        completed = true
        let total = (try? fm.attributesOfItem(atPath: packageURL.path)[.size] as? Int64) ?? 0
        logger.info("[Backup] done id=\(backupId) bytes=\(total) skipped=\(blobStore.skippedFiles)")

        let elapsed = Date().timeIntervalSince(started)
        let sizeText = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
        if blobStore.skippedFiles > 0 {
            say(AppLocalized("Export complete — \(sizeText) in \(BackupProgressReporter.durationText(elapsed)), \(blobStore.skippedFiles) file(s) excluded"))
        } else {
            say(AppLocalized("Export complete — \(sizeText) in \(BackupProgressReporter.durationText(elapsed))"))
        }

        var titles: [String: String] = [:]
        for s in rescueSessions where s.title?.isEmpty == false {
            titles[s.id] = s.title
        }

        return Summary(
            packageURL: packageURL, backupId: backupId,
            resumedCategories: resumedCategories, totalBytes: total,
            categories: stats, skippedFiles: blobStore.skippedFiles,
            skippedBytes: blobStore.skippedBytes, skippedPaths: blobStore.skippedPaths,
            sessionTitles: titles,
            duration: Date().timeIntervalSince(started))
    }


    /// A previous interrupted export that this request can pick up.
    private static func resumableRun(for options: Options) -> BackupExportJournal.Marker? {
        guard let marker = BackupExportJournal.interrupted() else { return nil }
        let staging = BackupExportJournal.stagingRoot(backupId: marker.backupId)
        guard FileManager.default.fileExists(atPath: staging.path) else { return nil }

        let wantsEncryption = !(options.passphrase ?? "").isEmpty
        guard marker.categories == options.categories.map(\.rawValue).sorted(),
              marker.maxFileBytes == options.maxFileBytes,
              marker.includeCredentials == options.includeCredentials,
              marker.encrypted == wantsEncryption
        else {
            logger.info("[Backup] previous export is not compatible with this request — starting fresh")
            BackupExportJournal.finish(backupId: marker.backupId)
            return nil
        }
        if stagingHasEncryptedMembers(staging) {
            logger.info("[Backup] previous export was interrupted during encryption — discarding staging and starting fresh")
            BackupExportJournal.finish(backupId: marker.backupId)
            return nil
        }
        return marker
    }

    /// True when any `.enc` member already exists under `staging` (the encryption stage renames each member
    /// in place, so a partial run leaves a mix of plaintext and `.enc` files).
    private static func stagingHasEncryptedMembers(_ staging: URL) -> Bool {
        guard let e = FileManager.default.enumerator(
            at: staging, includingPropertiesForKeys: [.isRegularFileKey]) else { return false }
        for case let url as URL in e where url.pathExtension == "enc" {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                return true
            }
        }
        return false
    }

    // MARK: - Chats

    /// Chats = messages **plus the whole `<sid>/` directory** (§3, second-round decision).
    private func exportChats(dataDir: URL, trees: BackupFileTreeExporter,
                             snapshotAt: Date,
                             progress: (@Sendable (String, Bool) -> Void)? = nil) async throws
        -> BackupManifest.CategoryStat {
        let store = ChatStore.shared
        let sessionIds = await store.allSessionIds()
        let tombstoned = Set(await store.tombstonedSessionIds())

        let inScope = sessionIds.filter { !tombstoned.contains($0) }
        var reporter = BackupProgressReporter(
            noun: AppLocalized("conversations"),
            total: inScope.count,
            emit: { text, transient in progress?(text, transient) })
        reporter.begin(AppLocalized("Exporting chats…"))

        let sessions = BackupJSONLWriter(directory: dataDir, baseName: "sessions")
        let messages = BackupJSONLWriter(directory: dataDir, baseName: "messages")
        let markers = BackupJSONLWriter(directory: dataDir, baseName: "compact_markers")
        let folders = BackupJSONLWriter(directory: dataDir, baseName: "folders")
        defer {
            try? sessions.close(); try? messages.close()
            try? markers.close(); try? folders.close()
        }

        var messageCount = 0
        var fileCount = 0
        var fileBytes: Int64 = 0

        for sid in sessionIds {
            BackupMemoryGovernor.shared.throttleIfNeeded(context: "chats \(sid.prefix(8))")
            guard !tombstoned.contains(sid) else { continue }
            reporter.step()
            guard let session = await store.getSession(sid) else { continue }
            guard session.updatedAt <= snapshotAt else {
                logger.info("[Backup] skip session newer than snapshot: \(sid)")
                continue
            }

            let extras = await store.getSessionExtras(sid)
            try sessions.write(BackupRecordEnvelope(t: "SessionV2", d: SessionRecord(
                session: session,
                memoryEnabled: extras.memoryEnabled,
                modelBinding: extras.modelBinding)))

            var sessionMessages = 0
            let sessionMsgs = await store.loadMessages(sessionId: sid)
            try autoreleasepool {
                for msg in sessionMsgs where msg.createdAt <= snapshotAt {
                    try messages.write(BackupRecordEnvelope(t: "MessageV2", d: msg))
                    messageCount += 1
                    sessionMessages += 1
                }
            }
            rescueSessions.append(.init(id: sid, title: session.title,
                                        messageCount: sessionMessages))
            for marker in await store.compactMarkers(sessionId: sid) {
                try markers.write(BackupRecordEnvelope(t: "CompactMarkerV2", d: marker))
            }

            let dir = AIChatViewModel.psychePersistentBase
                .appendingPathComponent(sid, isDirectory: true)
            let r = try trees.export(root: dir, logicalPrefix: "chats/\(sid)",
                                     category: .chats, sessionId: sid)
            fileCount += r.filesIncluded
            fileBytes += r.bytesIncluded
        }

        for folder in await store.listFolders() {
            try folders.write(BackupRecordEnvelope(t: "FolderV2", d: folder))
        }

        try sessions.close(); try messages.close()
        try markers.close(); try folders.close()

        reporter.finish(AppLocalized("Chats exported"),
                        detail: AppLocalized("\(inScope.count) conversations, \(messageCount) messages, \(fileCount) files"))

        return BackupManifest.CategoryStat(
            entries: messageCount + fileCount,
            bytes: sessions.totalBytes + messages.totalBytes + markers.totalBytes + fileBytes,
            encrypted: false, messages: messageCount, files: fileCount)
    }

    /// Session row + the two extras the sync layer keeps outside `ChatSession`, so a restore rebuilds the
    /// same state without a second lookup.
    private struct SessionRecord: Codable {
        let session: ChatSession
        let memoryEnabled: Bool
        let modelBinding: String?
    }

    // MARK: - Shared files

    /// §3.2 - the cross-session `/var/psyche/shared` bucket.
    private func exportSharedFiles(trees: BackupFileTreeExporter) throws
        -> BackupManifest.CategoryStat {
        let r = try trees.export(root: AIChatViewModel.psycheSharedPersistentDir,
                                 logicalPrefix: "shared",
                                 category: .sharedFiles)
        return BackupManifest.CategoryStat(
            entries: r.filesIncluded, bytes: r.bytesIncluded, encrypted: false)
    }

    // MARK: - Skills

    private func exportSkills(dataDir: URL, trees: BackupFileTreeExporter) async throws
        -> BackupManifest.CategoryStat {
        let rows = await MainActor.run { SkillStore.shared.skills.map(SkillRecord.init) }
        let writer = BackupJSONLWriter(directory: dataDir, baseName: "skills")
        defer { try? writer.close() }
        for row in rows {
            try writer.write(BackupRecordEnvelope(t: "SkillV2", d: row))
        }
        try writer.close()

        var fileBytes: Int64 = 0
        var fileCount = 0
        for row in rows {
            let dir = await MainActor.run { SkillStore.shared.skillDirectoryURL(for: row.id) }
            let r = try trees.export(root: dir, logicalPrefix: "skills/\(row.id)",
                                     category: .skills)
            fileBytes += r.bytesIncluded
            fileCount += r.filesIncluded
        }
        return BackupManifest.CategoryStat(
            entries: rows.count, bytes: writer.totalBytes + fileBytes, encrypted: false,
            files: fileCount)
    }

    /// `SkillStore.Skill` is not Codable (it is a UI model), so the format declares its own record.
    private struct SkillRecord: Codable {
        let id: String
        let name: String
        let description: String
        let version: String
        let isEnabled: Bool
        let installedAt: Date
        let updatedAt: Date
        let body: String
        let sourceURL: String?

        init(_ s: Skill) {
            id = s.id; name = s.name; description = s.description
            version = s.version; isEnabled = s.isEnabled
            installedAt = s.installedAt; updatedAt = s.updatedAt
            body = s.body; sourceURL = s.sourceURL
        }
    }

    // MARK: - Memory & Soul

    /// GLOBAL.md / SOUL.md / daily files, copied verbatim into `data/memory/`.
    private func exportMemory(dataDir: URL) throws -> BackupManifest.CategoryStat {
        let src = AIChatViewModel.psycheMemoryPersistentDir
        let dst = dataDir.appendingPathComponent("memory", isDirectory: true)
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)

        var count = 0
        var bytes: Int64 = 0
        let names = (try? fm.contentsOfDirectory(atPath: src.path)) ?? []
        for name in names where name.hasSuffix(".md") {
            let from = src.appendingPathComponent(name)
            guard (try? from.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { continue }
            let to = dst.appendingPathComponent(name)
            try? fm.removeItem(at: to)
            try fm.copyItem(at: from, to: to)
            count += 1
            bytes += (try? fm.attributesOfItem(atPath: from.path)[.size] as? Int64) ?? 0
        }
        return BackupManifest.CategoryStat(entries: count, bytes: bytes, encrypted: false)
    }

    // MARK: - Bots

    /// Every Bot profile plus its whole `bots/<id>/` directory.
    private func exportBots(dataDir: URL, trees: BackupFileTreeExporter) async throws
        -> BackupManifest.CategoryStat {
        let bots = await ChatStore.shared.listBots()
        let writer = BackupJSONLWriter(directory: dataDir, baseName: "bots")
        defer { try? writer.close() }

        var exported: [BotProfile] = []
        for bot in bots {
            guard BotDirectoryLayout.isValidBotId(bot.id) else {
                logger.warning("[Backup] skipping Bot with unsafe id: \(bot.id)")
                continue
            }
            try writer.write(BackupRecordEnvelope(t: "BotV1", d: BackupBotRecord(bot)))
            exported.append(bot)
        }
        try writer.close()

        var fileBytes: Int64 = 0
        var fileCount = 0
        for bot in exported {
            let r = try trees.export(root: BotDirectoryLayout.botRoot(for: bot.id),
                                     logicalPrefix: "bots/\(bot.id)",
                                     category: .bots)
            fileBytes += r.bytesIncluded
            fileCount += r.filesIncluded
        }
        return BackupManifest.CategoryStat(
            entries: exported.count, bytes: writer.totalBytes + fileBytes, encrypted: false,
            files: fileCount)
    }

    // MARK: - Providers

    /// Provider structure plus, unless the caller opts out, the credential section (§3.3: they are one
    /// category and restore together).
    private func exportProviders(dataDir: URL, staging: URL,
                                 includeCredentials: Bool) async throws
        -> BackupManifest.CategoryStat {
        let config = await MainActor.run { ProviderConfigStore.shared.config }
        let url = dataDir.appendingPathComponent("provider_config.json")
        try BackupJSONFile.write(config, to: url)
        var bytes = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0

        let ruleCount = try await exportThinkingRules(dataDir: dataDir)
        if ruleCount > 0 {
            let rulesURL = dataDir.appendingPathComponent("thinking_rules.jsonl")
            bytes += (try? fm.attributesOfItem(atPath: rulesURL.path)[.size] as? Int64) ?? 0
        }

        let subAgentCount = try await exportSubAgents(dataDir: dataDir)
        if subAgentCount > 0 {
            let agentsURL = dataDir.appendingPathComponent("sub_agents.jsonl")
            bytes += (try? fm.attributesOfItem(atPath: agentsURL.path)[.size] as? Int64) ?? 0
        }

        guard includeCredentials else {
            return BackupManifest.CategoryStat(
                entries: config.instances.count, bytes: bytes, encrypted: false,
                thinkingRules: ruleCount > 0 ? ruleCount : nil,
                includesCredentials: false)
        }

        bytes += try await writeSecrets(staging: staging,
                                        instances: config.instances)

        return BackupManifest.CategoryStat(
            entries: config.instances.count, bytes: bytes, encrypted: false,
            thinkingRules: ruleCount > 0 ? ruleCount : nil,
            includesCredentials: true)
    }

    /// Categories whose data is incomplete without `secrets.json`.
    private static let credentialBearingCategories: Set<BackupCategory> = [
        .environmentVariables, .mcpServers,
    ]

    /// Collect credentials from the Keychain and write `secrets.json`.
    @discardableResult
    private func writeSecrets(staging: URL,
                              instances: [ProviderInstance]? = nil) async throws -> Int64 {
        let secrets = await MainActor.run {
            let list = instances
                ?? ProviderConfigStore.shared.config.instances
            return BackupSecretsCollector.collect(instances: list)
        }
        let secretsURL = staging.appendingPathComponent("secrets.json")
        try BackupJSONFile.write(secrets, to: secretsURL)

        logger.warning("[Backup] credentials written: providers=\(secrets.providers.count) envVars=\(secrets.envVars.count) mcpOAuth=\(secrets.mcpOAuth.count)")

        return (try? fm.attributesOfItem(atPath: secretsURL.path)[.size] as? Int64) ?? 0
    }

    /// Write every user-authored thinking rule to `data/thinking_rules.jsonl`.
    private func exportSubAgents(dataDir: URL) async throws -> Int {
        let roster = await MainActor.run { SubAgentStore.shared.subAgents }
        let custom = roster.filter { !$0.isBuiltIn && $0.id != SubAgentDefinition.builtInId }
        guard !custom.isEmpty else { return 0 }

        let writer = BackupJSONLWriter(directory: dataDir, baseName: "sub_agents")
        defer { try? writer.close() }
        var written = 0
        for def in custom {
            let record = BackupSubAgentRecord(
                id: def.id,
                name: def.name,
                subAgentDescription: def.description,
                instructions: def.instructions,
                modelGroupId: def.modelGroupId,
                thinkingLevelOverride: def.thinkingLevelOverride?.rawValue,
                sortOrder: def.sortOrder,
                updatedAt: def.updatedAt
            )
            try writer.write(BackupRecordEnvelope(t: "SubAgentV1", d: record))
            written += 1
        }
        try writer.close()
        logger.info("[Backup] exported \(written) sub agent(s)")
        return written
    }

    private func exportThinkingRules(dataDir: URL) async throws -> Int {
        guard let db = await MainActor.run(body: { ProviderConfigStore.shared.db }) else { return 0 }
        let ids = await db.allCustomThinkingRuleIds()
        guard !ids.isEmpty else { return 0 }

        let writer = BackupJSONLWriter(directory: dataDir, baseName: "thinking_rules")
        defer { try? writer.close() }
        var written = 0
        for id in ids {
            guard let row = await db.thinkingRuleRow(id: id) else { continue }
            let record = BackupThinkingRuleRecord(
                id: id,
                instanceId: (row["instance_id"] as? String) ?? "",
                sortOrder: (row["sort_order"] as? Int) ?? 0,
                scopeKind: (row["scope_kind"] as? String) ?? "allModels",
                scopePattern: row["scope_pattern"] as? String,
                wireFormatJson: (row["wire_format_json"] as? String) ?? "{}",
                echoField: row["echo_field"] as? String,
                echoTiming: row["echo_timing"] as? String,
                label: (row["label"] as? String) ?? "",
                createdAt: Date(timeIntervalSince1970: (row["created_at"] as? Double) ?? 0),
                updatedAt: Date(timeIntervalSince1970: (row["updated_at"] as? Double) ?? 0)
            )
            try writer.write(BackupRecordEnvelope(t: "ThinkingRuleV1", d: record))
            written += 1
        }
        try writer.close()
        logger.info("[Backup] exported \(written) custom thinking rule(s)")
        return written
    }

    // MARK: - MCP servers

    /// `servers.json` is copied verbatim.
    private func exportMCPServers(dataDir: URL) throws -> BackupManifest.CategoryStat? {
        let src = MCPStore.syncFileURL
        guard fm.fileExists(atPath: src.path) else { return nil }
        let dst = dataDir.appendingPathComponent("mcp_servers.json")
        try? fm.removeItem(at: dst)
        try fm.copyItem(at: src, to: dst)
        let bytes = (try? fm.attributesOfItem(atPath: dst.path)[.size] as? Int64) ?? 0
        let serverCount = Self.mcpServerCount(at: dst) ?? 1
        return BackupManifest.CategoryStat(entries: serverCount, bytes: bytes, encrypted: false)
    }

    /// Number of servers declared in a `servers.json`, or nil if it cannot be read as one.
    static func mcpServerCount(at url: URL) -> Int? {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any] else {
            return nil
        }
        return servers.count
    }

    // MARK: - Environment variables

    /// The env-var METADATA (id, key, createdAt, note).
    private func exportEnvironmentVariables(dataDir: URL) async throws
        -> BackupManifest.CategoryStat? {
        let entries = await MainActor.run { () -> [EnvVarBackupEntry] in
            let store = EnvVarStore.shared
            return store.entries.map {
                EnvVarBackupEntry(id: $0.id, key: $0.key, createdAt: $0.createdAt,
                                  note: $0.note, enabled: store.isEnabled(id: $0.id))
            }
        }
        guard !entries.isEmpty else { return nil }
        let url = dataDir.appendingPathComponent("env_vars.json")
        try BackupJSONFile.write(entries, to: url)
        let bytes = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return BackupManifest.CategoryStat(entries: entries.count, bytes: bytes,
                                           encrypted: false)
    }

    // MARK: - Voice corrections

    private func exportVoiceCorrections(dataDir: URL) async throws
        -> BackupManifest.CategoryStat? {
        guard let db = VoiceCorrectionDB.shared else { return nil }

        let confusionTotal = await db.rowCount(table: "confusion_dictionary")
        let vocabTotal = await db.rowCount(table: "typed_vocabulary")
        let confusion = await db.allConfusion(orderBy: "confidence", locale: nil,
                                              limit: max(confusionTotal, 1))
        let vocabulary = await db.allVocabulary(orderBy: "frequency",
                                                limit: max(vocabTotal, 1))

        let writer = BackupJSONLWriter(directory: dataDir, baseName: "voice_correction")
        defer { try? writer.close() }
        for row in confusion {
            try writer.write(BackupRecordEnvelope(t: "VoiceConfusion", d: ConfusionRecord(row)))
        }
        for row in vocabulary {
            try writer.write(BackupRecordEnvelope(t: "VoiceVocabulary", d: VocabularyRecord(row)))
        }
        try writer.close()
        return BackupManifest.CategoryStat(
            entries: confusion.count + vocabulary.count,
            bytes: writer.totalBytes, encrypted: false)
    }

    private struct ConfusionRecord: Codable {
        let id: String, phoneticKey: String, variants: [String], correctedTerm: String
        let locale: String, frequency: Int, negativeFeedbackCount: Int
        let confidence: Double, lastSeen: Double, source: String
        init(_ r: ConfusionRow) {
            id = r.id; phoneticKey = r.phoneticKey; variants = r.variants
            correctedTerm = r.correctedTerm; locale = r.locale; frequency = r.frequency
            negativeFeedbackCount = r.negativeFeedbackCount; confidence = r.confidence
            lastSeen = r.lastSeen; source = r.source
        }
    }

    private struct VocabularyRecord: Codable {
        let id: String, term: String, phoneticKey: String, locale: String
        let posTag: String?, frequency: Int, distinctDays: Int
        let backgroundRank: Int?, lastSeen: Double, source: String
        init(_ r: VocabularyRow) {
            id = r.id; term = r.term; phoneticKey = r.phoneticKey; locale = r.locale
            posTag = r.posTag; frequency = r.frequency; distinctDays = r.distinctDays
            backgroundRank = r.backgroundRank; lastSeen = r.lastSeen; source = r.source
        }
    }

    // MARK: - Package assembly

    /// Encrypt every staged member in place, appending `.enc` to its name (§5.3).
    private func encryptStagedMembers(in staging: URL, keys: BackupCrypto.Keys) throws {
        var members: [URL] = []
        if let e = fm.enumerator(at: staging, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in e {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                else { continue }
                guard url.lastPathComponent != "manifest.json",
                      url.lastPathComponent != BackupRescueIndex.filename,
                      url.lastPathComponent != BackupRescueIndex.manifestCopyFilename
                else { continue }
                members.append(url)
            }
        }

        for url in members {
            let base = staging.standardizedFileURL.resolvingSymlinksInPath().path
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            let rel = full.hasPrefix(base + "/")
                ? String(full.dropFirst(base.count + 1))
                : url.lastPathComponent
            let key = rel == "secrets.json" ? keys.secretsKey : keys.dataKey
            let dest = url.appendingPathExtension("enc")
            try BackupCrypto.encryptFile(at: url, to: dest, key: key, path: rel + ".enc")
            try fm.removeItem(at: url)
        }
        logger.info("[Backup] encrypted \(members.count) member(s)")
    }

    private func writeBlobIndex(_ entries: [BackupBlobIndexEntry], to staging: URL) throws {
        let url = staging.appendingPathComponent("blobs.index.jsonl")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var out = Data()
        for e in entries {
            out.append(try encoder.encode(e))
            out.append(0x0A)
        }
        try out.write(to: url, options: .atomic)
    }

    /// Regular files staged for packaging, as plain URLs.
    private static func stagedFiles(under staging: URL, fm: FileManager) -> [URL] {
        guard let e = fm.enumerator(at: staging,
                                    includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var out: [URL] = []
        for case let url as URL in e {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                out.append(url)
            }
        }
        return out
    }

    private func buildManifest(backupId: String,
                               categories: [String: BackupManifest.CategoryStat],
                               blobStore: BackupBlobStore,
                               staging: URL,
                               encryption: BackupManifest.Encryption?,
                               snapshotAt: Date) async throws -> BackupManifest {
        let bundle = Bundle.main
        let deviceName = await MainActor.run { DeviceIdentity.displayName }

        var integrity: [String: String] = [:]
        let base = staging.standardizedFileURL.resolvingSymlinksInPath().path
        for url in Self.stagedFiles(under: staging, fm: fm) {
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            let rel = full.hasPrefix(base + "/")
                ? String(full.dropFirst(base.count + 1))
                : url.lastPathComponent
            guard rel != "manifest.json" else { continue }
            integrity[rel] = try BackupBlobStore.sha256OfFile(at: url)
        }

        if blobStore.packageSink != nil {
            for entry in blobStore.blobIndex {
                integrity[BackupBlobStore.packagePath(for: entry.sha256)] = entry.sha256
            }
        }

        return BackupManifest(
            createdAt: Date(),
            app: .init(platform: "ios",
                       version: bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
                       build: bundle.infoDictionary?["CFBundleVersion"] as? String ?? "?"),
            deviceName: deviceName,
            backupId: backupId,
            categories: categories,
            limits: BackupManifest.Limits(
                maxFileBytes: blobStore.maxFileBytesForManifest,
                skippedFiles: blobStore.skippedFiles,
                skippedBytes: blobStore.skippedBytes),
            encryption: encryption,
            integrity: integrity,
            manifestMac: nil,
            snapshotAt: snapshotAt)
    }

    /// Zip the staging tree via NSFileCoordinator - no ZIP library is linked, and this handles arbitrarily
    /// large trees without loading them into memory (the same primitive the existing session export uses).
    private func appendStagedMembers(from staging: URL, to writer: BackupZipWriter) throws {
        let root = staging.standardizedFileURL.path
        guard let e = fm.enumerator(at: staging, includingPropertiesForKeys: [.isRegularFileKey])
        else { return }
        var members: [(URL, String)] = []
        for case let url as URL in e {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { continue }
            var rel = url.standardizedFileURL.path
            guard rel.hasPrefix(root) else { continue }
            rel.removeFirst(root.count)
            if rel.hasPrefix("/") { rel.removeFirst() }
            guard !rel.isEmpty else { continue }
            members.append((url, rel))
        }
        try writer.addFiles(members.sorted(by: { $0.1 < $1.1 })
                                   .map { (source: $0.0, name: $0.1) })
    }

    private func archive(staging: URL, backupId: String,
                         at date: Date, deviceName: String,
                         encrypted: Bool) async throws -> URL {
        let out = fm.temporaryDirectory
            .appendingPathComponent(Self.packageFileName(
                backupId: backupId, at: date, deviceName: deviceName,
                encrypted: encrypted))
        try? fm.removeItem(at: out)

        let writer = try BackupZipWriter(url: out)
        try appendStagedMembers(from: staging, to: writer)
        try writer.close()
        return out
    }

    /// The one place a package filename is built, so the streaming and staged paths cannot drift apart
    /// again.
    static func packageFileName(backupId: String, at date: Date,
                                deviceName: String, encrypted: Bool = false) -> String {
        let device = filenameDeviceToken(deviceName)
        let stamp = filenameFormatter.string(from: date)
        let suffix = encrypted ? "-encrypted" : ""
        return "\(device)-\(stamp)-\(sortableID(backupId: backupId, at: date))\(suffix)"
            + ".\(BackupFormat.fileExtension)"
    }

    /// Lowercase Crockford-style Base32 of the run's millisecond timestamp, plus two characters derived
    /// from the backup id.
    static func sortableID(backupId: String, at date: Date) -> String {
        let alphabet = Array("0123456789abcdefghjkmnpqrstvwxyz")
        func encode(_ value: UInt64, width: Int) -> String {
            var v = value
            var out = [Character]()
            for _ in 0..<width {
                out.append(alphabet[Int(v & 31)])
                v >>= 5
            }
            return String(out.reversed())
        }
        let ms = UInt64(max(0, date.timeIntervalSince1970 * 1000))
        let time = encode(ms & 0xFF_FFFF_FFFF, width: 8)
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in backupId.utf8 {
            h = (h ^ UInt64(b)) &* 0x1000_0000_01b3
        }
        return time + encode(h, width: 3)
    }

    /// A filename-safe, ASCII device token, e.g.
    static func filenameDeviceToken(_ raw: String, fallback: String = "device") -> String {
        var out = ""
        var lastWasSeparator = false
        for ch in raw {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                out.append(ch)
                lastWasSeparator = false
            } else if ch == "'" || ch == "\u{2019}" {
                continue
            } else if !out.isEmpty && !lastWasSeparator {
                out.append("-")
                lastWasSeparator = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        if out.count > 24 {
            out = String(out.prefix(24))
            while out.hasSuffix("-") { out.removeLast() }
        }
        return out.isEmpty ? fallback : out
    }

    private static let filenameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
