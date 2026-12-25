import CloudKit
import Combine
import CryptoKit
import Darwin
import Foundation

private enum RoomCloudAccountError: LocalizedError {
    case changed
    var errorDescription: String? {
        AppLocalized("The iCloud account changed. Group sync is paused until you choose an account.")
    }
}

/// Room sync is opt-in even for someone who already syncs personal chats.
/// A changed room and its catalog entry commit atomically in a private zone.
@MainActor
final class RoomCloudSync: ObservableObject {
    static let shared = RoomCloudSync()
    static let preference = "cloudSync.v2.rooms"
    @Published private(set) var status = ""
    @Published private(set) var accountChanged = false
    private var scheduled: Task<Void, Never>?
    private var running: Task<Void, Never>?
    private var needsAnotherPass = false
    private let transport = RoomCloudTransport()

    func schedule(immediate: Bool = false) {
        guard RoomCloudTransport.enabled else { stop(); return }
        guard running == nil else { needsAnotherPass = true; return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            if !immediate {
                do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
            }
            guard let self, !Task.isCancelled, RoomCloudTransport.enabled else { return }
            self.running = Task { await self.perform() }
        }
    }

    func stop() {
        scheduled?.cancel()
        running?.cancel()
        needsAnotherPass = false
        if !status.isEmpty { status = "" }
    }

    /// Explicit user action. Existing checkpoints remain associated with
    /// their original account, and the next sync checks the new catalog.
    func rebindToCurrentAccount() async {
        stop()
        await running?.value
        do {
            try await transport.rebindToCurrentAccount()
            accountChanged = false
            status = AppLocalized("Group sync is connected to the current iCloud account.")
            schedule(immediate: true)
        } catch {
            status = error.localizedDescription
        }
    }

    private func perform() async {
        defer {
            running = nil
            if needsAnotherPass {
                needsAnotherPass = false
                schedule()
            }
        }
        status = AppLocalized("Syncing group chats…")
        do {
            let skipped = try await transport.sync()
            guard !Task.isCancelled else { return }
            accountChanged = false
            status = skipped == 0 ? AppLocalized("Group chats synced") :
                AppLocalized("Some files were excluded by your upload settings or are unavailable.")
        } catch RoomCloudAccountError.changed {
            guard !Task.isCancelled else { return }
            accountChanged = true
            status = RoomCloudAccountError.changed.localizedDescription
        } catch {
            guard !Task.isCancelled else { return }
            status = AppLocalized("Group chat sync incomplete. Try again.") + " " + error.localizedDescription
        }
    }
}

private actor RoomCloudTransport {
    typealias Issue = RoomSyncDocument.Conflict
    static var enabled: Bool {
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: "cloudSync.v2.enabled")
            && defaults.bool(forKey: "cloudSync.v2.rooms")
            && UploadPolicy.isEnabled(.chatSessions)
    }

    private let zone = CKRecordZone.ID(zoneName: "PsycheRoomsV1")
    private let fm = FileManager.default
    private let store = ChatStore.shared
    private let deleted = "deleted:"

    // Scope cached hashes to the iCloud account and the file's on-disk identity.
    // ctime catches attribute changes and same-size rewrites with restored mtimes.
    private struct FileStamp: Equatable {
        let device: UInt64
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
        let changedSeconds: Int64
        let changedNanoseconds: Int64
    }
    private struct DigestKey: Hashable {
        let account: String
        let path: String
    }
    private var digestCache: [DigestKey: (stamp: FileStamp, hash: String)] = [:]
    private var digestLRU: [DigestKey] = []
    private let digestCacheLimit = 512

    private var currentFilePolicy: String {
        "\(UploadPolicy.isEnabled(.sessionFiles)):\(UploadPolicy.maxFileSizeBytes)"
    }

    private func fileStamp(_ url: URL) throws -> FileStamp {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw Issue.unavailableFile
        }
        return FileStamp(device: UInt64(truncatingIfNeeded: info.st_dev),
                         inode: UInt64(truncatingIfNeeded: info.st_ino), size: Int64(info.st_size),
                         modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
                         modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
                         changedSeconds: Int64(info.st_ctimespec.tv_sec),
                         changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
    }

    private func fileDigest(_ url: URL, account: String) throws -> String {
        let stamp = try fileStamp(url)
        let key = DigestKey(account: account, path: url.standardizedFileURL.path)
        if let cached = digestCache[key], cached.stamp == stamp {
            digestLRU.removeAll { $0 == key }
            digestLRU.append(key)
            return cached.hash
        }
        digestCache.removeValue(forKey: key)
        digestLRU.removeAll { $0 == key }
        let hash = try BackupBlobStore.sha256OfFile(at: url)
        guard try fileStamp(url) == stamp else { throw Issue.unavailableFile }
        digestCache[key] = (stamp, hash)
        digestLRU.append(key)
        if digestLRU.count > digestCacheLimit {
            digestCache.removeValue(forKey: digestLRU.removeFirst())
        }
        return hash
    }

    private func checkEnabled() throws {
        guard Self.enabled, !Task.isCancelled else { throw CancellationError() }
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }

    private func digest(_ value: RoomSyncDocument) throws -> String {
        SHA256.hash(data: try encode(value)).map { String(format: "%02x", $0) }.joined()
    }

    private func migrateLegacyCheckpointsIfNeeded() async throws {
        let defaults = UserDefaults.standard
        let migrated = "cloudSync.rooms.legacyMigrated"
        guard !defaults.bool(forKey: migrated) else { return }
        if let original = defaults.string(forKey: "cloudSync.rooms.account") {
            guard await store.migrateLegacyRoomCheckpoints(account: original) else {
                throw Issue.changedLocally
            }
        }
        defaults.set(true, forKey: migrated)
    }

    func rebindToCurrentAccount() async throws {
        let container = try await SyncCloudKit.container()
        let user = try await container.userRecordID().recordName
        try await migrateLegacyCheckpointsIfNeeded()
        digestCache.removeAll()
        digestLRU.removeAll()
        UserDefaults.standard.set(user, forKey: "cloudSync.rooms.account")
    }

    func sync() async throws -> Int {
        try checkEnabled()
        let container = try await SyncCloudKit.container()
        let user = try await container.userRecordID().recordName
        let key = "cloudSync.rooms.account"
        if let original = UserDefaults.standard.string(forKey: key), original != user {
            throw RoomCloudAccountError.changed
        }
        try await migrateLegacyCheckpointsIfNeeded()
        UserDefaults.standard.set(user, forKey: key)
        let filePolicy = currentFilePolicy
        let db = container.privateCloudDatabase
        let zones = try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: zone)], deleting: [])
        _ = try zones.saveResults[zone]?.get()
        let catalogID = CKRecord.ID(recordName: "catalog", zoneID: zone)
        var catalog: CKRecord
        do { catalog = try await db.record(for: catalogID) }
        catch let error as CKError where error.code == .unknownItem {
            catalog = CKRecord(recordType: "PsycheRoomIndex", recordID: catalogID)
        }
        var index = [String: String]()
        if let data = catalog["entries"] as? Data {
            index = try JSONDecoder().decode([String: String].self, from: data)
        }
        let rooms = await store.listRooms()
        let localDeletes = await store.deletedRoomIDs()
        let ids = Set(rooms.map(\.id)).union(index.keys)
        var skipped = 0
        var firstFailure: Error?
        for id in ids.sorted() {
            try checkEnabled()
            guard BackupRoomArchive.validRoomId(id) else { throw Issue.invalidMember }
            let recordID = CKRecord.ID(recordName: "room-" + id, zoneID: zone)
            let checkpoint = await store.roomCloudCheckpoint(id, account: user)
            let knownVersion = checkpoint?.version
            let revision = await store.roomSyncRevision(id)
            let tombstone = index[id]?.hasPrefix(deleted) == true
            // A stable database revision and matching cloud catalog entry
            // avoid loading the complete transcript and hashing old files.
            // Recheck filesystem contents periodically as a safety net.
            if !localDeletes.contains(id), !tombstone, revision >= 0,
               let checkpoint, checkpoint.version == index[id],
               checkpoint.revision == revision, checkpoint.filePolicy == filePolicy,
               Date().timeIntervalSince1970 - checkpoint.verifiedAt < 86400 {
                continue
            }
            if tombstone {
                guard let local = try await store.roomDocument(id) else { continue }
                // A user-restored room or an offline edit is never silently removed.
                guard let knownVersion, index[id] == deleted + knownVersion else {
                    firstFailure = firstFailure ?? Issue.changedLocally
                    continue
                }
                var draft = local
                _ = try collectFiles(&draft, account: user)
                guard try digest(draft) == knownVersion else {
                    firstFailure = firstFailure ?? Issue.changedLocally
                    continue
                }
                try checkEnabled()
                try await store.applyCloudDeletion(id, expected: local)
                await BotRoomStore.shared.reload()
                continue
            }
            let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? fm.removeItem(at: dir) }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var saving = [CKRecord]()
            var removing = [CKRecord.ID]()
            if localDeletes.contains(id) {
                guard index[id] != nil else { continue }
                guard let knownVersion, index[id] == knownVersion else {
                    firstFailure = firstFailure ?? Issue.changedLocally
                    continue
                }
                index[id] = deleted + knownVersion
                removing.append(recordID)
            } else {
                do {
                    let local = try await store.roomDocument(id)
                    var outgoing = local
                    if var draft = outgoing {
                        skipped += try collectFiles(&draft, account: user)
                        outgoing = draft
                        let version = try digest(draft)
                        if version == index[id] {
                            await store.markRoomSynced(id, account: user, version: version, revision: revision, filePolicy: filePolicy)
                            continue
                        }
                    }
                    let record: CKRecord
                    var remote: RoomSyncDocument?
                    if index[id] != nil {
                        record = try await db.record(for: recordID)
                        guard let file = (record["archive"] as? CKAsset)?.fileURL else { throw Issue.unavailableFile }
                        let unpacked = dir.appendingPathComponent("in", isDirectory: true)
                        try BackupZipExtractor.extract(file, to: unpacked)
                        let data = try Data(contentsOf: unpacked.appendingPathComponent("room.json"))
                        let doc = try JSONDecoder().decode(RoomSyncDocument.self, from: data)
                        try doc.validate(for: id)
                        guard try digest(doc) == index[id] else { throw Issue.changedLocally }
                        remote = doc
                        outgoing = try outgoing?.merged(with: doc) ?? doc
                        try checkEnabled()
                        if let merged = outgoing {
                            try await install(merged, from: doc, root: unpacked, replacing: local)
                        }
                    } else {
                        record = CKRecord(recordType: "PsycheRoom", recordID: recordID)
                    }
                    guard let document = outgoing else { continue }
                    if document == remote, let version = index[id] {
                        await store.markRoomSynced(id, account: user, version: version, revision: revision, filePolicy: filePolicy)
                        continue
                    }
                    let archive = dir.appendingPathComponent("room.zip")
                    try pack(document, at: archive, preserving: remote)
                    record["archive"] = CKAsset(fileURL: archive)
                    saving.append(record)
                    index[id] = try digest(document)
                } catch {
                    firstFailure = firstFailure ?? error
                    continue
                }
            }
            try checkEnabled()
            guard currentFilePolicy == filePolicy else { throw Issue.changedLocally }
            catalog["entries"] = try encode(index) as CKRecordValue
            saving.append(catalog)
            let changes = try await db.modifyRecords(saving: saving, deleting: removing,
                                                     savePolicy: .ifServerRecordUnchanged, atomically: true)
            guard let updated = try changes.saveResults[catalogID]?.get() else { throw Issue.changedLocally }
            catalog = updated
            if removing.isEmpty, let version = index[id] {
                await store.markRoomSynced(id, account: user, version: version, revision: revision, filePolicy: filePolicy)
            }
        }
        if let error = firstFailure { throw error }
        return skipped
    }

    private func collectFiles(_ doc: inout RoomSyncDocument, account: String) throws -> Int {
        var skipped = 0
        let allowFiles = UploadPolicy.isEnabled(.sessionFiles)
        for file in doc.messages.flatMap(\.attachments) {
            guard let name = BackupRoomArchive.attachmentPath(roomId: doc.room.id, attachment: file) else {
                throw Issue.unavailableFile
            }
            let url = BotRoomAttachmentStorage.fileURL(for: file)
            guard allowFiles, file.fileSize <= Int64(UploadPolicy.maxFileSizeBytes),
                  fm.fileExists(atPath: url.path) else { skipped += 1; continue }
            try verifyFile(url, attachment: file)
            doc.files[name] = try fileDigest(url, account: account)
        }
        return skipped
    }

    private func verifyFile(_ url: URL, attachment: BotRoomAttachment) throws {
        let meta = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard meta.isRegularFile == true, meta.isSymbolicLink != true, let size = meta.fileSize,
              Int64(size) == attachment.fileSize,
              url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(
                BotRoomAttachmentStorage.rootURL.resolvingSymlinksInPath().standardizedFileURL.path + "/")
        else { throw Issue.unavailableFile }
    }

    private func pack(_ doc: RoomSyncDocument, at url: URL, preserving remote: RoomSyncDocument?) throws {
        let zip = try BackupZipWriter(url: url)
        guard try zip.addData(encode(doc), name: "room.json") else { throw Issue.unavailableFile }
        for file in doc.messages.flatMap(\.attachments) {
            guard let path = BackupRoomArchive.attachmentPath(roomId: doc.room.id, attachment: file),
                  let hash = doc.files[path] else { continue }
            let source = BotRoomAttachmentStorage.fileURL(for: file)
            try verifyFile(source, attachment: file)
            guard remote?.files[path] == hash || (UploadPolicy.isEnabled(.sessionFiles)
                  && file.fileSize <= Int64(UploadPolicy.maxFileSizeBytes)) else { throw Issue.unavailableFile }
            // Hash a private snapshot and archive that same file. Hashing the
            // live source before addFile would allow a change between the reads.
            let stamp = try fileStamp(source)
            let snapshot = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            try fm.copyItem(at: source, to: snapshot)
            defer { try? fm.removeItem(at: snapshot) }
            try verifyFile(source, attachment: file)
            guard try fileStamp(source) == stamp, try fileStamp(snapshot).size == file.fileSize,
                  try BackupBlobStore.sha256OfFile(at: snapshot) == hash else { throw Issue.unavailableFile }
            guard try zip.addFile(at: snapshot, name: path) else { throw Issue.unavailableFile }
        }
        try zip.close()
    }

    @MainActor
    private func stopRemovedSpeaker(in room: BotRoom) {
        let scheduler = BotRoomOrchestrator.shared
        if let speaker = scheduler.activeSpeakerByRoom[room.id], !room.memberBotIds.contains(speaker) {
            scheduler.stopRound(roomId: room.id)
        }
    }

    private func install(_ merged: RoomSyncDocument, from remote: RoomSyncDocument,
                         root: URL, replacing local: RoomSyncDocument?) async throws {
        var added = [URL]()
        var committed = false
        defer { if !committed { for path in added { try? fm.removeItem(at: path) } } }
        for file in remote.messages.flatMap(\.attachments) {
            guard let path = BackupRoomArchive.attachmentPath(roomId: remote.room.id, attachment: file)
            else { throw Issue.unavailableFile }
            guard let hash = remote.files[path] else { continue }
            let destination = BotRoomAttachmentStorage.fileURL(for: file)
            let directory = destination.deletingLastPathComponent()
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            guard directory.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path ==
                    BotRoomAttachmentStorage.rootURL.resolvingSymlinksInPath().standardizedFileURL.path
            else { throw Issue.unavailableFile }
            if !fm.fileExists(atPath: destination.path) {
                try fm.copyItem(at: root.appendingPathComponent(path), to: destination)
                added.append(destination)
            }
            try verifyFile(destination, attachment: file)
            guard try BackupBlobStore.sha256OfFile(at: destination) == hash else { throw Issue.unavailableFile }
        }
        var metadata = merged
        metadata.files = [:]
        if metadata != local {
            try checkEnabled()
            try await store.receiveRoomDocument(metadata, replacing: local)
            committed = true
            await stopRemovedSpeaker(in: metadata.room)
            await BotStore.shared.reload()
            await BotRoomStore.shared.reload()
        }
        committed = true
    }
}
