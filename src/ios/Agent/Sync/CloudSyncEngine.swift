import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

// MARK: - CloudSyncEngine

@available(iOS 17.0, *)
@MainActor
final class CloudSyncEngine: ObservableObject {
    static let shared = CloudSyncEngine()

    lazy var container = CKContainer(identifier: "iCloud.com.imzhien.psyche")
    let devicesZoneName = "devices"

    var syncEngine: CKSyncEngine?
    var stateSerialization: CKSyncEngine.State.Serialization?
    let stateURL: URL
    /// Directory for per-session record etag caches.
    let sessionCacheDir: URL
    /// Single-file plist of etags for the non-per-session record types (SyncDevice, Skill, ProviderConfig,
    /// EnvVar).
    let globalEtagCacheURL: URL
    /// Set when a global etag needs to be flushed to disk.
    var globalEtagCacheDirty: Bool = false
    /// When non-nil, the engine is in the middle of a `forceFullSync()` call.
    var fullSyncUploadCounts: [String: Int]?
    /// Periodic foreground sync timer - fires every 60s to push/pull changes.
    var foregroundSyncTimer: Timer?
    /// Pending debounced send task - cancelled and replaced on each scheduleSend call.
    var pendingSendTask: Task<Void, Never>?
    /// Cache server records (preserves etag) for conflict-free re-saves.
    var serverRecordCache: [CKRecord.ID: CKRecord] = [:]
    /// Session IDs whose per-session cache has been loaded into serverRecordCache.
    var loadedSessionCaches: Set<String> = []
    /// Session IDs whose per-session cache has unsaved changes.
    var dirtySessionCaches: Set<String> = []
    /// Access order of loaded per-session caches, most-recently-used LAST.
    var sessionCacheLRU: [String] = []
    /// Max per-session caches kept resident in memory.
    static let maxResidentSessionCaches = 12

    /// Record names for which the implementation've already cleared a stale etag after a NOT_FOUND and let
    /// the dirty scanner re-create them.
    var unknownItemEtagCleared: Set<String> = []

    /// Record types that belong to a session (persisted per-session).
    static let sessionRecordTypes: Set<String> = [
        "Session", "Message", "CompactMarker", "SessionFile",
    ]
    /// Timestamp of last ProviderConfig re-upload trigger - throttles bidirectional sync ping-pong.
    static var lastProviderConfigReuploadDate: Date = .distantPast
    /// Timestamp of last EnvVar re-upload trigger - throttles bidirectional sync ping-pong.
    static var lastEnvVarReuploadDate: Date = .distantPast
    /// SHA-256 hash of the last ProviderConfig JSON this device uploaded - used to detect own echoes.
    static var lastUploadedProviderConfigHash: String?
    /// SHA-256 hash of the last EnvVar JSON this device uploaded - used to detect own echoes.
    static var lastUploadedEnvVarHash: String?
    /// Consecutive SyncDevice save failures - stops immediate re-queue after 3 failures.
    var deviceRecordFailCount = 0
    /// Tracks whether the current fetch cycle received any remote record changes.
    var fetchHadRemoteChanges = false
    /// True when local DB is empty at sync start (fresh install / reinstall).
    var isRestoringFromCloud = false

    /// Thread-safe storage for pre-computed records, accessible from nonisolated delegate callbacks.
    let pendingChanges = PendingRecordChanges()
    /// Guard against concurrent sendChanges() calls - CKSyncEngine asserts if re-entered.
    var isSending = false

    @Published var syncStatus: SyncStatus = .idle
    @Published var knownDevices: [SyncDevice] = []
    @Published var lastSyncDate: Date?
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "cloudSync.enabled")
            if isEnabled {
                Self.clearZonePurgeTombstones()
                Task { await start() }
            } else {
                syncEngine = nil
                syncStatus = .disabled
                SyncDirtyScanner.shared.stop()
                stopForegroundSyncTimer()
                pendingSendTask?.cancel()
                pendingSendTask = nil
            }
        }
    }

    @Published var syncSessions: Bool {
        didSet { UserDefaults.standard.set(syncSessions, forKey: "cloudSync.syncSessions") }
    }
    @Published var syncFiles: Bool {
        didSet { UserDefaults.standard.set(syncFiles, forKey: "cloudSync.syncFiles") }
    }
    @Published var syncSkills: Bool {
        didSet { UserDefaults.standard.set(syncSkills, forKey: "cloudSync.syncSkills") }
    }
    @Published var syncProviders: Bool {
        didSet { UserDefaults.standard.set(syncProviders, forKey: "cloudSync.syncProviders") }
    }
    @Published var syncEnvironments: Bool {
        didSet { UserDefaults.standard.set(syncEnvironments, forKey: "cloudSync.syncEnvironments") }
    }

    /// Maximum file size (in bytes) for automatic sync.
    @Published var maxSyncFileSize: Int {
        didSet { UserDefaults.standard.set(maxSyncFileSize, forKey: "cloudSync.maxSyncFileSize") }
    }

    /// Record types that should be synced based on current category toggles.
    var enabledRecordTypes: Set<String> {
        var types = Set<String>()
        if syncSessions { types.formUnion(["Session", "Message", "CompactMarker", "SessionFile"]) }

        if syncSkills { types.insert("Skill") }
        if syncProviders { types.insert("ProviderConfig") }
        if syncEnvironments { types.insert("EnvVar") }
        return types
    }

    private init() {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        self.stateURL = library.appendingPathComponent("PsycheChat/sync_state.json")
        self.sessionCacheDir = library.appendingPathComponent("PsycheChat/sync_etag_cache")
        self.globalEtagCacheURL = library.appendingPathComponent("PsycheChat/sync_etag_global.plist")
        try? FileManager.default.createDirectory(at: sessionCacheDir, withIntermediateDirectories: true)
        self.isEnabled = UserDefaults.standard.bool(forKey: "cloudSync.enabled")

        let ud = UserDefaults.standard
        if ud.object(forKey: "cloudSync.syncSessions") == nil { ud.set(true, forKey: "cloudSync.syncSessions") }
        if ud.object(forKey: "cloudSync.syncFiles") == nil { ud.set(true, forKey: "cloudSync.syncFiles") }

        if ud.object(forKey: "cloudSync.syncSkills") == nil { ud.set(true, forKey: "cloudSync.syncSkills") }
        if ud.object(forKey: "cloudSync.syncProviders") == nil { ud.set(true, forKey: "cloudSync.syncProviders") }
        if ud.object(forKey: "cloudSync.syncEnvironments") == nil { ud.set(true, forKey: "cloudSync.syncEnvironments") }
        self.syncSessions = ud.bool(forKey: "cloudSync.syncSessions")
        self.syncFiles = ud.bool(forKey: "cloudSync.syncFiles")

        self.syncSkills = ud.bool(forKey: "cloudSync.syncSkills")
        self.syncProviders = ud.bool(forKey: "cloudSync.syncProviders")
        self.syncEnvironments = ud.bool(forKey: "cloudSync.syncEnvironments")
        if ud.object(forKey: "cloudSync.maxSyncFileSize") == nil { ud.set(1_048_576, forKey: "cloudSync.maxSyncFileSize") }
        self.maxSyncFileSize = ud.integer(forKey: "cloudSync.maxSyncFileSize")

        if let data = try? Data(contentsOf: stateURL) {
            self.stateSerialization = try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }

        let legacyCacheURL = library.appendingPathComponent("PsycheChat/sync_record_cache.bin")
        DispatchQueue.global(qos: .utility).async { [logger] in
            guard FileManager.default.fileExists(atPath: legacyCacheURL.path) else { return }
            try? FileManager.default.removeItem(at: legacyCacheURL)
            logger.info("[CloudSync] Removed legacy sync_record_cache.bin")
        }
    }
}
