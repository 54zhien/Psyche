#if DEBUG
import Foundation
import WebKit
import UIKit
import CloudKit
import AVFoundation
import SQLite3

extension DebugJSONRPC {

    // MARK: - JSON Response Helpers

    func successResponse(result: Any, id: Any?) -> String {
        let response: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id ?? NSNull(),
            "result": result,
            "_meta": Self.responseMeta,
        ]
        return jsonString(response)
    }

    func errorResponse(code: Int, message: String, id: Any?) -> String {
        let response: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id ?? NSNull(),
            "error": [
                "code": code,
                "message": message,
            ],
            "_meta": Self.responseMeta,
        ]
        return jsonString(response)
    }

    func jsonString(_ obj: Any) -> String {
        // [T-ios-debugrpc-json-nsexception-abort] `try?` only catches the
        // Swift-error path. NSJSONSerialization ALSO raises ObjC exceptions —
        // NSInvalidArgumentException for non-serializable values (NaN/Inf,
        // arbitrary objects) and NSMallocException when _convertJSONString's
        // CFString reallocation fails on a huge payload (device crash
        // 2026-07-23 20:58, Build 1.11(1): shell RPC stdout large enough that
        // __CFStringHandleOutOfMemory raised → abort on thread "sh-2").
        // Swift can't catch those; run the writer under the @try/@catch
        // bridge and fall back to a fixed error envelope.
        var data: Data?
        var reason: NSString?
        let ok = PsycheCatchObjCException({
            data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        }, &reason)
        guard ok, let data, let str = String(data: data, encoding: .utf8) else {
            if let reason {
                AppLogger(category: "DebugServer").error("[rpc] response serialization raised NSException (caught): \(reason)")
            }
            return "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32000,\"message\":\"Serialization failed\"}}"
        }
        return str
    }

    // MARK: - Env Var Handlers

    /// Serialize an EnvVarEntry for RPC. Includes hasValue (Keychain probe);
    /// optionally includes the decoded plaintext value when includeValues=true.
    @MainActor
    func encodeEnvVarEntry(_ entry: EnvVarEntry, includeValue: Bool) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        let stored = EnvVarStore.loadValueSync(forKey: entry.key)
        let hasValue = (stored?.isEmpty == false)
        var dict: [String: Any] = [
            "id": entry.id,
            "key": entry.key,
            "note": entry.note,
            "createdAt": iso.string(from: entry.createdAt),
            // EnvVarEntry has no per-row updatedAt yet — mirror createdAt so
            // callers can rely on the field being present.
            "updatedAt": iso.string(from: entry.createdAt),
            "hasValue": hasValue,
            "enabled": EnvVarStore.shared.isEnabled(id: entry.id),  // [T-envvar-disable]
        ]
        if includeValue {
            dict["value"] = stored ?? ""
        }
        return dict
    }

    /// debug.envvar.list — return all env-var entries. With
    /// `includeValues=true`, also includes the decoded Keychain value.
    func handleEnvVarList(params: [String: Any]) async -> Any {
        let includeValues = (params["includeValues"] as? Bool) ?? false
        return await MainActor.run { () -> [String: Any] in
            let entries = EnvVarStore.shared.entries
            let items = entries.map { self.encodeEnvVarEntry($0, includeValue: includeValues) }
            return ["count": items.count, "entries": items]
        }
    }

    /// debug.envvar.set — create or update an entry. Update by `id` first,
    /// else by `key`, else create new. Routes through EnvVarStore so the
    /// dirty-marking / sync push behaves identically to user edits.
    func handleEnvVarSet(params: [String: Any]) async -> Any {
        let key = (params["key"] as? String) ?? ""
        let value = params["value"] as? String
        let note = params["note"] as? String
        let idParam = params["id"] as? String
        let enabledParam = params["enabled"] as? Bool  // [T-envvar-disable]

        return await MainActor.run { () -> [String: Any] in
            let store = EnvVarStore.shared
            // Resolve target entry: explicit id, then matching key, else new.
            let existing: EnvVarEntry?
            if let idParam, !idParam.isEmpty {
                existing = store.entry(id: idParam)
            } else if !key.isEmpty {
                let upper = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                existing = store.entries.first(where: { $0.key == upper })
            } else {
                existing = nil
            }

            if let existing {
                let newKey = key.isEmpty ? existing.key : key
                // Use existing value when caller passed nil (note-only update).
                let newValue: String
                if let value {
                    newValue = value
                } else {
                    newValue = EnvVarStore.loadValueSync(forKey: existing.key) ?? ""
                }
                store.update(id: existing.id, key: newKey, value: newValue, note: note)
                if let enabledParam { store.setEnabled(id: existing.id, enabledParam) }
                if let updated = store.entry(id: existing.id) {
                    return self.encodeEnvVarEntry(updated, includeValue: false)
                }
                return ["error": "update failed"]
            } else {
                guard !key.isEmpty else {
                    return ["error": "missing key"]
                }
                store.add(key: key, value: value ?? "", note: note ?? "")
                let upper = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if let created = store.entries.first(where: { $0.key == upper }) {
                    if let enabledParam { store.setEnabled(id: created.id, enabledParam) }
                    return self.encodeEnvVarEntry(created, includeValue: false)
                }
                return ["error": "add failed (invalid key or duplicate)"]
            }
        }
    }

    /// debug.envvar.delete — delete by `id` or by `key`. Routes through
    /// EnvVarStore so the entry's per-key sync record is queued for delete.
    func handleEnvVarDelete(params: [String: Any]) async -> Any {
        let idParam = params["id"] as? String
        let keyParam = params["key"] as? String
        return await MainActor.run { () -> [String: Any] in
            let store = EnvVarStore.shared
            let target: EnvVarEntry?
            if let idParam, !idParam.isEmpty {
                target = store.entry(id: idParam)
            } else if let keyParam, !keyParam.isEmpty {
                let upper = keyParam.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                target = store.entries.first(where: { $0.key == upper })
            } else {
                return ["deleted": false, "error": "missing id or key"]
            }
            guard let target else {
                return ["deleted": false]
            }
            store.delete(id: target.id)
            return ["deleted": true, "id": target.id, "key": target.key]
        }
    }

    // MARK: - Error Type

    struct RPCError: Error {
        let code: Int
        let message: String
    }

    // MARK: - Quick Test handler

    func handleProvidersQuickTest(params: [String: Any]) async throws -> Any {
        guard let entryId = params["entryId"] as? String else {
            throw RPCError(code: -32602, message: "Missing required 'entryId' (string).")
        }
        let (entry, requestedKinds) = try await MainActor.run {
            let store = ProviderConfigStore.shared
            // Built-in System voices/ASR are virtual entries (no store record) —
            // reconstruct the per-voice entry so Quick Test works on them too.
            guard let entry = store.entry(for: entryId) ?? UnifiedModelPicker.systemEntry(for: entryId) else {
                throw RPCError(code: -32602, message: "No model entry found for id '\(entryId)'.")
            }
            let allKinds: [ModelQuickTestSheet.Kind] = [.text, .imageGen, .speechOut, .transcription]
            let kinds: [ModelQuickTestSheet.Kind]
            if let raw = params["kinds"] as? [String] {
                kinds = raw.compactMap { ModelQuickTestSheet.Kind(rawValue: $0) }
            } else {
                let m = entry.model.modalityOverride ?? entry.model.capabilities.supportedModalities
                kinds = allKinds.filter { kind in
                    switch kind {
                    case .text:          return m.contains(.textOutput)
                    case .imageGen:      return m.contains(.imageOutput)
                    case .speechOut:     return m.contains(.audioOutput)
                    case .transcription: return m.contains(.audioInput)
                    }
                }
            }
            return (entry, kinds)
        }
        guard !requestedKinds.isEmpty else {
            throw RPCError(code: -32602, message: "No applicable test kinds for model '\(entry.model.displayName)'.")
        }

        var results: [[String: Any]] = []
        await withTaskGroup(of: (ModelQuickTestSheet.Kind, String, String, TimeInterval).self) { group in
            for kind in requestedKinds {
                group.addTask { @MainActor in
                    let start = Date()
                    do {
                        let state = try await TestSession.performTestStatic(kind, entry: entry)
                        let elapsed = Date().timeIntervalSince(start)
                        let detail: String
                        switch state {
                        case .text(let t): detail = t
                        case .transcript(let spoken, let heard): detail = "spoken: \(spoken) | heard: \(heard)"
                        case .audio(let d):
                            let dur = (try? AVAudioPlayer(data: d))?.duration ?? -1
                            detail = "\(d.count) bytes, \(String(format: "%.2f", dur))s"
                        case .image(let d): detail = "\(d.count) bytes"
                        default: detail = ""
                        }
                        return (kind, "ok", detail, elapsed)
                    } catch {
                        return (kind, "error", error.localizedDescription, Date().timeIntervalSince(start))
                    }
                }
            }
            for await (kind, status, detail, elapsed) in group {
                results.append([
                    "kind": kind.rawValue,
                    "status": status,
                    "elapsed": String(format: "%.2fs", elapsed),
                    "detail": detail,
                ])
            }
        }
        return [
            "model": entry.model.displayName,
            "modelId": entry.model.id,
            "entryId": entryId,
            "results": results,
        ]
    }

    // MARK: - DB inspection (read-only SQL over the app's SQLite files)

    /// The app's SQLite databases, keyed by a short logical name. Paths resolved
    /// at call time so a not-yet-created db (e.g. voice-correction before first
    /// use) simply reports exists=false rather than erroring. This is the
    /// allow-list: `name` params for the other db.* methods must be one of these,
    /// so no arbitrary filesystem path can be opened.
    func knownDatabases() -> [(name: String, url: URL)] {
        // Every app SQLite db lives under Library/PsycheChat/ (verified against
        // ChatStore, ProviderConfigDB, VoiceCorrectionDB, AlarmOffloadBridge),
        // except the rootfs meta.db which lives inside the iSH rootfs.
        let fm = FileManager.default
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let chatBase = library.appendingPathComponent("PsycheChat", isDirectory: true)
        let rootfs = RootfsManager.shared.rootfsPath
        return [
            ("psyche", chatBase.appendingPathComponent("psyche.db")),
            ("skills", chatBase.appendingPathComponent("psyche").appendingPathComponent("skills.db")),
            ("provider-config", chatBase.appendingPathComponent("provider-config.db")),
            ("voice-correction", chatBase.appendingPathComponent("voice-correction.db")),
            ("alarm-labels", chatBase.appendingPathComponent("alarm-labels.db")),
            ("rootfs-meta", rootfs.appendingPathComponent("meta.db")),
        ]
    }

    func resolveDatabase(_ name: String) throws -> URL {
        guard let entry = knownDatabases().first(where: { $0.name == name }) else {
            let names = knownDatabases().map(\.name).joined(separator: ", ")
            throw RPCError(code: -32602, message: "Unknown db '\(name)'. Known: \(names). Use debug.db.list.")
        }
        guard FileManager.default.fileExists(atPath: entry.url.path) else {
            throw RPCError(code: -32602, message: "Database '\(name)' does not exist yet at \(entry.url.path)")
        }
        return entry.url
    }

    /// Open a database strictly read-only. Uses a file: URI with mode=ro so we
    /// can never mutate the live db a running actor also holds open.
    func openReadOnly(_ url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let uri = "file:\(url.path)?mode=ro&immutable=0"
        let rc = sqlite3_open_v2(uri, &handle,
                                 SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "rc=\(rc)"
            handle.map { sqlite3_close($0) }
            throw RPCError(code: -32000, message: "Failed to open db read-only: \(msg)")
        }
        // 5s busy timeout so a concurrent writer's lock doesn't fail us outright.
        sqlite3_busy_timeout(handle, 5000)
        return handle
    }

    /// Reject anything that isn't a single read-only statement. Defence in depth:
    /// the connection is already opened read-only (writes fail at the engine),
    /// but this gives a clear error instead of a cryptic SQLITE_READONLY and
    /// blocks multi-statement smuggling.
    func assertReadOnlySQL(_ sql: String) throws {
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RPCError(code: -32602, message: "Empty sql.")
        }
        // Disallow statement separators that would allow a second statement.
        // A trailing semicolon is fine; an interior one is not.
        let withoutTrailing = trimmed.hasSuffix(";") ? String(trimmed.dropLast()) : trimmed
        if withoutTrailing.contains(";") {
            throw RPCError(code: -32602, message: "Only a single statement is allowed (no ';' inside the query).")
        }
        let head = withoutTrailing.lowercased()
        let allowed = ["select", "pragma", "explain", "with", "values"]
        guard allowed.contains(where: { head.hasPrefix($0) }) else {
            throw RPCError(code: -32602, message: "Only read-only queries allowed (SELECT/WITH/PRAGMA/EXPLAIN/VALUES). Got: \(head.prefix(20))…")
        }
    }

    /// Run a prepared read-only statement and materialise up to `limit` rows as
    /// [[column: value]]. NULL → NSNull, INTEGER/FLOAT → Number, TEXT → String,
    /// BLOB → {"__blob__": byteCount} (never inlined — could be huge/binary).
    func runQuery(dbURL: URL, sql: String, limit: Int) throws -> [String: Any] {
        let db = try openReadOnly(dbURL)
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw RPCError(code: -32000, message: "SQL error: \(msg)")
        }
        defer { sqlite3_finalize(stmt) }

        let colCount = Int(sqlite3_column_count(stmt))
        var columns: [String] = []
        for i in 0..<colCount {
            columns.append(String(cString: sqlite3_column_name(stmt, Int32(i))))
        }

        var rows: [[String: Any]] = []
        var truncated = false
        while sqlite3_step(stmt) == SQLITE_ROW {
            if rows.count >= limit { truncated = true; break }
            var row: [String: Any] = [:]
            for i in 0..<colCount {
                let c = Int32(i)
                let value: Any
                switch sqlite3_column_type(stmt, c) {
                case SQLITE_NULL:
                    value = NSNull()
                case SQLITE_INTEGER:
                    value = sqlite3_column_int64(stmt, c)
                case SQLITE_FLOAT:
                    value = sqlite3_column_double(stmt, c)
                case SQLITE_BLOB:
                    value = ["__blob__": Int(sqlite3_column_bytes(stmt, c))]
                default:
                    if let text = sqlite3_column_text(stmt, c) {
                        value = String(cString: text)
                    } else {
                        value = NSNull()
                    }
                }
                row[columns[i]] = value
            }
            rows.append(row)
        }
        return [
            "columns": columns,
            "rows": rows,
            "rowCount": rows.count,
            "truncated": truncated,
        ]
    }

    func handleDBList() throws -> Any {
        let fm = FileManager.default
        let dbs = knownDatabases().map { entry -> [String: Any] in
            var info: [String: Any] = ["name": entry.name, "path": entry.url.path]
            if let attrs = try? fm.attributesOfItem(atPath: entry.url.path),
               let size = attrs[.size] as? Int {
                info["exists"] = true
                info["sizeBytes"] = size
            } else {
                info["exists"] = false
            }
            return info
        }
        return ["databases": dbs]
    }

    func handleDBTables(params: [String: Any]) throws -> Any {
        guard let name = params["name"] as? String, !name.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'name' is required (a db from debug.db.list).")
        }
        let url = try resolveDatabase(name)
        let r = try runQuery(
            dbURL: url,
            sql: "SELECT name, type FROM sqlite_master WHERE type IN ('table','view') AND name NOT LIKE 'sqlite_%' ORDER BY name",
            limit: 500
        )
        return ["db": name, "tables": r["rows"] ?? []]
    }

    func handleDBSchema(params: [String: Any]) throws -> Any {
        guard let name = params["name"] as? String, !name.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'name' is required.")
        }
        let url = try resolveDatabase(name)
        // Optional 'table' → column layout via PRAGMA; else the full DDL dump.
        if let table = params["table"] as? String, !table.isEmpty {
            guard table.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
                throw RPCError(code: -32602, message: "Invalid table name.")
            }
            let cols = try runQuery(dbURL: url, sql: "PRAGMA table_info(\(table))", limit: 200)
            let idx = try runQuery(dbURL: url, sql: "PRAGMA index_list(\(table))", limit: 100)
            return ["db": name, "table": table, "columns": cols["rows"] ?? [], "indexes": idx["rows"] ?? []]
        }
        let ddl = try runQuery(
            dbURL: url,
            sql: "SELECT name, type, sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY type, name",
            limit: 500
        )
        return ["db": name, "objects": ddl["rows"] ?? []]
    }

    func handleDBQuery(params: [String: Any]) throws -> Any {
        guard let name = params["name"] as? String, !name.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'name' is required.")
        }
        guard let sql = params["sql"] as? String else {
            throw RPCError(code: -32602, message: "Invalid params: 'sql' is required.")
        }
        try assertReadOnlySQL(sql)
        let url = try resolveDatabase(name)
        let requested = params["limit"] as? Int ?? 200
        let limit = min(max(requested, 1), 2000)
        var result = try runQuery(dbURL: url, sql: sql, limit: limit)
        result["db"] = name
        return result
    }
}
#endif
