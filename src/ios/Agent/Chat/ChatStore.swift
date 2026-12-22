//
//  ChatStore.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

private let iCloudLogger = AppLogger(category: "iCloud")

private let logger = AppLogger(category: "ChatStore")
/// memory-toggle trace is grep-able (`[MemDiag]`) without ChatStore noise.
private let memDiagLogger = AppLogger(category: "MemDiag")

// MARK: - ChatStore Actor

/// Persistent store for chat sessions, messages, and media files.
actor ChatStore {
    #if DEBUG
    /// Test-only injection point.
    nonisolated(unsafe) static var testOverride: ChatStore?
    private static let defaultShared = ChatStore()
    static var shared: ChatStore { testOverride ?? defaultShared }
    #else
    static let shared = ChatStore()
    #endif

    /// The SQLite handle is declared nonisolated(unsafe): `init` is nonisolated for actors, so the
    /// connection is opened from there.
    nonisolated(unsafe) var db: OpaquePointer?
    /// Base URL for per-session media storage: Library/PsycheChat/psyche/.
    let psycheBaseURL: URL

    let dbURL: URL

    var sessionListCache: [ChatSession]?
    /// Sessions whose ROW CONTENT changed since the cache was built (a new message, a retitle, a model
    /// switch).
    var dirtySessionIds: Set<String> = []
    /// Set when the row SET or the ORDERING RULES change - a session created or deleted, a folder move, a
    /// pin, a bulk restore or merge.
    var sessionListNeedsFullRebuild = true

    /// Mark the cached session list stale.
    func invalidateSessionListCache() {
        sessionListNeedsFullRebuild = true
    }

    /// Targeted invalidation: only `sessionId`'s row content changed, so the next listSessions() re-queries
    /// that one row and reuses the rest of the cached array verbatim.
    func invalidateSessionListCache(sessionId: String) {
        dirtySessionIds.insert(sessionId)
    }

    /// Everything here runs inside the `dispatch_once` for `ChatStore.shared`, so any thread that touches
    /// the singleton afterwards - the main thread during scene creation, most importantly - blocks until
    /// this returns.
    init() {
        let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let baseURL = libraryURL.appendingPathComponent("PsycheChat", isDirectory: true)
        self.dbURL = baseURL.appendingPathComponent("psyche.db")
        self.psycheBaseURL = baseURL.appendingPathComponent("psyche", isDirectory: true)

        try? FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: psycheBaseURL, withIntermediateDirectories: true)

        AppLogger.withDeferredLogging {
            openDatabase()
            createTables()
            armRebootGuardIfDegraded()
        }
    }

    // MARK: - [T-ios-reboot-config-loss] Protected-data reboot guard

    /// True when the DB cannot actually serve queries after open.
    nonisolated(unsafe) private var dbDegraded = false

    nonisolated private func probeDBUsable() -> Bool {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, "SELECT count(*) FROM sessions", -1, &stmt, nil)
        sqlite3_finalize(stmt)
        return rc == SQLITE_OK
    }

    nonisolated private func armRebootGuardIfDegraded() {
        guard !probeDBUsable() else { return }
        dbDegraded = true
        logger.error("[RebootGuard] psyche.db unusable after open — likely launched before first unlock; arming post-unlock reopen")
        for name in [UIApplication.protectedDataDidBecomeAvailableNotification,
                     UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                Task { await ChatStore.shared.reopenIfDegraded() }
            }
        }
    }

    func reopenIfDegraded() {
        guard dbDegraded else { return }
        reloadDatabase()
        guard probeDBUsable() else {
            logger.warning("[RebootGuard] reopen attempt still degraded — will retry on the next unlock/activation signal")
            return
        }
        dbDegraded = false
        invalidateSessionListCache()
        logger.info("[RebootGuard] psyche.db reopened after unlock — session store restored")
        NotificationCenter.default.post(name: .chatStoreDidReopen, object: nil)
    }

    /// Initialize with a custom base URL (for testing).
    init(baseURL: URL) {
        self.dbURL = baseURL.appendingPathComponent("psyche.db")
        self.psycheBaseURL = baseURL.appendingPathComponent("psyche", isDirectory: true)

        try? FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: psycheBaseURL, withIntermediateDirectories: true)

        openDatabase()
        createTables()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Reload / Close (for backup & restore)

    func closeDatabase() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    func reloadDatabase() {
        closeDatabase()
        openDatabase()
        createTables()
    }

    // MARK: - Sync Zone Name

    /// Zone name for dirty record tracking.
    var syncZoneName: String = ""

    func setSyncZoneName(_ name: String) {
        syncZoneName = name
    }

    // MARK: - Deferred Sync Dirty Marks

    /// When true, markDirty writes to the dirty table but does not trigger scheduleSend.
    private(set) var syncSendDeferred = false

    /// Owners (one per AIChatViewModel instance) currently holding the send deferral. `syncSendDeferred` is
    /// true while this is non-empty.
    private var syncDeferralOwners = Set<String>()

    func beginSyncSendDeferral(owner: String) {
        syncDeferralOwners.insert(owner)
        syncSendDeferred = true
    }

    func endSyncSendDeferral(owner: String) {
        syncDeferralOwners.remove(owner)
        syncSendDeferred = !syncDeferralOwners.isEmpty
    }

    /// Session IDs touched during agent processing - used to scan file directories for changes when the
    /// agent loop finishes.
    var pendingSyncSessionIds = Set<String>()

    /// Flush deferred sync: scan session file directories and trigger CloudKit upload.
    func flushPendingSyncDirty() {
        guard syncDeferralOwners.isEmpty else {
            iCloudLogger.info("[iCloud] flushPendingSyncDirty: deferred — \(self.syncDeferralOwners.count) loop(s) still running, \(self.pendingSyncSessionIds.count) sessions pending")
            return
        }
        syncSendDeferred = false
        let f0 = CFAbsoluteTimeGetCurrent()
        var fileCount = 0
        for sessionId in pendingSyncSessionIds {
            fileCount += scanAndMarkSessionFiles(sessionId: sessionId)
        }
        let f1 = CFAbsoluteTimeGetCurrent()
        let sessionCount = pendingSyncSessionIds.count
        pendingSyncSessionIds.removeAll()
        iCloudLogger.info("[iCloud] flushPendingSyncDirty: \(sessionCount) sessions, \(fileCount) files — scanFiles=\(String(format: "%.0f", (f1-f0)*1000))ms")
        if #available(iOS 17.0, *) {
            Task { @MainActor in
                CloudSyncEngine.shared.scheduleSend()
            }
        }
    }
}
