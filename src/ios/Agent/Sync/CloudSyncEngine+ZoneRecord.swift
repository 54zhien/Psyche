import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    // MARK: - Zone & Device Record (via CKSyncEngine pending changes)

    /// Queue zone creation and device record via CKSyncEngine's pending changes.
    /// Never call `modifyRecordZones` or `modifyRecords` directly — CKSyncEngine owns the database.
    func queueZonesAndDeviceRecord() {
        guard let engine = syncEngine else { return }

        // [T-icloud-zone-delete-resurrect] Skip any zone the user deleted from
        // the Zones inventory. This queue is what resurrected those zones: it
        // runs on every start() and on accountChange, so a zone deleted from
        // the UI came straight back — which is exactly the "delete does
        // nothing, it's still there after refresh" report.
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

        // Self-guards on the purge list (a record save would re-create its
        // zone implicitly).
        queueDeviceRecord()
        logger.info("[CloudSync] Queued zones + device record")
    }

    /// Queue the SyncDevice record as a pending change for the next send cycle.
    func queueDeviceRecord() {
        guard let engine = syncEngine else { return }

        // [T-icloud-zone-delete-resurrect] Saving a record into a zone
        // re-creates that zone implicitly, so the device heartbeat is a back
        // door that would resurrect `devices` even with the saveZone skipped.
        // Guarded here rather than at the call sites: this is reached from the
        // foreground timer and the send-failure retry too, and any unguarded
        // path is enough to undo the user's delete.
        guard !Self.purgedZoneNames.contains(devicesZoneName) else { return }

        let devicesZoneID = CKRecordZone.ID(zoneName: devicesZoneName)

        // [T-ios-deviceid-blank-ckrecordid-crash] This was the ONLY CKRecord.ID
        // construction site with neither a validity pre-check nor an ObjC
        // try/catch — the sibling sites (buildCKRecord, the delete path) already
        // wrap theirs. An empty/whitespace `deviceId` (a blank Keychain payload;
        // fixed at source in DeviceIdentity) made CloudKit raise
        // NSInvalidArgumentException, and an ObjC exception crossing Swift frames
        // is uncatchable — objc_terminate → SIGABRT on the main thread, right
        // after foregrounding, since both the 180s foreground timer and the
        // accountChange handler call this from a @MainActor Task.
        //
        // Kept even though the source is fixed: a device that already stored a bad
        // id keeps whatever DeviceIdentity now returns, and this file must not be
        // one bad input away from aborting the app. Skipping the device record
        // costs only this heartbeat — the next timer tick re-queues it — whereas
        // the alternative is a crash loop the user can only escape by disabling
        // iCloud sync, which is exactly what was reported.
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

        // Reuse cached server record (preserves etag) to avoid "record already exists" errors
        let record = serverRecordCache[recordID] ?? CKRecord(recordType: "SyncDevice", recordID: recordID)
        record["deviceId"] = DeviceIdentity.deviceId
        record["deviceName"] = DeviceIdentity.deviceName
        record["lastSeen"] = Date()
        record["osVersion"] = DeviceIdentity.osVersion
        record["zoneName"] = DeviceIdentity.zoneName
        // Report which content types this device is uploading
        var uploadTypes: [String] = []
        if syncSessions { uploadTypes.append("Sessions") }
        if syncSkills { uploadTypes.append("Skills") }
        if syncProviders { uploadTypes.append("Providers") }
        if syncEnvironments { uploadTypes.append("Environments") }
        record["uploadTypes"] = uploadTypes.joined(separator: ",")
        pendingChanges.appendRecord(record)

        // Tell the engine there's a pending record change
        engine.state.add(pendingRecordZoneChanges: [
            .saveRecord(recordID)
        ])
    }
}
