import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

/// All sync paths share the same signed container. A rejected initialization
/// can unwind CloudKit's dispatch_once. Do not enter it again in this process.
@MainActor
enum SyncCloudKit {
    struct Unavailable: LocalizedError {
        static let message = "Can't open the iCloud container. Check the app's CloudKit signing entitlements."
        var errorDescription: String? { AppLocalized(String.LocalizationValue(Self.message)) }
    }

    private static var opened: CKContainer?
    private(set) static var failure: Unavailable?

    static func container() throws -> CKContainer {
        if let opened { return opened }
        if let failure { throw failure }
        var reason: NSString?
        guard let container = PsycheOpenCloudContainer("iCloud.com.imzhien.psyche", &reason) else {
            let error = Unavailable()
            failure = error
            logger.error("[CloudSync] CloudKit container initialization failed: \(reason ?? "unknown")")
            throw error
        }
        opened = container
        return container
    }
}

// MARK: - CloudSyncEngine

@available(iOS 17.0, *)
@MainActor
final class CloudSyncEngine: ObservableObject {
    static let shared = CloudSyncEngine()

    let devicesZoneName = "devices"

    var syncEngine: CKSyncEngine?
    var stateSerialization: CKSyncEngine.State.Serialization?
    let stateURL: URL
    /// Directory for per-session record etag caches.
    let sessionCacheDir: URL
    /// Single-file plist of etags for the non-per-session record types
    /// (SyncDevice, Skill, ProviderConfig, EnvVar). Persisted across
    /// restarts so that the next upload re-uses the server etag and
    /// doesn't hit "record to insert already exists" conflict loops.
    let globalEtagCacheURL: URL
    /// Set when a global etag needs to be flushed to disk.
    var globalEtagCacheDirty: Bool = false
    /// When non-nil, the engine is in the middle of a `forceFullSync()` call.
    /// `.sentRecordZoneChanges` tallies successful uploads by type into this
    /// dict so we can log a per-type summary when the full sync finishes —
    /// crucial for diagnosing "iPhone full-synced but iPad never received
    /// Skill/EnvVar" reports.
    var fullSyncUploadCounts: [String: Int]?
    /// Periodic foreground sync timer — fires every 60s to push/pull changes.
    var foregroundSyncTimer: Timer?
    /// Pending debounced send task — cancelled and replaced on each scheduleSend call.
    var pendingSendTask: Task<Void, Never>?
    /// Cache server records (preserves etag) for conflict-free re-saves.
    /// Global records (SyncDevice, ProviderConfig, EnvVar) are in-memory only (few records).
    /// Session-scoped records (Session, Message, SessionFile, etc.) are persisted per-session
    /// using lightweight CKRecord system fields (~200 bytes each) so etags survive app restarts
    /// without the O(N) cost of serializing all records into a single file.
    var serverRecordCache: [CKRecord.ID: CKRecord] = [:]
    /// Session IDs whose per-session cache has been loaded into serverRecordCache.
    var loadedSessionCaches: Set<String> = []
    /// Session IDs whose per-session cache has unsaved changes.
    var dirtySessionCaches: Set<String> = []
    /// [T-ios-sync-etag-cache-lru] Access order of loaded per-session caches,
    /// most-recently-used LAST. Used to evict the coldest sessions' etags from
    /// `serverRecordCache` once too many are resident — the etags still live on
    /// disk (`sessionCacheDir/<sessionId>.plist`) and are reloaded on demand by
    /// `ensureSessionCacheLoaded`, so eviction is lossless. Without a bound the
    /// cache grew unbounded (every browsed session's full record set stayed
    /// resident for the whole launch → hundreds of MB of CKRecord/ID/path
    /// strings after a long session).
    var sessionCacheLRU: [String] = []
    /// Max per-session caches kept resident in memory. Coldest beyond this are
    /// flushed to disk and dropped from `serverRecordCache`.
    static let maxResidentSessionCaches = 12

    /// Record names for which we've already cleared a stale etag after a
    /// NOT_FOUND and let the dirty scanner re-create them. Bounds recovery to a
    /// single attempt per record while it stays stuck: although a create
    /// (no etag) normally can't return NOT_FOUND, CloudKit can still reject the
    /// recreated record (e.g. a transient masquerade or repeated zone churn), so
    /// without this guard the un-cleared dirty mark would re-create it forever.
    /// Cleared on a successful save so a future legitimate NOT_FOUND (second
    /// peer-delete) is recoverable again. [T-icloud-notfound-retry-loop]
    var unknownItemEtagCleared: Set<String> = []

    /// Record types that belong to a session (persisted per-session).
    static let sessionRecordTypes: Set<String> = [
        "Session", "Message", "CompactMarker", "SessionFile",
    ]
    /// Timestamp of last ProviderConfig re-upload trigger — throttles bidirectional sync ping-pong.
    static var lastProviderConfigReuploadDate: Date = .distantPast
    /// Timestamp of last EnvVar re-upload trigger — throttles bidirectional sync ping-pong.
    static var lastEnvVarReuploadDate: Date = .distantPast
    /// SHA-256 hash of the last ProviderConfig JSON this device uploaded — used to detect own echoes.
    /// Internal (not private) so the V2 hydrator can stamp it on its own uploads.
    static var lastUploadedProviderConfigHash: String?
    /// SHA-256 hash of the last EnvVar JSON this device uploaded — used to detect own echoes.
    /// Internal (not private) so the V2 hydrator can stamp it on its own uploads.
    static var lastUploadedEnvVarHash: String?
    /// Consecutive SyncDevice save failures — stops immediate re-queue after 3 failures.
    var deviceRecordFailCount = 0
    /// Tracks whether the current fetch cycle received any remote record changes.
    /// Reset on willFetchChanges, set on fetchedRecordZoneChanges, checked on didFetchChanges.
    var fetchHadRemoteChanges = false
    /// True when local DB is empty at sync start (fresh install / reinstall).
    /// Allows importing own-zone records from iCloud to restore data.
    var isRestoringFromCloud = false

    /// Thread-safe storage for pre-computed records, accessible from nonisolated delegate callbacks.
    let pendingChanges = PendingRecordChanges()
    /// Guard against concurrent sendChanges() calls — CKSyncEngine asserts if re-entered.
    var isSending = false

    @Published var syncStatus: SyncStatus = .idle
    @Published var knownDevices: [SyncDevice] = []
    @Published var lastSyncDate: Date?
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "cloudSync.enabled")
            if isEnabled {
                // [T-icloud-zone-delete-resurrect] Turning sync back ON is an
                // explicit request for v1 to work again, so drop the purge
                // tombstones — otherwise a zone deleted long ago would
                // permanently suppress the zone this engine needs, and sync
                // would come back half-dead with no way to fix it from the UI.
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

    /// Maximum file size (in bytes) for automatic sync. Files larger than this are skipped.
    /// Default: 1 MB. User-configurable via settings.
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
        // Default all categories to true if never set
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

        // Load persisted state
        if let data = try? Data(contentsOf: stateURL) {
            self.stateSerialization = try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }

        // Migration: remove legacy disk cache (replaced by in-memory-only cache).
        // The old cache could grow to tens of thousands of NSKeyedArchiver'd CKRecords,
        // causing multi-second main-thread blocks on load and save.
        //
        // [T-ios27-scene-create-watchdog] The delete and its log line are
        // deferred off this thread. This initializer runs inside the
        // `dispatch_once` for `CloudSyncEngine.shared`, and on iOS 27 an NSLog
        // from inside a once token can park on a notification round trip
        // (`-[NSOperation waitUntilFinished]`), which then blocks every later
        // toucher of the singleton — the main thread included, at a 10 s hard
        // kill during scene creation. Removing a legacy file is pure cleanup
        // with no ordering requirement, so it does not belong on this path at
        // all.
        let legacyCacheURL = library.appendingPathComponent("PsycheChat/sync_record_cache.bin")
        DispatchQueue.global(qos: .utility).async { [logger] in
            guard FileManager.default.fileExists(atPath: legacyCacheURL.path) else { return }
            try? FileManager.default.removeItem(at: legacyCacheURL)
            logger.info("[CloudSync] Removed legacy sync_record_cache.bin")
        }
    }
}
