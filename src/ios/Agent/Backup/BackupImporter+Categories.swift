import Foundation

private let logger = AppLogger(category: "Backup")

/// What was captured before a category was touched, so it can be undone.
///
/// §8.1 says the snapshot covers "only the categories that will be modified".
/// For file-tree categories that means copying the affected directories aside;
/// for DB-backed categories a full row-level snapshot would be prohibitive on a
/// 100k-message database, so those record no file snapshot and rely on
/// per-record LWW being idempotent (re-running a Merge import is a no-op).
struct BackupRollbackSnapshot {
    let category: BackupCategory
    /// live directory → saved copy
    var directories: [(live: URL, saved: URL)] = []
    /// live file → saved copy, for categories backed by a single file rather
    /// than a tree (provider-config.json).
    var files: [(live: URL, saved: URL)] = []
}

/// Reads one JSONL record at a time. Only the current record and a fixed-size
/// read buffer are retained, even when an older package has a single huge shard.
final class BackupJSONLReader<Payload: Codable> {
    private let files: [URL]
    private let decoder: JSONDecoder
    private let enveloped: Bool
    private var fileIndex = 0
    private var handle: FileHandle?
    private var chunk = Data()
    private var offset = 0
    private var line = Data()
    private(set) var unreadable = 0

    init(files: [URL], preciseDates: Bool = false, enveloped: Bool = true) {
        self.files = files
        self.enveloped = enveloped
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = preciseDates ? .secondsSince1970 : .iso8601
    }

    convenience init(directory: URL, base: String, preciseDates: Bool = false) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0 == "\(base).jsonl" || ($0.hasPrefix("\(base)-") && $0.hasSuffix(".jsonl")) }
            .sorted()
        self.init(files: names.map { directory.appendingPathComponent($0) }, preciseDates: preciseDates)
    }

    deinit { try? handle?.close() }

    func next() throws -> Payload? {
        while true {
            try Task.checkCancellation()
            if offset < chunk.count {
                if let end = chunk[offset...].firstIndex(of: 0x0A) {
                    line.append(chunk[offset..<end])
                    offset = end + 1
                    if let value = decodeLine() { return value }
                } else {
                    line.append(chunk[offset...])
                    offset = chunk.count
                }
                continue
            }
            if let handle {
                if let data = try handle.read(upToCount: 64 * 1024), !data.isEmpty {
                    chunk = data
                    offset = 0
                    continue
                }
                try handle.close()
                self.handle = nil
                chunk = Data()
                offset = 0
                if let value = decodeLine() { return value }
            }
            guard fileIndex < files.count else { return nil }
            handle = try FileHandle(forReadingFrom: files[fileIndex])
            fileIndex += 1
        }
    }

    private func decodeLine() -> Payload? {
        defer { line.removeAll(keepingCapacity: false) }
        guard !line.isEmpty else { return nil }
        do {
            if enveloped { return try decoder.decode(BackupRecordEnvelope<Payload>.self, from: line).d }
            return try decoder.decode(Payload.self, from: line)
        } catch {
            unreadable += 1
            return nil
        }
    }
}

/// Room history is interleaved in arbitrary order. Spool it by room on disk so
/// each room can be restored in one database transaction without retaining all
/// room messages in memory. Filenames are generated locally from UUIDs.
final class BackupRoomHistorySpool {
    private let directory: URL
    private let encoder = JSONEncoder()
    private var files: [String: URL] = [:]
    private var handles: [String: FileHandle] = [:]
    private var recent: [String] = []
    private(set) var counts: [String: Int] = [:]

    init(parent: URL) throws {
        directory = parent.appendingPathComponent("room-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        encoder.dateEncodingStrategy = .secondsSince1970
    }

    deinit {
        for handle in handles.values { try? handle.close() }
        try? FileManager.default.removeItem(at: directory)
    }

    func append(_ message: BotRoomMessage) throws {
        let id = message.roomId
        let file: URL
        if let existing = files[id] {
            file = existing
        } else {
            file = directory.appendingPathComponent(UUID().uuidString + ".jsonl")
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
                throw BackupImporter.ImportError.unreadablePackage("Cannot stage room history")
            }
            files[id] = file
        }
        let handle: FileHandle
        if let open = handles[id] {
            handle = open
            recent.removeAll { $0 == id }
        } else {
            if recent.count >= 24, let oldest = recent.first {
                try handles.removeValue(forKey: oldest)?.close()
                recent.removeFirst()
            }
            handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            handles[id] = handle
        }
        recent.append(id)
        var data = try encoder.encode(BackupRecordEnvelope(t: "RoomMessage", d: message))
        data.append(0x0A)
        try handle.write(contentsOf: data)
        counts[id, default: 0] += 1
    }

    func finishWriting() throws {
        for handle in handles.values { try handle.close() }
        handles.removeAll()
        recent.removeAll()
    }

    func file(for roomId: String) -> URL? { files[roomId] }
}

extension BackupImporter {

    // MARK: - File index

    func readFileIndex(at root: URL) throws -> [BackupFileIndexEntry] {
        let url = root.appendingPathComponent("files.index.jsonl")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let reader = BackupJSONLReader<BackupFileIndexEntry>(files: [url], enveloped: false)
        var entries: [BackupFileIndexEntry] = []
        while let entry = try reader.next() { entries.append(entry) }
        // An incomplete file index could silently omit user files.
        guard reader.unreadable == 0 else {
            throw ImportError.unreadablePackage("Invalid backup file index")
        }
        return entries
    }

    // MARK: - Rollback

    func snapshotForRollback(category: BackupCategory, staging: URL) throws -> BackupRollbackSnapshot {
        var snap = BackupRollbackSnapshot(category: category)
        let fm = FileManager.default

        // Only directory-backed categories get a copy-aside. Chats is excluded
        // deliberately: snapshotting every session directory could mean copying
        // gigabytes to undo a merge that is itself idempotent.
        let liveDirs: [URL]
        switch category {
        case .sharedFiles: liveDirs = [AIChatViewModel.psycheSharedPersistentDir]
        case .memory: liveDirs = [AIChatViewModel.psycheMemoryPersistentDir]
        // Whole `bots/` tree, like Shared Files: a restore overwrites files
        // inside it, and the DB half (Bot rows) is idempotent LWW.
        case .bots: liveDirs = [BotDirectoryLayout.botsRootURL]
        case .mcpServers: liveDirs = [MCPStore.syncFileURL.deletingLastPathComponent()]
        // [review B3] Providers had NO rollback at all. It is a single JSON
        // file rather than a directory, so it is snapshotted via a dedicated
        // file-level entry instead of the directory copy-aside used above.
        case .providers: liveDirs = []
        // Environment variables merge into the live store rather than
        // replacing a file, so there is nothing to snapshot.
        case .chats, .skills, .voiceCorrections, .environmentVariables:
            liveDirs = []
        }

        // File-backed categories: snapshot the single file.
        if category == .providers {
            let live = ProviderConfigStore.configFileURLForBackup
            if fm.fileExists(atPath: live.path) {
                let saved = staging.appendingPathComponent("providers-provider-config.json")
                try? fm.removeItem(at: saved)
                try fm.copyItem(at: live, to: saved)
                // [review I4] Record the live target in a sidecar. Directory
                // snapshots put a `.live-path` file INSIDE themselves, which a
                // plain file cannot do — so without this, reconcileAtLaunch
                // skipped the providers snapshot entirely and a crash mid
                // provider-restore left it unrecoverable.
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
            // Record where this came from, so a launch-time reconcile after a
            // crash can restore it without re-deriving the mapping.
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
            // Atomic swap rather than remove-then-copy: the old pair left the
            // user's directory deleted and not yet replaced if the process died
            // between the two steps — for shared files that is the entire
            // directory.
            try BackupRestoreJournal.restoreMissingFiles(directory: pair.saved, onto: pair.live)
        }
        for pair in snapshot.files {
            try BackupRestoreJournal.restoreSnapshotFile(pair.saved, to: pair.live)
        }
        // A file-level provider rollback only rewrites the JSON on disk; the
        // in-memory store still holds the merged config, so it must be reloaded
        // or the UI would keep showing state that is no longer persisted.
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
        let rooms = try await importRooms(root: root, fileIndex: fileIndex)
        report.imported += rooms.imported
        report.skipped += rooms.skipped
        report.unreadable += rooms.unreadable
        report.filesWritten += rooms.files
        report.bytesWritten += rooms.bytes
        report.missingBlobs += rooms.missing

        // Folders first: sessions carry a folderId, and applying the folder
        // beforehand means the reference resolves immediately.
        let folders = BackupJSONLReader<ChatFolder>(directory: dataDir, base: "folders")
        while let env = try folders.next() {
            await store.applyRemoteFolder(env)
        }
        report.unreadable += folders.unreadable

        // Sessions before messages — restoreMessage requires the parent row.
        var allowedSessions = Set<String>()
        var writtenSessionIds = Set<String>()
        var pendingBindings: [String: SessionModelBinding] = [:]
        var pendingInference: [String: SessionInferenceConfig] = [:]
        // Read legacy references even for a chats-only restore. Only the
        // preferences of sessions actually written are applied here.
        let legacyConfig: ProviderConfig? = {
            guard let data = try? Data(contentsOf: root.appendingPathComponent("data/provider_config.json"))
            else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try? decoder.decode(ProviderConfig.self, from: data)
        }()
        let modelReferences = BackupSessionModelReferences(legacyConfig?.modelEntries ?? [])
        struct SessionRecord: Codable {
            let session: ChatSession
            let memoryEnabled: Bool
            let modelBinding: String?
            let sessionModelBinding: SessionModelBinding?
            let sessionInference: SessionInferenceConfig?
            let sessionPreferencesIncluded: Bool?
        }
        let sessions = BackupJSONLReader<SessionRecord>(directory: dataDir, base: "sessions")
        do {
            while let rec = try sessions.next() {
                // The Bot profile may be restored later or on another device.
                var session = rec.session
                let sid = session.id
                // An old package has no Bot linkage. Preserve the local owner if
                // a newer legacy record updates an already-owned session.
                if session.botId == nil, let local = await store.getSession(sid), local.botId != nil {
                    session.botId = local.botId
                    session.source = local.source
                    session.segmentIndex = local.segmentIndex
                    session.isArchivedSegment = local.isArchivedSegment
                }
                if let botId = session.botId, !BotDirectoryLayout.isValidBotId(botId) {
                    report.unreadable += 1
                    continue
                }
                if session.source == "room" {
                    guard let bot = session.botId,
                          let roomId = BotRoom.roomId(sessionId: sid, botId: bot),
                          rooms.created.contains(roomId) else {
                        report.skipped += 1
                        continue
                    }
                }
                // Refuse rather than silently skip: a running agent loop owns its
                // message list, and writing under it would scramble sort_order.
                if await store.isSessionRunning(sid) {
                    report.skipped += 1
                    continue
                }
                await store.clearRestoreTombstone(sessionId: sid)
                let outcome = await store.restoreSession(session,
                                                         memoryEnabled: rec.memoryEnabled,
                                                         modelBinding: rec.modelBinding)
                switch outcome {
                case .inserted, .updated:
                    if case .inserted = outcome { report.imported += 1 } else { report.updated += 1 }
                    allowedSessions.insert(sid)
                    writtenSessionIds.insert(sid)
                    let legacyBinding: SessionModelBinding? = {
                        guard rec.sessionPreferencesIncluded != true,
                              legacyConfig?.sessionBindings[sid] == nil,
                              !session.modelId.isEmpty else { return nil }
                        return SessionModelBinding(sessionId: sid,
                            primarySource: modelReferences.legacySource(session.modelId),
                            subModelSource: nil, inheritsPrimary: false)
                    }()
                    let oldBinding = rec.sessionPreferencesIncluded == true ? nil : legacyConfig?.sessionBindings[sid]
                    if let binding = rec.sessionModelBinding ?? oldBinding ?? legacyBinding,
                       binding.sessionId == sid {
                        var restored = modelReferences.normalized(binding)
                        // Legacy backups did not distinguish inherited choices from
                        // explicit ones. Keep the recorded choice until inheritance
                        // is selected again, even when the provider is offline.
                        if restored.inheritsPrimary == nil { restored.inheritsPrimary = false }
                        pendingBindings[sid] = restored
                    }
                    let oldInference = rec.sessionPreferencesIncluded == true ? nil : legacyConfig?.sessionInferenceConfigs[sid]
                    if let inference = rec.sessionInference ?? oldInference {
                        pendingInference[sid] = inference
                    }
                    if pendingBindings.count + pendingInference.count >= 64 {
                        report.unavailableModels += await Self.restoreSessionPreferences(bindings: pendingBindings, inference: pendingInference)
                        pendingBindings.removeAll(keepingCapacity: true)
                        pendingInference.removeAll(keepingCapacity: true)
                    }
                    await store.markDirty(recordType: "Session", recordId: sid)
                case .skippedLocalNewer:
                    report.skipped += 1
                    allowedSessions.insert(sid)
                case .skippedNoParent: report.skipped += 1
                }
            }
        } catch {
            _ = await Self.restoreSessionPreferences(bindings: pendingBindings, inference: pendingInference)
            throw error
        }
        report.unreadable += sessions.unreadable
        report.unavailableModels += await Self.restoreSessionPreferences(bindings: pendingBindings, inference: pendingInference)

        let messages = BackupJSONLReader<RawMessage>(directory: dataDir, base: "messages")
        while let msg = try messages.next() {
            guard allowedSessions.contains(msg.sessionId) else { report.skipped += 1; continue }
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
                // [T-token-attribution-snapshot] RawMessage decodes these
                // straight from the package; nil for older packages.
                modelId: msg.modelId, modelDisplayName: msg.modelDisplayName,
                providerType: msg.providerType,
                providerInstanceId: msg.providerInstanceId,
                errorInfo: msg.errorInfo,
                reasoningEchoJSON: msg.reasoningEchoJSON)
            switch outcome {
            case .inserted:
                report.imported += 1
                await store.markDirty(recordType: "Message", recordId: msg.id)
            case .updated:
                report.updated += 1
                await store.markDirty(recordType: "Message", recordId: msg.id)
            case .skippedLocalNewer, .skippedNoParent: report.skipped += 1
            }
        }

        report.unreadable += messages.unreadable
        let markers = BackupJSONLReader<CompactMarker>(directory: dataDir, base: "compact_markers")
        while let marker = try markers.next() {
            guard allowedSessions.contains(marker.sessionId) else { report.skipped += 1; continue }
            switch await store.restoreCompactMarker(marker) {
            case .inserted: report.imported += 1
            case .updated: report.updated += 1
            case .skippedLocalNewer, .skippedNoParent: report.skipped += 1
            }
        }

        report.unreadable += markers.unreadable

        // Session file trees: rebuild <sid>/ wholesale (§8.3).
        let files = try restoreFileTree(
            root: root, fileIndex: fileIndex, category: .chats,
            destinationFor: { path in
                // "chats/<sid>/<rel…>" → Library/PsycheChat/psyche/<sid>/<rel…>
                let parts = path.split(separator: "/", maxSplits: 2).map(String.init)
                guard parts.count >= 3, parts[0] == "chats",
                      allowedSessions.contains(parts[1]) else { return nil }
                return AIChatViewModel.psychePersistentBase
                    .appendingPathComponent(parts[1], isDirectory: true)
                    .appendingPathComponent(parts[2])
            })
        report.skipped += files.preserved
        report.filesWritten += files.written
        report.bytesWritten += files.bytes
        report.missingBlobs += files.missingBlobs

        // Old packages may contain chats without a Bot category. Migrate only
        // rows actually written by this import, after restoring their files.
        if !writtenSessionIds.isEmpty {
            await BotStore.shared.migrateLegacyOrphanSessions(only: writtenSessionIds)
        }
        return report
    }

    /// Keep local explicit choices when merging an older backup. An inherited
    /// local choice may be replaced by an explicit choice from the package.
    /// References remain intact even if the provider has not been restored or
    /// authenticated yet, and always include the provider identity.
    @MainActor
    private static func restoreSessionPreferences(bindings: [String: SessionModelBinding],
                                                  inference: [String: SessionInferenceConfig]) -> Int {
        guard !bindings.isEmpty || !inference.isEmpty else { return 0 }
        let store = ProviderConfigStore.shared
        var config = store.config
        var changed = false
        for (id, incoming) in bindings {
            if var local = config.sessionBindings[id] {
                var updated = false
                if local.inheritsPrimary == true, incoming.inheritsPrimary != true {
                    local.primarySource = incoming.primarySource
                    local.inheritsPrimary = incoming.inheritsPrimary
                    updated = true
                }
                if local.subModelSource == nil, let sub = incoming.subModelSource {
                    local.subModelSource = sub
                    updated = true
                }
                if updated { config.sessionBindings[id] = local; changed = true }
            } else {
                config.sessionBindings[id] = incoming
                changed = true
            }
        }
        for (id, incoming) in inference {
            if let local = config.sessionInferenceConfigs[id] {
                guard local.inheritsThinkingLevel == true, incoming.inheritsThinkingLevel != true else { continue }
            }
            config.sessionInferenceConfigs[id] = incoming
            changed = true
        }
        if changed {
            store.config = config
            store.save()
        }
        return bindings.keys.filter { id in
            guard let binding = config.sessionBindings[id] else { return false }
            if binding.inheritsPrimary != true,
               case .failure = store.checkedEntry(store.entry(for: binding.primarySource.preferredReference)) { return true }
            if let sub = binding.subModelSource,
               case .failure = store.checkedEntry(store.entry(for: sub.preferredReference)) { return true }
            return false
        }.count
    }

    /// Restore a room only after its bots exist. A colliding room remains
    /// untouched, including its files. The store inserts history without
    /// scheduling deliveries or agent turns.
    private func importRooms(root: URL, fileIndex: [BackupFileIndexEntry]) async throws
        -> (created: Set<String>, imported: Int, skipped: Int, unreadable: Int,
            files: Int, bytes: Int64, missing: Int) {
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let rooms = BackupJSONLReader<BotRoom>(directory: dataDir, base: "rooms", preciseDates: true)
        let messages = BackupJSONLReader<BotRoomMessage>(directory: dataDir, base: "room_messages", preciseDates: true)
        let spool = try BackupRoomHistorySpool(parent: root)
        var invalidMessages = 0
        while let message = try messages.next() {
            guard BackupRoomArchive.validRoomId(message.roomId), !message.id.isEmpty else {
                invalidMessages += 1
                continue
            }
            try spool.append(message)
        }
        try spool.finishWriting()
        let store = ChatStore.shared
        let fm = FileManager.default
        var created = Set<String>()
        var imported = 0, skipped = 0, unreadable = messages.unreadable + invalidMessages, files = 0, missing = 0
        var bytes: Int64 = 0
        var index: [String: BackupFileIndexEntry] = [:]
        for entry in fileIndex where entry.category == BackupCategory.chats.rawValue
            && entry.path.hasPrefix("rooms/") {
            if index[entry.path] != nil {
                throw BackupError.writeFailed("Duplicate room attachment path", underlying: nil)
            }
            index[entry.path] = entry
        }
        var visited = Set<String>()
        while let room = try rooms.next() {
            try Task.checkCancellation()
            visited.insert(room.id)
            guard BackupRoomArchive.validRoomId(room.id) else { unreadable += 1; continue }
            if await store.getRoom(room.id) != nil { skipped += 1; continue }
            let historyFile = spool.file(for: room.id)
            let history = historyFile.map { BackupJSONLReader<BotRoomMessage>(files: [$0], preciseDates: true) }
            var ownedFiles: [URL] = []
            var seen = Set<String>()
            var roomBytes: Int64 = 0
            do {
                let dir = BotRoomAttachmentStorage.directory(forRoomId: room.id)
                let rootPath = BotRoomAttachmentStorage.rootURL.resolvingSymlinksInPath().standardizedFileURL.path
                let expectedDir = rootPath + "/" + room.id
                guard dir.resolvingSymlinksInPath().standardizedFileURL.path == expectedDir else {
                    throw BackupError.writeFailed("Unsafe room attachment directory", underlying: nil)
                }
                while let message = try history?.next() {
                    guard message.roomId == room.id else {
                        throw BackupError.writeFailed("Invalid room history", underlying: nil)
                    }
                    for attachment in message.attachments {
                        guard let path = BackupRoomArchive.attachmentPath(roomId: room.id, attachment: attachment) else {
                            throw BackupError.writeFailed("Invalid room attachment path", underlying: nil)
                        }
                        guard seen.insert(path).inserted else { continue }
                        guard let entry = index[path], entry.skipped == nil,
                              let sha = entry.sha256, BackupRoomArchive.isDigest(sha) else {
                            missing += 1
                            continue
                        }
                        let blob = root.appendingPathComponent("blobs")
                            .appendingPathComponent(String(sha.prefix(2))).appendingPathComponent(sha)
                        guard fm.fileExists(atPath: blob.path),
                              try BackupBlobStore.sha256OfFile(at: blob) == sha else {
                            missing += 1
                            continue
                        }
                        let dest = BotRoomAttachmentStorage.fileURL(for: attachment)
                        guard dest.resolvingSymlinksInPath().standardizedFileURL.path
                                .hasPrefix(expectedDir + "/") else {
                            throw BackupError.writeFailed("Unsafe room attachment path", underlying: nil)
                        }
                        if fm.fileExists(atPath: dest.path) {
                            guard try BackupBlobStore.sha256OfFile(at: dest) == sha else {
                                throw BackupError.writeFailed("Room attachment already exists", underlying: nil)
                            }
                            continue
                        }
                        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                        let staged = dir.appendingPathComponent(".restore-\(UUID().uuidString).tmp")
                        defer { try? fm.removeItem(at: staged) }
                        try copyRestoreBlob(from: blob, to: staged)
                        try fm.moveItem(at: staged, to: dest)
                        ownedFiles.append(dest)
                        roomBytes += entry.size
                    }
                }
                if let history, history.unreadable > 0 {
                    throw BackupError.writeFailed("Invalid staged room history", underlying: nil)
                }
                guard try await store.restoreRoom(room, historyFile: historyFile) else {
                    throw BackupError.writeFailed("Could not restore room or its members", underlying: nil)
                }
                created.insert(room.id)
                imported += 1 + (spool.counts[room.id] ?? 0)
                files += ownedFiles.count
                bytes += roomBytes
            } catch {
                for file in ownedFiles { try? fm.removeItem(at: file) }
                if error is CancellationError { throw error }
                unreadable += 1
                logger.error("[Restore] Could not restore room \(room.id): \(error.localizedDescription)")
            }
        }
        unreadable += rooms.unreadable
        for (id, count) in spool.counts where !visited.contains(id) { skipped += count }
        return (created, imported, skipped, unreadable, files, bytes, missing)
    }

    // MARK: - Bots

    /// Merge Bot profiles (last-writer-wins on `updated_at`) and rebuild each
    /// restored Bot's `bots/<id>/` directory.
    ///
    /// Runs BEFORE chats (see `orderedCategories`) so the conversation
    /// segments that follow find their Bot.
    private func importBots(root: URL, fileIndex: [BackupFileIndexEntry]) async throws
        -> CategoryReport {
        var report = CategoryReport(category: BackupCategory.bots.rawValue)
        let store = ChatStore.shared
        let dataDir = root.appendingPathComponent("data", isDirectory: true)

        let references: BackupSessionModelReferences = {
            guard let data = try? Data(contentsOf: root.appendingPathComponent("data/provider_config.json")) else {
                return BackupSessionModelReferences([])
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let config = try? decoder.decode(ProviderConfig.self, from: data)
            return BackupSessionModelReferences(config?.modelEntries ?? [])
        }()
        var restoredIds = Set<String>()
        for var rec in try readJSONL(dataDir, base: "bots", as: BackupBotRecord.self) {
            if let model = rec.modelIdOverride {
                rec.modelIdOverride = references.legacySource(model).preferredReference
            }
            // The id becomes a path component below; anything that could
            // escape `bots/` is refused, exactly like the live code paths.
            guard BotDirectoryLayout.isValidBotId(rec.id) else {
                logger.error("[Restore] REJECTED Bot with unsafe id in package")
                report.unreadable += 1
                continue
            }
            switch await store.restoreBot(rec) {
            case .imported: report.imported += 1
            case .updated: report.updated += 1
            case .skipped:
                report.skipped += 1
                continue
            case .failed:
                report.unreadable += 1
                continue
            }
            restoredIds.insert(rec.id)
            if let model = rec.modelIdOverride {
                let unavailable = await MainActor.run { () -> Bool in
                    if case .failure = ProviderConfigStore.shared.chatModel(sessionId: nil, botModelId: model) { return true }
                    return false
                }
                if unavailable { report.unavailableModels += 1 }
            }
        }

        // Only Bots that actually won above get their files rewritten: a Bot
        // kept because the local copy is newer must keep its local files too.
        let wanted = restoredIds
        let files = try restoreFileTree(
            root: root, fileIndex: fileIndex, category: .bots,
            destinationFor: { path in
                // "bots/<id>/<rel…>" → <botsRoot>/<id>/<rel…>
                let parts = path.split(separator: "/", maxSplits: 2,
                                       omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 3, parts[0] == "bots",
                      !parts[2].isEmpty,
                      wanted.contains(parts[1]),
                      BotDirectoryLayout.isValidBotId(parts[1]) else { return nil }
                // The containment check only bounds the whole `bots/` root; a
                // `..` here could still land in a DIFFERENT Bot's directory.
                guard !parts[2].split(separator: "/").contains("..") else { return nil }
                return BotDirectoryLayout.botRoot(for: parts[1])
                    .appendingPathComponent(parts[2])
            })
        report.skipped += files.preserved
        report.filesWritten = files.written
        report.bytesWritten = files.bytes
        report.missingBlobs = files.missingBlobs

        // Empty directories are not always in the index, and a package from a
        // Bot with no files still needs its skeleton and a SOUL.md.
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
        report.skipped += files.preserved
        report.filesWritten = files.written
        report.bytesWritten = files.bytes
        report.missingBlobs = files.missingBlobs
        // Per §3.2 no meta.db write is needed: every mount re-walks this
        // directory and re-registers rows, so the guest sees the files after the
        // next boot.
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
        for rec in try readJSONL(dataDir, base: "skills", as: SkillRecord.self) {
            // importSkillFromSync preserves the id and applies its own LWW,
            // which is exactly Merge semantics; it also skips markDirty, so the
            // rescan below stages the changes instead.
            // [T-skill-restore-untitled] Pass the name the backup recorded.
            // It is only consulted if parsing rec.body fails to yield one —
            // a skill whose SKILL.md has malformed frontmatter would otherwise
            // restore as "Untitled Skill" despite the backup knowing better.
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
        report.skipped += files.preserved
        report.filesWritten = files.written
        report.bytesWritten = files.bytes
        report.missingBlobs = files.missingBlobs

        // [T-ios-skill-backup-fakefs] Make the restored bundled files visible
        // to the guest NOW. restoreFileTree only copies blobs into the App
        // Group directory; unlike SKILL.md (importSkillFromSync → syncToRootfs
        // → ensureFakefsMetadata) nothing above registered these paths in
        // iSH's meta.db. Shared Files can skip that because every mount
        // re-walks its directory (see importSharedFiles) — but a skill's
        // scripts have to run right after the restore, not after the next
        // cold start. Same per-file registration importFromArchive and the
        // GitHub importer do, batched per skill directory; idempotent, so
        // skills whose files already had rows are unaffected.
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

            // Identical content is a skip, not an import.
            //
            // mtime cannot decide this: ZIP timestamps have 2-second
            // resolution and extraction does not preserve the original mtime
            // at all, so the package copy's date is meaningless. Restoring a
            // package onto the device that produced it was reporting all five
            // memory files as freshly "imported" — a report the user would
            // read as "5 files changed" when nothing did. These files are
            // small (a few KB), so hashing them is cheap and exact.
            if let localData = try? Data(contentsOf: to),
               let pkgData = try? Data(contentsOf: from),
               localData == pkgData {
                report.skipped += 1
                continue
            }
            // Without a trustworthy original timestamp, keep the current
            // memory when the package contains a different file.
            if fm.fileExists(atPath: to.path) {
                report.skipped += 1
                continue
            }
            do {
                try fm.copyItem(at: from, to: to)
                report.imported += 1
            } catch {
                report.unreadable += 1
            }
        }

        // SOUL.md is cached in memory; a raw file write leaves that cache stale
        // until something else refreshes it.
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
        guard let publicConfig = try? decoder.decode(ProviderConfig.self, from: data) else {
            report.unreadable += 1
            return report
        }
        let config = try await MainActor.run {
            try BackupSecretsImporter.providerConfig(from: root, publicConfig: publicConfig)
        }
        // Restore an archive only once per provider and composite model key.
        // Different providers may legitimately use the same wire model name.
        var unique = config
        var instanceIds = Set<String>()
        unique.instances.removeAll { !instanceIds.insert($0.id).inserted }
        var modelIds = Set<String>()
        unique.modelEntries.removeAll { !modelIds.insert($0.id).inserted }
        let merged = unique

        let before = await MainActor.run { ProviderConfigStore.shared.config.instances.count }
        if #available(iOS 17.0, *) {
            await CloudSyncEngine.mergeProviderConfigForRestore(merged)
        } else {
            await MainActor.run { Self.mergeProviderConfigFallback(merged) }
        }
        // A provider can already exist locally without having fetched its model
        // list. Preserve its backed-up catalog rows so restored chats and Bots
        // can resolve their exact provider/model references immediately.
        await MainActor.run { Self.restoreMissingModelEntries(merged.modelEntries) }
        let after = await MainActor.run { ProviderConfigStore.shared.config.instances.count }

        // Report what the merge actually did, not the package's instance count:
        // an instance already present locally is not a new arrival.
        //
        // [T-backup-provider-false-updated] `updated` used to be
        // `config.instances.count - imported`, i.e. "every instance in the
        // package that wasn't newly inserted" — with no content comparison at
        // all. Both mergers here are union-by-id and SKIP anything already
        // present (mergeProviderConfigFallback appends only when the id is
        // absent; CloudSyncEngine's restore merge behaves the same way), so
        // those instances were not updated — they were left untouched.
        // Restoring a package onto the device that produced it therefore
        // reported "Updated 9" while changing nothing, which is the reported
        // symptom. Count them as `skipped`, which is what actually happened
        // and what every other category (chats via LWW, memory via content
        // hash) already reports for an unchanged item.
        report.imported = max(0, after - before)
        report.skipped = max(0, config.instances.count - report.imported)

        // [T-backup-thinking-rules] AFTER the instance merge, never before: a
        // rule's `instance_id` points at a ProviderInstance, so importing rules
        // first would attach them to instances that do not exist yet and they
        // would resolve to nothing, silently.
        //
        // Absent in packages written by older builds — that is not an error,
        // the file simply isn't there and `readJSONL` returns [].
        let rules = try readJSONL(root.appendingPathComponent("data", isDirectory: true),
                              base: "thinking_rules", as: BackupThinkingRuleRecord.self)
        if !rules.isEmpty {
            let outcome = await Self.importThinkingRules(rules)
            report.imported += outcome.written
            report.skipped += outcome.skipped
        }

        let agents = try readJSONL(root.appendingPathComponent("data", isDirectory: true),
                               base: "sub_agents", as: BackupSubAgentRecord.self)
        if !agents.isEmpty {
            let outcome = await Self.importSubAgents(agents)
            report.imported += outcome.written
            report.skipped += outcome.skipped
        }

        // §3.3: credentials belong to this category and restore with it.
        // Absent for a "share copy" package, which is why nil is not an error.
        let credentialIds = await MainActor.run { () -> Set<String> in
            let local = ProviderConfigStore.shared.config.instances
            return Set(config.instances.compactMap { incoming in
                guard let current = local.first(where: { $0.id == incoming.id }),
                      current.providerType == incoming.providerType,
                      current.credentialType == incoming.credentialType,
                      current.customBaseURL == incoming.customBaseURL,
                      current.azureMode == incoming.azureMode else { return nil }
                return incoming.id
            })
        }
        if let creds = await MainActor.run(body: {
            BackupSecretsImporter.restoreProviders(from: root, instanceIds: credentialIds)
        }) {
            report.credentialsRestored = creds.providersRestored
            report.credentialsKept = creds.providersSkippedExisting
        }
        return report
    }

    /// [T-subagent-own-store] Merge restored sub agents into SubAgentStore.
    ///
    /// Delegates to `SubAgentRoster.merge`, the same function the iCloud
    /// hydrator uses, rather than writing a second merge. That gives the
    /// restore the same properties for free:
    ///   * a LOCAL definition with a newer `updatedAt` wins, so restoring an
    ///     older package cannot roll back an agent edited since;
    ///   * a package agent whose NAME collides with a local one collapses
    ///     deterministically instead of producing two entries the model cannot
    ///     tell apart;
    ///   * `normalize` still bounds the count and keeps the built-in first.
    ///
    /// Nothing is deleted — merge is a union, which is what the restore
    /// confirmation promises.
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
                modelEntryId: r.modelEntryId,
                // [T-subagent-thinking-override] Absent in a package written
                // before the field existed → nil → "not set".
                thinkingLevelOverride: r.thinkingLevelOverride
                    .flatMap { ThinkingLevel.parse($0) },  // Android writes "HIGH"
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
            // Push the restored roster to this device's peers, the same way a
            // local edit would.
            store.markAllDirty()
        }
        logger.info("[Restore] sub agents: \(written) applied, \(skipped) skipped (local newer or unchanged)")
        return (written, skipped)
    }

    /// [T-backup-thinking-rules] Merge restored thinking rules into the
    /// provider DB.
    ///
    /// Deliberately delegates to `upsertThinkingRuleFromInbound`, the same call
    /// the iCloud sync hydrator uses, rather than writing a second merge:
    ///   * conflict is resolved by id (`ON CONFLICT(id) DO UPDATE`);
    ///   * a LOCAL row with an equal-or-newer `updated_at` wins, so restoring
    ///     an older package cannot roll back a rule edited since;
    ///   * it hard-codes `is_builtin = 0`, so nothing arriving from a package
    ///     can ever masquerade as a built-in rule.
    ///
    /// Returns (written, skipped) so the caller reports what actually changed
    /// rather than counting every record in the file as an import — the same
    /// distinction [T-backup-provider-false-updated] restored for instances.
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
        // The resolver reads rules through a process-wide cache, so a restore
        // that only touched SQLite would not affect the next request until the
        // app restarted.
        await ProviderConfigStore.shared.reloadThinkingRuleCache()
        logger.info("[Restore] thinking rules: \(written) applied, \(skipped) skipped (local newer or unchanged)")
        return (written, skipped)
    }


    /// model-entry overlay or tombstone reconciliation — those matter for
    /// device-to-device convergence, not for "put my backup back" — but it
    /// must never delete, which is the property that was broken.
    @MainActor
    private static func restoreMissingModelEntries(_ entries: [ModelEntry]) {
        let store = ProviderConfigStore.shared
        var config = store.config
        let instances = Set(config.instances.map(\.id))
        var existing = Set(config.modelEntries.map(\.id))
        var changed = false
        for entry in entries where instances.contains(entry.providerInstanceId) {
            if existing.insert(entry.id).inserted {
                config.modelEntries.append(entry)
                changed = true
            }
        }
        if changed {
            store.config = config
            store.save()
        }
    }

    @MainActor
    static func mergeProviderConfigFallback(_ remote: ProviderConfig) {
        let store = ProviderConfigStore.shared
        var local = store.config

        // [T-backup-restore-order] Restore the BACKUP's order, then keep
        // local-only items after it.
        //
        // Appending backup items to the end preserved neither side's
        // arrangement: the provider list is drag-reorderable and its order
        // lives in the array itself (ProviderConfigDB writes the array index
        // into `sort_order`), so a restore used to leave the list looking
        // shuffled — the reported "恢复会把服务商、分组的排序全部打乱".
        //
        // Local wins on CONTENT for an id present on both sides (this path is
        // deliberately additive and never overwrites), but the package decides
        // POSITION for the items it carries.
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
        local.agentLoopModelEntryIds = Array(
            Set(local.agentLoopModelEntryIds).union(remote.agentLoopModelEntryIds))

        // [T-backup-restore-tombstone] This path already brings a deleted item
        // back (it appends by id and never consults tombstones), but it left
        // the item's tombstone in place. Every later run of the shared merger
        // starts by removing tombstoned ids, so the next restore or legacy
        // snapshot merge would delete the group again. Clear the tombstones
        // of everything the package carries, the same rule as the iOS 17 path.
        local.deletedInstances = ProviderConfigTombstone.survivingRestore(
            local.deletedInstances, restoring: Set(remote.instances.map(\.id)))
        local.deletedModelEntries = ProviderConfigTombstone.survivingRestore(
            local.deletedModelEntries, restoring: Set(remote.modelEntries.map(\.id)))

        store.applyConfig(local)
    }

    // MARK: - MCP servers

    private func importMCPServers(root: URL) async throws -> CategoryReport {
        var report = CategoryReport(category: BackupCategory.mcpServers.rawValue)
        let src = root.appendingPathComponent("data/mcp_servers.json")
        let fm = FileManager.default
        guard fm.fileExists(atPath: src.path) else { return report }
        guard let publicConfig = try JSONSerialization.jsonObject(with: Data(contentsOf: src)) as? [String: Any] else {
            throw BackupError.writeFailed("Invalid MCP configuration", underlying: nil)
        }
        let incoming = try await MainActor.run {
            try BackupSecretsImporter.mcpConfig(from: root, publicConfig: publicConfig)
        }
        guard let servers = incoming["mcpServers"] as? [String: Any] else {
            throw BackupError.writeFailed("Invalid MCP configuration", underlying: nil)
        }
        let dst = MCPStore.syncFileURL
        var local: [String: Any] = ["mcpServers": [:]]
        if fm.fileExists(atPath: dst.path) {
            guard let value = try JSONSerialization.jsonObject(with: Data(contentsOf: dst)) as? [String: Any] else {
                throw BackupError.writeFailed("Invalid local MCP configuration", underlying: nil)
            }
            local = value
        }
        var localServers = local["mcpServers"] as? [String: Any] ?? [:]
        var inserted = Set<String>()
        var matching = Set<String>()
        for (id, server) in servers {
            if let existing = localServers[id] {
                if try BackupCredentialScope.canonicalJSON(existing) == BackupCredentialScope.canonicalJSON(server) {
                    matching.insert(id)
                }
                report.skipped += 1
                continue
            }
            localServers[id] = server
            inserted.insert(id)
            report.imported += 1
        }
        if !inserted.isEmpty {
            local["mcpServers"] = localServers
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try BackupCredentialScope.canonicalJSON(local).write(to: dst, options: .atomic)
        }
        // The store caches servers in memory; scanExternalChanges reloads from
        // disk, stamps updatedAt and marks each changed server dirty.
        let credentialIds = inserted.union(matching)
        let creds = await MainActor.run {
            MCPStore.shared.scanExternalChanges()
            return BackupSecretsImporter.restoreMCP(from: root, serverIds: credentialIds)
        }
        report.credentialsRestored = creds?.mcpOAuthRestored ?? 0
        report.credentialsKept = creds?.mcpOAuthSkippedExisting ?? 0
        return report
    }

    // MARK: - Environment variables

    /// MERGE, never replace.
    ///
    /// Restoring must not cost the user variables this device already has —
    /// including ones created after the backup was taken. So an existing key is
    /// left exactly as it is (entry AND value), and only genuinely new keys are
    /// added. That also makes restoring the same package twice a no-op.
    ///
    /// Values arrive separately, via secrets.json under the credential policy,
    /// and only in an encrypted package. A variable restored without its value
    /// is created with an empty one: visible in the list, flagged by its own
    /// empty state, and waiting to be filled in — which is far better than the
    /// variable not existing at all and the user not knowing it is missing.
    private func importEnvironmentVariables(root: URL) async throws -> CategoryReport {
        var report = CategoryReport(category: BackupCategory.environmentVariables.rawValue)
        let src = root.appendingPathComponent("data/env_vars.json")
        guard FileManager.default.fileExists(atPath: src.path) else { return report }

        let data = try Data(contentsOf: src)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // [T-envvar-disable] EnvVarBackupEntry reads `enabled` (missing in an
        // older backup → enabled).
        let incoming = try decoder.decode([EnvVarBackupEntry].self, from: data)

        // [T-envvar-backup-values] Values first (secrets.json, never
        // overwriting), so the variables created below pick them up even when
        // the Providers category - whose credential pass used to be the only
        // writer of these values - is not part of this restore.
        await MainActor.run {
            _ = BackupSecretsImporter.restoreEnvVarValues(from: root, allowedNames: Set(incoming.map(\.key)))
        }

        // [T-swift6-sendable-hop] The hop is a @Sendable closure, so it may not
        // mutate the `report` accumulator; return the deltas and fold them in
        // here instead.
        let (importedCount, skippedCount) = await MainActor.run { () -> (imported: Int, skipped: Int) in
            var imported = 0
            var skipped = 0
            let store = EnvVarStore.shared
            var existing = Set(store.entries.map(\.key))
            for entry in incoming {
                // An existing variable of that name is left exactly as it is,
                // its enabled state included (never overwrite).
                guard !existing.contains(entry.key) else {
                    skipped += 1
                    continue
                }
                // The secrets importer may already have written this key's
                // value into the Keychain; keep it rather than blanking it.
                let value = EnvVarStore.loadValueSync(forKey: entry.key) ?? ""
                store.add(key: entry.key, value: value, note: entry.note)
                existing.insert(entry.key)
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

        // The database upserts increment counters. Preserve existing local
        // rows and skip duplicate keys when the same package is restored again.
        struct ConfusionKey: Hashable { let phonetic: String; let term: String; let locale: String }
        struct VocabularyKey: Hashable { let term: String; let locale: String }
        let confusion = await db.allConfusion(orderBy: "lastSeen", locale: nil, limit: Int(Int32.max))
        let vocabulary = await db.allVocabulary(orderBy: "lastSeen", limit: Int(Int32.max))
        var confusionKeys = Set(confusion.map { ConfusionKey(phonetic: $0.phoneticKey, term: $0.correctedTerm, locale: $0.locale) })
        var vocabularyKeys = Set(vocabulary.map { VocabularyKey(term: $0.term, locale: $0.locale) })
        for rec in try readJSONL(dataDir, base: "voice_correction", as: ConfusionRecord.self)
        where !rec.correctedTerm.isEmpty {
            try Task.checkCancellation()
            guard confusionKeys.insert(ConfusionKey(phonetic: rec.phoneticKey, term: rec.correctedTerm, locale: rec.locale)).inserted else {
                report.skipped += 1
                continue
            }
            await db.upsertConfusion(
                phoneticKey: rec.phoneticKey,
                originalVariant: rec.variants.first ?? rec.correctedTerm,
                correctedTerm: rec.correctedTerm, locale: rec.locale,
                contextSample: nil, asrProvider: "restore", source: rec.source)
            report.imported += 1
        }
        for rec in try readJSONL(dataDir, base: "voice_correction", as: VocabularyRecord.self)
        where !rec.term.isEmpty {
            try Task.checkCancellation()
            guard vocabularyKeys.insert(VocabularyKey(term: rec.term, locale: rec.locale)).inserted else {
                report.skipped += 1
                continue
            }
            await db.upsertVocabulary(
                term: rec.term, phoneticKey: rec.phoneticKey, locale: rec.locale,
                posTag: rec.posTag, backgroundRank: rec.backgroundRank.map { Int(Int32(clamping: $0)) },
                occurrences: min(max(rec.frequency, 1), Int(Int32.max)),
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
    ///
    /// Single source of truth for the containment check below, kept next to it
    /// so a new category cannot be added with a destination mapping but no
    /// bound.
    func containmentRoot(for category: BackupCategory) -> URL {
        switch category {
        case .chats: return AIChatViewModel.psychePersistentBase
        case .sharedFiles: return AIChatViewModel.psycheSharedPersistentDir
        case .skills: return AIChatViewModel.psycheSkillsPersistentDir
        case .memory: return AIChatViewModel.psycheMemoryPersistentDir
        case .bots: return BotDirectoryLayout.botsRootURL
        case .providers, .mcpServers, .voiceCorrections, .environmentVariables:
            // These write single known files, not index-driven trees; give them
            // the app-group root so the check is still meaningful if one ever
            // starts using restoreFileTree.
            return AIChatViewModel.psycheAppGroupRoot
        }
    }

    /// True when `url` really resolves inside `root`.
    ///
    /// Compares STANDARDIZED, SYMLINK-RESOLVED paths and requires a trailing
    /// separator on the prefix, so `/a/b-evil` is not accepted as being inside
    /// `/a/b`.
    ///
    /// The two steps are complementary and both are needed:
    ///   - `standardizedFileURL` is purely lexical — it collapses `.`, `..` and
    ///     redundant separators without touching the filesystem, and explicitly
    ///     does NOT resolve symlinks.
    ///   - `resolvingSymlinksInPath()` is the filesystem half. Without it a
    ///     symlink anywhere in the path (a parent component inside the root, or
    ///     the leaf itself) could point outside `root` while the lexical form
    ///     still looked contained. `psycheAppGroupRoot`'s shared/skills/memory
    ///     are exposed to iOS Files via the FileProvider extension, so their
    ///     contents are not solely under this app's control.
    ///
    /// [T-ios-restore-symlink-containment] BOTH sides must be resolved, and
    /// resolving only one is worse than resolving neither. On iOS `/var` is a
    /// symlink to `/private/var`, and the container APIs
    /// (`containerURL(forSecurityApplicationGroupIdentifier:)`,
    /// `urls(for:.documentDirectory)`) hand back the UNRESOLVED `/var/…` form.
    /// Resolve just the target and it becomes `/private/var/…` while the base
    /// stays `/var/…`; the prefix test is then always false and every file in
    /// every category is rejected — i.e. restore silently stops working
    /// entirely. Resolving both keeps them in the same form.
    ///
    /// Note `resolvingSymlinksInPath()` leaves a non-existent trailing
    /// component untouched (it only resolves the portion that exists), so the
    /// normal case — writing a file that is not there yet — is unaffected.
    func isContained(_ url: URL, within root: URL) -> Bool {
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        let target = url.standardizedFileURL.resolvingSymlinksInPath().path
        return target == base || target.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    /// Write a category's files back out of `blobs/` using the index.
    /// - Parameter containmentRootOverride: the root that destinations must
    ///   stay inside. Defaults to `containmentRoot(for:)`, i.e. the real
    ///   category directory — production never passes this. It exists so tests
    ///   can exercise the blob-accounting logic against a temp directory
    ///   WITHOUT weakening the [B1] path-traversal guard, which would otherwise
    ///   reject every test destination before the code under test is reached.
    ///   The guard still runs; only the root it enforces is injectable.
    func restoreFileTree(root: URL,
                         fileIndex: [BackupFileIndexEntry],
                         category: BackupCategory,
                         containmentRootOverride: URL? = nil,
                         destinationFor: (String) -> URL?)
        throws -> (written: Int, bytes: Int64, missingBlobs: Int, preserved: Int) {
        let fm = FileManager.default
        var written = 0
        var bytes: Int64 = 0
        var rejectedPaths = 0
        var missingBlobs = 0
        var preserved = 0

        for entry in fileIndex where entry.category == category.rawValue {
            try Task.checkCancellation()
            // §3.4 tombstones carry no content by design — counted, not written.
            if entry.skipped != nil { continue }
            guard let dest = destinationFor(entry.path) else { continue }

            // [T-ios-backup-restore-path-traversal] `entry.path` comes from
            // files.index.jsonl INSIDE the package, which is attacker-controlled
            // whenever a user restores a file someone sent them — and this
            // feature exists to accept packages from AirDrop / Files / share
            // links. `URL.appendingPathComponent` does not standardize, and
            // `copyItem` lets the kernel resolve `..`, so a path like
            // "chats/<sid>/../../../evil" resolved to <sandbox>/Library/evil
            // and wrote attacker bytes outside the intended directory.
            //
            // Note the ZIP extractor's own traversal guard does NOT cover this:
            // the archive's entry names are all benign (`blobs/<xx>/<sha>`) and
            // the malicious path lives in the index CONTENT.
            //
            // Containment is checked on the standardized path, which is what
            // the filesystem will actually use.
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
            // [review S7] The index says this file is in the package, but its
            // content blob isn't there. The export is not a snapshot: a file
            // written between the index pass and the blob copy can be recorded
            // and then not stored. This used to `continue` silently — the file
            // simply never appeared and the restore still reported success,
            // which is the one outcome a backup tool must never produce.
            // Counted here and surfaced in the report instead.
            guard fm.fileExists(atPath: blob.path) else {
                logger.warning("[Restore] index references a blob that is not in the package: \(entry.path) sha=\(sha.prefix(12))")
                missingBlobs += 1
                continue
            }

            try? fm.createDirectory(at: dest.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            do {
                // Merge preserves every existing file, even when an old
                // package has no trustworthy modification timestamp. Moving
                // the staged copy without replacing also protects against a
                // file created between the existence check and the move.
                if fm.fileExists(atPath: dest.path) {
                    preserved += 1
                    continue
                }
                let staged = dest.deletingLastPathComponent()
                    .appendingPathComponent(".restore-\(UUID().uuidString).tmp")
                defer { try? fm.removeItem(at: staged) }
                try copyRestoreBlob(from: blob, to: staged)
                try fm.moveItem(at: staged, to: dest)
                written += 1
                bytes += entry.size
            } catch {
                if error is CancellationError { throw error }
                if fm.fileExists(atPath: dest.path) { preserved += 1; continue }
                throw BackupError.writeFailed("Could not restore \(entry.path)", underlying: error)
            }
        }
        if rejectedPaths > 0 {
            logger.error("[Restore] \(rejectedPaths) path(s) in \(category.rawValue) were rejected for escaping their root")
        }
        if missingBlobs > 0 {
            logger.error("[Restore] \(category.rawValue): \(missingBlobs) file(s) referenced by the index are MISSING from the package")
        }
        return (written, bytes, missingBlobs, preserved)
    }

    /// Copy in bounded chunks so cancellation can interrupt a large attachment.
    private func copyRestoreBlob(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        guard fm.createFile(atPath: destination.path, contents: nil) else {
            throw BackupError.writeFailed("Could not stage backup file", underlying: nil)
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        while true {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty else { break }
            try output.write(contentsOf: chunk)
        }
    }

    /// Read every shard of a JSONL stream, unwrapping the `t`/`v`/`d` envelope.
    func readJSONL<T: Codable>(_ dir: URL, base: String, as type: T.Type,
                               preciseDates: Bool = false) throws -> [T] {
        let reader = BackupJSONLReader<T>(directory: dir, base: base, preciseDates: preciseDates)
        var out: [T] = []
        while let record = try reader.next() { out.append(record) }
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
            await BotRoomStore.shared.reload()
            // Refresh single chats as well.
            await MainActor.run {
                NotificationCenter.default.post(name: .cloudSyncDidFetchChanges, object: nil)
            }
        }
    }
}
