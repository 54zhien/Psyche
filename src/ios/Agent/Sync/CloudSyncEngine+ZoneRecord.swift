import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    // MARK: - Zone & Device Record (via CKSyncEngine pending changes)

    /// Queue zone creation and device record via CKSyncEngine's pending changes.
    func queueZonesAndDeviceRecord() {
        guard let engine = syncEngine else { return }

        let purged = Self.purgedZoneNames
        var zoneChanges: [CKSyncEngine.PendingDatabaseChange] = []
        for name in [DeviceIdentity.zoneName, devicesZoneName] where !purged.contains(name) {
            zoneChanges.append(.saveZone(CKRecordZone(zoneID: CKRecordZone.ID(zoneName: name))))
        }
        if !zoneChanges.isEmpty {
            engine.state.add(pendingDatabaseChanges: zoneChanges)
        }
        if !purged.isEmpty {
            logger.info("[CloudSync] skipped re-creating purged zones: \(purged.sorted().joined(separator: ", "))")
        }

        queueDeviceRecord()
        logger.info("[CloudSync] Queued zones + device record")
    }

    /// Queue the SyncDevice record as a pending change for the next send cycle.
    func queueDeviceRecord() {
        guard let engine = syncEngine else { return }

        guard !Self.purgedZoneNames.contains(devicesZoneName) else { return }

        let devicesZoneID = CKRecordZone.ID(zoneName: devicesZoneName)

        let deviceRecordName = DeviceIdentity.deviceId
        guard ICloudSharedZoneTransport.isValidCKRecordName(deviceRecordName) else {
            logger.error("[CloudSync] Skipping device record — invalid deviceId recordName \(ICloudSharedZoneTransport.escapeForLog(deviceRecordName))")
            return
        }
        var recordIDOpt: CKRecord.ID?
        let recordIDOk = noff_try_objc {
            recordIDOpt = CKRecord.ID(recordName: deviceRecordName, zoneID: devicesZoneID)
        }
        guard recordIDOk, let recordID = recordIDOpt else {
            logger.error("[CloudSync] CKRecord.ID threw for deviceId \(ICloudSharedZoneTransport.escapeForLog(deviceRecordName)) — skipping device record")
            return
        }

        let record = serverRecordCache[recordID] ?? CKRecord(recordType: "SyncDevice", recordID: recordID)
        record["deviceId"] = DeviceIdentity.deviceId
        record["deviceName"] = DeviceIdentity.deviceName
        record["lastSeen"] = Date()
        record["osVersion"] = DeviceIdentity.osVersion
        record["zoneName"] = DeviceIdentity.zoneName
        var uploadTypes: [String] = []
        if syncSessions { uploadTypes.append("Sessions") }
        if syncSkills { uploadTypes.append("Skills") }
        if syncProviders { uploadTypes.append("Providers") }
        if syncEnvironments { uploadTypes.append("Environments") }
        record["uploadTypes"] = uploadTypes.joined(separator: ",")
        pendingChanges.appendRecord(record)

        engine.state.add(pendingRecordZoneChanges: [
            .saveRecord(recordID)
        ])
    }
}
