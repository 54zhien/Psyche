import Foundation
import CryptoKit

private let logger = AppLogger(category: "SyncCore")

/// Wires ChatStore (and a couple of sibling stores) into SyncCoreHydrators.
@MainActor
enum ChatStoreSyncHydrators {

    static func registerAll() async {
        let h = SyncCoreHydrators.shared

        h.register(
            recordType: "SessionV2",
            builder: { id in await buildSession(id: id) },
            merger: { record in await mergeSession(record: record) },
            deletionApplier: { id in await deleteSession(id: id) }
        )

        h.register(
            recordType: "MessageV2",
            builder: { id in await buildMessage(id: id) },
            merger: { record in await mergeMessage(record: record) },
            deletionApplier: { id in await deleteMessage(id: id) }
        )
        h.register(
            recordType: "CompactMarkerV2",
            builder: { id in await buildCompactMarker(id: id) },
            merger: { record in await mergeCompactMarker(record: record) },
            deletionApplier: { id in await deleteCompactMarker(id: id) }
        )
        h.register(
            recordType: "FolderV2",
            builder: { id in await buildFolder(id: id) },
            merger: { record in await mergeFolder(record: record) },
            deletionApplier: { id in await applyFolderDeletion(id: id) }
        )
        h.register(
            recordType: "SessionFileV2",
            builder: { id in await buildSessionFile(id: id) },
            merger: { record in await mergeSessionFile(record: record) }
        )
        h.register(
            recordType: "SkillV2",
            builder: { id in await buildSkill(id: id) },
            merger: { record in await mergeSkill(record: record) },
            deletionApplier: { id in await applySkillDeletion(id: id) }
        )
        h.register(
            recordType: "ProviderConfigV2",
            builder: { _ in await buildProviderConfig() },
            merger: { record in await mergeProviderConfig(record: record) }
        )

        h.register(
            recordType: "MCPServerItem",
            builder: { id in await buildMCPServerItem(id: id) },
            merger: { record in await mergeMCPServerItem(record: record) },
            deletionApplier: { id in await applyMCPServerItemDeletion(id: id) }
        )
        h.register(
            recordType: "ProviderInstanceV3",
            builder: { id in await buildProviderInstanceV3(id: id) },
            merger: { record in await mergeProviderInstanceV3(record: record) },
            deletionApplier: { id in await deleteProviderInstanceV3(id: id) }
        )
        h.register(
            recordType: "ProviderModelEntryV3",
            builder: { id in await buildProviderModelEntryV3(id: id) },
            merger: { record in await mergeProviderModelEntryV3(record: record) },
            deletionApplier: { id in await deleteProviderModelEntryV3(id: id) }
        )
        h.register(
            recordType: "ProviderModelGroupV3",
            builder: { id in await buildProviderModelGroupV3(id: id) },
            merger: { record in await mergeProviderModelGroupV3(record: record) },
            deletionApplier: { id in await deleteProviderModelGroupV3(id: id) }
        )
        h.register(
            recordType: "ProviderThinkingRuleV3",
            builder: { id in await buildProviderThinkingRuleV3(id: id) },
            merger: { record in await mergeProviderThinkingRuleV3(record: record) },
            deletionApplier: { id in await deleteProviderThinkingRuleV3(id: id) }
        )
        h.register(
            recordType: "SubAgentV3",
            builder: { id in await buildSubAgentV3(id: id) },
            merger: { record in await mergeSubAgentV3(record: record) },
            deletionApplier: { id in await deleteSubAgentV3(id: id) }
        )
        h.register(
            recordType: "EnvVarV2",
            builder: { _ -> PortableRecord? in nil },
            merger: { record in await mergeEnvVars(record: record) }
        )
        h.register(
            recordType: "EnvVarItem",
            builder: { id in await buildEnvVarItem(id: id) },
            merger: { record in await mergeEnvVarItem(record: record) },
            deletionApplier: { id in await applyEnvVarItemDeletion(id: id) }
        )
        h.register(
            recordType: "EnvVarStateItem",
            builder: { id in await buildEnvVarState(id: id) },
            merger: { record in await mergeEnvVarState(record: record) },
            deletionApplier: { id in await applyEnvVarStateDeletion(id: id) }
        )
        h.register(
            recordType: "SyncDeviceV2",
            builder: { id in await buildDevice(id: id) },
            merger: { record in await mergeDevice(record: record) }
        )
        h.register(
            recordType: "SoulV2",
            builder: { _ in await buildSoul() },
            merger: { record in await mergeSoul(record: record) }
        )
        h.register(
            recordType: "MemoryGlobalV2",
            builder: { _ in await buildMemoryGlobal() },
            merger: { record in await mergeMemoryGlobal(record: record) }
        )
        h.register(
            recordType: "MemoryDailyV2",
            builder: { id in await buildMemoryDaily(dateKey: id) },
            merger: { record in await mergeMemoryDaily(record: record) }
        )

        logger.info("[SyncCore] ChatStoreSyncHydrators registered: \(SyncCoreHydrators.shared.registeredRecordTypes.count) types")
    }

    // MARK: - Session

    private static func buildSession(id: String) async -> PortableRecord? {
        guard let session = await ChatStore.shared.getSession(id) else { return nil }
        let extras = await ChatStore.shared.getSessionExtras(id)
        let synced = SyncedSession.from(session, memoryEnabled: extras.memoryEnabled, modelBinding: extras.modelBinding)
        return SyncableTypeRegistry.shared
            .metadata(for: "SessionV2")?
            .buildPortable(synced)
    }

    private static func mergeSession(record: PortableRecord) async {
        guard let id = stringField(record, "sessionId") else { return }
        let title = optionalStringField(record, "title")
        let modelId = stringField(record, "modelId") ?? "unknown"
        let createdAt = dateField(record, "createdAt") ?? Date()
        let updatedAt = dateField(record, "updatedAt") ?? record.updatedAt
        let category = optionalStringField(record, "category")
        let memoryEnabled = (intField(record, "memoryEnabled") ?? 1) == 1
        let modelBinding = optionalStringField(record, "modelBinding")
        let pinnedAt = dateField(record, "pinnedAt")
        let folderFieldPresent = record.fields["folderId"] != nil
        let folderId = optionalStringField(record, "folderId")
        let parentFieldPresent = record.fields["parentSessionId"] != nil
        let parentSessionId = optionalStringField(record, "parentSessionId")
        let parentToolUseId = optionalStringField(record, "parentToolUseId")

        var session = ChatSession(
            id: id, title: title, category: category, modelId: modelId,
            createdAt: createdAt, updatedAt: updatedAt
        )
        session.pinnedAt = pinnedAt
        await ChatStore.shared.mergeRemoteSession(
            session, fromDeviceId: "",
            memoryEnabled: memoryEnabled,
            modelBinding: modelBinding,
            remotePinnedAtRaw: pinnedAt,
            remoteFolderId: folderId,
            remoteHasFolderField: folderFieldPresent,
            remoteParentSessionId: parentSessionId,
            remoteParentToolUseId: parentToolUseId,
            remoteHasParentField: parentFieldPresent
        )
    }

    private static func deleteSession(id: String) async {
        _ = await TombstoneManager.shared.applyRemoteSessionDeletion(sessionId: id)
    }

    // MARK: - Folder

    private static func buildFolder(id: String) async -> PortableRecord? {
        guard let folder = await ChatStore.shared.getFolder(id) else { return nil }
        let synced = SyncedFolder.from(folder)
        return SyncableTypeRegistry.shared
            .metadata(for: "FolderV2")?
            .buildPortable(synced)
    }

    private static func mergeFolder(record: PortableRecord) async {
        guard let id = stringField(record, "folderId") else { return }
        let updatedAt = dateField(record, "updatedAt") ?? record.updatedAt
        if await ChatStore.shared.isRecentlyDeletedRecord(type: "Folder", id: id, remoteUpdatedAt: updatedAt) {
            logger.info("[SyncCore] mergeFolder SKIP (recently deleted locally): id=\(id.prefix(8))")
            return
        }
        let folder = ChatFolder(
            id: id,
            name: stringField(record, "name") ?? "",
            icon: optionalStringField(record, "icon"),
            color: optionalStringField(record, "color"),
            origin: stringField(record, "origin") ?? "manual",
            sortIndex: intField(record, "sortIndex") ?? 0,
            pinnedAt: dateField(record, "pinnedAt"),
            desc: optionalStringField(record, "desc"),
            createdAt: dateField(record, "createdAt") ?? Date(),
            updatedAt: updatedAt
        )
        guard !folder.name.isEmpty else { return }
        await ChatStore.shared.applyRemoteFolder(folder)
    }

    /// Inbound op=delete on FolderV2: members' folder_id cleared, folder row dropped, NO session deleted,
    /// no re-queue (delete-loop guard - the deleting peer already pushed the tombstone and its members'
    /// updates).
    private static func applyFolderDeletion(id: String) async {
        await ChatStore.shared.applyRemoteFolderDeletion(id: id)
        logger.info("[SyncCore] applied FolderV2 deletion: id=\(id.prefix(8))")
    }

    // MARK: - Message

    private static func buildMessage(id: String) async -> PortableRecord? {
        guard let msg = await ChatStore.shared.loadSingleMessage(id: id) else { return nil }
        let updatedAt = await ChatStore.shared.messageUpdatedAt(id: id)
        let synced = SyncedMessage.from(msg, updatedAt: updatedAt)
        return SyncableTypeRegistry.shared
            .metadata(for: "MessageV2")?
            .buildPortable(synced)
    }

    private static func mergeMessage(record: PortableRecord) async {
        guard let id = stringField(record, "messageId"),
              let sessionId = stringField(record, "sessionId"),
              let role = stringField(record, "role"),
              let createdAt = dateField(record, "createdAt") else { return }
        let partsJson = stringField(record, "partsJson") ?? "[]"
        let tokenUsageJson = optionalStringField(record, "tokenUsageJson")
        let reasoningContent = optionalStringField(record, "reasoningContent")
        let streamInterruptCount = intField(record, "streamInterruptCount") ?? 0
        let sortOrder = intField(record, "sortOrder") ?? 0
        let updatedAt = dateField(record, "updatedAt") ?? record.updatedAt

        await ChatStore.shared.mergeRemoteMessage(
            id: id, sessionId: sessionId, role: role,
            partsJson: partsJson, createdAt: createdAt,
            tokenUsageJson: tokenUsageJson, sortOrder: sortOrder,
            reasoningContent: reasoningContent,
            streamInterruptCount: streamInterruptCount,
            updatedAt: updatedAt,
            modelId: optionalStringField(record, "modelId"),
            modelDisplayName: optionalStringField(record, "modelDisplayName"),
            providerType: optionalStringField(record, "providerType"),
            providerInstanceId: optionalStringField(record, "providerInstanceId")
        )
    }

    private static func deleteMessage(id: String) async {
        await ChatStore.shared.deleteLocalMessage(messageId: id)
        logger.debug("[SyncCore] applied MessageV2 deletion: id=\(id.prefix(8))")
    }

    // MARK: - CompactMarker

    private static func buildCompactMarker(id: String) async -> PortableRecord? {
        guard let m = await ChatStore.shared.getCompactMarker(id: id) else { return nil }
        let synced = SyncedCompactMarker.from(m)
        return SyncableTypeRegistry.shared
            .metadata(for: "CompactMarkerV2")?
            .buildPortable(synced)
    }

    // MARK: - Device

    private static func buildDevice(id: String) async -> PortableRecord? {
        guard id == DeviceIdentity.deviceId else { return nil }
        let displayName = UploadPolicy.customDeviceName ?? DeviceIdentity.deviceName
        let synced = SyncedDevice(
            id: id,
            deviceName: displayName,
            lastSeen: Date(),
            osVersion: DeviceIdentity.osVersion,
            uploadTypes: UploadPolicy.currentUploadTypesString(),
            appVersion: Self.appVersionCode
        )
        return SyncableTypeRegistry.shared
            .metadata(for: "SyncDeviceV2")?
            .buildPortable(synced)
    }

    private static let appVersionCode: Int = {
        let dict = Bundle.main.infoDictionary
        if let s = dict?["CFBundleVersion"] as? String, let i = Int(s) { return i }
        return 0
    }()

    // MARK: - CompactMarker merge

    private static func mergeCompactMarker(record: PortableRecord) async {
        guard let id = stringField(record, "markerId"),
              let sessionId = stringField(record, "sessionId") else { return }
        let summary = stringField(record, "summary") ?? ""
        let firstKeptSortOrder = intField(record, "firstKeptSortOrder") ?? 0
        let compactedCount = intField(record, "compactedCount") ?? 0
        let createdAt = dateField(record, "createdAt") ?? Date()
        let uiBoundarySortOrder = intField(record, "uiBoundarySortOrder")
        let boundaryMessageId = optionalStringField(record, "boundaryMessageId")
        let firstKeptMessageId = optionalStringField(record, "firstKeptMessageId")
        let lastCompactedMessageId = optionalStringField(record, "lastCompactedMessageId")
        let markerVersion = intField(record, "markerVersion") ?? 1
        let marker = CompactMarker(
            id: id, sessionId: sessionId, summary: summary,
            firstKeptSortOrder: firstKeptSortOrder, compactedCount: compactedCount,
            createdAt: createdAt,
            uiBoundarySortOrder: uiBoundarySortOrder,
            boundaryMessageId: boundaryMessageId,
            firstKeptMessageId: firstKeptMessageId,
            lastCompactedMessageId: lastCompactedMessageId,
            version: markerVersion
        )
        await ChatStore.shared.mergeRemoteCompactMarker(marker)
    }

    /// Apply a remote tombstone for a compact marker.
    private static func deleteCompactMarker(id: String) async {
        let removed = await ChatStore.shared.deleteLocalCompactMarker(id: id)
        logger.info("[SyncCore] applied CompactMarkerV2 deletion: id=\(id.prefix(8)) removed=\(removed)")
    }

    // MARK: - SessionFile

    /// SessionFile recordId is "sessionId:relativePath" (compositeKey).
    private static func buildSessionFile(id: String) async -> PortableRecord? {
        let parts = id.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let sessionId = String(parts[0])
        let relativePath = String(parts[1])
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let fileURL = library.appendingPathComponent("PsycheChat/psyche/\(sessionId)/\(relativePath)")
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSize = (attrs?[.size] as? Int) ?? 0
        let modDate = (attrs?[.modificationDate] as? Date) ?? Date()
        let maxSize = UploadPolicy.maxFileSizeBytes
        if fileSize > maxSize {
            logger.info("[SyncCore] skipping oversized SessionFileV2: \(relativePath) size=\(fileSize) cap=\(maxSize)")
            return nil
        }
        let mime = SessionFileMimeMap.mimeType(for: fileURL.pathExtension)
        let synced = SyncedSessionFile(
            sessionId: sessionId,
            relativePath: relativePath,
            fileSize: fileSize,
            mimeType: mime,
            updatedAt: modDate,
            fileURL: fileURL
        )
        var portable = SyncableTypeRegistry.shared.metadata(for: "SessionFileV2")?.buildPortable(synced)
        if var p = portable {
            let asset = PortableAsset(key: "asset", fileURL: fileURL, size: fileSize, mimeType: mime)
            p = PortableRecord(
                id: p.id, fields: p.fields, assets: ["asset": asset],
                schemaVersion: p.schemaVersion,
                minimumCompatibleVersion: p.minimumCompatibleVersion,
                unknownFields: p.unknownFields, updatedAt: p.updatedAt
            )
            portable = p
        }
        return portable
    }

    private static func mergeSessionFile(record: PortableRecord) async {
        guard let sessionId = stringField(record, "sessionId"),
              let relativePath = stringField(record, "relativePath"),
              let asset = record.assets["asset"] else {
            logger.warning("[SyncCore] mergeSessionFile: missing asset for id=\(record.id.id.prefix(16))")
            return
        }
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let destURL = library.appendingPathComponent("PsycheChat/psyche/\(sessionId)/\(relativePath)")
        let fm = FileManager.default
        let remoteFileUpdatedAt = dateField(record, "updatedAt") ?? record.updatedAt
        if await ChatStore.shared.isResurrectionOfDeleted(sessionId, remoteUpdatedAt: remoteFileUpdatedAt) {
            logger.info("[SyncCore] mergeSessionFile SKIP (session recently deleted — resurrection blocked): \(sessionId.prefix(8))/\(relativePath)")
            return
        }
        if let localAttrs = try? fm.attributesOfItem(atPath: destURL.path),
           let localMtime = localAttrs[.modificationDate] as? Date {
            let slack: TimeInterval = 5
            if localMtime.timeIntervalSince(remoteFileUpdatedAt) > slack {
                logger.info("[SyncCore] mergeSessionFile SKIP (local newer): \(sessionId.prefix(8))/\(relativePath) localMtime=\(localMtime) remoteUpdatedAt=\(remoteFileUpdatedAt)")
                return
            }
        }
        do {
            try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destURL.path) { try? fm.removeItem(at: destURL) }
            try fm.copyItem(at: asset.fileURL, to: destURL)
            logger.debug("[SyncCore] applied SessionFileV2: \(sessionId.prefix(8))/\(relativePath) size=\(asset.size)")
        } catch {
            logger.error("[SyncCore] mergeSessionFile failed \(sessionId)/\(relativePath): \(error.localizedDescription)")
        }
    }

    // MARK: - Skill

    private static func buildSkill(id: String) async -> PortableRecord? {
        let snapshot = await MainActor.run { () -> SkillSnapshot? in
            guard let s = SkillStore.shared.skills.first(where: { $0.id == id }) else { return nil }
            return SkillSnapshot(
                id: s.id, name: s.name, description: s.description,
                version: s.version, importSource: s.importSource.dbValue,
                isEnabled: s.isEnabled, installedAt: s.installedAt,
                updatedAt: s.updatedAt,
                skillDir: SkillStore.shared.skillDirectoryURL(for: s.id)
            )
        }
        guard let snap = snapshot else { return nil }
        let bodyText = SkillStore.readSkillContent(in: snap.skillDir) ?? ""
        let bundleAssetURL = await SkillStore.skillZipFile(skillId: id, skillDir: snap.skillDir)
        let synced = SyncedSkill(
            id: snap.id, name: snap.name, description: snap.description,
            version: snap.version, importSource: snap.importSource,
            isEnabled: snap.isEnabled ? 1 : 0,
            installedAt: snap.installedAt, updatedAt: snap.updatedAt,
            bodyText: bodyText, bundleZipURL: bundleAssetURL
        )
        var portable = SyncableTypeRegistry.shared.metadata(for: "SkillV2")?.buildPortable(synced)
        if var p = portable, let zipURL = bundleAssetURL,
           let size = try? FileManager.default.attributesOfItem(atPath: zipURL.path)[.size] as? Int {
            let asset = PortableAsset(key: "bundleAsset", fileURL: zipURL, size: size, mimeType: "application/zip")
            p = PortableRecord(
                id: p.id, fields: p.fields, assets: ["bundleAsset": asset],
                schemaVersion: p.schemaVersion,
                minimumCompatibleVersion: p.minimumCompatibleVersion,
                unknownFields: p.unknownFields, updatedAt: p.updatedAt
            )
            portable = p
        }
        return portable
    }

    private static func mergeSkill(record: PortableRecord) async {
        guard let id = stringField(record, "skillId") else { return }
        let bodyText = stringField(record, "bodyText") ?? ""
        let updatedAt = dateField(record, "updatedAt") ?? record.updatedAt
        if await ChatStore.shared.isRecentlyDeletedRecord(type: "Skill", id: id, remoteUpdatedAt: updatedAt) {
            logger.info("[SyncCore] mergeSkill SKIP (recently deleted locally): id=\(id.prefix(8))")
            return
        }
        let installedAt = dateField(record, "installedAt") ?? Date()
        let isEnabled = (intField(record, "isEnabled") ?? 1) == 1
        let importSource = stringField(record, "importSource") ?? "file"
        var zipData: Data? = nil
        if let asset = record.assets["bundleAsset"] {
            zipData = try? Data(contentsOf: asset.fileURL)
        }
        await MainActor.run {
            SkillStore.shared.importSkillFromSyncWithAsset(
                skillId: id, content: bodyText, zipData: zipData,
                source: SkillImportSource.fromDB(importSource),
                isEnabled: isEnabled,
                installedAt: installedAt, updatedAt: updatedAt
            )
        }
        logger.info("[SyncCore] applied SkillV2: id=\(id.prefix(8)) bodyLen=\(bodyText.count) hasZip=\(zipData != nil)")
    }

    /// Apply an inbound op=delete on SkillV2: hard-delete the local skill without re-queueing a deletion
    /// back into the sync layer.
    private static func applySkillDeletion(id: String) async {
        await MainActor.run {
            SkillStore.shared.applyRemoteDeletion(id: id)
        }
        logger.info("[SyncCore] applied SkillV2 deletion: id=\(id.prefix(8))")
    }

    // MARK: - ProviderConfig

    private static func buildProviderConfig() async -> PortableRecord? {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let configURL = library.appendingPathComponent("PsycheChat/provider-config.json")
        guard let data = try? Data(contentsOf: configURL),
              let json = String(data: data, encoding: .utf8) else { return nil }
        let secrets: String = {
            if #available(iOS 17.0, *) {
                return CloudSyncEngine.exportProviderSecrets(configJson: json)
            }
            return "[]"
        }()
        if #available(iOS 17.0, *) {
            CloudSyncEngine.lastUploadedProviderConfigHash =
                SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let synced = SyncedProviderConfig(
            configJson: json,
            secretsJsonBase64: secrets,
            updatedAt: Date()
        )
        return SyncableTypeRegistry.shared.metadata(for: "ProviderConfigV2")?.buildPortable(synced)
    }

    private static func mergeProviderConfig(record: PortableRecord) async {
        if ProviderV3Bootstrap.isEnabled {
            logger.info("[v3] inbound ProviderConfigV2 dropped — v3 is the authoritative provider sync surface")
            return
        }
        guard let json = stringField(record, "configJson") else { return }
        if #available(iOS 17.0, *) {
            let outcome = await CloudSyncEngine.mergeProviderConfig(remoteJson: json)
            if let secretsJson = stringField(record, "secretsJson"), !secretsJson.isEmpty {
                CloudSyncEngine.importProviderSecrets(secretsJson: secretsJson)
            }
            switch outcome {
            case .applied:
                logger.info("[SyncCore] applied ProviderConfigV2 via v1 merger (\(json.count) chars)")
            case .skippedDecodeFailure:
                logger.warning("[SyncCore] ProviderConfigV2 merge skipped: remote JSON decode failed (\(json.count) chars)")
            case .skippedOwnEcho:
                logger.info("[SyncCore] ProviderConfigV2 merge skipped: own echo (\(json.count) chars)")
            case .skippedLocalDirty:
                logger.info("[SyncCore] ProviderConfigV2 merge skipped: local pending upload (\(json.count) chars)")
            }
        } else {
            logger.info("[SyncCore] ProviderConfigV2 merge skipped: pre-iOS-17 (\(json.count) chars)")
        }
    }

    // MARK: - MCPServers (legacy whole-file, inbound-only)

    // MARK: - MCPServerItem (per-server)

    /// Build a per-server record. `id` is the server name (also the CK recordName).
    private static func buildMCPServerItem(id: String) async -> PortableRecord? {
        guard let (json, createdAt, updatedAt) = MCPStore.entryJsonForSync(name: id) else {
            return nil
        }
        let synced = SyncedMCPServer(id: id, entryJson: json, createdAt: createdAt, updatedAt: updatedAt)
        return SyncableTypeRegistry.shared.metadata(for: "MCPServerItem")?.buildPortable(synced)
    }

    private static func mergeMCPServerItem(record: PortableRecord) async {
        guard let name = stringField(record, "serverName"), !name.isEmpty else {
            logger.warning("[SyncCore] mergeMCPServerItem: missing serverName field")
            return
        }
        guard let entryJson = stringField(record, "entryJson") else {
            logger.warning("[SyncCore] mergeMCPServerItem: missing entryJson for '\(name)'")
            return
        }
        let createdAt = dateField(record, "createdAt") ?? Date()
        let updatedAt = dateField(record, "updatedAt") ?? record.updatedAt
        if await ChatStore.shared.isRecentlyDeletedRecord(type: "MCPServerItem", id: name, remoteUpdatedAt: updatedAt) {
            logger.info("[SyncCore] mergeMCPServerItem SKIP (recently deleted locally): '\(name)'")
            return
        }
        let pendingDirty = await ChatStore.shared.loadDirtyRecords()
        if pendingDirty.contains(where: { $0.recordType == "MCPServerItem" && $0.recordId == name && $0.operation != "delete" }) {
            logger.info("[SyncCore] mergeMCPServerItem SKIP (local upsert pending): '\(name)'")
            return
        }
        await MainActor.run {
            MCPStore.shared.applyRemoteServerItem(
                name: name, entryJson: entryJson,
                remoteCreatedAt: createdAt, remoteUpdatedAt: updatedAt
            )
        }
    }

    /// Apply an inbound op=delete tombstone: hard-delete the server by name.
    private static func applyMCPServerItemDeletion(id: String) async {
        await MainActor.run {
            MCPStore.shared.applyRemoteServerDeletion(name: id)
        }
        logger.info("[SyncCore] applied MCPServerItem deletion '\(id)'")
    }

    // MARK: - EnvVars

    private static func buildEnvVars() async -> PortableRecord? {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let envURL = library.appendingPathComponent("PsycheChat/env-vars.json")
        guard let data = try? Data(contentsOf: envURL),
              let json = String(data: data, encoding: .utf8) else { return nil }
        let secrets: String = {
            if #available(iOS 17.0, *) {
                return CloudSyncEngine.exportEnvVarSecrets(envJson: json)
            }
            return "[]"
        }()
        if #available(iOS 17.0, *) {
            CloudSyncEngine.lastUploadedEnvVarHash =
                SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let synced = SyncedEnvVars(
            envVarsJson: json,
            envSecretsJsonBase64: secrets,
            updatedAt: Date()
        )
        return SyncableTypeRegistry.shared.metadata(for: "EnvVarV2")?.buildPortable(synced)
    }

    private static func mergeEnvVars(record: PortableRecord) async {
        guard let json = stringField(record, "envVarsJson") else { return }
        if #available(iOS 17.0, *) {
            await MainActor.run {
                CloudSyncEngine.mergeEnvVars(remoteJson: json)
            }
            if let secretsJson = stringField(record, "envSecretsJson"), !secretsJson.isEmpty {
                CloudSyncEngine.importEnvVarSecrets(secretsJson: secretsJson)
            }
        }
        logger.info("[SyncCore] applied EnvVarV2 via v1 merger (\(json.count) chars)")
    }

    // MARK: - EnvVarItem (per-variable)

    /// Build a per-variable record.
    private static func buildEnvVarItem(id: String) async -> PortableRecord? {
        let entry = await MainActor.run { EnvVarStore.shared.entry(id: id) }
        guard let entry else {
            return nil
        }
        let value = EnvVarStore.loadValueSync(forKey: entry.key) ?? ""
        let valueB64 = Data(value.utf8).base64EncodedString()
        let synced = SyncedEnvVar(
            id: entry.id,
            key: entry.key,
            valueB64: valueB64,
            note: entry.note,
            createdAt: entry.createdAt,
            updatedAt: Date()
        )
        return SyncableTypeRegistry.shared.metadata(for: "EnvVarItem")?.buildPortable(synced)
    }

    /// Apply an inbound per-variable record.
    private static func mergeEnvVarItem(record: PortableRecord) async {
        guard let id = stringField(record, "entryId") else {
            logger.warning("[SyncCore] mergeEnvVarItem: missing entryId field")
            return
        }
        guard let key = stringField(record, "key") else {
            logger.warning("[SyncCore] mergeEnvVarItem: missing key for id=\(id.prefix(8))")
            return
        }
        let valueB64 = stringField(record, "valueB64") ?? ""
        let note = stringField(record, "note") ?? ""
        let createdAt = dateField(record, "createdAt") ?? Date()
        let updatedAt = dateField(record, "updatedAt") ?? record.updatedAt
        if await ChatStore.shared.isRecentlyDeletedRecord(type: "EnvVarItem", id: id, remoteUpdatedAt: updatedAt) {
            logger.info("[SyncCore] mergeEnvVarItem SKIP (recently deleted locally): id=\(id.prefix(8))")
            return
        }
        let pendingDirty = await ChatStore.shared.loadDirtyRecords()
        if pendingDirty.contains(where: { $0.recordType == "EnvVarItem" && $0.recordId == id && $0.operation != "delete" }) {
            logger.info("[SyncCore] mergeEnvVarItem SKIP (local upsert pending): id=\(id.prefix(8))")
            return
        }
        let value: String = {
            guard !valueB64.isEmpty,
                  let data = Data(base64Encoded: valueB64),
                  let s = String(data: data, encoding: .utf8) else { return "" }
            return s
        }()
        await MainActor.run {
            EnvVarStore.shared.applyRemoteItem(
                id: id, key: key, value: value, note: note,
                createdAt: createdAt, updatedAt: updatedAt
            )
        }
        logger.info("[SyncCore] applied EnvVarItem id=\(id.prefix(8)) key=\(key)")
    }

    /// Apply an inbound op=delete tombstone.
    private static func applyEnvVarItemDeletion(id: String) async {
        await MainActor.run {
            EnvVarStore.shared.applyRemoteDeletion(id: id)
        }
        logger.info("[SyncCore] applied EnvVarItem deletion id=\(id.prefix(8))")
    }

    // MARK: - EnvVarStateItem [T-envvar-disable]

    private static func buildEnvVarState(id: String) async -> PortableRecord? {
        guard let rec = await MainActor.run(body: { EnvVarStore.shared.stateRecord(id: id) }) else {
            return nil
        }
        let synced = SyncedEnvVarState(id: id, key: rec.key, enabled: rec.enabled ? 1 : 0,
                                       updatedAt: rec.updatedAt)
        return SyncableTypeRegistry.shared.metadata(for: "EnvVarStateItem")?.buildPortable(synced)
    }

    /// LWW on the state's own clock (EnvVarStateBook.applyRemote): a record missing `enabled` or its clock
    /// changes nothing, an older or equal one is ignored.
    private static func mergeEnvVarState(record: PortableRecord) async {
        guard let id = stringField(record, "entryId") else {
            logger.warning("[SyncCore] mergeEnvVarState: missing entryId field")
            return
        }
        let key = stringField(record, "key") ?? ""
        let enabled = intField(record, "enabled").map { $0 != 0 }
        let updatedAt = dateField(record, "updatedAt")
        if await ChatStore.shared.isRecentlyDeletedRecord(type: "EnvVarItem", id: id,
                                                          remoteUpdatedAt: updatedAt ?? record.updatedAt) {
            logger.info("[SyncCore] mergeEnvVarState SKIP (variable recently deleted locally): id=\(id.prefix(8))")
            return
        }
        let applied = await MainActor.run {
            EnvVarStore.shared.applyRemoteState(id: id, key: key, enabled: enabled, updatedAt: updatedAt)
        }
        logger.info("[SyncCore] EnvVarStateItem id=\(id.prefix(8)) key=\(key) applied=\(applied)")
    }

    private static func applyEnvVarStateDeletion(id: String) async {
        await MainActor.run { EnvVarStore.shared.applyRemoteStateDeletion(id: id) }
    }

    // MARK: - SyncDevice

    private static func mergeDevice(record: PortableRecord) async {
        guard let id = stringField(record, "deviceId") else { return }
        let device = SyncDevice(
            id: id,
            deviceName: stringField(record, "deviceName") ?? "Unknown",
            zoneName: "psyche-devices",
            lastSeen: dateField(record, "lastSeen") ?? Date(),
            osVersion: stringField(record, "osVersion") ?? "",
            uploadTypes: (stringField(record, "uploadTypes") ?? "")
                .components(separatedBy: ",").filter { !$0.isEmpty }
        )
        await ChatStore.shared.upsertSyncDevice(device)
        logger.info("[Discovery] peer=\(id.prefix(8)) name=\(device.deviceName) lastSeen=\(device.lastSeen) via=engine")
    }

    // MARK: - Helper

    private struct SkillSnapshot {
        let id: String
        let name: String
        let description: String
        let version: String
        let importSource: String
        let isEnabled: Bool
        let installedAt: Date
        let updatedAt: Date
        let skillDir: URL
    }

    /// Minimal MIME helper for SessionFile builds.
    private enum SessionFileMimeMap {
        static func mimeType(for ext: String) -> String? {
            switch ext.lowercased() {
            case "txt", "md":  return "text/plain"
            case "json":       return "application/json"
            case "png":        return "image/png"
            case "jpg", "jpeg": return "image/jpeg"
            case "pdf":        return "application/pdf"
            default:           return nil
            }
        }
    }

    // MARK: - Soul (SOUL.md singleton)

    /// Build the outbound SoulV2 record from the on-disk SOUL.md file.
    private static func buildSoul() async -> PortableRecord? {
        let url = await MainActor.run { SoulStore.fileURL }
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            logger.info("[SyncCore] buildSoul: SOUL.md missing on disk, skipping push")
            return nil
        }
        guard let file = await MainActor.run(body: { SoulStore.load() }) else {
            logger.info("[SyncCore] buildSoul: SOUL.md unreadable, skipping push")
            return nil
        }
        let text = await MainActor.run { SoulMDParser.serialize(file) }
        let mtime = ((try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? Date()
        let synced = SyncedSoul(contentMarkdown: text, updatedAt: mtime)
        return SyncableTypeRegistry.shared.metadata(for: "SoulV2")?.buildPortable(synced)
    }

    /// Apply an inbound SoulV2 record.
    private static func mergeSoul(record: PortableRecord) async {
        guard let text = stringField(record, "contentMarkdown") else {
            logger.warning("[SyncCore] mergeSoul: missing contentMarkdown field")
            return
        }
        let updatedAt = dateField(record, "updatedAt") ?? record.updatedAt
        await MainActor.run {
            SoulStore.applyRemoteContent(text, remoteUpdatedAt: updatedAt)
        }
        logger.info("[SyncCore] applied SoulV2 (\(text.count) chars, updatedAt=\(updatedAt))")
    }

    // MARK: - Memory Global (GLOBAL.md singleton)

    private static func buildMemoryGlobal() async -> PortableRecord? {
        let url = AIChatViewModel.psycheMemoryPersistentDir
                    .appendingPathComponent("GLOBAL.md")
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let text = try? String(contentsOf: url, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        let mtime: Date = {
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let d = attrs[.modificationDate] as? Date { return d }
            return Date()
        }()
        let synced = SyncedMemoryGlobal(contentMarkdown: text, updatedAt: mtime)
        return SyncableTypeRegistry.shared.metadata(for: "MemoryGlobalV2")?.buildPortable(synced)
    }

    private static func mergeMemoryGlobal(record: PortableRecord) async {
        guard let text = stringField(record, "contentMarkdown") else {
            logger.warning("[SyncCore] mergeMemoryGlobal: missing contentMarkdown")
            return
        }
        let remoteUpdatedAt = dateField(record, "updatedAt") ?? record.updatedAt

        let url = AIChatViewModel.psycheMemoryPersistentDir
                    .appendingPathComponent("GLOBAL.md")
        let fm = FileManager.default

        if let localText = try? String(contentsOf: url, encoding: .utf8),
           localText == text {
            return
        }

        if fm.fileExists(atPath: url.path),
           let attrs = try? fm.attributesOfItem(atPath: url.path),
           let localMtime = attrs[.modificationDate] as? Date,
           localMtime >= remoteUpdatedAt {
            logger.info("[SyncCore] mergeMemoryGlobal: local is newer, skipping")
            return
        }

        try? fm.createDirectory(at: url.deletingLastPathComponent(),
                                 withIntermediateDirectories: true)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.modificationDate: remoteUpdatedAt], ofItemAtPath: url.path)
            logger.info("[SyncCore] applied MemoryGlobalV2 (\(text.count) chars, remoteUpdatedAt=\(remoteUpdatedAt))")
            NotificationCenter.default.post(name: .memoryFilesDidChange, object: nil)
        } catch {
            logger.error("[SyncCore] mergeMemoryGlobal write failed: \(error)")
        }
    }

    // MARK: - Memory Daily (per-day log, Set Union merge)

    /// Lightweight entry parsed from a daily log block delimited by <.-- timestamp -->.
    private struct MemoryEntry: Codable, Equatable {
        let timestamp: String
        let content: String
    }

    /// Parse a daily log file into its constituent MemoryEntry blocks.
    private static func parseMemoryEntries(from text: String) -> [MemoryEntry] {
        let lines = text.components(separatedBy: "\n")
        var entries: [MemoryEntry] = []
        var currentTimestamp: String? = nil
        var currentLines: [String] = []

        for line in lines {
            if line.hasPrefix("<!-- "), line.hasSuffix(" -->") {
                if let ts = currentTimestamp {
                    let body = currentLines.joined(separator: "\n")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty {
                        entries.append(MemoryEntry(timestamp: ts, content: body))
                    }
                }
                let inner = String(line.dropFirst(5).dropLast(4))
                currentTimestamp = inner
                currentLines = []
            } else {
                currentLines.append(line)
            }
        }
        if let ts = currentTimestamp {
            let body = currentLines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty {
                entries.append(MemoryEntry(timestamp: ts, content: body))
            }
        }
        return entries
    }

    /// Serialise a list of MemoryEntry back into daily log file format (newest first).
    private static func serialiseMemoryEntries(_ entries: [MemoryEntry]) -> String {
        let sorted = entries.sorted { $0.timestamp > $1.timestamp }
        return sorted.map { "<!-- \($0.timestamp) -->\n\($0.content)\n" }
                     .joined(separator: "\n")
    }

    private static func buildMemoryDaily(dateKey: String) async -> PortableRecord? {
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
        if let fileDate = fmt.date(from: dateKey), fileDate < cutoff {
            return nil
        }

        let url = AIChatViewModel.psycheMemoryPersistentDir
                    .appendingPathComponent("\(dateKey).md")
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }

        let entries = parseMemoryEntries(from: text)
        guard !entries.isEmpty else { return nil }

        guard let jsonData = try? JSONEncoder().encode(entries),
              let jsonStr = String(data: jsonData, encoding: .utf8) else { return nil }

        let mtime: Date = {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let d = attrs[.modificationDate] as? Date { return d }
            return Date()
        }()

        let synced = SyncedMemoryDaily(id: dateKey, entriesJson: jsonStr, updatedAt: mtime)
        return SyncableTypeRegistry.shared.metadata(for: "MemoryDailyV2")?.buildPortable(synced)
    }

    private static func mergeMemoryDaily(record: PortableRecord) async {
        guard let dateKey = stringField(record, "dateKey"),
              dateKey.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
              let entriesJson = stringField(record, "entriesJson"),
              let remoteEntries = try? JSONDecoder().decode(
                  [MemoryEntry].self, from: Data(entriesJson.utf8))
        else {
            logger.warning("[SyncCore] mergeMemoryDaily: missing or unparseable fields")
            return
        }
        let remoteUpdatedAt = dateField(record, "updatedAt") ?? record.updatedAt

        let url = AIChatViewModel.psycheMemoryPersistentDir
                    .appendingPathComponent("\(dateKey).md")
        let fm = FileManager.default

        var localEntries: [MemoryEntry] = []
        if fm.fileExists(atPath: url.path),
           let localText = try? String(contentsOf: url, encoding: .utf8) {
            localEntries = parseMemoryEntries(from: localText)
        }

        var merged: [String: MemoryEntry] = [:]
        for e in localEntries {
            if let existing = merged[e.timestamp] {
                if existing.content != e.content {
                    let conflictKey = "\(e.timestamp)#\(stableContentHash(e.content))"
                    merged[conflictKey] = MemoryEntry(timestamp: conflictKey, content: e.content)
                }
            } else {
                merged[e.timestamp] = e
            }
        }
        var remoteAdded = 0
        for e in remoteEntries {
            if let existing = merged[e.timestamp] {
                if existing.content != e.content {
                    let conflictKey = "\(e.timestamp)#\(stableContentHash(e.content))"
                    if merged[conflictKey] == nil {
                        merged[conflictKey] = MemoryEntry(timestamp: conflictKey, content: e.content)
                        remoteAdded += 1
                        logger.warning("[SyncCore] mergeMemoryDaily: same-timestamp conflict at \(e.timestamp), kept both as separate entries")
                    }
                }
            } else {
                merged[e.timestamp] = e
                remoteAdded += 1
            }
        }

        if remoteAdded == 0, fm.fileExists(atPath: url.path) {
            return
        }
        let allEntries = Array(merged.values)
        let newText = serialiseMemoryEntries(allEntries)

        try? fm.createDirectory(at: url.deletingLastPathComponent(),
                                 withIntermediateDirectories: true)
        do {
            try newText.write(to: url, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.modificationDate: remoteUpdatedAt], ofItemAtPath: url.path)
            logger.info("[SyncCore] applied MemoryDailyV2 dateKey=\(dateKey) totalEntries=\(allEntries.count) newFromRemote=\(remoteAdded)")
            NotificationCenter.default.post(name: .memoryFilesDidChange, object: nil)
        } catch {
            logger.error("[SyncCore] mergeMemoryDaily write failed: \(error)")
        }
    }

    /// Deterministic content hash for conflict keys (FNV-1a 64-bit).
    private static func stableContentHash(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for byte in s.utf8 {
            h ^= UInt64(byte)
            h = h &* 0x100000001b3
        }
        return String(h, radix: 16)
    }

    // MARK: - Field accessors

    private static func stringField(_ r: PortableRecord, _ key: String) -> String? {
        if case .string(let s) = r.fields[key] ?? .null { return s }
        return nil
    }
    private static func optionalStringField(_ r: PortableRecord, _ key: String) -> String? {
        switch r.fields[key] {
        case .string(let s): return s
        default: return nil
        }
    }
    private static func intField(_ r: PortableRecord, _ key: String) -> Int? {
        if case .int(let i) = r.fields[key] ?? .null { return i }
        return nil
    }
    private static func dateField(_ r: PortableRecord, _ key: String) -> Date? {
        if case .date(let d) = r.fields[key] ?? .null { return d }
        return nil
    }

    // MARK: - V3 Provider sync (per-record)

    /// Build a SyncedProviderInstanceV3 portable record from the DB row.
    private static func buildProviderInstanceV3(id: String) async -> PortableRecord? {
        guard let db = ProviderConfigStore.shared.db else { return nil }
        guard let row = await db.instanceRow(id: id) else { return nil }
        let synced = SyncedProviderInstanceV3(
            id: id,
            label: (row["label"] as? String) ?? "",
            providerType: (row["provider_type"] as? String) ?? "",
            credentialType: row["credential_type"] as? String,
            customBaseURL: row["custom_base_url"] as? String,
            appendV1Suffix: ((row["append_v1_suffix"] as? Bool) ?? true) ? 1 : 0,
            imageEndpointMode: row["image_endpoint_mode"] as? String,
            imageEndpointResolved: row["image_endpoint_resolved"] as? String,
            isEnabled: ((row["is_enabled"] as? Bool) ?? true) ? 1 : 0,
            sortOrder: (row["sort_order"] as? Int) ?? 0,
            secretBlob: row["secret_blob"] as? String,
            secretKind: row["secret_kind"] as? String,
            secretUpdatedAt: (row["secret_updated_at"] as? Double).map { Date(timeIntervalSince1970: $0) },
            createdAt: Date(timeIntervalSince1970: (row["created_at"] as? Double) ?? 0),
            updatedAt: Date(timeIntervalSince1970: (row["updated_at"] as? Double) ?? 0),
            extrasJson: row["extras_json"] as? String,
            customUserAgent: row["custom_user_agent"] as? String,
            azureMode: ((row["azure_mode"] as? Bool) ?? false) ? 1 : 0
        )
        return SyncableTypeRegistry.shared
            .metadata(for: "ProviderInstanceV3")?
            .buildPortable(synced)
    }

    private static func mergeProviderInstanceV3(record: PortableRecord) async {
        guard let db = ProviderConfigStore.shared.db else {
            logger.warning("[v3] mergeProviderInstanceV3 DROPPED (DB not open yet) id=\(record.id.id.prefix(8)) — will re-pull")
            return
        }
        let id = record.id.id
        let label = stringField(record, "label") ?? ""
        let providerType = stringField(record, "providerType") ?? ""
        let credentialType = optionalStringField(record, "credentialType")
        let customBaseURL = optionalStringField(record, "customBaseURL")
        let appendV1Suffix = (intField(record, "appendV1Suffix") ?? 1) != 0
        let imageEndpointMode = optionalStringField(record, "imageEndpointMode")
        let imageEndpointResolved = optionalStringField(record, "imageEndpointResolved")
        let isEnabled = (intField(record, "isEnabled") ?? 1) != 0
        let sortOrder = intField(record, "sortOrder") ?? 0
        let secretBlob = optionalStringField(record, "secretBlob")
        let secretKind = optionalStringField(record, "secretKind")
        let secretUpdatedAt = dateField(record, "secretUpdatedAt")?.timeIntervalSince1970
        let createdAt = (dateField(record, "createdAt") ?? Date()).timeIntervalSince1970
        let updatedAt = (dateField(record, "updatedAt") ?? Date()).timeIntervalSince1970
        let extrasJson = optionalStringField(record, "extrasJson")
        let customUserAgent = optionalStringField(record, "customUserAgent")
        let azureMode = (intField(record, "azureMode") ?? 0) != 0
        if await ChatStore.shared.isRecentlyDeletedRecord(
            type: "ProviderInstanceV3", id: id,
            remoteUpdatedAt: Date(timeIntervalSince1970: updatedAt)) {
            logger.info("[v3] mergeProviderInstanceV3 SKIP (recently deleted locally): id=\(id.prefix(8))")
            return
        }
        let applied = await db.upsertInstanceFromInbound(
            id: id, label: label, providerType: providerType,
            credentialType: credentialType, customBaseURL: customBaseURL,
            appendV1Suffix: appendV1Suffix,
            imageEndpointMode: imageEndpointMode, imageEndpointResolved: imageEndpointResolved,
            isEnabled: isEnabled, sortOrder: sortOrder,
            secretBlob: secretBlob, secretKind: secretKind, secretUpdatedAt: secretUpdatedAt,
            createdAt: createdAt, updatedAt: updatedAt, extrasJson: extrasJson,
            customUserAgent: customUserAgent,
            azureMode: azureMode
        )
        if applied {
            logger.info("[v3] applied ProviderInstanceV3 \(id.prefix(8)) label=\(label.prefix(20))")
            await refreshStoreFromDB()
        } else {
            logger.info("[v3] skipped ProviderInstanceV3 \(id.prefix(8)) — local row is newer (LWW)")
        }
    }

    private static func deleteProviderInstanceV3(id: String) async {
        guard let db = ProviderConfigStore.shared.db else {
            logger.warning("[v3] deleteProviderInstanceV3 DROPPED (DB not open yet) id=\(id.prefix(8))")
            return
        }
        await db.deleteInstanceRow(id: id)
        logger.info("[v3] deleted ProviderInstanceV3 \(id.prefix(8))")
        await refreshStoreFromDB()
    }

    private static func buildProviderModelEntryV3(id: String) async -> PortableRecord? {
        guard let db = ProviderConfigStore.shared.db else { return nil }
        guard let row = await db.entryRow(id: id) else { return nil }
        let synced = SyncedProviderModelEntryV3(
            id: id,
            providerInstanceId: (row["provider_instance_id"] as? String) ?? "",
            baseModelJson: (row["base_model_json"] as? String) ?? "{}",
            overridesJson: row["overrides_json"] as? String,
            isCustom: ((row["is_custom"] as? Bool) ?? false) ? 1 : 0,
            isHidden: ((row["is_hidden"] as? Bool) ?? false) ? 1 : 0,
            userModifiedAt: (row["user_modified_at"] as? Double).map { Date(timeIntervalSince1970: $0) },
            sortOrder: (row["sort_order"] as? Int) ?? 0,
            updatedAt: Date(timeIntervalSince1970: (row["updated_at"] as? Double) ?? 0),
            extrasJson: row["extras_json"] as? String,
            legacyUuid: row["uuid"] as? String
        )
        return SyncableTypeRegistry.shared
            .metadata(for: "ProviderModelEntryV3")?
            .buildPortable(synced)
    }

    private static func mergeProviderModelEntryV3(record: PortableRecord) async {
        guard let db = ProviderConfigStore.shared.db else {
            logger.warning("[v3] mergeProviderModelEntryV3 DROPPED (DB not open yet) id=\(record.id.id.prefix(8)) — will re-pull")
            return
        }
        let rawId = record.id.id
        let entryUpdatedAt = dateField(record, "updatedAt") ?? Date()
        let canonInstanceId = stringField(record, "providerInstanceId") ?? ""
        let canonBaseJson = stringField(record, "baseModelJson") ?? "{}"
        let canonModelId = (try? JSONSerialization.jsonObject(with: Data(canonBaseJson.utf8)) as? [String: Any])?["id"] as? String
        let id: String = {
            if rawId.contains("/") { return rawId }
            if let m = canonModelId, !canonInstanceId.isEmpty, !m.isEmpty {
                return "\(canonInstanceId)/\(m)"
            }
            return rawId
        }()
        var recentlyDeleted = await ChatStore.shared.isRecentlyDeletedRecord(
            type: "ProviderModelEntryV3", id: id, remoteUpdatedAt: entryUpdatedAt)
        if !recentlyDeleted && id != rawId {
            recentlyDeleted = await ChatStore.shared.isRecentlyDeletedRecord(
                type: "ProviderModelEntryV3", id: rawId, remoteUpdatedAt: entryUpdatedAt)
        }
        if recentlyDeleted {
            logger.debug("[v3] mergeProviderModelEntryV3 SKIP (recently deleted locally): id=\(id.prefix(16))")
            return
        }
        let applied = await db.upsertEntryFromInbound(
            id: id,
            providerInstanceId: stringField(record, "providerInstanceId") ?? "",
            baseModelJson: stringField(record, "baseModelJson") ?? "{}",
            overridesJson: optionalStringField(record, "overridesJson"),
            isCustom: (intField(record, "isCustom") ?? 0) != 0,
            isHidden: (intField(record, "isHidden") ?? 0) != 0,
            userModifiedAt: dateField(record, "userModifiedAt")?.timeIntervalSince1970,
            sortOrder: intField(record, "sortOrder") ?? 0,
            updatedAt: (dateField(record, "updatedAt") ?? Date()).timeIntervalSince1970,
            extrasJson: optionalStringField(record, "extrasJson")
        )
        if applied {
            logger.info("[v3] applied ProviderModelEntryV3 \(id.prefix(8))")
            await refreshStoreFromDB()
        }
        let instanceId = stringField(record, "providerInstanceId") ?? ""
        let baseJson = stringField(record, "baseModelJson") ?? "{}"
        let modelId = (try? JSONSerialization.jsonObject(with: Data(baseJson.utf8)) as? [String: Any])?["id"] as? String
        if let modelId, !instanceId.isEmpty {
            let compositeKey = "\(instanceId)/\(modelId)"
            var pairs: [String: String] = [:]
            if let legacy = optionalStringField(record, "legacyUuid") { pairs[legacy] = compositeKey }
            if !id.contains("/") { pairs[id] = compositeKey }
            if !pairs.isEmpty {
                await MainActor.run { ProviderConfigStore.shared.learnLegacyUuids(pairs) }
            }
        }
    }

    private static func deleteProviderModelEntryV3(id: String) async {
        guard let db = ProviderConfigStore.shared.db else {
            logger.warning("[v3] deleteProviderModelEntryV3 DROPPED (DB not open yet) id=\(id.prefix(8))")
            return
        }
        let canonical = await MainActor.run { ProviderConfigStore.shared.canonicalEntryId(forLegacy: id) }
        await db.deleteEntryRow(id: id)
        if let canonical, canonical != id {
            await db.deleteEntryRow(id: canonical)
            logger.info("[v3] deleted ProviderModelEntryV3 \(id.prefix(8)) (+canonical \(canonical))")
        } else {
            logger.info("[v3] deleted ProviderModelEntryV3 \(id.prefix(16))")
        }
        await refreshStoreFromDB()
    }

    private static func buildProviderModelGroupV3(id: String) async -> PortableRecord? {
        guard let db = ProviderConfigStore.shared.db else { return nil }
        guard let row = await db.groupRow(id: id) else { return nil }
        let synced = SyncedProviderModelGroupV3(
            id: id,
            name: (row["name"] as? String) ?? "",
            strategy: (row["strategy"] as? String) ?? "fallback",
            fallbackStrategy: (row["fallback_strategy"] as? String) ?? "limited",
            defaultThinkingLevel: row["default_thinking_level"] as? String,
            contextLimitTokens: row["context_limit_tokens"] as? Int,
            contextLimitRemembered: row["context_limit_remembered"] as? Int,
            memberEntryIdsJson: (row["member_entry_ids_json"] as? String) ?? "[]",
            sortOrder: (row["sort_order"] as? Int) ?? 0,
            updatedAt: Date(timeIntervalSince1970: (row["updated_at"] as? Double) ?? 0),
            extrasJson: row["extras_json"] as? String,
            removedMembersJson: Self.encodeGroupMemberTombstones(
                added: (row["added_members_json"] as? String) ?? "{}",
                removed: (row["removed_members_json"] as? String) ?? "{}"
            )
        )
        return SyncableTypeRegistry.shared
            .metadata(for: "ProviderModelGroupV3")?
            .buildPortable(synced)
    }

    /// Pack the group's added/removed member-timestamp maps into one JSON envelope for the single
    /// `removedMembersJson` record field.
    private static func encodeGroupMemberTombstones(added: String, removed: String) -> String {
        let a = added.isEmpty ? "{}" : added
        let r = removed.isEmpty ? "{}" : removed
        if a == "{}" && r == "{}" { return "{}" }
        return "{\"added\":\(a),\"removed\":\(r)}"
    }

    /// Split the wire envelope back into (added, removed) timestamp maps.
    private static func logOrphanGroupMembers(groupId: String, source: String) async {
        guard let db = ProviderConfigStore.shared.db,
              let json = await db.groupRow(id: groupId)?["member_entry_ids_json"] as? String,
              let members = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String],
              !members.isEmpty else { return }

        let known = Set(await MainActor.run { ProviderConfigStore.shared.config.modelEntries.map(\.id) })
        let orphans = members.filter { !known.contains($0) }
        guard !orphans.isEmpty else { return }

        let peerInstances = Set(orphans.compactMap { $0.split(separator: "/").first.map(String.init) })
        logger.warning("""
            [OrphanMembers] group=\(groupId.prefix(8)) source=\(source) \
            orphans=\(orphans.count)/\(members.count) \
            peerInstances=\(peerInstances.map { String($0.prefix(8)) }.sorted()) \
            sample=\(orphans.prefix(3).map { String($0.prefix(50)) })
            """)
    }

    private static func decodeGroupMemberTombstones(_ json: String?) -> (added: [String: Date], removed: [String: Date]) {
        guard let json, !json.isEmpty, json != "{}",
              let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return ([:], [:]) }
        func mapOf(_ key: String) -> [String: Date] {
            guard let sub = obj[key] as? [String: Double] else { return [:] }
            var out: [String: Date] = [:]
            for (k, v) in sub { out[k] = Date(timeIntervalSince1970: v) }
            return out
        }
        return (mapOf("added"), mapOf("removed"))
    }

    private static func mergeProviderModelGroupV3(record: PortableRecord) async {
        guard let db = ProviderConfigStore.shared.db else {
            logger.warning("[v3] mergeProviderModelGroupV3 DROPPED (DB not open yet) id=\(record.id.id.prefix(8)) — will re-pull")
            return
        }
        let id = record.id.id
        if await ChatStore.shared.isRecentlyDeletedRecord(
            type: "ProviderModelGroupV3", id: id,
            remoteUpdatedAt: dateField(record, "updatedAt") ?? Date()) {
            logger.info("[v3] mergeProviderModelGroupV3 SKIP (recently deleted locally): id=\(id.prefix(8))")
            return
        }
        let inboundMembersJson = stringField(record, "memberEntryIdsJson") ?? "[]"
        let inboundCount = ((try? JSONSerialization.jsonObject(with: Data(inboundMembersJson.utf8))) as? [Any])?.count ?? -1
        let localCount = (await db.groupRow(id: id)?["member_entry_ids_json"] as? String)
            .flatMap { ((try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [Any])?.count } ?? -1
        let (inboundAdded, inboundRemoved) = decodeGroupMemberTombstones(optionalStringField(record, "removedMembersJson"))
        let applied = await db.upsertGroupFromInbound(
            id: id,
            name: stringField(record, "name") ?? "",
            strategy: stringField(record, "strategy") ?? "fallback",
            fallbackStrategy: stringField(record, "fallbackStrategy") ?? "limited",
            defaultThinkingLevel: optionalStringField(record, "defaultThinkingLevel"),
            contextLimitTokens: intField(record, "contextLimitTokens"),
            contextLimitRemembered: intField(record, "contextLimitRemembered"),
            memberEntryIdsJson: inboundMembersJson,
            sortOrder: intField(record, "sortOrder") ?? 0,
            updatedAt: (dateField(record, "updatedAt") ?? Date()).timeIntervalSince1970,
            extrasJson: optionalStringField(record, "extrasJson"),
            inboundAddedMembers: inboundAdded,
            inboundRemovedMembers: inboundRemoved,
            inboundMeta: "record=ProviderModelGroupV3 schema=\(record.schemaVersion) inboundTombstones=added:\(inboundAdded.count)/removed:\(inboundRemoved.count)"
        )
        if applied {
            await logOrphanGroupMembers(groupId: id, source: "v3-inbound")
            let mergedCount = (await db.groupRow(id: id)?["member_entry_ids_json"] as? String)
                .flatMap { ((try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [Any])?.count } ?? -1
            logger.info("[v3] applied ProviderModelGroupV3 \(id.prefix(8)) members union-merged: local=\(localCount) inbound=\(inboundCount) → \(mergedCount) (added-tombstones=\(inboundAdded.count) removed-tombstones=\(inboundRemoved.count))")
            await refreshStoreFromDB()
        } else {
            logger.info("[v3] skipped ProviderModelGroupV3 \(id.prefix(8)) (no scalar/member change) members(local=\(localCount) inbound=\(inboundCount))")
        }
    }

    // MARK: - ProviderThinkingRuleV3 (T-icloud-thinking-rules-sync)

    /// Outbound.
    private static func buildProviderThinkingRuleV3(id: String) async -> PortableRecord? {
        guard let db = ProviderConfigStore.shared.db else { return nil }
        guard let row = await db.thinkingRuleRow(id: id) else { return nil }
        let synced = SyncedProviderThinkingRuleV3(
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
        return SyncableTypeRegistry.shared
            .metadata(for: "ProviderThinkingRuleV3")?
            .buildPortable(synced)
    }

    /// Inbound upsert.
    private static func mergeProviderThinkingRuleV3(record: PortableRecord) async {
        guard let db = ProviderConfigStore.shared.db else {
            logger.warning("[v3] mergeProviderThinkingRuleV3 DROPPED (DB not open yet) id=\(record.id.id.prefix(8)) — will re-pull")
            return
        }
        let id = record.id.id
        if await ChatStore.shared.isRecentlyDeletedRecord(
            type: "ProviderThinkingRuleV3", id: id,
            remoteUpdatedAt: dateField(record, "updatedAt") ?? Date()) {
            logger.info("[v3] mergeProviderThinkingRuleV3 SKIP (recently deleted locally): id=\(id.prefix(8))")
            return
        }
        guard let instanceId = stringField(record, "instanceId"), !instanceId.isEmpty else {
            logger.warning("[v3] mergeProviderThinkingRuleV3 SKIP (no instanceId) id=\(id.prefix(8))")
            return
        }
        guard ProviderConfigStore.shared.config.instances.contains(where: { $0.id == instanceId }) else {
            logger.info("[v3] mergeProviderThinkingRuleV3 SKIP (unknown instance \(instanceId.prefix(8))) id=\(id.prefix(8))")
            return
        }
        let applied = await db.upsertThinkingRuleFromInbound(
            id: id,
            instanceId: instanceId,
            sortOrder: intField(record, "sortOrder") ?? 0,
            scopeKind: stringField(record, "scopeKind") ?? "allModels",
            scopePattern: optionalStringField(record, "scopePattern"),
            wireFormatJson: stringField(record, "wireFormatJson") ?? "{}",
            echoField: optionalStringField(record, "echoField"),
            echoTiming: optionalStringField(record, "echoTiming"),
            label: stringField(record, "label") ?? "",
            createdAt: (dateField(record, "createdAt") ?? Date()).timeIntervalSince1970,
            updatedAt: (dateField(record, "updatedAt") ?? Date()).timeIntervalSince1970
        )
        logger.info("[v3] mergeProviderThinkingRuleV3 \(applied ? "APPLIED" : "SKIPPED (local newer)") id=\(id.prefix(8))")
        if applied {
            await ProviderConfigStore.shared.reloadThinkingRuleCache()
        }
    }

    /// Inbound delete.
    private static func deleteProviderThinkingRuleV3(id: String) async {
        guard let db = ProviderConfigStore.shared.db else {
            logger.warning("[v3] deleteProviderThinkingRuleV3 DROPPED (DB not open yet) id=\(id.prefix(8))")
            return
        }
        await db.deleteThinkingRule(id: id)
        logger.info("[v3] deleted ProviderThinkingRuleV3 \(id.prefix(8))")
        await ProviderConfigStore.shared.reloadThinkingRuleCache()
    }

    // MARK: - SubAgentV3 (T-subagent-own-store)

    /// Outbound. nil when the definition no longer exists locally (deleted between the markDirty and the
    /// push) - the caller drops the dirty row.
    private static func buildSubAgentV3(id: String) async -> PortableRecord? {
        guard let def = SubAgentStore.shared.subAgent(id: id) else { return nil }
        let synced = SyncedSubAgentV3(
            id: def.id,
            name: def.name,
            subAgentDescription: def.description,
            instructions: def.instructions,
            modelGroupId: def.modelGroupId,
            thinkingLevelOverride: def.thinkingLevelOverride?.rawValue,
            isBuiltIn: def.isBuiltIn ? 1 : 0,
            sortOrder: def.sortOrder,
            updatedAt: def.updatedAt
        )
        return SyncableTypeRegistry.shared
            .metadata(for: "SubAgentV3")?
            .buildPortable(synced)
    }

    /// Inbound upsert.
    private static func mergeSubAgentV3(record: PortableRecord) async {
        let id = record.id.id
        if await ChatStore.shared.isRecentlyDeletedRecord(
            type: "SubAgentV3", id: id,
            remoteUpdatedAt: dateField(record, "updatedAt") ?? Date()) {
            logger.info("[v3] mergeSubAgentV3 SKIP (recently deleted locally): id=\(id.prefix(8))")
            return
        }
        guard let name = stringField(record, "name"), !name.isEmpty else {
            logger.warning("[v3] mergeSubAgentV3 SKIP (no name) id=\(id.prefix(8))")
            return
        }
        let incoming = SubAgentDefinition(
            id: id,
            name: name,
            description: stringField(record, "description") ?? "",
            instructions: stringField(record, "instructions") ?? "",
            modelGroupId: optionalStringField(record, "modelGroupId"),
            thinkingLevelOverride: optionalStringField(record, "thinkingLevelOverride")
                .flatMap { ThinkingLevel.parse($0) },
            isBuiltIn: (intField(record, "isBuiltIn") ?? 0) != 0,
            sortOrder: intField(record, "sortOrder") ?? 0,
            updatedAt: dateField(record, "updatedAt") ?? Date()
        )
        let store = SubAgentStore.shared
        let before = store.subAgents
        let merged = SubAgentRoster.merge(local: before, remote: [incoming]) {
            logger.info("[v3] mergeSubAgentV3: \($0)")
        }
        guard merged != before else {
            logger.info("[v3] mergeSubAgentV3 SKIPPED (local newer or identical) id=\(id.prefix(8))")
            return
        }
        store.applyMergedFromSync(merged)
        logger.info("[v3] mergeSubAgentV3 APPLIED id=\(id.prefix(8)) roster=\(merged.count)")
    }

    /// Inbound delete.
    private static func deleteSubAgentV3(id: String) async {
        let store = SubAgentStore.shared
        guard store.subAgent(id: id) != nil else { return }
        store.applyMergedFromSync(store.subAgents.filter { $0.id != id })
        logger.info("[v3] deleted SubAgentV3 \(id.prefix(8))")
    }

    private static func deleteProviderModelGroupV3(id: String) async {
        guard let db = ProviderConfigStore.shared.db else {
            logger.warning("[v3] deleteProviderModelGroupV3 DROPPED (DB not open yet) id=\(id.prefix(8))")
            return
        }
        await db.deleteGroupRow(id: id)
        logger.info("[v3] deleted ProviderModelGroupV3 \(id.prefix(8))")
        await refreshStoreFromDB()
    }

    /// After any V3 inbound mutation, re-hydrate the ProviderConfigStore's in-memory `config` from the DB
    /// so the UI reflects the change.
    private static func refreshStoreFromDB() async {
        await RefreshCoalescer.shared.schedule()
    }

    /// Serializes + debounces provider-store refreshes so a burst of inbound V3 merges collapses into a
    /// single full rebuild.
    private actor RefreshCoalescer {
        static let shared = RefreshCoalescer()
        private var pending = false
        private var task: Task<Void, Never>?
        /// Quiet window: a refresh fires this long after the LAST schedule() call, so a tight burst of
        /// per-record merges produces one refresh.
        private static let debounceNanos: UInt64 = 250_000_000

        func schedule() {
            pending = true
            task?.cancel()
            task = Task { [weak self] in
                try? await Task.sleep(nanoseconds: RefreshCoalescer.debounceNanos)
                if Task.isCancelled { return }
                await self?.fire()
            }
        }

        private func fire() async {
            guard pending else { return }
            pending = false
            await ChatStoreSyncHydrators.performRefreshStoreFromDB()
        }
    }

    /// The actual refresh: dump the DB off-main, then apply on the main actor.
    private static func performRefreshStoreFromDB() async {
        guard let db = ProviderConfigStore.shared.db else {
            logger.warning("[v3] refreshStoreFromDB skipped — DB not open yet")
            return
        }
        let fresh = await db.dumpProviderConfig()
        await MainActor.run {
            ProviderConfigStore.shared.applyMergedConfigFromSync(fresh)
        }
    }
}

// MARK: - V3 bootstrap / feature flag

/// Controls whether the v3 per-record sync surface is the authoritative inbound path for ProviderConfig
/// data.
@MainActor
enum ProviderV3Bootstrap {
    private static let key = "cloudSync.providerV3.enabled"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: key)
        logger.info("[v3] ProviderV3Bootstrap.setEnabled(\(enabled))")
    }
}
