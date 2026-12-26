import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    // MARK: - CKRecord ↔ Local DB Mapping

    /// Keep JSON serialization and the optional protected asset write off
    /// the main actor. CKRecord and CKAsset stay with the sync engine.
    nonisolated private static func prepareMessagePayload(_ message: RawMessage) async throws
        -> (json: String?, asset: URL?, usage: String?) {
        let encoder = JSONEncoder()
        let data = try encoder.encode(message.parts)
        let usage = message.tokenUsage.flatMap { try? encoder.encode($0) }
            .flatMap { String(data: $0, encoding: .utf8) }
        if data.count > 750_000 {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "_parts.json")
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return (nil, url, usage)
        }
        return (String(data: data, encoding: .utf8) ?? "[]", nil, usage)
    }

    func buildCKRecord(type: String, id: String) async -> CKRecord? {
        guard !type.isEmpty, !id.isEmpty else {
            logger.warning("[CloudSync] buildCKRecord called with empty type or id")
            return nil
        }
        // Legacy v1 queues can outlive the settings or app version that
        // created them. Never build an ordinary record for a room worker.
        switch await ChatStore.shared.ordinaryUploadScope(recordType: type, recordId: id) {
        case .roomExecution, .missing, .unavailable: return nil
        case .ordinary, .unrelated: break
        }
        let recordName = "\(type):\(id)"
        let zoneID = CKRecordZone.ID(zoneName: DeviceIdentity.zoneName)
        // CKRecord.ID throws NSException (not Swift Error) for invalid recordName —
        // wrap in ObjC @try/@catch to prevent crash loop
        var recordID: CKRecord.ID?
        let ok = noff_try_objc {
            recordID = CKRecord.ID(recordName: recordName, zoneID: zoneID)
        }
        guard ok, let recordID else {
            logger.error("[CloudSync] CKRecord.ID threw for recordName '\(recordName)' — skipping")
            return nil
        }
        // Ensure per-session etag cache is loaded before lookup
        if Self.sessionRecordTypes.contains(type),
           let sessionId = Self.extractSessionId(from: recordName, type: type) {
            await MainActor.run { ensureSessionCacheLoaded(sessionId) }
        }
        // Reuse cached server record (preserves etag) to avoid "record already exists" errors
        let record = serverRecordCache[recordID] ?? CKRecord(recordType: type, recordID: recordID)

        switch type {
        case "Session":
            guard let session = await ChatStore.shared.getSession(id) else { return nil }
            record["sessionId"] = session.id
            record["botId"] = session.botId
            record["source"] = session.source
            record["segmentIndex"] = session.segmentIndex.map { NSNumber(value: $0) }
            record["isArchivedSegment"] = session.isArchivedSegment.map { NSNumber(value: $0 ? 1 : 0) }
            record["title"] = session.title
            record["category"] = session.category
            record["modelId"] = session.modelId
            record["createdAt"] = session.createdAt
            record["updatedAt"] = session.updatedAt
            // Sync additional session state
            let extras = await ChatStore.shared.getSessionExtras(id)
            record["memoryEnabled"] = extras.memoryEnabled ? 1 : 0
            record["modelBinding"] = extras.modelBinding
            // pinnedAt: 0 = explicitly unpinned, nil = never set (old device), positive = pinned timestamp
            if let pinnedAt = session.pinnedAt {
                record["pinnedAt"] = pinnedAt
            } else {
                // Send 0 sentinel to propagate "not pinned" state
                record["pinnedAt"] = Date(timeIntervalSince1970: 0)
            }

        case "CompactMarker":
            guard let marker = await ChatStore.shared.getCompactMarker(id: id) else { return nil }
            record["markerId"] = marker.id
            record["sessionId"] = marker.sessionId
            record["summary"] = marker.summary
            record["firstKeptSortOrder"] = marker.firstKeptSortOrder
            record["compactedCount"] = marker.compactedCount
            record["createdAt"] = marker.createdAt
            if let uiBoundary = marker.uiBoundarySortOrder {
                record["uiBoundarySortOrder"] = uiBoundary
            }
            // Legacy id field (pre-Phase A name). Send both for cross-version compat.
            if let bmId = marker.boundaryMessageId {
                record["boundaryMessageId"] = bmId
            }
            // Phase A: primary id-based boundary fields.
            if let fkmId = marker.firstKeptMessageId {
                record["firstKeptMessageId"] = fkmId
            }
            if let lcmId = marker.lastCompactedMessageId {
                record["lastCompactedMessageId"] = lcmId
            }

        case "Message":
            guard let (msg, updatedAt) = await ChatStore.shared.loadMessageWithRevision(id: id) else { return nil }
            record["messageId"] = msg.id
            record["sessionId"] = msg.sessionId
            record["role"] = msg.role.rawValue
            record["createdAt"] = msg.createdAt

            do {
                let payload = try await Self.prepareMessagePayload(msg)
                record["partsAsset"] = payload.asset.map { CKAsset(fileURL: $0) }
                record["partsJson"] = payload.json
                if let usage = payload.usage { record["tokenUsageJson"] = usage }
            } catch {
                logger.error("[CloudSync] Could not prepare message payload: \(error.localizedDescription)")
                return nil
            }
            record["reasoningContent"] = msg.reasoningContent
            record["streamInterruptCount"] = msg.streamInterruptCount
            record["sortOrder"] = msg.sortOrder
            record["updatedAt"] = updatedAt
            if let modelId = msg.modelId { record["modelId"] = modelId }
            if let modelDisplayName = msg.modelDisplayName { record["modelDisplayName"] = modelDisplayName }
            if let providerType = msg.providerType { record["providerType"] = providerType }
            if let providerInstanceId = msg.providerInstanceId { record["providerInstanceId"] = providerInstanceId }

        case "SessionFile":
            // id format: "sessionId:relativePath" (e.g. "ABC123:workspace/notes.md")
            let parts = id.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let sessionId = String(parts[0])
            let relativePath = String(parts[1])
            let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
            let fileURL = library.appendingPathComponent("PsycheChat/psyche/\(sessionId)/\(relativePath)")
            guard FileManager.default.fileExists(atPath: fileURL.path),
                  FileManager.default.isReadableFile(atPath: fileURL.path) else { return nil }
            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            let fileSize = (attrs?[.size] as? Int) ?? 0
            if fileSize > maxSyncFileSize {
                logger.info("[CloudSync] Skipping session file (too large: \(fileSize)): \(relativePath)")
                return nil
            }
            record["sessionId"] = sessionId
            record["relativePath"] = relativePath
            record["asset"] = CKAsset(fileURL: fileURL)
            record["mimeType"] = Self.mimeType(for: fileURL.pathExtension)
            record["fileSize"] = fileSize

        case "Skill":
            guard let skill = await MainActor.run(body: { SkillStore.shared.skills.first { $0.id == id } }) else {
                logger.info("[SkillSync] SEND skip: skill '\(id)' not found locally (deleted?)")
                return nil
            }

            logger.info("[SkillSync] SEND begin: '\(skill.name)' id=\(id) version=\(skill.version) updatedAt=\(skill.updatedAt)")

            // Skip if any file was modified within the last 60s (skill may still be installing).
            let isStable = await MainActor.run { SkillStore.shared.isSkillStable(id) }
            if !isStable {
                logger.info("[SkillSync] SEND deferred: '\(skill.name)' has recently modified files — will retry next cycle")
                return nil   // handled below: caller preserves dirty entry for Skill type
            }

            record["skillId"] = skill.id
            record["name"] = skill.name
            record["description"] = skill.description
            record["version"] = skill.version
            record["importSource"] = skill.importSource.dbValue
            record["isEnabled"] = skill.isEnabled ? 1 : 0
            record["installedAt"] = skill.installedAt

            // Use the filesystem's max modification date if it's newer than the DB's
            // updatedAt. This covers files created outside SkillStore (e.g. via iSH shell)
            // that don't bump updatedAt in the DB.
            let fsMaxDate = await MainActor.run { SyncDirtyScanner.maxModDate(inSkill: id) }
            var effectiveUpdatedAt = skill.updatedAt
            if fsMaxDate > skill.updatedAt {
                effectiveUpdatedAt = fsMaxDate
                logger.info("[SkillSync] SEND updatedAt bumped: '\(skill.name)' DB=\(skill.updatedAt) → FS=\(fsMaxDate)")
                await MainActor.run { SkillStore.shared.bumpUpdatedAt(skillId: id, to: fsMaxDate) }
            }
            record["updatedAt"] = effectiveUpdatedAt

            if let body = await MainActor.run(body: { SkillStore.shared.readSkillContent(skill.id) }) {
                record["bodyText"] = body
                logger.info("[SkillSync] SEND body: '\(skill.name)' SKILL.md \(body.count) chars")
            } else {
                logger.warning("[SkillSync] SEND warning: '\(skill.name)' has no SKILL.md content")
            }

            // Pack all skill files (SKILL.md + scripts/references/assets) into a ZIP CKAsset
            // [T-skill-zip-off-main] Built off the main thread and reused
            // while the skill's files are unchanged (SkillZipPackager).
            let skillDir = await MainActor.run { SkillStore.shared.skillDirectoryURL(for: id) }
            if let zipURL = await SkillStore.skillZipFile(skillId: id, skillDir: skillDir) {
                record["bundleAsset"] = CKAsset(fileURL: zipURL)
                let zipSize = ((try? FileManager.default.attributesOfItem(atPath: zipURL.path))?[.size] as? Int) ?? 0
                logger.info("[SkillSync] SEND bundle: '\(skill.name)' ZIP \(zipSize) bytes")
            } else {
                logger.info("[SkillSync] SEND bundle: '\(skill.name)' no bundled files (SKILL.md only)")
            }

            logger.info("[SkillSync] SEND ready: '\(skill.name)' record prepared for upload")

        case "ProviderConfig":
            // Sync the provider config JSON (instances, model entries, groups, defaults).
            //
            // Upload filter: strip non-user-modified modelEntries before serializing
            // for iCloud. API-truth entries (what the local `replaceEntries` fetched
            // from each provider's API) are per-device and must not cross devices —
            // letting them propagate produces ghost lists that disagree with what
            // a local Refresh would produce. Only entries carrying actual user
            // intent (custom additions, overrides, isHidden) are sent.
            //
            // The local on-disk `provider-config.json` is left untouched; we only
            // re-serialize a filtered copy for the wire.
            let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
            let configURL = library.appendingPathComponent("PsycheChat/provider-config.json")
            guard let rawData = try? Data(contentsOf: configURL),
                  var uploadConfig = try? JSONDecoder().decode(ProviderConfig.self, from: rawData) else {
                return nil
            }
            let beforeEntryCount = uploadConfig.modelEntries.count
            uploadConfig.modelEntries = uploadConfig.modelEntries.filter(\.isUserModified)
            let afterEntryCount = uploadConfig.modelEntries.count
            guard let data = try? JSONEncoder().encode(uploadConfig) else { return nil }
            let configJson = String(data: data, encoding: .utf8) ?? "{}"
            logger.info("[ModelList] buildCKRecord (upload): entries filtered \(beforeEntryCount) -> \(afterEntryCount) (dropped \(beforeEntryCount - afterEntryCount) API-truth entries)")
            // Record hash so we can detect our own echo on receive
            Self.lastUploadedProviderConfigHash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            // If >750KB, store as asset
            if data.count > 750_000 {
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("provider-config-sync.json")
                try? data.write(to: tempURL)
                record["configAsset"] = CKAsset(fileURL: tempURL)
                record["configJson"] = nil
            } else {
                record["configJson"] = configJson
            }
            // Also export API keys as base64 so new devices get them immediately
            // (iCloud Keychain sync can lag behind CloudKit by minutes/hours).
            record["secretsJson"] = Self.exportProviderSecrets(configJson: configJson)
            record["updatedAt"] = Date()

        case "EnvVar":
            // Sync env var keys and base64-encoded values.
            let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
            let envURL = library.appendingPathComponent("PsycheChat/env-vars.json")
            guard let data = try? Data(contentsOf: envURL) else { return nil }
            let envJson = String(data: data, encoding: .utf8) ?? "[]"
            // Record hash so we can detect our own echo on receive
            Self.lastUploadedEnvVarHash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            record["envVarsJson"] = envJson
            // Also export env var values as base64 for immediate availability on new devices.
            record["envSecretsJson"] = Self.exportEnvVarSecrets(envJson: envJson)
            record["updatedAt"] = Date()

        default:
            return nil
        }

        return record
    }
}
