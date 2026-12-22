import Foundation

private let logger = AppLogger(category: "UploadPolicy")

/// Per-device user preference: which v2 record types this device is allowed to push to iCloud, and the
/// per-file size cap on SessionFile asset content.
enum UploadPolicy {

    enum Category: String, CaseIterable {
        case chatSessions
        case sessionFiles
        case skills
        case providers             // ProviderConfig
        case envVars
        case memory

        /// SQLite record_type values that fall under this category.
        var recordTypes: Set<String> {
            switch self {
            case .chatSessions:
                return ["Session", "SessionV2", "Message", "MessageV2", "CompactMarker", "CompactMarkerV2",
                        "Folder", "FolderV2"]
            case .sessionFiles:
                return ["SessionFile", "SessionFileV2"]
            case .skills:
                return ["Skill", "SkillV2"]
            case .providers:
                return ["ProviderConfig", "ProviderConfigV2",
                        "ProviderInstanceV3", "ProviderModelEntryV3", "ProviderModelGroupV3",
                        "ProviderThinkingRuleV3",
                        "SubAgentV3"]
            case .envVars:
                return ["EnvVar", "EnvVarV2", "EnvVarItem", "EnvVarStateItem"]
            case .memory:
                return ["MemoryGlobalV2", "MemoryDailyV2"]
            }
        }

        var defaultsKey: String { "cloudSync.v2.upload.\(rawValue)" }

        /// Display name for the Settings UI.
        var displayName: String {
            switch self {
            case .chatSessions: return "Chat Sessions"
            case .sessionFiles: return "Session Files"
            case .skills:       return "Skills"
            case .providers:    return "Providers"
            case .envVars:      return "Environments"
            case .memory:       return "Memory Files"
            }
        }
    }

    /// Read whether the user has opted IN to syncing a category.
    static func isEnabled(_ cat: Category) -> Bool {
        if UserDefaults.standard.object(forKey: cat.defaultsKey) == nil {
            UserDefaults.standard.set(true, forKey: cat.defaultsKey)
            return true
        }
        return UserDefaults.standard.bool(forKey: cat.defaultsKey)
    }

    static func setEnabled(_ cat: Category, _ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: cat.defaultsKey)
    }

    /// Quick lookup: should `markDirty(recordType:)` be allowed through?
    static func allowsRecordType(_ recordType: String) -> Bool {
        if recordType == "SyncDevice" || recordType == "SyncDeviceV2" {
            return true
        }
        for cat in Category.allCases where cat.recordTypes.contains(recordType) {
            return isEnabled(cat)
        }
        logger.warning("[UploadPolicy] recordType '\(recordType)' matches NO category — allowing by default; add it to UploadPolicy.Category.recordTypes")
        return true
    }

    // MARK: - Per-file cap

    /// Max per-file size in bytes that this device is willing to push for SessionFile asset content.
    static let maxFileSizeKey = "cloudSync.v2.upload.maxFileSize"
    static var maxFileSizeBytes: Int {
        get {
            let v = UserDefaults.standard.integer(forKey: maxFileSizeKey)
            return v > 0 ? v : (1 * 1024 * 1024)
        }
        set { UserDefaults.standard.set(newValue, forKey: maxFileSizeKey) }
    }

    /// Comma-joined string of category record-types currently enabled, used in SyncedDevice.uploadTypes so
    /// peers can see what the implementation sync.
    static func currentUploadTypesString() -> String {
        Category.allCases
            .filter { isEnabled($0) }
            .map { $0.rawValue }
            .joined(separator: ",")
    }

    // MARK: - Custom device name

    static let deviceNameKey = "cloudSync.v2.deviceName"
    static var customDeviceName: String? {
        get { UserDefaults.standard.string(forKey: deviceNameKey) }
        set {
            if let s = newValue, !s.isEmpty {
                UserDefaults.standard.set(s, forKey: deviceNameKey)
            } else {
                UserDefaults.standard.removeObject(forKey: deviceNameKey)
            }
        }
    }
}
