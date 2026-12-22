import Foundation
import Security
import UIKit

private let logger = AppLogger(category: "DeviceIdentity")

/// Stable device identity persisted in Keychain (survives app reinstall).
enum DeviceIdentity {
    private static let keychainService = "com.psyche.app.device"
    private static let keychainAccount = "deviceId"
    /// Last id this install used (UserDefaults outlives the ThisDeviceOnly keychain item across
    /// reinstalls).
    private static let previousIdKey = "deviceIdentity.previousId"
    /// An id that was replaced and still needs its cloud record retired.
    private static let retiredIdKey = "deviceIdentity.retiredId"
    static func takeRetiredDeviceId() -> String? {
        let v = UserDefaults.standard.string(forKey: retiredIdKey)
        if v != nil { UserDefaults.standard.removeObject(forKey: retiredIdKey) }
        return v
    }

    /// Stable UUID for this device, persisted in Keychain.
    static var deviceId: String {
        lock.lock()
        if let cached = _cachedDeviceId {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let outcome = readKeychainDetailed()
        switch outcome {
        case .found(let raw):
            UserDefaults.standard.set(raw.trimmingCharacters(in: .whitespacesAndNewlines), forKey: previousIdKey)
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                lock.lock(); _cachedDeviceId = trimmed; lock.unlock()
                return trimmed
            }
            fallthrough
        case .absent:
            let newId = UUID().uuidString
            writeKeychain(newId)
            lock.lock(); _cachedDeviceId = newId; lock.unlock()
            let prev = UserDefaults.standard.string(forKey: previousIdKey)
            if let prev, prev != newId, !prev.hasPrefix("provisional-") {
                UserDefaults.standard.set(prev, forKey: retiredIdKey)
                logger.info("[DeviceIdentity] minted new deviceId; previous \(prev.prefix(8)) queued for retirement")
            } else {
                logger.info("[DeviceIdentity] minted new deviceId (keychain reported the item absent)")
            }
            UserDefaults.standard.set(newId, forKey: previousIdKey)
            return newId
        case .unreadable(let status):
            let ephemeral = provisionalId
            logger.error(
                "[DeviceIdentity] keychain unreadable (OSStatus=\(status)) — device is likely "
                + "locked after reboot. Using a PROVISIONAL id for this call; the real id will "
                + "be read once protected data is available. Nothing was written."
            )
            return ephemeral
        }
    }

    /// True when `deviceId` would answer with a provisional value because the Keychain cannot be read right
    /// now.
    static var isProvisional: Bool {
        _ = deviceId
        lock.lock(); defer { lock.unlock() }
        return _cachedDeviceId == nil
    }

    /// Stable for the lifetime of the process so repeated calls during a locked window at least agree with
    /// each other, but never persisted and never memoized into `_cachedDeviceId`.
    private static let provisionalId = "provisional-\(UUID().uuidString)"

    private static let lock = NSLock()
    private static var _cachedDeviceId: String?

    /// Human-readable device name with short ID suffix for disambiguation.
    static var deviceName: String {
        let shortId = String(deviceId.suffix(4)).uppercased()
        return "\(displayName) · \(shortId)"
    }

    // MARK: - User-set device name

    /// A name the user typed for this device, or nil when they have not set one.
    static var customName: String? {
        get {
            let raw = UserDefaults.standard.string(forKey: customNameKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (raw?.isEmpty == false) ? raw : nil
        }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else {
                UserDefaults.standard.removeObject(forKey: customNameKey)
                return
            }
            UserDefaults.standard.set(String(trimmed.prefix(customNameMaxLength)),
                                      forKey: customNameKey)
        }
    }

    static let customNameKey = "device.customName"
    /// Generous enough for "Alex's Work iPhone 17 Pro", short enough that it cannot dominate a backup
    /// filename or a row in the sync device list.
    static let customNameMaxLength = 48

    /// The automatic name, i.e. what `displayName` falls back to when the user has set nothing.
    static var automaticName: String {
        let userName = UIDevice.current.name
        let genericNames: Set<String> = ["iPhone", "iPad", "iPod touch", "Mac", "Apple Watch"]
        return genericNames.contains(userName) ? modelName : userName
    }

    /// The name to show for this device anywhere in the UI: the user's own if they set one, otherwise the
    /// automatic name.
    static var displayName: String {
        customName ?? automaticName
    }

    /// Hardware model name (e.g. "iPhone 16 Pro", "iPad Pro 13\" (M4)", "MacBook Pro").
    static var modelName: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machine = withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(validatingUTF8: $0) ?? "Unknown"
            }
        }
        return modelNameMap(for: machine)
    }

    private static func modelNameMap(for identifier: String) -> String {
        let map: [String: String] = [
            "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max",
            "iPhone18,3": "iPhone 17", "iPhone18,4": "iPhone Air",
            "iPhone18,5": "iPhone 17e",
            "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
            "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus",
            "iPhone17,5": "iPhone 16e",
            "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
            "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus",
            "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
            "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
            "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
            "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13",
            // iPhone SE
            "iPhone12,8": "iPhone SE (2nd generation)",
            "iPhone14,6": "iPhone SE (3rd generation)",
            "iPad16,3": "iPad Pro 11\" (M4)", "iPad16,4": "iPad Pro 11\" (M4)",
            "iPad16,5": "iPad Pro 13\" (M4)", "iPad16,6": "iPad Pro 13\" (M4)",
            "iPad14,3": "iPad Pro 11\" (M2)", "iPad14,4": "iPad Pro 11\" (M2)",
            "iPad14,5": "iPad Pro 12.9\" (M2)", "iPad14,6": "iPad Pro 12.9\" (M2)",
            "iPad13,4": "iPad Pro 11\" (M1)", "iPad13,5": "iPad Pro 11\" (M1)",
            "iPad13,6": "iPad Pro 11\" (M1)", "iPad13,7": "iPad Pro 11\" (M1)",
            "iPad13,8": "iPad Pro 12.9\" (M1)", "iPad13,9": "iPad Pro 12.9\" (M1)",
            "iPad13,10": "iPad Pro 12.9\" (M1)", "iPad13,11": "iPad Pro 12.9\" (M1)",
            "iPad15,3": "iPad Air 11\" (M3)", "iPad15,4": "iPad Air 11\" (M3)",
            "iPad15,5": "iPad Air 13\" (M3)", "iPad15,6": "iPad Air 13\" (M3)",
            "iPad14,8": "iPad Air 11\" (M2)", "iPad14,9": "iPad Air 11\" (M2)",
            "iPad14,10": "iPad Air 13\" (M2)", "iPad14,11": "iPad Air 13\" (M2)",
            "iPad13,16": "iPad Air (M1)", "iPad13,17": "iPad Air (M1)",
            "iPad14,1": "iPad mini (6th generation)",
            "iPad14,2": "iPad mini (6th generation)",
            "iPad16,1": "iPad mini (A17 Pro)", "iPad16,2": "iPad mini (A17 Pro)",
            "iPad13,18": "iPad (10th generation)",
            "iPad13,19": "iPad (10th generation)",
            "iPad15,7": "iPad (11th generation)",
            "iPad15,8": "iPad (11th generation)",
            "arm64": "Mac", "x86_64": "Mac",
        ]
        if let name = map[identifier] { return name }
        if identifier.hasPrefix("iPhone") { return "iPhone" }
        if identifier.hasPrefix("iPad") { return "iPad" }
        #if targetEnvironment(macCatalyst)
        return macModelName() ?? "Mac"
        #else
        return UIDevice.current.model
        #endif
    }

    #if targetEnvironment(macCatalyst)
    private static func macModelName() -> String? {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return nil }
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let hwModel = String(cString: model)
        let macMap: [String: String] = [
            "Mac14,6": "MacBook Pro 16\" (M2 Pro)",
            "Mac14,10": "MacBook Pro 16\" (M2 Max)",
            "Mac14,5": "MacBook Pro 14\" (M2 Pro)",
            "Mac14,9": "MacBook Pro 14\" (M2 Max)",
            "Mac15,3": "MacBook Pro 14\" (M3)",
            "Mac15,6": "MacBook Pro 14\" (M3 Pro)",
            "Mac15,7": "MacBook Pro 14\" (M3 Pro)",
            "Mac15,8": "MacBook Pro 14\" (M3 Max)",
            "Mac15,9": "MacBook Pro 16\" (M3 Pro)",
            "Mac15,10": "MacBook Pro 16\" (M3 Pro)",
            "Mac15,11": "MacBook Pro 16\" (M3 Max)",
            "Mac16,1": "MacBook Pro 14\" (M4)",
            "Mac16,5": "MacBook Pro 14\" (M4 Pro)",
            "Mac16,6": "MacBook Pro 14\" (M4 Pro)",
            "Mac16,7": "MacBook Pro 16\" (M4 Pro)",
            "Mac16,8": "MacBook Pro 14\" (M4 Max)",
            "Mac16,10": "MacBook Pro 16\" (M4 Max)",
            "Mac15,12": "MacBook Air 13\" (M3)",
            "Mac15,13": "MacBook Air 15\" (M3)",
            "Mac16,12": "MacBook Air 13\" (M4)",
            "Mac16,13": "MacBook Air 15\" (M4)",
            "Mac14,2": "MacBook Air 13\" (M2)",
            "Mac14,15": "MacBook Air 15\" (M2)",
            "Mac15,4": "iMac 24\" (M3)",
            "Mac15,5": "iMac 24\" (M3)",
            "Mac16,2": "iMac 24\" (M4)",
            "Mac16,3": "Mac mini (M4)",
            "Mac16,4": "Mac mini (M4 Pro)",
            "Mac14,12": "Mac mini (M2)",
            "Mac14,13": "Mac mini (M2 Pro)",
            "Mac14,14": "Mac Pro (M2 Ultra)",
            "Mac14,8": "Mac Studio (M2 Max)",
        ]
        return macMap[hwModel] ?? (hwModel.hasPrefix("Mac") ? "Mac" : nil)
    }
    #endif

    /// CKRecordZone name for this device.
    static var zoneName: String {
        "device-\(deviceId)"
    }

    /// OS version string.
    static var osVersion: String {
        UIDevice.current.systemVersion
    }

    // MARK: - Keychain Helpers

    /// Why a Keychain read did not produce a value.
    private enum KeychainOutcome {
        case found(String)
        /// The item genuinely is not there (`errSecItemNotFound`), or is there but undecodable - either way,
        /// regenerating is correct.
        case absent
        /// Present-or-not is unknown because the Keychain refused to answer.
        case unreadable(OSStatus)
    }

    private static func readKeychainDetailed() -> KeychainOutcome {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data,
                  let s = String(data: data, encoding: .utf8) else {
                return .absent
            }
            return .found(s)
        case errSecItemNotFound:
            return .absent
        default:
            return .unreadable(status)
        }
    }

    @discardableResult
    private static func writeKeychain(_ value: String) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        SecItemDelete(query as CFDictionary)
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            logger.error("[DeviceIdentity] failed to persist deviceId (OSStatus=\(status)); id will not survive relaunch")
            return false
        }
        return true
    }
}
