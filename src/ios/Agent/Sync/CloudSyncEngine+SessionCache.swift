import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    // MARK: - Server Record Cache Persistence

    // MARK: - Server Record Cache (Per-Session Persistence)

    /// Strip a CKRecord down to just its system fields (recordID, recordType, change tag, timestamps) - the
    /// only thing `serverRecordCache` is used.
    private func systemFieldsOnly(_ record: CKRecord) -> CKRecord {
        let encoder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: encoder)
        encoder.finishEncoding()
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: encoder.encodedData) else {
            return record
        }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder) ?? record
    }

    /// Update the in-memory cache with the server's version of a record (preserves etag).
    func cacheServerRecord(_ record: CKRecord) {
        let previousTag = serverRecordCache[record.recordID]?.recordChangeTag
        serverRecordCache[record.recordID] = systemFieldsOnly(record)
        if Self.sessionRecordTypes.contains(record.recordType),
           let sessionId = Self.extractSessionId(from: record.recordID.recordName, type: record.recordType) {
            dirtySessionCaches.insert(sessionId)
        } else {
            globalEtagCacheDirty = true
            let newTag = record.recordChangeTag ?? "(nil)"
            let oldTag = previousTag ?? "(nil)"
            logger.info("[CloudSync] cacheServerRecord global \(record.recordType) \(record.recordID.recordName) etag \(oldTag) -> \(newTag)")
        }
    }

    /// Extract session ID from a recordName like "Message:sessionId:messageId" or "Session:sessionId".
    static func extractSessionId(from recordName: String, type: String) -> String? {
        let afterType = recordName.dropFirst(type.count + 1)
        if type == "Session" {
            return String(afterType)
        }
        if let colonIdx = afterType.firstIndex(of: ":") {
            return String(afterType[afterType.startIndex..<colonIdx])
        }
        return String(afterType)
    }

    /// Ensure the per-session cache is loaded into memory for a given session.
    func ensureSessionCacheLoaded(_ sessionId: String) {
        touchSessionLRU(sessionId)

        guard !loadedSessionCaches.contains(sessionId) else { return }
        loadedSessionCaches.insert(sessionId)

        let cacheURL = sessionCacheDir.appendingPathComponent("\(sessionId).plist")
        if let data = try? Data(contentsOf: cacheURL),
           let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Data] {
            var loaded = 0
            for (_, systemFieldsData) in dict {
                let coder = try? NSKeyedUnarchiver(forReadingFrom: systemFieldsData)
                coder?.requiresSecureCoding = true
                if let coder, let record = CKRecord(coder: coder) {
                    coder.finishDecoding()
                    serverRecordCache[record.recordID] = record
                    loaded += 1
                } else {
                    coder?.finishDecoding()
                }
            }
            if loaded > 0 {
                logger.info("[CloudSync] Loaded \(loaded) etags for session \(sessionId.prefix(8))")
            }
        }

        evictColdSessionCachesIfNeeded()
    }

    /// Move `sessionId` to the most-recently-used end of the LRU order.
    private func touchSessionLRU(_ sessionId: String) {
        if let idx = sessionCacheLRU.firstIndex(of: sessionId) {
            sessionCacheLRU.remove(at: idx)
        }
        sessionCacheLRU.append(sessionId)
    }

    /// While more than `maxResidentSessionCaches` per-session caches are resident, flush the coldest (so
    /// its freshest etags survive on disk) and drop its records from `serverRecordCache`.
    private func evictColdSessionCachesIfNeeded() {
        while loadedSessionCaches.count > Self.maxResidentSessionCaches,
              let coldest = sessionCacheLRU.first(where: { loadedSessionCaches.contains($0) }) {
            if dirtySessionCaches.contains(coldest) {
                flushDirtySessionCaches(only: coldest)
            }
            let victimIDs = serverRecordCache.compactMap { (rid, record) -> CKRecord.ID? in
                guard Self.sessionRecordTypes.contains(record.recordType),
                      Self.extractSessionId(from: rid.recordName, type: record.recordType) == coldest
                else { return nil }
                return rid
            }
            for rid in victimIDs { serverRecordCache.removeValue(forKey: rid) }
            loadedSessionCaches.remove(coldest)
            if let idx = sessionCacheLRU.firstIndex(of: coldest) {
                sessionCacheLRU.remove(at: idx)
            }
            logger.info("[CloudSync] [etag-lru] evicted session \(coldest.prefix(8)) (\(victimIDs.count) etags) — resident=\(self.loadedSessionCaches.count)")
        }
    }

    /// Flush dirty per-session caches to disk.
    func flushDirtySessionCaches() {
        guard !dirtySessionCaches.isEmpty else { return }
        let sessionIds = dirtySessionCaches
        dirtySessionCaches.removeAll()
        for sessionId in sessionIds {
            writeSessionCachePlist(sessionId)
        }
    }

    /// Flush exactly one session's dirty etags (used by LRU eviction before dropping a victim so its
    /// freshest etags survive).
    func flushDirtySessionCaches(only sessionId: String) {
        guard dirtySessionCaches.remove(sessionId) != nil else { return }
        writeSessionCachePlist(sessionId)
    }

    /// Serialize one session's resident records' system fields to its plist.
    private func writeSessionCachePlist(_ sessionId: String) {
        var dict: [String: Data] = [:]
        for (recordID, record) in serverRecordCache {
            guard Self.sessionRecordTypes.contains(record.recordType),
                  Self.extractSessionId(from: recordID.recordName, type: record.recordType) == sessionId else {
                continue
            }
            let encoder = NSKeyedArchiver(requiringSecureCoding: true)
            record.encodeSystemFields(with: encoder)
            encoder.finishEncoding()
            dict[recordID.recordName] = encoder.encodedData
        }
        guard !dict.isEmpty else { return }

        let cacheURL = sessionCacheDir.appendingPathComponent("\(sessionId).plist")
        if let plistData = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) {
            try? plistData.write(to: cacheURL, options: .atomic)
        }
    }

    /// Remove the per-session cache file when a session is deleted.
    func removeSessionCache(_ sessionId: String) {
        loadedSessionCaches.remove(sessionId)
        dirtySessionCaches.remove(sessionId)
        let staleIDs = serverRecordCache.compactMap { (rid, record) -> CKRecord.ID? in
            guard Self.sessionRecordTypes.contains(record.recordType),
                  Self.extractSessionId(from: rid.recordName, type: record.recordType) == sessionId
            else { return nil }
            return rid
        }
        for rid in staleIDs { serverRecordCache.removeValue(forKey: rid) }
        if let idx = sessionCacheLRU.firstIndex(of: sessionId) {
            sessionCacheLRU.remove(at: idx)
        }
        let cacheURL = sessionCacheDir.appendingPathComponent("\(sessionId).plist")
        try? FileManager.default.removeItem(at: cacheURL)
    }

    /// Populate `serverRecordCache` with etags for the non-per-session record types (SyncDevice, Skill,
    /// ProviderConfig, EnvVar).
    func loadGlobalEtagCache() {
        guard let data = try? Data(contentsOf: globalEtagCacheURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Data] else {
            logger.info("[CloudSync] loadGlobalEtagCache: no cache file at \(self.globalEtagCacheURL.lastPathComponent)")
            return
        }
        var loaded = 0
        var byType: [String: Int] = [:]
        for (_, systemFieldsData) in dict {
            let coder = try? NSKeyedUnarchiver(forReadingFrom: systemFieldsData)
            coder?.requiresSecureCoding = true
            if let coder, let record = CKRecord(coder: coder) {
                coder.finishDecoding()
                serverRecordCache[record.recordID] = record
                byType[record.recordType, default: 0] += 1
                loaded += 1
            } else {
                coder?.finishDecoding()
            }
        }
        logger.info("[CloudSync] loadGlobalEtagCache: loaded \(loaded) global etags byType=\(byType)")
    }

    /// Persist the in-memory etags for non-per-session record types to disk.
    func flushGlobalEtagCacheIfNeeded() {
        guard globalEtagCacheDirty else { return }
        globalEtagCacheDirty = false

        var dict: [String: Data] = [:]
        var byType: [String: Int] = [:]
        for (recordID, record) in serverRecordCache {
            guard !Self.sessionRecordTypes.contains(record.recordType) else { continue }
            let encoder = NSKeyedArchiver(requiringSecureCoding: true)
            record.encodeSystemFields(with: encoder)
            encoder.finishEncoding()
            dict[recordID.recordName] = encoder.encodedData
            byType[record.recordType, default: 0] += 1
        }

        if dict.isEmpty {
            try? FileManager.default.removeItem(at: globalEtagCacheURL)
            logger.info("[CloudSync] flushGlobalEtagCache: empty, removed cache file")
            return
        }
        if let plistData = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) {
            try? plistData.write(to: globalEtagCacheURL, options: .atomic)
            logger.info("[CloudSync] flushGlobalEtagCache: wrote \(dict.count) etags byType=\(byType) (\(plistData.count) bytes)")
        }
    }
}
