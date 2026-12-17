import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    // MARK: - Per-Device Sync Preferences (Download)

    /// Whether syncing FROM a specific remote device is enabled.
    func isDeviceSyncEnabled(_ deviceId: String) -> Bool {
        UserDefaults.standard.bool(forKey: "cloudSync.device.\(deviceId).enabled")
    }

    /// Enable or disable syncing FROM a specific remote device.
    /// When enabling for the first time, defaults Sessions to on.
    func setDeviceSyncEnabled(_ deviceId: String, enabled: Bool) {
        let ud = UserDefaults.standard
        let key = "cloudSync.device.\(deviceId).enabled"
        let wasEverSet = ud.object(forKey: key) != nil
        ud.set(enabled, forKey: key)

        // First time enabling: default Sessions + Skills to true, Providers to false
        if enabled && !wasEverSet {
            ud.set(true, forKey: "cloudSync.device.\(deviceId).syncSessions")
            ud.set(true, forKey: "cloudSync.device.\(deviceId).syncSkills")
        }

        objectWillChange.send()
        logger.info("[CloudSync] Device \(deviceId) sync enabled: \(enabled)")
    }

    /// Whether a specific content type is enabled for a remote device.
    func isDeviceContentEnabled(_ deviceId: String, type: String) -> Bool {
        UserDefaults.standard.bool(forKey: "cloudSync.device.\(deviceId).sync\(type)")
    }

    /// Enable or disable a specific content type for a remote device.
    func setDeviceContentEnabled(_ deviceId: String, type: String, enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "cloudSync.device.\(deviceId).sync\(type)")
        objectWillChange.send()
    }

    /// Returns the set of remote device IDs that have sync enabled.
    func enabledRemoteDeviceIds() -> Set<String> {
        var ids = Set<String>()
        for device in knownDevices {
            if device.id != DeviceIdentity.deviceId && isDeviceSyncEnabled(device.id) {
                ids.insert(device.id)
            }
        }
        return ids
    }
}
