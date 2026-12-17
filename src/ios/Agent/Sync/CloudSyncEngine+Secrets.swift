import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    // MARK: - Provider Config & EnvVar Merge

    // MARK: - Secret Export/Import (base64 via CloudKit)

    /// Export provider API keys as JSON:
    ///   [{"instanceId": "...", "apiKey": "<b64>", "updatedAt": <unix_ts>}]
    ///
    /// `updatedAt` is the local UserDefaults-tracked time this key was last saved
    /// via `ProviderKeychainHelper.saveAPIKey`. It lets receiving devices do
    /// last-write-wins on key rotation — without this, the import path defaults
    /// to "only write if empty", silently blocking any rotated key from
    /// propagating across devices.
    static func exportProviderSecrets(configJson: String) -> String {
        guard let data = configJson.data(using: .utf8),
              let config = try? JSONDecoder().decode(ProviderConfig.self, from: data) else { return "[]" }
        var secrets: [[String: Any]] = []
        for instance in config.instances {
            if let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id), !key.isEmpty {
                let b64 = Data(key.utf8).base64EncodedString()
                let savedAt = ProviderKeychainHelper.apiKeySavedAt(instanceId: instance.id)
                secrets.append([
                    "instanceId": instance.id,
                    "apiKey": b64,
                    "updatedAt": savedAt.timeIntervalSince1970
                ])
            }
        }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: secrets),
              let jsonStr = String(data: jsonData, encoding: .utf8) else { return "[]" }
        return jsonStr
    }

    /// Import provider API keys from JSON. Conflict resolution (per instance):
    ///   - Keychain empty locally → always write.
    ///   - Remote entry has no `updatedAt` (legacy payload from old app version) →
    ///     write only if local is empty (current behavior for pre-LWW data).
    ///   - Remote `updatedAt` > local `savedAt` → remote is newer, overwrite.
    ///   - Otherwise → skip (local is newer or equal).
    static func importProviderSecrets(secretsJson: String) {
        guard let data = secretsJson.data(using: .utf8),
              let secrets = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        for entry in secrets {
            guard let instanceId = entry["instanceId"] as? String,
                  let b64Key = entry["apiKey"] as? String,
                  let keyData = Data(base64Encoded: b64Key),
                  let key = String(data: keyData, encoding: .utf8),
                  !key.isEmpty else { continue }

            let remoteUpdatedAt: Date? = {
                if let n = entry["updatedAt"] as? Double { return Date(timeIntervalSince1970: n) }
                if let s = entry["updatedAt"] as? String, let n = Double(s) { return Date(timeIntervalSince1970: n) }
                return nil
            }()
            let localExisting = ProviderKeychainHelper.loadAPIKey(instanceId: instanceId)
            let localSavedAt = ProviderKeychainHelper.apiKeySavedAt(instanceId: instanceId)

            let shouldWrite: Bool
            let reason: String
            if localExisting == nil {
                shouldWrite = true
                reason = "local-empty"
            } else if localExisting == key {
                shouldWrite = false
                reason = "identical"
            } else if let remoteTs = remoteUpdatedAt {
                if remoteTs > localSavedAt {
                    shouldWrite = true
                    reason = "remote-newer(\(remoteTs) > \(localSavedAt))"
                } else {
                    shouldWrite = false
                    reason = "local-newer-or-equal(\(localSavedAt) >= \(remoteTs))"
                }
            } else {
                // Legacy payload (no timestamp) — preserve the old "only-if-empty"
                // behavior to avoid quietly stomping on keys the user has already set.
                shouldWrite = false
                reason = "legacy-payload-no-timestamp"
            }

            if shouldWrite {
                ProviderKeychainHelper.saveAPIKey(key, instanceId: instanceId)
                // saveAPIKey stamps local savedAt to Date() via UserDefaults. But since
                // this write was a sync-in, the correct stamp is the REMOTE timestamp
                // (so subsequent merges on this device compare against the winning value
                // and we don't ping-pong).
                if let remoteTs = remoteUpdatedAt {
                    ProviderKeychainHelper.stampAPIKeySavedAt(remoteTs, instanceId: instanceId)
                }
                logger.info("[iCloud] Imported API key for instance \(instanceId.prefix(8)) — \(reason)")
            } else {
                logger.info("[iCloud] Skipped API key for instance \(instanceId.prefix(8)) — \(reason)")
            }
        }
    }

    /// Export env var values as base64 JSON: [{"key": "VAR_NAME", "value": "base64..."}]
    static func exportEnvVarSecrets(envJson: String) -> String {
        guard let data = envJson.data(using: .utf8),
              let entries = try? JSONDecoder().decode([EnvVarEntry].self, from: data) else { return "[]" }
        var secrets: [[String: String]] = []
        for entry in entries {
            if let value = EnvVarStore.loadValueSync(forKey: entry.key), !value.isEmpty {
                let b64 = Data(value.utf8).base64EncodedString()
                secrets.append(["key": entry.key, "value": b64])
            }
        }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: secrets),
              let jsonStr = String(data: jsonData, encoding: .utf8) else { return "[]" }
        return jsonStr
    }

    /// Import env var values from base64 JSON. Only writes if Keychain doesn't already have the value.
    static func importEnvVarSecrets(secretsJson: String) {
        guard let data = secretsJson.data(using: .utf8),
              let secrets = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else { return }
        for entry in secrets {
            guard let key = entry["key"],
                  let b64Value = entry["value"],
                  let valueData = Data(base64Encoded: b64Value),
                  let value = String(data: valueData, encoding: .utf8),
                  !value.isEmpty else { continue }
            if EnvVarStore.loadValueSync(forKey: key) == nil {
                EnvVarStore.saveValueSync(value, forKey: key)
                logger.info("[iCloud] Imported env var value for \(key)")
            }
        }
    }

    /// Merge remote ProviderConfig into local.
    /// - Instances: union by id, conflicts → newer file wins
    /// - ModelEntries: only user-modified remote entries are consumed; API-truth is
    ///   dropped. Overlay uses (providerInstanceId, baseModel.id) alignment with
    ///   timestamp-based conflict resolution via `userModifiedAt`.
    /// - ModelGroups: union by id, with same-name different-id collapse (so two
    ///   devices that independently created a "Coding" group converge to one).
    /// - Defaults / agent loop IDs / sessionBindings / sessionInferenceConfigs:
    ///   keep local (per-device independent).
    /// Outcome of a `mergeProviderConfig(remoteJson:)` call. Lets callers
    /// log honestly — the previous "applied via v1 merger" log was
    /// printed even when one of the early-skip guards bailed out, which
    /// masked the dirty-zombie ping-pong that kept two devices' provider
    /// lists out of sync (mergeProviderConfig was returning early on
    /// every inbound, but the hydrator's blanket log made it look like
    /// the merge had run).
}
