import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    // MARK: - Process Remote Records

    func processRemoteRecord(_ record: CKRecord) async {
        let deviceId = record.recordID.zoneID.zoneName.replacingOccurrences(of: "device-", with: "")

        // Skip records from our own device zone (we already have the data locally),
        // except SyncDevice records which update our own device info.
        // When restoring from cloud (fresh install), import own-zone records too.
        if deviceId == DeviceIdentity.deviceId && record.recordType != "SyncDevice" && !isRestoringFromCloud {
            return
        }

        switch record.recordType {
        case "SyncDevice":
            let device = SyncDevice(
                id: record["deviceId"] as? String ?? record.recordID.recordName,
                deviceName: record["deviceName"] as? String ?? "Unknown",
                zoneName: record["zoneName"] as? String ?? "",
                lastSeen: record["lastSeen"] as? Date ?? Date(),
                osVersion: record["osVersion"] as? String ?? "",
                uploadTypes: (record["uploadTypes"] as? String ?? "").components(separatedBy: ",").filter { !$0.isEmpty }
            )
            logger.info("[iCloud] processRemoteRecord SyncDevice: id=\(device.id) name=\(device.deviceName) zone=\(device.zoneName) upload=\(device.uploadTypes)")
            await ChatStore.shared.upsertSyncDevice(device)
            if let idx = knownDevices.firstIndex(where: { $0.id == device.id }) {
                knownDevices[idx] = device
            } else if device.id != DeviceIdentity.deviceId {
                knownDevices.append(device)
            }

        case "Session":
            // Parse pinnedAt: nil = old device (field absent), 0 = explicitly unpinned, >0 = pinned
            let remotePinnedAt: Date? = {
                guard let date = record["pinnedAt"] as? Date else { return nil }
                return date.timeIntervalSince1970 > 0 ? date : nil
            }()
            var session = ChatSession(
                id: record["sessionId"] as? String ?? "",
                title: record["title"] as? String,
                category: record["category"] as? String,
                modelId: record["modelId"] as? String ?? "unknown",
                createdAt: record["createdAt"] as? Date ?? Date(),
                updatedAt: record["updatedAt"] as? Date ?? Date()
            )
            session.pinnedAt = remotePinnedAt
            session.botId = record["botId"] as? String
            session.source = record["source"] as? String
            session.segmentIndex = record["segmentIndex"] as? Int
            session.isArchivedSegment = (record["isArchivedSegment"] as? Int).map { $0 != 0 }
            let memoryEnabled = (record["memoryEnabled"] as? Int ?? 1) == 1
            let modelBinding = record["modelBinding"] as? String
            // remotePinnedAtRaw distinguishes "old device / field absent" (nil) from "explicitly unpinned" (0)
            let remotePinnedAtRaw = record["pinnedAt"] as? Date
            logger.info("[iCloud] processRemoteRecord Session: id=\(session.id) title=\(session.title ?? "nil") deviceId=\(deviceId)")
            // Merge into local sessions (last-write-wins by updated_at)
            await ChatStore.shared.mergeRemoteSession(session, fromDeviceId: deviceId, memoryEnabled: memoryEnabled, modelBinding: modelBinding, remotePinnedAtRaw: remotePinnedAtRaw)
            // Also keep in remote_sessions for browsing/reference
            await ChatStore.shared.upsertRemoteSession(session, deviceId: deviceId)

        case "CompactMarker":
            let marker = CompactMarker(
                id: record["markerId"] as? String ?? record.recordID.recordName,
                sessionId: record["sessionId"] as? String ?? "",
                summary: record["summary"] as? String ?? "",
                firstKeptSortOrder: record["firstKeptSortOrder"] as? Int ?? 0,
                compactedCount: record["compactedCount"] as? Int ?? 0,
                createdAt: record["createdAt"] as? Date ?? Date(),
                uiBoundarySortOrder: record["uiBoundarySortOrder"] as? Int,
                boundaryMessageId: record["boundaryMessageId"] as? String,
                firstKeptMessageId: record["firstKeptMessageId"] as? String,
                lastCompactedMessageId: record["lastCompactedMessageId"] as? String
            )
            logger.info("[iCloud] processRemoteRecord CompactMarker: id=\(marker.id) session=\(marker.sessionId)")
            await ChatStore.shared.mergeRemoteCompactMarker(marker)

        case "Message":
            let partsJson: String
            if let asset = record["partsAsset"] as? CKAsset, let fileURL = asset.fileURL,
               let data = try? Data(contentsOf: fileURL) {
                partsJson = String(data: data, encoding: .utf8) ?? "[]"
            } else {
                partsJson = record["partsJson"] as? String ?? "[]"
            }

            let messageId = record["messageId"] as? String ?? ""
            let sessionId = record["sessionId"] as? String ?? ""
            let role = record["role"] as? String ?? "user"
            let createdAt = record["createdAt"] as? Date ?? Date()
            let tokenUsageJson = record["tokenUsageJson"] as? String
            let sortOrder = record["sortOrder"] as? Int ?? 0
            let reasoningContent = record["reasoningContent"] as? String
            let streamInterruptCount = record["streamInterruptCount"] as? Int ?? 0
            // updatedAt may be nil when sent from older app versions — fallback handled by mergeRemoteMessage
            let updatedAt = record["updatedAt"] as? Date
            let modelId = record["modelId"] as? String
            let modelDisplayName = record["modelDisplayName"] as? String
            let providerType = record["providerType"] as? String
            let providerInstanceId = record["providerInstanceId"] as? String

            // Keep in remote_messages for reference
            await ChatStore.shared.upsertRemoteMessage(
                id: messageId, deviceId: deviceId, sessionId: sessionId,
                role: role, partsJson: partsJson, createdAt: createdAt,
                tokenUsageJson: tokenUsageJson, sortOrder: sortOrder,
                reasoningContent: reasoningContent, streamInterruptCount: streamInterruptCount
            )
            // Merge into local messages if the session exists locally (was merged via mergeRemoteSession)
            await ChatStore.shared.mergeRemoteMessage(
                id: messageId, sessionId: sessionId, role: role, partsJson: partsJson,
                createdAt: createdAt, tokenUsageJson: tokenUsageJson, sortOrder: sortOrder,
                reasoningContent: reasoningContent, streamInterruptCount: streamInterruptCount,
                updatedAt: updatedAt,
                modelId: modelId, modelDisplayName: modelDisplayName,
                providerType: providerType, providerInstanceId: providerInstanceId
            )

        case "SessionFile":
            let sessionId = record["sessionId"] as? String ?? ""
            let relativePath = record["relativePath"] as? String ?? ""
            let relComponents = relativePath.split(separator: "/").map(String.init)
            guard !sessionId.isEmpty, !sessionId.contains("/"), sessionId != ".", sessionId != "..",
                  !relativePath.isEmpty, !relativePath.hasPrefix("/"), !relComponents.contains("..") else {
                logger.warning("[iCloud] Refusing unsafe SessionFile path: session='\(sessionId)' path='\(relativePath)'")
                return
            }
            if let asset = record["asset"] as? CKAsset, let srcURL = asset.fileURL {
                let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
                let baseURL = library.appendingPathComponent("PsycheChat/psyche", isDirectory: true)
                    .appendingPathComponent(sessionId, isDirectory: true)
                let destURL = relComponents.reduce(baseURL) { $0.appendingPathComponent($1) }
                let canonicalBase = baseURL.standardizedFileURL.path
                let canonicalDest = destURL.standardizedFileURL.path
                guard canonicalDest.hasPrefix(canonicalBase + "/") else {
                    logger.warning("[iCloud] Refusing escaping SessionFile path: \(canonicalDest)")
                    return
                }
                let fm = FileManager.default
                try? fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Overwrite if exists (last-write-wins)
                if fm.fileExists(atPath: destURL.path) { try? fm.removeItem(at: destURL) }
                try? fm.copyItem(at: srcURL, to: destURL)
                logger.info("[iCloud] synced session file: \(sessionId)/\(relativePath)")
            }

        case "Skill":
            let skillId = record["skillId"] as? String ?? ""
            let name = record["name"] as? String ?? ""
            let description = record["description"] as? String ?? ""
            let version = record["version"] as? String ?? "1.0.0"
            let importSource = record["importSource"] as? String ?? "file"
            let isEnabled = (record["isEnabled"] as? Int ?? 1) == 1
            let installedAt = record["installedAt"] as? Date ?? Date()
            let updatedAt = record["updatedAt"] as? Date ?? Date()
            let bodyText = record["bodyText"] as? String ?? ""

            logger.info("[SkillSync] RECV begin: '\(name)' id=\(skillId) version=\(version) source=\(importSource) updatedAt=\(updatedAt) from device=\(deviceId)")
            logger.info("[SkillSync] RECV body: '\(name)' SKILL.md \(bodyText.count) chars")

            // Extract bundled files ZIP if present
            var zipData: Data?
            if let asset = record["bundleAsset"] as? CKAsset, let fileURL = asset.fileURL {
                zipData = try? Data(contentsOf: fileURL)
                let fileCount: Int
                if let zd = zipData, let entries = try? SkillStore.readZipEntries(data: zd) {
                    fileCount = entries.filter { !$0.isDirectory && $0.name != "SKILL.md" }.count
                } else {
                    fileCount = -1
                }
                logger.info("[SkillSync] RECV bundle: '\(name)' ZIP \(zipData?.count ?? 0) bytes, \(fileCount) bundled files")
            } else {
                logger.info("[SkillSync] RECV bundle: '\(name)' no bundleAsset (SKILL.md only — old sender or no bundled files)")
            }

            // Keep in remote_skills for reference
            await ChatStore.shared.upsertRemoteSkill(
                id: skillId, deviceId: deviceId, name: name, description: description,
                version: version, importSource: importSource, isEnabled: isEnabled,
                installedAt: installedAt, updatedAt: updatedAt, bodyText: bodyText
            )

            // Merge into local skills using remote skillId directly (last-write-wins)
            let localSkill = await MainActor.run { SkillStore.shared.skills.first { $0.id == skillId } }
            let source = SkillImportSource.fromDB(importSource)
            if let local = localSkill {
                if updatedAt > local.updatedAt {
                    logger.info("[SkillSync] RECV merge UPDATE: '\(name)' remote(\(updatedAt)) > local(\(local.updatedAt)) — applying")
                    await MainActor.run {
                        SkillStore.shared.importSkillFromSyncWithAsset(
                            skillId: skillId, content: bodyText, zipData: zipData,
                            source: source,
                            isEnabled: isEnabled, installedAt: installedAt, updatedAt: updatedAt
                        )
                    }
                    logger.info("[SkillSync] RECV merge UPDATE done: '\(name)'")
                } else {
                    logger.info("[SkillSync] RECV merge SKIP: '\(name)' local(\(local.updatedAt)) >= remote(\(updatedAt)) — keeping local")
                }
            } else {
                logger.info("[SkillSync] RECV merge INSERT: '\(name)' id=\(skillId) — new skill from remote")
                await MainActor.run {
                    SkillStore.shared.importSkillFromSyncWithAsset(
                        skillId: skillId, content: bodyText, zipData: zipData,
                        source: source,
                        isEnabled: isEnabled, installedAt: installedAt, updatedAt: updatedAt
                    )
                }
                logger.info("[SkillSync] RECV merge INSERT done: '\(name)'")
            }

        case "ProviderConfig":
            let configJson: String
            if let asset = record["configAsset"] as? CKAsset, let fileURL = asset.fileURL,
               let data = try? Data(contentsOf: fileURL) {
                configJson = String(data: data, encoding: .utf8) ?? "{}"
            } else {
                configJson = record["configJson"] as? String ?? "{}"
            }
            let updatedAt = record["updatedAt"] as? Date ?? Date()

            // Import API keys from base64 if Keychain doesn't have them yet.
            if let secretsJson = record["secretsJson"] as? String {
                Self.importProviderSecrets(secretsJson: secretsJson)
            }

            // Keep in remote table for reference
            await ChatStore.shared.upsertRemoteProviderConfig(
                deviceId: deviceId, configJson: configJson, updatedAt: updatedAt
            )

            // Merge: union instances/modelEntries/modelGroups by ID, prefer newer file for conflicts
            await Self.mergeProviderConfig(remoteJson: configJson)

        case "EnvVar":
            let envVarsJson = record["envVarsJson"] as? String ?? "[]"
            let updatedAt = record["updatedAt"] as? Date ?? Date()

            // Import env var values from base64 if Keychain doesn't have them yet.
            if let envSecretsJson = record["envSecretsJson"] as? String {
                Self.importEnvVarSecrets(secretsJson: envSecretsJson)
            }

            await ChatStore.shared.upsertRemoteEnvVars(
                deviceId: deviceId, envVarsJson: envVarsJson, updatedAt: updatedAt
            )

            // Merge: union env vars by ID, prefer newer file for conflicts
            await MainActor.run {
                Self.mergeEnvVars(remoteJson: envVarsJson)
            }

        default:
            // V2 record types live in v2's shared zone and are handled by
            // ICloudSharedZoneTransport. CKSyncEngine still hands them to
            // v1's fetched-changes delegate when v1 fetches anything from
            // psyche-shared (e.g. when v1 is briefly active before pause
            // takes effect). Silently ignore — warning would spam the log
            // tens of thousands of times during migration.
            if record.recordType.hasSuffix("V2") {
                return
            }
            logger.warning("[CloudSync] Unknown record type: \(record.recordType)")
        }
    }

    /// Process a remote deletion.
    /// - `deletedSessionIds`: session IDs whose Session record is also deleted in this batch.
    ///   When a whole session is deleted, its child Message deletes are ignored (the session
    ///   stays intact on other devices). When only individual messages are deleted (retry,
    ///   manual delete), the deletion propagates to keep message lists consistent.
    func processRemoteDeletion(_ recordID: CKRecord.ID, recordType: CKRecord.RecordType, deletedSessionIds: Set<String> = []) async {
        let deviceId = recordID.zoneID.zoneName.replacingOccurrences(of: "device-", with: "")
        let name = recordID.recordName
        // recordName format is "Type:id"
        let id = name.contains(":") ? String(name.split(separator: ":", maxSplits: 1).last ?? "") : name

        switch recordType {
        case "Message":
            // Always clean up the remote reference table.
            await ChatStore.shared.deleteRemoteMessage(id: id, deviceId: deviceId)

            // Determine if this is a message-level deletion (retry / manual) vs.
            // a cascading deletion from a whole-session delete.
            // recordName = "Message:sessionId:messageId"
            let components = id.split(separator: ":", maxSplits: 1)
            let sessionId = components.count > 1 ? String(components[0]) : ""
            let messageId = components.count > 1 ? String(components[1]) : id

            if !sessionId.isEmpty && deletedSessionIds.contains(sessionId) {
                // Session itself is being deleted in this batch — don't touch local messages.
                logger.info("[iCloud] Skipping Message deletion (session also deleted): '\(messageId)' session=\(sessionId) device=\(deviceId)")
            } else {
                // Individual message deletion — propagate to local DB to keep lists in sync.
                await ChatStore.shared.deleteLocalMessage(messageId: messageId)
                logger.info("[iCloud] Propagated remote Message deletion: '\(messageId)' session=\(sessionId) device=\(deviceId)")
            }
        case "Session":
            // Session deletions are never propagated — other devices keep their copy.
            await ChatStore.shared.deleteRemoteSession(id: id, deviceId: deviceId)
            logger.info("[iCloud] Ignoring remote Session deletion: '\(id)' from device=\(deviceId)")
        case "Skill":
            await ChatStore.shared.deleteRemoteSkill(id: id, deviceId: deviceId)
            logger.info("[SkillSync] RECV delete ignored: '\(id)' from device=\(deviceId)")
        case "ProviderConfig":
            await ChatStore.shared.deleteRemoteProviderConfig(deviceId: deviceId)
            logger.info("[iCloud] Ignoring remote ProviderConfig deletion: '\(id)' from device=\(deviceId)")
        case "EnvVar":
            await ChatStore.shared.deleteRemoteEnvVars(deviceId: deviceId)
            logger.info("[iCloud] Ignoring remote EnvVar deletion: '\(id)' from device=\(deviceId)")
        default:
            logger.info("[iCloud] Ignoring remote deletion for unknown type '\(recordType)': '\(id)' from device=\(deviceId)")
        }
    }
}
