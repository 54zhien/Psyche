import CryptoKit
import Foundation
import Security
import UIKit
import os.log

// MARK: - Keychain Helper

enum ProviderKeychainHelper {
    private static let account = "api-key"

    /// UserDefaults key for the local "last saved at" timestamp of an API key.
    private static func apiKeySavedAtUDKey(instanceId: String) -> String {
        "providerKey.savedAt.\(instanceId)"
    }

    /// Timestamp of the last local save for this instance's API key, or `.distantPast` if never stamped
    /// (legacy entries written before this field existed).
    static func apiKeySavedAt(instanceId: String) -> Date {
        let ud = UserDefaults.standard
        if let ts = ud.object(forKey: apiKeySavedAtUDKey(instanceId: instanceId)) as? Date {
            return ts
        }
        return .distantPast
    }

    /// Stamp the "saved at" time for this instance's API key.
    static func stampAPIKeySavedAt(_ date: Date, instanceId: String) {
        UserDefaults.standard.set(date, forKey: apiKeySavedAtUDKey(instanceId: instanceId))
    }

    static func saveAPIKey(_ key: String, instanceId: String, caller: String = #function) {
        let service = "com.psyche.app.provider.\(instanceId)"
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(deleteQuery as CFDictionary)
        var syncDelete = deleteQuery
        syncDelete[kSecAttrSynchronizable as String] = true
        SecItemDelete(syncDelete as CFDictionary)
        var addQuery = deleteQuery
        addQuery[kSecValueData as String] = Data(key.utf8)
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        addQuery[kSecAttrSynchronizable as String] = true
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        stampAPIKeySavedAt(Date(), instanceId: instanceId)
        AppLogger(category: "Keychain").info("write apiKey instanceId=\(instanceId.prefix(8)) keyLen=\(key.count) addStatus=\(addStatus) caller=\(caller)")
        notifyAuthChanged(instanceId: instanceId)
    }

    static func loadAPIKey(instanceId: String, caller: String = #function) -> String? {
        let service = "com.psyche.app.provider.\(instanceId)"
        let syncQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let syncStatus = SecItemCopyMatching(syncQuery as CFDictionary, &result)
        if syncStatus == errSecSuccess, let data = result as? Data {
            let s = String(data: data, encoding: .utf8)
            if s == nil {
                AppLogger(category: "Keychain").error("read apiKey instanceId=\(instanceId.prefix(8)) src=sync FOUND BUT NOT UTF-8 bytes=\(data.count) caller=\(caller)")
            }
            return s
        }
        let legacyQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        result = nil
        let legacyStatus = SecItemCopyMatching(legacyQuery as CFDictionary, &result)
        guard legacyStatus == errSecSuccess, let data = result as? Data else {
            AppLogger(category: "Keychain").info("read apiKey instanceId=\(instanceId.prefix(8)) hit=false syncStatus=\(syncStatus) legacyStatus=\(legacyStatus) caller=\(caller)")
            return nil
        }
        let s = String(data: data, encoding: .utf8)
        AppLogger(category: "Keychain").info("read apiKey instanceId=\(instanceId.prefix(8)) src=legacy hit=\(s != nil) keyLen=\(s?.count ?? 0) syncStatus=\(syncStatus) caller=\(caller)")
        return s
    }

    static func deleteAPIKey(instanceId: String, caller: String = #function) {
        let service = "com.psyche.app.provider.\(instanceId)"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let s1 = SecItemDelete(query as CFDictionary)
        var syncQuery = query
        syncQuery[kSecAttrSynchronizable as String] = true
        let s2 = SecItemDelete(syncQuery as CFDictionary)
        UserDefaults.standard.removeObject(forKey: apiKeySavedAtUDKey(instanceId: instanceId))
        AppLogger(category: "Keychain").info("delete apiKey instanceId=\(instanceId.prefix(8)) legacyStatus=\(s1) syncStatus=\(s2) caller=\(caller)")
        notifyAuthChanged(instanceId: instanceId)
    }

    // MARK: - OAuth Token (per-instance)

    /// Called at the end of every credential write/delete.
    private static func notifyAuthChanged(instanceId: String) {
        ProviderCredentialCache.shared.invalidate(instanceId)
        Task { @MainActor in ProviderConfigStore.shared.authRevision &+= 1 }
    }

    /// Raw-bytes accessors for the structured OAuth blob.
    static func saveRawOAuthToken(_ data: Data, instanceId: String) {
        let service = "com.psyche.app.provider.\(instanceId)"
        let acct = "oauth-token"
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct,
        ]
        SecItemDelete(deleteQuery as CFDictionary)
        var syncDelete = deleteQuery
        syncDelete[kSecAttrSynchronizable as String] = true
        SecItemDelete(syncDelete as CFDictionary)
        var addQuery = deleteQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        addQuery[kSecAttrSynchronizable as String] = true
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status != errSecSuccess {
            AppLogger(category: "Keychain").warning("write rawOAuthToken instanceId=\(instanceId.prefix(8)) status=\(status)")
        }
        clearOAuthNeedsReauth(instanceId: instanceId)
    }

    static func loadRawOAuthToken(instanceId: String) -> Data? {
        let service = "com.psyche.app.provider.\(instanceId)"
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "oauth-token",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func saveOAuthToken<T: Codable>(_ token: T, instanceId: String, caller: String = #function) {
        guard let data = try? JSONEncoder().encode(token) else {
            AppLogger(category: "Keychain").warning("write oauthToken instanceId=\(instanceId.prefix(8)) ENCODE FAILED caller=\(caller)")
            return
        }
        let service = "com.psyche.app.provider.\(instanceId)"
        let acct = "oauth-token"
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct,
        ]
        SecItemDelete(deleteQuery as CFDictionary)
        var syncDelete = deleteQuery
        syncDelete[kSecAttrSynchronizable as String] = true
        SecItemDelete(syncDelete as CFDictionary)
        var addQuery = deleteQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        addQuery[kSecAttrSynchronizable as String] = true
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        AppLogger(category: "Keychain").info("write oauthToken instanceId=\(instanceId.prefix(8)) blobLen=\(data.count) addStatus=\(addStatus) caller=\(caller)")
        clearOAuthNeedsReauth(instanceId: instanceId)
        notifyAuthChanged(instanceId: instanceId)
    }

    static func loadOAuthToken<T: Codable>(instanceId: String, as type: T.Type, caller: String = #function) -> T? {
        let service = "com.psyche.app.provider.\(instanceId)"
        let acct = "oauth-token"
        let syncQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct,
            kSecAttrSynchronizable as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let syncStatus = SecItemCopyMatching(syncQuery as CFDictionary, &result)
        if syncStatus == errSecSuccess, let data = result as? Data {
            let decoded = try? JSONDecoder().decode(type, from: data)
            if decoded == nil {
                AppLogger(category: "Keychain").error("read oauthToken instanceId=\(instanceId.prefix(8)) src=sync FOUND BUT UNDECODABLE as \(type) blobLen=\(data.count) caller=\(caller)")
            }
            return decoded
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        result = nil
        let legacyStatus = SecItemCopyMatching(query as CFDictionary, &result)
        guard legacyStatus == errSecSuccess, let data = result as? Data else {
            AppLogger(category: "Keychain").info("read oauthToken instanceId=\(instanceId.prefix(8)) hit=false syncStatus=\(syncStatus) legacyStatus=\(legacyStatus) caller=\(caller)")
            return nil
        }
        let decoded = try? JSONDecoder().decode(type, from: data)
        AppLogger(category: "Keychain").info("read oauthToken instanceId=\(instanceId.prefix(8)) src=legacy hit=true decoded=\(decoded != nil) syncStatus=\(syncStatus) caller=\(caller)")
        return decoded
    }

    static func deleteOAuthToken(instanceId: String, caller: String = #function) {
        let service = "com.psyche.app.provider.\(instanceId)"
        let acct = "oauth-token"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct,
        ]
        let s1 = SecItemDelete(query as CFDictionary)
        var syncQuery = query
        syncQuery[kSecAttrSynchronizable as String] = true
        let s2 = SecItemDelete(syncQuery as CFDictionary)
        AppLogger(category: "Keychain").info("delete oauthToken instanceId=\(instanceId.prefix(8)) legacyStatus=\(s1) syncStatus=\(s2) caller=\(caller)")
        clearOAuthNeedsReauth(instanceId: instanceId)
        notifyAuthChanged(instanceId: instanceId)
    }

    // MARK: - OAuth "needs re-login" mark

    /// Set when the token endpoint rejects a refresh.
    private static func oauthNeedsReauthUDKey(instanceId: String) -> String {
        "oauthNeedsReauthFingerprint.\(instanceId)"
    }

    private static func oauthFingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func markOAuthNeedsReauth(instanceId: String, caller: String = #function) {
        guard let data = loadRawOAuthToken(instanceId: instanceId) else { return }
        let fingerprint = oauthFingerprint(data)
        let key = oauthNeedsReauthUDKey(instanceId: instanceId)
        if UserDefaults.standard.string(forKey: key) == fingerprint { return }
        UserDefaults.standard.set(fingerprint, forKey: key)
        AppLogger(category: "Keychain").warning("mark oauthNeedsReauth instanceId=\(instanceId.prefix(8)) credentials kept caller=\(caller)")
        notifyAuthChanged(instanceId: instanceId)
    }

    /// True when the stored OAuth credential is the one a refresh rejected and no manual token (which never
    /// refreshes) stands in for it.
    static func oauthNeedsReauth(instanceId: String) -> Bool {
        guard let mark = UserDefaults.standard.string(forKey: oauthNeedsReauthUDKey(instanceId: instanceId)),
              let data = loadRawOAuthToken(instanceId: instanceId),
              oauthFingerprint(data) == mark
        else { return false }
        return loadOAuthString(instanceId: instanceId, account: "manual-oauth-token")?.isEmpty != false
    }

    private static func clearOAuthNeedsReauth(instanceId: String) {
        UserDefaults.standard.removeObject(forKey: oauthNeedsReauthUDKey(instanceId: instanceId))
    }

    // MARK: - OAuth Strings (per-instance, e.g. email, project ID)

    static func saveOAuthString(_ value: String, instanceId: String, account: String, caller: String = #function) {
        let service = "com.psyche.app.provider.\(instanceId)"
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(deleteQuery as CFDictionary)
        var syncDelete = deleteQuery
        syncDelete[kSecAttrSynchronizable as String] = true
        SecItemDelete(syncDelete as CFDictionary)
        var addQuery = deleteQuery
        addQuery[kSecValueData as String] = Data(value.utf8)
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        addQuery[kSecAttrSynchronizable as String] = true
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        AppLogger(category: "Keychain").info("write oauthString instanceId=\(instanceId.prefix(8)) acct=\(account) valLen=\(value.count) addStatus=\(addStatus) caller=\(caller)")
        notifyAuthChanged(instanceId: instanceId)
    }

    static func loadOAuthString(instanceId: String, account: String, caller: String = #function) -> String? {
        let service = "com.psyche.app.provider.\(instanceId)"
        let syncQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let syncStatus = SecItemCopyMatching(syncQuery as CFDictionary, &result)
        if syncStatus == errSecSuccess, let data = result as? Data {
            let s = String(data: data, encoding: .utf8)
            if s == nil {
                AppLogger(category: "Keychain").error("read oauthString instanceId=\(instanceId.prefix(8)) acct=\(account) src=sync FOUND BUT NOT UTF-8 bytes=\(data.count) caller=\(caller)")
            }
            return s
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        result = nil
        let legacyStatus = SecItemCopyMatching(query as CFDictionary, &result)
        guard legacyStatus == errSecSuccess, let data = result as? Data else {
            AppLogger(category: "Keychain").info("read oauthString instanceId=\(instanceId.prefix(8)) acct=\(account) hit=false syncStatus=\(syncStatus) legacyStatus=\(legacyStatus) caller=\(caller)")
            return nil
        }
        let s = String(data: data, encoding: .utf8)
        AppLogger(category: "Keychain").info("read oauthString instanceId=\(instanceId.prefix(8)) acct=\(account) src=legacy hit=\(s != nil) valLen=\(s?.count ?? 0) syncStatus=\(syncStatus) caller=\(caller)")
        return s
    }

    static func deleteOAuthString(instanceId: String, account: String, caller: String = #function) {
        let service = "com.psyche.app.provider.\(instanceId)"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let s1 = SecItemDelete(query as CFDictionary)
        var syncQuery = query
        syncQuery[kSecAttrSynchronizable as String] = true
        let s2 = SecItemDelete(syncQuery as CFDictionary)
        AppLogger(category: "Keychain").info("delete oauthString instanceId=\(instanceId.prefix(8)) acct=\(account) legacyStatus=\(s1) syncStatus=\(s2) caller=\(caller)")
        notifyAuthChanged(instanceId: instanceId)
    }
}
