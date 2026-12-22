import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    // MARK: - Discover Remote Devices

    /// Subscribe to remote device zones so CKSyncEngine fetches their changes.
    func discoverDeviceZones() async {
        do {
            let ownZoneName = DeviceIdentity.zoneName
            let db = container.privateCloudDatabase
            let newZoneIDs: [CKRecordZone.ID] = try await Task.detached {
                let zones = try await db.allRecordZones()
                return zones.compactMap { zone -> CKRecordZone.ID? in
                    let name = zone.zoneID.zoneName
                    guard name.hasPrefix("device-"), name != ownZoneName else { return nil }
                    return zone.zoneID
                }
            }.value
            for zid in newZoneIDs {
                logger.info("[CloudSync] Found remote zone: \(zid.zoneName)")
            }
            if !newZoneIDs.isEmpty, let engine = syncEngine {
                engine.state.add(pendingDatabaseChanges: newZoneIDs.map {
                    .saveZone(CKRecordZone(zoneID: $0))
                })
            }
        } catch {
            logger.error("[CloudSync] Failed to discover zones: \(error)")
        }
    }

    // MARK: - State Persistence

    func saveState(_ stateSer: CKSyncEngine.State.Serialization) {
        self.stateSerialization = stateSer
        if let data = try? JSONEncoder().encode(stateSer) {
            try? data.write(to: stateURL)
        }
    }

    /// Classify a `CKError` as transient (worth retrying) vs permanent (drop the dirty mark).
    nonisolated static func isTransientCKError(_ error: CKError) -> Bool {
        switch error.code {
        case .networkUnavailable,
             .networkFailure,
             .serviceUnavailable,
             .requestRateLimited,
             .zoneBusy,
             .resultsTruncated,
             .changeTokenExpired,
             .partialFailure,
             .internalError:
            return true
        default:
            return false
        }
    }

    /// Extract a human-readable summary from a CKRecord for sync log display.
    static func summaryForRecord(_ record: CKRecord) -> String {
        switch record.recordType {
        case "Session":
            return record["title"] as? String ?? "Untitled"
        case "Message":
            let sessionId = record["sessionId"] as? String ?? ""
            let role = record["role"] as? String ?? ""
            return "\(role) in \(sessionId.prefix(8))..."
        case "SessionFile":
            return record["relativePath"] as? String ?? ""
        case "Skill":
            return record["name"] as? String ?? record["skillId"] as? String ?? ""
        case "CompactMarker":
            return "session \(( record["sessionId"] as? String ?? "").prefix(8))..."
        case "ProviderConfig":
            return "provider-config"
        case "EnvVar":
            return "env-vars"
        case "SyncDevice":
            return record["deviceName"] as? String ?? ""
        default:
            return ""
        }
    }

    /// Extract summary from a record name (for sent records where the implementation do not have the full
    /// CKRecord).
    static func summaryForRecordName(_ name: String, type: String) -> String {
        let id = name.contains(":") ? String(name.split(separator: ":", maxSplits: 1).last ?? "") : name
        switch type {
        case "Session":
            return id.prefix(8) + "..."
        case "SessionFile":
            return id
        case "Skill":
            return id
        default:
            return id.prefix(12) + (id.count > 12 ? "..." : "")
        }
    }

    static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "pdf": return "application/pdf"
        case "txt": return "text/plain"
        case "json": return "application/json"
        case "mp4": return "video/mp4"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        default: return "application/octet-stream"
        }
    }
}
