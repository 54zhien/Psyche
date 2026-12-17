#if DEBUG
import Foundation
import WebKit
import UIKit
import CloudKit
import AVFoundation
import SQLite3

extension DebugJSONRPC {
    /// debug.sync.transports — list registered transports + capabilities.
    func handleSyncTransports() async -> Any {
        if #available(iOS 17.0, *) {
            let core = await MainActor.run { SyncCore.shared }
            let entries = await MainActor.run {
                core.transports.map { t -> [String: Any] in
                    [
                        "name": t.name,
                        "capabilities": t.capabilities.rawValue,
                        "isLan": t is LANTransport,
                    ] as [String: Any]
                }
            }
            return [
                "isRunning": await MainActor.run { core.isRunning },
                "transports": entries,
                "lanImplemented": LANTransport.isImplemented,
                "registeredRecordTypes": SyncableTypeRegistry.shared.allRecordTypes,
            ] as [String: Any]
        }
        return ["status": "unavailable"] as [String: Any]
    }

    /// debug.sync.tombstones — current tombstoned session ids.
    func handleSyncTombstones(params: [String: Any]) async -> Any {
        if #available(iOS 17.0, *) {
            if let sid = params["sessionId"] as? String, !sid.isEmpty {
                let tomb = await TombstoneManager.shared.isTombstoned(sessionId: sid)
                return ["sessionId": sid, "tombstoned": tomb] as [String: Any]
            }
            let all = await TombstoneManager.shared.allTombstonedSessionIds()
            return ["count": all.count, "sessionIds": all] as [String: Any]
        }
        return ["status": "unavailable"] as [String: Any]
    }

    /// debug.sync.providerV3.status — report the v3 per-record provider
    /// sync state. Used by both manual debugging and the audit script
    /// that compares two devices' provider-config state.
    func handleProviderV3Status() async -> Any {
        let enabled = await MainActor.run { ProviderV3Bootstrap.isEnabled }
        let migrated = UserDefaults.standard.bool(forKey: "cloudSync.providerV3.migrationCompleted")
        let db = await MainActor.run { ProviderConfigStore.shared.db }
        let counts: (instances: Int, entries: Int, groups: Int)
        if let db {
            counts = await db.counts()
        } else {
            counts = (0, 0, 0)
        }
        return [
            "enabled": enabled,
            "migrationCompleted": migrated,
            "dbOpen": db != nil,
            "counts": [
                "instances": counts.instances,
                "entries": counts.entries,
                "groups": counts.groups,
            ],
        ] as [String: Any]
    }

    /// debug.sync.providerV3.setEnabled — kill-switch for v3. Off resumes
    /// V2-merge inbound + stops V3 outbound apply behaviors so a faulty
    /// v3 rollout can be reverted in the field without a code change.
    /// Takes effect immediately for inbound; outbound V3 records already
    /// in the dirty queue will still drain on the next send cycle
    /// (harmless — peers on v3 will just LWW them).
    func handleProviderV3SetEnabled(params: [String: Any]) async -> Any {
        let enable = (params["enabled"] as? Bool) ?? true
        await MainActor.run { ProviderV3Bootstrap.setEnabled(enable) }
        return ["enabled": enable] as [String: Any]
    }

    /// debug.sync.dirtyByType — same shape as the existing dump.dirty
    /// section but standalone (no sessionId required).
    func handleSyncDirtyByType() async -> Any {
        let summary = await ChatStore.shared.countDirtyRecords()
        return [
            "total": summary.total,
            "byType": summary.byType,
        ] as [String: Any]
    }

    /// Run an ad-hoc CKQuery against the iCloud private database for
    /// experimentation. Lets us probe which predicates / sorts the
    /// container's current schema actually accepts without needing to
    /// rebuild the app for each variant.
    ///
    /// Params:
    ///   recordType  (string, default "MessageV2")
    ///   zone        (string, default "psyche-shared")
    ///   predicate   (string, default "TRUEPREDICATE")
    ///   predicateArgs (array of strings, optional — passed positionally
    ///                  via NSPredicate(format:argumentArray:); each
    ///                  string parsed as ISO8601 date if it looks like one,
    ///                  otherwise as raw string)
    ///   sortKey     (string, optional — e.g. "modificationDate",
    ///                "creationDate", "___modTime", "title")
    ///   sortAscending (bool, default false)
    ///   limit       (int, default 5)
    ///   desiredKeys (array of strings, optional — narrow the fetched
    ///                fields to keep response small; pass [] for ALL)
    ///
    /// Returns one of:
    ///   { "ok": true, "count": N, "records": [{ "name": ..., "type": ...,
    ///     "modificationDate": "...", "creationDate": "...", "fields": {...} }, ...] }
    ///   { "ok": false, "errorCode": Int, "ckCode": Int, "description": "..." }
    func handleSyncCKQuery(params: [String: Any]) async -> Any {
        let recordType = (params["recordType"] as? String) ?? "MessageV2"
        let zoneName = (params["zone"] as? String) ?? "psyche-shared"
        let predicateString = (params["predicate"] as? String) ?? "TRUEPREDICATE"
        let predicateArgs = params["predicateArgs"] as? [String] ?? []
        let sortKey = params["sortKey"] as? String
        let sortAscending = (params["sortAscending"] as? Bool) ?? false
        let limit = (params["limit"] as? Int) ?? 5
        let desiredKeysParam = params["desiredKeys"] as? [String]

        let predicate: NSPredicate
        if predicateArgs.isEmpty {
            predicate = NSPredicate(format: predicateString)
        } else {
            // Parse ISO date-like strings into Date so the predicate
            // can compare date fields properly.
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let parsed: [Any] = predicateArgs.map { s in
                if let d = iso.date(from: s) { return d as NSDate }
                if let d = ISO8601DateFormatter().date(from: s) { return d as NSDate }
                return s as NSString
            }
            predicate = NSPredicate(format: predicateString, argumentArray: parsed)
        }
        let query = CKQuery(recordType: recordType, predicate: predicate)
        if let key = sortKey {
            query.sortDescriptors = [NSSortDescriptor(key: key, ascending: sortAscending)]
        }
        let zoneID = CKRecordZone.ID(zoneName: zoneName)
        let container = CKContainer(identifier: "iCloud.com.imzhien.psyche")
        do {
            let result = try await container.privateCloudDatabase.records(
                matching: query,
                inZoneWith: zoneID,
                desiredKeys: desiredKeysParam,
                resultsLimit: limit
            )
            var out: [[String: Any]] = []
            for (_, recResult) in result.matchResults {
                if case .success(let rec) = recResult {
                    var entry: [String: Any] = [
                        "name": rec.recordID.recordName,
                        "type": rec.recordType,
                    ]
                    if let mod = rec.modificationDate {
                        entry["modificationDate"] = ISO8601DateFormatter().string(from: mod)
                    }
                    if let created = rec.creationDate {
                        entry["creationDate"] = ISO8601DateFormatter().string(from: created)
                    }
                    if desiredKeysParam == nil || !(desiredKeysParam?.isEmpty ?? true) {
                        var fields: [String: String] = [:]
                        for key in rec.allKeys() {
                            let val = rec[key]
                            fields[key] = String(describing: val).prefix(120).description
                        }
                        entry["fields"] = fields
                    }
                    out.append(entry)
                }
            }
            return [
                "ok": true,
                "count": out.count,
                "records": out,
            ] as [String: Any]
        } catch {
            let nse = error as NSError
            let ck = error as? CKError
            return [
                "ok": false,
                "errorCode": nse.code,
                "ckCode": ck?.code.rawValue ?? -1,
                "description": error.localizedDescription,
            ] as [String: Any]
        }
    }

    /// List all CKRecordZone IDs in the user's private database. Used to
    /// diagnose v1 zone presence (device-<id>) and confirm v2 zones
    /// (psyche-shared / psyche-devices / psyche-secrets) when migration
    /// counters look suspect.
    func handleSyncAllZones() async -> Any {
        let container = CKContainer(identifier: "iCloud.com.imzhien.psyche")
        do {
            let zones = try await container.privateCloudDatabase.allRecordZones()
            return [
                "ok": true,
                "count": zones.count,
                "zones": zones.map { ["zoneName": $0.zoneID.zoneName, "ownerName": $0.zoneID.ownerName] },
            ] as [String: Any]
        } catch {
            let nse = error as NSError
            let ck = error as? CKError
            return [
                "ok": false,
                "errorCode": nse.code,
                "ckCode": ck?.code.rawValue ?? -1,
                "description": error.localizedDescription,
            ] as [String: Any]
        }
    }

    /// Return this device's stable identifier — used as the zone-name
    /// suffix for v1 ("device-<id>") and the device record key for
    /// SyncDevice records.
    func handleSyncDeviceId() async -> Any {
        return [
            "ok": true,
            "deviceId": DeviceIdentity.deviceId,
        ] as [String: Any]
    }

    /// Per-zone record + asset-byte rollup. Walks the user's private
    /// database zones, counts each known record type via paginated
    /// `desiredKeys=["fileSize"]` queries, and reports the totals.
    ///
    /// CloudKit does NOT expose a per-zone "used storage" API, so this
    /// is the closest we can get to "how much space does X zone hold".
    /// Each recordType run is one CKQuery + cursor pagination capped at
    /// 200 pages × 400 results = 80k records per type. Body bytes
    /// (record fields other than the asset) are NOT included — we only
    /// sum `fileSize` because that's the dominant cost for media-heavy
    /// types like SessionFile/SessionFileV2.
    ///
    /// Params:
    ///   zone (optional): single zone name. Defaults to all v2 zones
    ///     + the caller's own v1 zone.
    ///   recordTypes (optional): override the default per-zone type
    ///     list. Useful for ad-hoc probes.
    func handleSyncZoneStats(params: [String: Any]) async -> Any {
        let containerId = "iCloud.com.imzhien.psyche"
        let container = CKContainer(identifier: containerId)
        let db = container.privateCloudDatabase

        // Resolve zone list.
        let requestedZone = params["zone"] as? String
        var zonesToScan: [(name: String, types: [String])] = []
        if let z = requestedZone {
            // Caller supplied a zone — let them also pass recordTypes
            // explicitly, otherwise we guess by zone name.
            let userTypes = params["recordTypes"] as? [String]
            zonesToScan.append((z, userTypes ?? Self.guessRecordTypes(forZone: z)))
        } else {
            // Default: all v2 zones + own v1 zone.
            let myDeviceId = DeviceIdentity.deviceId
            zonesToScan = [
                ("psyche-shared", ["SessionV2", "MessageV2", "CompactMarkerV2", "SessionFileV2", "SkillV2"]),
                ("psyche-devices", ["SyncDeviceV2"]),
                ("psyche-secrets", ["ProviderConfigV2", "EnvVarV2", "EnvVarItem"]),
                ("device-\(myDeviceId)", ["Session", "Message", "CompactMarker", "SessionFile"]),
            ]
        }

        struct TypeStat {
            var count: Int = 0
            var assetBytes: Int64 = 0
        }
        var zoneResults: [[String: Any]] = []
        var totalRecords = 0
        var totalAssetBytes: Int64 = 0

        for (zoneName, recordTypes) in zonesToScan {
            let zoneID = CKRecordZone.ID(zoneName: zoneName)
            var perType: [String: TypeStat] = [:]
            var zoneCount = 0
            var zoneBytes: Int64 = 0
            var zoneMissing = false
            for type in recordTypes {
                do {
                    let stat = try await Self.scanZoneTypeStats(
                        type: type, zoneID: zoneID, db: db)
                    perType[type] = TypeStat(count: stat.count, assetBytes: stat.assetBytes)
                    zoneCount += stat.count
                    zoneBytes += stat.assetBytes
                } catch let error as CKError where error.code == .zoneNotFound {
                    zoneMissing = true
                    break
                } catch let error as CKError where error.code == .unknownItem
                                                || error.code == .invalidArguments {
                    // Schema doesn't have this type in this zone — skip.
                    continue
                } catch {
                    perType[type] = TypeStat(count: -1, assetBytes: -1)
                }
            }
            totalRecords += zoneCount
            totalAssetBytes += zoneBytes
            var entry: [String: Any] = [
                "zone": zoneName,
                "exists": !zoneMissing,
                "recordCount": zoneCount,
                "assetBytes": zoneBytes,
                "assetSizeFormatted": ByteCountFormatter.string(
                    fromByteCount: zoneBytes, countStyle: .file),
            ]
            entry["byType"] = perType.mapValues { stat -> [String: Any] in
                [
                    "count": stat.count,
                    "assetBytes": stat.assetBytes,
                    "assetSizeFormatted": ByteCountFormatter.string(
                        fromByteCount: stat.assetBytes, countStyle: .file),
                ]
            }
            zoneResults.append(entry)
        }
        return [
            "ok": true,
            "zones": zoneResults,
            "totalRecords": totalRecords,
            "totalAssetBytes": totalAssetBytes,
            "totalAssetSizeFormatted": ByteCountFormatter.string(
                fromByteCount: totalAssetBytes, countStyle: .file),
        ] as [String: Any]
    }

    /// Fallback recordType list when a caller asks for a single zone
    /// without specifying types. Matches the v2 zone layout (see
    /// ICloudSharedZoneTransport.zoneByRecordType) and treats anything
    /// matching `device-*` as a v1 zone.
    static func guessRecordTypes(forZone zone: String) -> [String] {
        switch zone {
        case "psyche-shared":
            return ["SessionV2", "MessageV2", "CompactMarkerV2", "SessionFileV2", "SkillV2"]
        case "psyche-devices":
            return ["SyncDeviceV2"]
        case "psyche-secrets":
            return ["ProviderConfigV2", "EnvVarV2", "EnvVarItem"]
        default:
            if zone.hasPrefix("device-") {
                return ["Session", "Message", "CompactMarker", "SessionFile"]
            }
            return []
        }
    }

    /// Paginated scan of one (recordType, zone) tuple. Predicate uses a
    /// queryable field appropriate to each known type so CK doesn't
    /// reject the query with "field not queryable" (recordName is the
    /// default but isn't marked queryable on these schemas).
    static func scanZoneTypeStats(
        type: String, zoneID: CKRecordZone.ID, db: CKDatabase
    ) async throws -> (count: Int, assetBytes: Int64) {
        let epoch = Date(timeIntervalSince1970: 946_684_800) as NSDate
        let predicate: NSPredicate
        let assetField: String?
        switch type {
        case "SessionFile":
            // No createdAt/updatedAt — use sessionId.
            predicate = NSPredicate(format: "sessionId != %@", "__none__" as NSString)
            assetField = "fileSize"
        case "SessionFileV2":
            predicate = NSPredicate(format: "sessionId != %@", "__none__" as NSString)
            assetField = "asset_size"
        case "SkillV2":
            predicate = NSPredicate(format: "updatedAt > %@", epoch)
            assetField = "assetSize"
        case "ProviderConfigV2", "EnvVarV2", "EnvVarItem", "SyncDeviceV2":
            // Singletons / device records carry only updatedAt — there
            // is no createdAt to anchor on.
            predicate = NSPredicate(format: "updatedAt > %@", epoch)
            assetField = nil
        default:
            predicate = NSPredicate(format: "createdAt > %@", epoch)
            assetField = nil
        }
        var desired: [String] = []
        if let f = assetField { desired.append(f) }

        let query = CKQuery(recordType: type, predicate: predicate)
        var cursor: CKQueryOperation.Cursor? = nil
        var count = 0
        var bytes: Int64 = 0
        for _ in 0..<200 {
            let resp: (matchResults: [(CKRecord.ID, Swift.Result<CKRecord, Error>)],
                       queryCursor: CKQueryOperation.Cursor?)
            if let cur = cursor {
                resp = try await db.records(continuingMatchFrom: cur,
                                            desiredKeys: desired,
                                            resultsLimit: CKQueryOperation.maximumResults)
            } else {
                resp = try await db.records(matching: query,
                                            inZoneWith: zoneID,
                                            desiredKeys: desired,
                                            resultsLimit: CKQueryOperation.maximumResults)
            }
            count += resp.matchResults.count
            if let field = assetField {
                for (_, r) in resp.matchResults {
                    if case .success(let rec) = r,
                       let n = rec[field] as? Int64 {
                        bytes += n
                    } else if case .success(let rec) = r,
                              let n = rec[field] as? Int {
                        bytes += Int64(n)
                    }
                }
            }
            if let next = resp.queryCursor { cursor = next } else { break }
        }
        return (count, bytes)
    }

    // MARK: - Browser Debug Handlers

    func getBrowserPool() async throws -> BrowserTabPool {
        return try await MainActor.run {
            guard let pool = BrowserTabPool.debugInstance else {
                throw RPCError(code: -32000, message: "No active browser session")
            }
            return pool
        }
    }

    @MainActor func resolveTab(pool: BrowserTabPool, params: [String: Any]) throws -> BrowserTabPool.Tab {
        let tabId = params["tabId"] as? Int ?? pool.selectedTabId
        guard let tab = pool.tabs.first(where: { $0.id == tabId }) else {
            if pool.tabs.isEmpty {
                throw RPCError(code: -32000, message: "No tabs open")
            }
            throw RPCError(code: -32602, message: "Tab not found: \(tabId)")
        }
        return tab
    }

    func handleBrowserListTabs() async throws -> Any {
        let pool = try await getBrowserPool()
        return await MainActor.run {
            var tabs: [[String: Any]] = []
            for tab in pool.tabs {
                tabs.append([
                    "id": tab.id,
                    "url": tab.manager.currentURL,
                    "title": tab.manager.pageTitle,
                    "selected": tab.id == pool.selectedTabId,
                    "inUse": tab.inUse,
                ])
            }
            return ["tabs": tabs] as [String: Any]
        }
    }

    func handleBrowserPageInfo(params: [String: Any]) async throws -> Any {
        let pool = try await getBrowserPool()
        let (webView, info): (WKWebView, [String: Any]) = try await MainActor.run {
            let tab = try resolveTab(pool: pool, params: params)
            let wv = tab.manager.webView
            let dict: [String: Any] = [
                "tabId": tab.id,
                "url": wv.url?.absoluteString ?? tab.manager.currentURL,
                "title": wv.title ?? tab.manager.pageTitle,
                "isLoading": tab.manager.isLoading,
                "canGoBack": wv.canGoBack,
                "canGoForward": wv.canGoForward,
            ]
            return (wv, dict)
        }
        var result = info
        // Get viewport/scroll info via async JS
        let jsSource = "JSON.stringify({scrollX:window.scrollX,scrollY:window.scrollY,pageWidth:document.documentElement.scrollWidth,pageHeight:document.documentElement.scrollHeight,viewportWidth:window.innerWidth,viewportHeight:window.innerHeight,readyState:document.readyState})"
        if let raw = try? await webView.evaluateJavaScript(jsSource) as? String,
           let data = raw.data(using: .utf8),
           let viewport = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            result["viewport"] = viewport
        }
        return result
    }

    /// [T-browser-bg-stuck-diag] Probe whether a WKWebView whose WebContent JS
    /// thread is pinned (via a page with an infinite loop) can be recovered, and
    /// whether the tab is reusable afterwards. Answers the load-bearing question
    /// for the fix design: once we detect a stuck browser op, can we actually
    /// cancel it and re-issue, or is the tab poisoned?
    ///
    /// Params:
    ///   url    — page to load (should pin the JS thread). Required.
    ///   method — "stopLoading" | "loadBlank" | "reload" | "closeReopen" | "none"
    ///   tabId  — optional; else current tab.
    ///
    /// Sequence: fire a bounded evaluateJavaScript against the (pinned) page and
    /// confirm it hangs; apply the cancel `method`; then try a fresh
    /// evaluateJavaScript ("1+1") with a short bound and report whether it
    /// returns — i.e. whether the WebContent is responsive again.
    func handleBrowserCancelTest(params: [String: Any]) async throws -> Any {
        guard let url = params["url"] as? String, !url.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'url' is required")
        }
        let method = params["method"] as? String ?? "stopLoading"
        let pool = try await getBrowserPool()

        // Bounded JS eval helper (wall-clock GCD timer, mirrors the manager's).
        func boundedEval(_ webView: WKWebView, _ js: String, _ timeout: TimeInterval) async -> (ok: Bool, ms: Int, value: String) {
            let start = Date()
            let done = NSLock()
            var finished = false
            return await withCheckedContinuation { (cont: CheckedContinuation<(Bool, Int, String), Never>) in
                let timer = DispatchSource.makeTimerSource(queue: .global())
                timer.schedule(deadline: .now() + timeout)
                func finish(_ ok: Bool, _ v: String) {
                    done.lock(); if finished { done.unlock(); return }; finished = true; done.unlock()
                    timer.cancel()
                    cont.resume(returning: (ok, Int(Date().timeIntervalSince(start) * 1000), v))
                }
                timer.setEventHandler { finish(false, "TIMEOUT") }
                timer.resume()
                Task { @MainActor in
                    webView.evaluateJavaScript(js) { value, error in
                        if let error { finish(false, "err:\(error.localizedDescription.prefix(40))") }
                        else { finish(true, "\(value ?? "nil")") }
                    }
                }
            }
        }

        // 1. Load the pinning page (don't await full navigation — it may hang).
        let webView: WKWebView = try await MainActor.run {
            let tab = try resolveTab(pool: pool, params: params)
            if let u = URL(string: url) {
                tab.manager.webView.load(URLRequest(url: u))
            }
            return tab.manager.webView
        }
        // Give the page a moment to start its busy loop.
        try? await Task.sleep(nanoseconds: 2_000_000_000)

        // 2. Confirm it's pinned: a trivial eval should time out (3s bound).
        let before = await boundedEval(webView, "1+1", 3)

        // 3. Apply the cancel method.
        var methodNote = method
        await MainActor.run {
            switch method {
            case "stopLoading":
                webView.stopLoading()
            case "loadBlank":
                webView.load(URLRequest(url: URL(string: "about:blank")!))
            case "reload":
                webView.reload()
            case "closeReopen":
                // Close the tab (drops the WKWebView) and open a fresh one.
                if let tab = try? resolveTab(pool: pool, params: params) {
                    _ = pool.closeTab(id: tab.id)
                }
                methodNote = "closeReopen (tab dropped)"
            case "none":
                break
            default:
                methodNote = "unknown:\(method)"
            }
        }
        // Let the cancel take effect.
        try? await Task.sleep(nanoseconds: 2_000_000_000)

        // 4. Probe recovery. For closeReopen, open a fresh tab + simple page.
        let after: (ok: Bool, ms: Int, value: String)
        var identityNote = ""
        if method == "closeReopen" {
            let oldPtr = ObjectIdentifier(webView)
            let freshWV: WKWebView? = await MainActor.run {
                _ = pool.newTab(url: "about:blank")
                // newTab sets selectedTabId to the new tab — resolve THAT, not
                // tabs.first (which may still be the pinned tab).
                let sel = pool.selectedTabId
                return pool.tabs.first(where: { $0.id == sel })?.manager.webView
            }
            if let fresh = freshWV {
                let same = ObjectIdentifier(fresh) == oldPtr
                identityNote = same ? " (WARNING: same WKWebView object as pinned!)" : " (distinct new WKWebView)"
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                after = await boundedEval(fresh, "1+1", 3)
            } else {
                after = (false, 0, "no fresh tab")
            }
        } else {
            after = await boundedEval(webView, "1+1", 3)
        }

        return [
            "url": url,
            "method": methodNote,
            "beforeCancel": ["responsive": before.ok, "ms": before.ms, "value": before.value],
            "afterCancel": ["responsive": after.ok, "ms": after.ms, "value": after.value, "identity": identityNote],
            "verdict": before.ok
                ? "page did NOT pin (test invalid — before eval succeeded)"
                : (after.ok ? "RECOVERED: \(methodNote) unblocked the WebView" : "STILL STUCK: \(methodNote) did NOT recover the WebView"),
        ]
    }

    /// [T-browser-bg-stuck-diag] Fire N concurrent navigate actions through the
    /// REAL agent path (`execute(singleTab:false)`, exactly what
    /// AIChatViewModel+ConcurrentTools does) and report which tab each landed on.
    /// Directly measures the concurrent-navigate tab race: if fan-out works, each
    /// gets a distinct tab; if the race bites, they pile onto one tab and
    /// serialize.
    func handleBrowserConcurrentTest(params: [String: Any]) async throws -> Any {
        let url = params["url"] as? String ?? "about:blank"
        let count = min(max(params["count"] as? Int ?? 2, 2), 4)
        let pool = try await getBrowserPool()

        let results = await withTaskGroup(of: (Int, Int?, Double, Bool).self) { group in
            for i in 0..<count {
                group.addTask {
                    let start = Date()
                    let json = "{\"action\":\"navigate\",\"url\":\"\(url)\"}"
                    guard let input = BrowserActionInput.parse(from: json) else {
                        return (i, nil, 0, false)
                    }
                    do {
                        let r = try await pool.execute(action: input, singleTab: false)
                        return (i, r.tabId, Date().timeIntervalSince(start), r.success)
                    } catch {
                        return (i, nil, Date().timeIntervalSince(start), false)
                    }
                }
            }
            var out: [(Int, Int?, Double, Bool)] = []
            for await r in group { out.append(r) }
            return out
        }

        let perAction = results.sorted { $0.0 < $1.0 }.map { (i, tab, dur, ok) -> [String: Any] in
            ["index": i, "tabId": tab as Any, "durationMs": Int(dur * 1000), "success": ok]
        }
        let tabs = results.compactMap { $0.1 }
        let distinct = Set(tabs).count
        return [
            "url": url,
            "count": count,
            "perAction": perAction,
            "distinctTabs": distinct,
            "verdict": distinct == count
                ? "OK: all \(count) actions got distinct tabs (fan-out worked)"
                : "RACE: \(count) concurrent navigates collapsed onto \(distinct) tab(s) — they serialized instead of running in parallel",
        ]
    }

    func handleBrowserExecuteJS(params: [String: Any]) async throws -> Any {
        guard let script = params["script"] as? String, !script.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'script' is required")
        }
        let pool = try await getBrowserPool()
        let webView: WKWebView = try await MainActor.run {
            let tab = try resolveTab(pool: pool, params: params)
            return tab.manager.webView
        }
        let wrapped = "(function(){\(script)})()"
        do {
            let raw = try await webView.evaluateJavaScript(wrapped)
            if let raw {
                return ["result": raw]
            }
            return ["result": NSNull()] as [String: Any]
        } catch {
            throw RPCError(code: -32000, message: BrowserJSErrorFormatter.message(error))
        }
    }

    func evaluateBrowserJS(_ js: String, params: [String: Any]) async throws -> Any {
        let pool = try await getBrowserPool()
        let webView: WKWebView = try await MainActor.run {
            let tab = try resolveTab(pool: pool, params: params)
            return tab.manager.webView
        }
        do {
            let raw = try await webView.evaluateJavaScript(js)
            if let str = raw as? String,
               let data = str.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return json
            }
            return ["result": String(describing: raw ?? "null")]
        } catch {
            throw RPCError(code: -32000, message: BrowserJSErrorFormatter.message(error))
        }
    }

    func handleBrowserGetReadable(params: [String: Any]) async throws -> Any {
        return try await evaluateBrowserJS(BrowserUseJS.getReadable(), params: params)
    }

    func handleBrowserGetText(params: [String: Any]) async throws -> Any {
        let selector = params["selector"] as? String
        return try await evaluateBrowserJS(BrowserUseJS.getText(selector: selector), params: params)
    }

    func handleBrowserScreenshot(params: [String: Any]) async throws -> Any {
        let pool = try await getBrowserPool()
        let webView: WKWebView = try await MainActor.run {
            let tab = try resolveTab(pool: pool, params: params)
            return tab.manager.webView
        }
        let config = WKSnapshotConfiguration()
        let image = try await webView.takeSnapshot(configuration: config)
        guard let pngData = image.pngData() else {
            throw RPCError(code: -32000, message: "Failed to encode screenshot")
        }
        return [
            "base64": pngData.base64EncodedString(),
            "size": pngData.count,
            "encoding": "png",
        ] as [String: Any]
    }

}
#endif
