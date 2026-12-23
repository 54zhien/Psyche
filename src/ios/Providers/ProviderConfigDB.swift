import Foundation
import SQLite3

private let logger = AppLogger(category: "ProviderConfigDB")

actor ProviderConfigDB {

    // MARK: - File locations

    /// Default DB path: same PsycheChat folder as `provider-config.json`.
    static func defaultURL() -> URL {
        let library = FileManager.default
            .urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let base = library.appendingPathComponent("PsycheChat", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("provider-config.db")
    }

    static let schemaVersion: Int32 = 3

    private let dbURL: URL
    var db: OpaquePointer?

    /// [T-icloud-agentloop-wipe] Set by the most recent `dumpProviderConfig()`
    /// when the local-only agent-loop table could not be READ. The dumped
    /// config then carries `[]` for those fields, which is indistinguishable
    /// from a genuine empty selection — so any caller about to write that
    /// config back (notably the inbound-sync replace path) must check this and
    /// skip, or it will erase the user's agent-loop choice. (Psyche#98.)
    private(set) var agentLoopReadFailed = false

    // MARK: - Init / schema

    init(url: URL? = nil) throws {
        let resolvedURL = url ?? Self.defaultURL()
        self.dbURL = resolvedURL

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(resolvedURL.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw ProviderConfigDBError.openFailed(path: resolvedURL.path, code: rc)
        }
        self.db = handle

        // WAL mode: same as psyche.db. Tolerates concurrent reads while we
        // upsert per-row from the sync inbound path.
        Self.exec(db: handle, "PRAGMA journal_mode = WAL")
        Self.exec(db: handle, "PRAGMA foreign_keys = ON")
        Self.exec(db: handle, "PRAGMA synchronous = NORMAL")

        try Self.runMigrations(db: handle)

        logger.info("[v3] ProviderConfigDB opened at \(resolvedURL.path)")
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Schema (DDL)

    /// Applies any pending schema migrations up to `schemaVersion`. Idempotent.
    /// Tracks current version via `PRAGMA user_version`. Each upgrade step is
    /// a single TRANSACTION so a crash partway leaves the DB at the previous
    /// version (which the next launch re-attempts cleanly).
    private static func runMigrations(db: OpaquePointer) throws {
        var current: Int32 = 0
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil) == SQLITE_OK,
           sqlite3_step(stmt) == SQLITE_ROW {
            current = sqlite3_column_int(stmt, 0)
        }
        sqlite3_finalize(stmt)

        // [T-provider-custom-user-agent-persist] Idempotent column backstops MUST
        // run on EVERY open, BEFORE the version-gated early return below. The
        // `custom_user_agent` column was added WITHOUT a schemaVersion bump, so a
        // DB already at the current user_version (the common case for existing
        // installs) would hit the early return and never gain the column — then
        // the SELECT/INSERT that reference it fail to prepare, loadAllInstanceRows
        // returns [], and EVERY provider silently disappears. Running the ensure
        // here repairs any DB regardless of user_version.
        Self.ensureInstanceCustomUAColumn(db: db)
        // [T-icloud-agentloop-wipe] Same reasoning: provider_agent_loop_ids was
        // created ONLY inside the `current < 1` block, so a DB that reached this
        // version by another route has no such table and every agent-loop
        // read/write against it fails silently.
        Self.ensureAgentLoopTable(db: db)
        // [T-thinking-rules-phase2] Same unconditional placement and same reason: a DB
        // already at the current user_version must still gain this table.
        Self.ensureThinkingRulesTable(db: db)

        if current >= schemaVersion {
            logger.info("[v3] schema up-to-date at version \(current)")
            return
        }

        logger.info("[v3] migrating schema \(current) → \(schemaVersion)")
        exec(db: db, "BEGIN IMMEDIATE")

        if current < 1 {
            // ── v1: initial schema ──
            //
            // Sync-domain tables: one row per CloudKit V3 record. updated_at
            // drives LWW. extras_json carries unknown fields from newer
            // builds so we don't round-trip-strip them (the exact failure
            // mode that pinned v2 into a ping-pong loop when a stale build
            // dropped the deletedInstances field).

            exec(db: db, """
                CREATE TABLE provider_instances (
                    id                       TEXT PRIMARY KEY,
                    label                    TEXT NOT NULL,
                    provider_type            TEXT NOT NULL,
                    credential_type          TEXT,
                    custom_base_url          TEXT,
                    append_v1_suffix         INTEGER NOT NULL DEFAULT 1,
                    image_endpoint_mode      TEXT,
                    image_endpoint_resolved  TEXT,
                    custom_user_agent        TEXT,
                    azure_mode               INTEGER NOT NULL DEFAULT 0,
                    is_enabled               INTEGER NOT NULL DEFAULT 1,
                    sort_order               INTEGER NOT NULL DEFAULT 0,
                    secret_blob              TEXT,
                    secret_kind              TEXT,
                    secret_updated_at        REAL,
                    created_at               REAL NOT NULL,
                    updated_at               REAL NOT NULL,
                    extras_json              TEXT
                )
            """)

            exec(db: db, """
                CREATE TABLE provider_model_entries (
                    id                       TEXT PRIMARY KEY,
                    provider_instance_id     TEXT NOT NULL,
                    base_model_json          TEXT NOT NULL,
                    overrides_json           TEXT,
                    is_custom                INTEGER NOT NULL DEFAULT 0,
                    is_hidden                INTEGER NOT NULL DEFAULT 0,
                    user_modified_at         REAL,
                    sort_order               INTEGER NOT NULL DEFAULT 0,
                    updated_at               REAL NOT NULL,
                    extras_json              TEXT,
                    FOREIGN KEY(provider_instance_id) REFERENCES provider_instances(id) ON DELETE CASCADE
                )
            """)
            exec(db: db, "CREATE INDEX idx_entries_instance ON provider_model_entries(provider_instance_id)")

            // ── local-only tables (NOT synced, per-device state) ──

            exec(db: db, """
                CREATE TABLE provider_local_kv (
                    key   TEXT PRIMARY KEY,
                    value TEXT
                )
            """)

            exec(db: db, """
                CREATE TABLE provider_session_bindings (
                    session_id    TEXT PRIMARY KEY,
                    binding_json  TEXT NOT NULL,
                    updated_at    REAL NOT NULL
                )
            """)

            exec(db: db, """
                CREATE TABLE provider_session_inference_configs (
                    session_id    TEXT PRIMARY KEY,
                    config_json   TEXT NOT NULL,
                    updated_at    REAL NOT NULL
                )
            """)

        }

        if current >= 1 && current < 3 {
            // Clear retired selections without promoting a previously routed
            // model to a user-selected default. Keep direct primary bindings.
            let rc = exec(db: db, """
                DROP TABLE IF EXISTS provider_model_groups;
                DELETE FROM provider_agent_loop_ids WHERE kind = 'group';
                DELETE FROM provider_local_kv WHERE key IN (
                    'defaultPrimaryGroupId', 'defaultSubGroupId',
                    'voiceInputGroupId', 'voiceOutputGroupId', 'visionGroupId'
                );
                DELETE FROM provider_session_bindings
                WHERE json_valid(binding_json) AND json_type(binding_json, '$.primarySource.group') IS NOT NULL;
                UPDATE provider_session_bindings
                SET binding_json = json_remove(binding_json, '$.subModelSource')
                WHERE json_valid(binding_json) AND json_type(binding_json, '$.subModelSource.group') IS NOT NULL;
                """)
            guard rc == SQLITE_OK else {
                exec(db: db, "ROLLBACK")
                throw ProviderConfigDBError.migrationFailed(code: rc)
            }
        }

        exec(db: db, "PRAGMA user_version = \(schemaVersion)")
        exec(db: db, "COMMIT")
        logger.info("[v3] schema migration complete")

    }

    /// Add `custom_user_agent` to provider_instances if absent. Idempotent —
    /// safe to call on every DB open. The column was introduced after the
    /// original v1 schema, so any DB created by an earlier build lacks it; a
    /// SELECT/INSERT that references the missing column would otherwise fail to
    /// prepare and silently drop the per-provider custom UA (it round-trips
    /// only through in-memory + JSON mirror, so it looked set until a cold
    /// start reloaded from this DB and read it back as nil → "UA reverts to
    /// default after a while"). [T-provider-custom-user-agent-persist]
    private static func ensureInstanceCustomUAColumn(db: OpaquePointer) {
        var existing = Set<String>()
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(provider_instances)", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 1) { existing.insert(String(cString: c)) }
            }
        }
        sqlite3_finalize(stmt)
        // Empty set = table doesn't exist yet (brand-new DB, before the v1
        // CREATE TABLE runs — which already includes the column). Skip the ALTER
        // so we don't log a spurious "no such table" error; nothing to repair.
        guard !existing.isEmpty else { return }
        if !existing.contains("custom_user_agent") {
            exec(db: db, "ALTER TABLE provider_instances ADD COLUMN custom_user_agent TEXT")
            logger.info("[v3] schema repair: added missing column custom_user_agent")
        }
        // [T-ios-azure-openai] Same idempotent backstop for the azure_mode column
        // (added after v1 schema, no schemaVersion bump). Without it, a DB at the
        // current user_version never gains the column → the instance SELECT/INSERT
        // that reference it fail to prepare and every provider disappears.
        if !existing.contains("azure_mode") {
            exec(db: db, "ALTER TABLE provider_instances ADD COLUMN azure_mode INTEGER NOT NULL DEFAULT 0")
            logger.info("[v3] schema repair: added missing column azure_mode")
        }
    }

    @discardableResult
    static func exec(db: OpaquePointer, _ sql: String) -> Int32 {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            logger.error("[v3] sqlite_exec failed (\(rc)): \(msg) — SQL: \(sql.prefix(120))")
            sqlite3_free(err)
        }
        return rc
    }

    // MARK: - Read API (used by ProviderConfigStore cache hydration in S3)

    /// Whether the DB has been populated. False = newly created, expects
    /// migration from `provider-config.json` next (Stage S2).
    func isEmpty() -> Bool {
        guard let db else { return true }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM provider_instances", -1, &stmt, nil) == SQLITE_OK else {
            return true
        }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return true }
        return sqlite3_column_int(stmt, 0) == 0
    }

    /// Fetch every row in `provider_instances` ordered by `sort_order`,
    /// returning the raw SQL row dicts. The caller (ProviderConfigStore in
    /// S3) maps these into `ProviderInstance` values. Returning dicts here
    /// rather than typed structs lets the read-only API stay decoupled
    /// from the model layer for now — S3 wires the mapping.
    func loadAllInstanceRows() -> [[String: Any]] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
            SELECT id, label, provider_type, credential_type, custom_base_url,
                   append_v1_suffix, image_endpoint_mode, image_endpoint_resolved,
                   is_enabled, sort_order, secret_blob, secret_kind,
                   secret_updated_at, created_at, updated_at, extras_json,
                   custom_user_agent, azure_mode
            FROM provider_instances
            ORDER BY sort_order ASC, created_at ASC
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        var rows: [[String: Any]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append([
                "id": Self.text(stmt, 0),
                "label": Self.text(stmt, 1),
                "provider_type": Self.text(stmt, 2),
                "credential_type": Self.optText(stmt, 3) as Any,
                "custom_base_url": Self.optText(stmt, 4) as Any,
                "append_v1_suffix": sqlite3_column_int(stmt, 5) != 0,
                "image_endpoint_mode": Self.optText(stmt, 6) as Any,
                "image_endpoint_resolved": Self.optText(stmt, 7) as Any,
                "is_enabled": sqlite3_column_int(stmt, 8) != 0,
                "sort_order": Int(sqlite3_column_int(stmt, 9)),
                "secret_blob": Self.optText(stmt, 10) as Any,
                "secret_kind": Self.optText(stmt, 11) as Any,
                "secret_updated_at": Self.optDouble(stmt, 12) as Any,
                "created_at": sqlite3_column_double(stmt, 13),
                "updated_at": sqlite3_column_double(stmt, 14),
                "extras_json": Self.optText(stmt, 15) as Any,
                "custom_user_agent": Self.optText(stmt, 16) as Any,
                "azure_mode": sqlite3_column_int(stmt, 17) != 0,
            ])
        }
        return rows
    }

    func loadAllEntryRows() -> [[String: Any]] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
            SELECT id, provider_instance_id, base_model_json, overrides_json,
                   is_custom, is_hidden, user_modified_at, sort_order, updated_at, extras_json
            FROM provider_model_entries
            ORDER BY provider_instance_id, sort_order ASC
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        var rows: [[String: Any]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append([
                "id": Self.text(stmt, 0),
                "provider_instance_id": Self.text(stmt, 1),
                "base_model_json": Self.text(stmt, 2),
                "overrides_json": Self.optText(stmt, 3) as Any,
                "is_custom": sqlite3_column_int(stmt, 4) != 0,
                "is_hidden": sqlite3_column_int(stmt, 5) != 0,
                "user_modified_at": Self.optDouble(stmt, 6) as Any,
                "sort_order": Int(sqlite3_column_int(stmt, 7)),
                "updated_at": sqlite3_column_double(stmt, 8),
                "extras_json": Self.optText(stmt, 9) as Any,
            ])
        }
        return rows
    }

    /// Returns the value previously set via `setLocalKV` for the given key,
    /// or nil if no row exists. Used for `defaultPrimaryEntryId` etc.
    func localKV(_ key: String) -> String? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT value FROM provider_local_kv WHERE key = ?", -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        sqlite3_bind_text(stmt, 1, key, -1, Self.SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.optText(stmt, 0)
    }

    // MARK: - Write API (used by migration + S3 mutate-path redirects)

    /// Bulk-replace the entire sync-domain content of the DB from a
    /// `ProviderConfig` value. Used during one-shot migration from
    /// `provider-config.json` (Stage S2) and from
    /// `ProviderConfigStore.applyMergedConfigFromSync` (Stage S3).
    ///
    /// Wraps the whole replace in a single transaction so a crash partway
    /// leaves the prior contents intact. Per-row updated_at defaults to
    /// the legacy `userModifiedAt` if present, otherwise the per-row
    /// createdAt, otherwise `now`.
    /// - Parameter preserveLocalOnlyStateIfEmpty: guard for the INBOUND-SYNC
    ///   caller only. See the agent-loop block below — the guard must NOT be on
    ///   for a user-initiated save, because clearing every agent-loop model is a
    ///   legitimate action that also funnels through here via `save()`.
    func bulkReplace(from config: ProviderConfig, preserveLocalOnlyStateIfEmpty: Bool = false) {
        guard let db else { return }
        let now = Date().timeIntervalSince1970

        Self.exec(db: db, "BEGIN IMMEDIATE")
        let storedInst = Dictionary(uniqueKeysWithValues: loadAllInstanceRows().compactMap { r in (r["id"] as? String).map { ($0, r) } })
        let storedEntry = Dictionary(uniqueKeysWithValues: loadAllEntryRows().compactMap { r in (r["id"] as? String).map { ($0, r) } })
        var instChanged = 0, entryChanged = 0

        Self.exec(db: db, "DELETE FROM provider_local_kv")
        Self.exec(db: db, "DELETE FROM provider_session_bindings")
        Self.exec(db: db, "DELETE FROM provider_session_inference_configs")
        let incomingAgentLoop = config.agentLoopModelEntryIds.count
        let existingAgentLoop = preserveLocalOnlyStateIfEmpty ? agentLoopRowCount() : 0
        let preserveAgentLoop = preserveLocalOnlyStateIfEmpty && incomingAgentLoop == 0 && existingAgentLoop > 0
        if preserveAgentLoop {
            logger.warning("[v3] bulkReplace PRESERVING agent-loop ids: incoming=0 existing=\(existingAgentLoop) — refusing to erase the user's selection (Psyche#98 defect 2)")
        } else {
            Self.exec(db: db, "DELETE FROM provider_agent_loop_ids")
        }

        // Instances
        for (idx, inst) in config.instances.enumerated() {
            let providerType = inst.unknownProviderTypeRaw ?? inst.providerType.rawValue
            if let r = storedInst[inst.id],
               (r["label"] as? String) == inst.label,
               (r["provider_type"] as? String) == providerType,
               (r["credential_type"] as? String) == inst.credentialType.rawValue,
               (r["custom_base_url"] as? String) == inst.customBaseURL,
               ((r["append_v1_suffix"] as? Int) ?? ((r["append_v1_suffix"] as? Bool) == true ? 1 : 0)) == (inst.appendV1Suffix ? 1 : 0),
               (r["image_endpoint_mode"] as? String) == inst.imageEndpointMode.rawValue,
               (r["image_endpoint_resolved"] as? String) == inst.imageEndpointResolved?.rawValue,
               ((r["is_enabled"] as? Int) ?? ((r["is_enabled"] as? Bool) == true ? 1 : 0)) == (inst.isEnabled ? 1 : 0),
               (r["sort_order"] as? Int) == idx,
               (r["custom_user_agent"] as? String) == inst.customUserAgent,
               ((r["azure_mode"] as? Int) ?? ((r["azure_mode"] as? Bool) == true ? 1 : 0)) == (inst.azureMode ? 1 : 0) {
                continue   // identical — keep the stored row and its updated_at
            }
            instChanged += 1
            upsertInstanceRow(
                id: inst.id,
                label: inst.label,
                providerType: providerType,
                credentialType: inst.credentialType.rawValue,
                customBaseURL: inst.customBaseURL,
                appendV1Suffix: inst.appendV1Suffix,
                imageEndpointMode: inst.imageEndpointMode.rawValue,
                imageEndpointResolved: inst.imageEndpointResolved?.rawValue,
                isEnabled: inst.isEnabled,
                sortOrder: idx,
                secretBlob: storedInst[inst.id]?["secret_blob"] as? String,
                secretKind: storedInst[inst.id]?["secret_kind"] as? String,
                secretUpdatedAt: storedInst[inst.id]?["secret_updated_at"] as? Double,
                createdAt: inst.createdAt.timeIntervalSince1970,
                updatedAt: now,
                extrasJson: storedInst[inst.id]?["extras_json"] as? String,
                customUserAgent: inst.customUserAgent,
                azureMode: inst.azureMode
            )
        }
        let keepInst = Set(config.instances.map(\.id))
        for id in storedInst.keys where !keepInst.contains(id) { deleteInstanceRow(id: id) }

        // Entries
        for (idx, entry) in config.modelEntries.enumerated() {
            let baseJSON = (try? Self.jsonString(entry.baseModel)) ?? "{}"
            let overridesJSON: String? = entry.overrides.isEmpty ? nil : (try? Self.jsonString(entry.overrides))
            let userMod = entry.userModifiedAt?.timeIntervalSince1970
            if let r = storedEntry[entry.uuid],
               (r["provider_instance_id"] as? String) == entry.providerInstanceId,
               (r["base_model_json"] as? String) == baseJSON,
               (r["overrides_json"] as? String) == overridesJSON,
               ((r["is_custom"] as? Int) ?? ((r["is_custom"] as? Bool) == true ? 1 : 0)) == (entry.isCustom ? 1 : 0),
               ((r["is_hidden"] as? Int) ?? ((r["is_hidden"] as? Bool) == true ? 1 : 0)) == (entry.isHidden ? 1 : 0),
               (r["user_modified_at"] as? Double) == userMod,
               (r["sort_order"] as? Int) == idx {
                continue
            }
            entryChanged += 1
            upsertEntryRow(
                id: entry.uuid,
                providerInstanceId: entry.providerInstanceId,
                baseModelJson: baseJSON,
                overridesJson: overridesJSON,
                isCustom: entry.isCustom,
                isHidden: entry.isHidden,
                userModifiedAt: userMod,
                sortOrder: idx,
                updatedAt: now,
                extrasJson: storedEntry[entry.uuid]?["extras_json"] as? String
            )
        }
        let keepEntry = Set(config.modelEntries.map(\.uuid))
        for id in storedEntry.keys where !keepEntry.contains(id) { deleteEntryRow(id: id) }
        logger.info("[v3] bulkReplace changed instances=\(instChanged) entries=\(entryChanged)")

        // Per-device fields — never synced.
        if let v = config.defaultPrimaryEntryId {
            setLocalKVRow("defaultPrimaryEntryId", value: v)
        }
        if let v = config.defaultSubEntryId {
            setLocalKVRow("defaultSubEntryId", value: v)
        }
        if let v = config.visionEntryId {
            setLocalKVRow("visionEntryId", value: v)
        }
        for (sid, binding) in config.sessionBindings {
            if let json = try? Self.jsonString(binding) {
                upsertSessionBindingRow(sessionId: sid, bindingJson: json, updatedAt: now)
            }
        }
        for (sid, cfg) in config.sessionInferenceConfigs {
            if let json = try? Self.jsonString(cfg) {
                upsertSessionInferenceConfigRow(sessionId: sid, configJson: json, updatedAt: now)
            }
        }
        // Skipped entirely when the guard above kept the existing rows —
        // re-inserting an empty list would be a no-op, but stepping over it
        // keeps the "preserve" branch obviously side-effect-free.
        if !preserveAgentLoop {
            for (idx, eid) in config.agentLoopModelEntryIds.enumerated() {
                insertAgentLoopIdRow(kind: "entry", targetId: eid, sortOrder: idx)
            }
        }

        Self.exec(db: db, "COMMIT")
        let c = counts()
        logger.info("[v3] bulkReplace done: instances=\(c.instances) entries=\(c.entries)")
    }

    /// Build a `ProviderConfig` value from the current DB contents.
    /// Used by ProviderConfigStore (S3) to (a) hydrate its in-memory
    /// cache after launch and (b) re-serialize provider-config.json as
    /// the downgrade safety mirror after every mutate.
    func dumpProviderConfig() -> ProviderConfig {
        let instanceRows = loadAllInstanceRows()
        let entryRows = loadAllEntryRows()

        var instances: [ProviderInstance] = []
        for row in instanceRows {
            guard let id = row["id"] as? String,
                  let label = row["label"] as? String,
                  let typeRaw = row["provider_type"] as? String else {
                // Missing the absolute primary keys (id/label/type string) —
                // an unwritable row, nothing we can salvage. Still log it so a
                // disappearance is never silent.
                logger.error("[v3] dumpProviderConfig: instance row missing id/label/provider_type — skipping (id=\((row["id"] as? String)?.prefix(8) ?? "nil"))")
                continue
            }
            // [T-icloud-provider-sync-consistency] If the provider_type string
            // is from a NEWER build this enum can't decode, do NOT drop the
            // whole instance (that's how forward-incompatible data silently
            // vanishes and — combined with sync — propagates a delete). Keep
            // the row with a best-effort fallback type so it survives the
            // round-trip; the newer build still owns the authoritative copy.
            let parsedType = ProviderType(rawValue: typeRaw)
            let providerType: ProviderType = parsedType ?? {
                logger.error("[v3] dumpProviderConfig: instance \(id.prefix(8)) has unknown provider_type='\(typeRaw)' — marking .unsupported (raw preserved) to avoid data loss")
                return .unsupported
            }()
            // Preserve the original raw type string so a re-save round-trips it
            // unchanged instead of overwriting with the sentinel.
            let unknownTypeRaw: String? = (parsedType == nil) ? typeRaw : nil
            let credentialType: ProviderCredential = {
                if let s = row["credential_type"] as? String,
                   let c = ProviderCredential(rawValue: s) {
                    return c
                }
                return .apiKey
            }()
            let imageMode: ImageEndpointMode = {
                if let s = row["image_endpoint_mode"] as? String,
                   let m = ImageEndpointMode(rawValue: s) {
                    return m
                }
                return .auto
            }()
            let imageResolved: ImageEndpointMode? = {
                if let s = row["image_endpoint_resolved"] as? String {
                    return ImageEndpointMode(rawValue: s)
                }
                return nil
            }()
            let inst = ProviderInstance(
                id: id,
                label: label,
                providerType: providerType,
                credentialType: credentialType,
                isEnabled: (row["is_enabled"] as? Bool) ?? true,
                createdAt: Date(timeIntervalSince1970: (row["created_at"] as? Double) ?? 0),
                customBaseURL: row["custom_base_url"] as? String,
                appendV1Suffix: (row["append_v1_suffix"] as? Bool) ?? true,
                imageEndpointMode: imageMode,
                imageEndpointResolved: imageResolved,
                customUserAgent: row["custom_user_agent"] as? String,
                azureMode: (row["azure_mode"] as? Bool) ?? false,
                unknownProviderTypeRaw: unknownTypeRaw
            )
            instances.append(inst)
        }

        var entries: [ModelEntry] = []
        let decoder = JSONDecoder()
        for row in entryRows {
            guard let id = row["id"] as? String,
                  let instanceId = row["provider_instance_id"] as? String,
                  let baseJSON = row["base_model_json"] as? String,
                  let baseData = baseJSON.data(using: .utf8),
                  let baseModel = try? decoder.decode(LLMModel.self, from: baseData) else {
                // [T-icloud-provider-sync-consistency] Never let an
                // unparseable base_model_json silently drop an entry without a
                // trace. The entry stays in the DB (we don't delete it here);
                // it just isn't surfaced this dump. emitV3MarkDirty no longer
                // diff-infers entry deletes, so this does NOT propagate a
                // removal — the row and its cloud record survive.
                logger.error("[v3] dumpProviderConfig: entry \((row["id"] as? String)?.prefix(8) ?? "nil") has unparseable base_model_json — preserved in DB, skipped this dump")
                continue
            }
            var overrides = ModelOverrides()
            if let ovJSON = row["overrides_json"] as? String,
               let ovData = ovJSON.data(using: .utf8),
               let ov = try? decoder.decode(ModelOverrides.self, from: ovData) {
                overrides = ov
            }
            let userModAt: Date? = {
                if let d = row["user_modified_at"] as? Double { return Date(timeIntervalSince1970: d) }
                return nil
            }()
            let entry = ModelEntry(
                uuid: id,
                providerInstanceId: instanceId,
                model: baseModel,
                overrides: overrides,
                isCustom: (row["is_custom"] as? Bool) ?? false,
                isHidden: (row["is_hidden"] as? Bool) ?? false,
                userModifiedAt: userModAt
            )
            entries.append(entry)
        }

        // Local-only fields.
        let defaultPrimary = localKV("defaultPrimaryEntryId")
        let defaultSub = localKV("defaultSubEntryId")
        let bindings = loadAllSessionBindings()
        let inferCfgs = loadAllSessionInferenceConfigs()
        // [T-icloud-agentloop-wipe] nil means the READ failed, not "empty".
        // dumpProviderConfig has no in-memory state to fall back to, so it still
        // yields `[]` — but it records the failure on `agentLoopReadFailed` so
        // the condition is observable (and logged by loadAgentLoopIds) rather
        // than silently indistinguishable from a genuinely empty selection.
        //
        // The actual protection against the wipe lives in bulkReplace's
        // `preserveLocalOnlyStateIfEmpty` guard, which refuses to delete
        // non-empty on-disk rows for an empty INBOUND config regardless of why
        // the list came back empty.
        let agentLoopEntriesRead = loadAgentLoopIds(kind: "entry")
        agentLoopReadFailed = (agentLoopEntriesRead == nil)
        let agentLoopEntries = agentLoopEntriesRead ?? []
        let visionEntry = localKV("visionEntryId")

        return ProviderConfig(
            instances: instances,
            modelEntries: entries,
            defaultPrimaryEntryId: defaultPrimary,
            defaultSubEntryId: defaultSub,
            sessionBindings: bindings,
            agentLoopModelEntryIds: agentLoopEntries,
            visionEntryId: visionEntry,
            sessionInferenceConfigs: inferCfgs
        )
    }

    /// One-shot migration from `provider-config.json` into DB. Idempotent
    /// (gated by a UserDefaults flag — caller checks it before invoking).
    /// Called by `ProviderConfigStore` in S3 on first launch of a v3 build.
    func migrateFromLegacyJSON(at jsonURL: URL) -> Bool {
        guard let data = try? Data(contentsOf: jsonURL),
              let config = try? JSONDecoder().decode(ProviderConfig.self, from: data) else {
            logger.warning("[v3] migrateFromLegacyJSON: failed to read/decode \(jsonURL.path)")
            return false
        }
        logger.info("[v3] migrateFromLegacyJSON: ingesting \(config.instances.count) instances / \(config.modelEntries.count) entries")
        bulkReplace(from: config)
        return true
    }

    // MARK: - Per-record API (used by V3 hydrator inbound merges in S5)

    /// Fetch a single instance row. Returns nil if id not present. Used by
    /// the V3 sync builder to package an outbound record.
    func instanceRow(id: String) -> [String: Any]? {
        return loadAllInstanceRows().first { ($0["id"] as? String) == id }
    }

    func entryRow(id: String) -> [String: Any]? {
        return loadAllEntryRows().first { ($0["id"] as? String) == id }
    }


    /// LWW-guarded upsert from an inbound V3 SyncedProviderInstanceV3.
    /// Returns true if applied, false if skipped (local row has newer
    /// updated_at). Used by mergeProviderInstanceV3 hydrator inbound.
    func upsertInstanceFromInbound(
        id: String, label: String, providerType: String,
        credentialType: String?, customBaseURL: String?, appendV1Suffix: Bool,
        imageEndpointMode: String?, imageEndpointResolved: String?,
        isEnabled: Bool, sortOrder: Int,
        secretBlob: String?, secretKind: String?, secretUpdatedAt: Double?,
        createdAt: Double, updatedAt: Double, extrasJson: String?,
        customUserAgent: String?,
        azureMode: Bool = false
    ) -> Bool {
        guard let db else { return false }
        // LWW: skip if local row has updated_at >= incoming.
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT updated_at FROM provider_instances WHERE id = ?", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
            if sqlite3_step(stmt) == SQLITE_ROW {
                let localTs = sqlite3_column_double(stmt, 0)
                sqlite3_finalize(stmt)
                if localTs >= updatedAt {
                    return false
                }
            } else {
                sqlite3_finalize(stmt)
            }
        }
        upsertInstanceRow(
            id: id, label: label, providerType: providerType,
            credentialType: credentialType, customBaseURL: customBaseURL,
            appendV1Suffix: appendV1Suffix,
            imageEndpointMode: imageEndpointMode, imageEndpointResolved: imageEndpointResolved,
            isEnabled: isEnabled, sortOrder: sortOrder,
            secretBlob: secretBlob, secretKind: secretKind, secretUpdatedAt: secretUpdatedAt,
            createdAt: createdAt, updatedAt: updatedAt, extrasJson: extrasJson,
            customUserAgent: customUserAgent,
            azureMode: azureMode
        )
        return true
    }

    func upsertEntryFromInbound(
        id: String, providerInstanceId: String,
        baseModelJson: String, overridesJson: String?,
        isCustom: Bool, isHidden: Bool, userModifiedAt: Double?,
        sortOrder: Int, updatedAt: Double, extrasJson: String?
    ) -> Bool {
        guard let db else { return false }
        var localTs: Double?
        var localUserModifiedAt: Double?
        var localIsHidden = false
        var localOverridesJson: String?
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT updated_at, user_modified_at, is_hidden, overrides_json FROM provider_model_entries WHERE id = ?", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
            if sqlite3_step(stmt) == SQLITE_ROW {
                localTs = sqlite3_column_double(stmt, 0)
                if sqlite3_column_type(stmt, 1) != SQLITE_NULL {
                    localUserModifiedAt = sqlite3_column_double(stmt, 1)
                }
                localIsHidden = sqlite3_column_int(stmt, 2) != 0
                if sqlite3_column_type(stmt, 3) != SQLITE_NULL {
                    localOverridesJson = Self.text(stmt, 3)
                }
            }
        }
        sqlite3_finalize(stmt)
        if let localTs, localTs >= updatedAt { return false }

        // [T-ios-hidden-models-restored] Overlay guard — mirror the V2 merge's
        // userModifiedAt-aware conflict resolution (CloudSyncEngine
        // mergeProviderConfig) that this V3 per-record path was missing.
        //
        // The row-level updated_at LWW above is blind to WHO made the change:
        // bulkReplace stamps updated_at = userModifiedAt ?? now, so a peer
        // device's never-touched entry re-stamps to "now" on every save and
        // perpetually looks fresher than a locally-hidden entry whose
        // updated_at is frozen at the hide time. After an app update changes
        // model metadata, the peer marks ALL its entries dirty and the inbound
        // batch stomped every local isHidden back to false — the "100+ hidden
        // models all restored" report.
        //
        // Rule: the USER-INTENT overlay (isHidden / overrides / userModifiedAt)
        // only moves forward — a remote with no userModifiedAt (never edited
        // there) or an older stamp keeps the local overlay; the remote's
        // API-truth fields (baseModelJson etc.) still apply via updated_at LWW.
        var effIsHidden = isHidden
        var effOverridesJson = overridesJson
        var effUserModifiedAt = userModifiedAt
        if let localUM = localUserModifiedAt, (userModifiedAt ?? 0) < localUM {
            effIsHidden = localIsHidden
            effOverridesJson = localOverridesJson
            effUserModifiedAt = localUM
        }

        upsertEntryRow(
            id: id, providerInstanceId: providerInstanceId,
            baseModelJson: baseModelJson, overridesJson: effOverridesJson,
            isCustom: isCustom, isHidden: effIsHidden,
            userModifiedAt: effUserModifiedAt,
            sortOrder: sortOrder, updatedAt: updatedAt, extrasJson: extrasJson
        )
        return true
    }

    /// Delete a row by id. Used by V3 deletionApplier paths. Cascading FK
    /// on provider_model_entries.provider_instance_id removes dependent
    /// entries when an instance is deleted.
    func deleteInstanceRow(id: String) {
        guard let db else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "DELETE FROM provider_instances WHERE id = ?", -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
        sqlite3_step(stmt)
    }

    func deleteEntryRow(id: String) {
        guard let db else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "DELETE FROM provider_model_entries WHERE id = ?", -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
        sqlite3_step(stmt)
    }

    // MARK: - Per-table upsert helpers (private; used by bulkReplace + S3 mutates)

    private func upsertInstanceRow(
        id: String, label: String, providerType: String,
        credentialType: String?, customBaseURL: String?, appendV1Suffix: Bool,
        imageEndpointMode: String?, imageEndpointResolved: String?,
        isEnabled: Bool, sortOrder: Int,
        secretBlob: String?, secretKind: String?, secretUpdatedAt: Double?,
        createdAt: Double, updatedAt: Double, extrasJson: String?,
        customUserAgent: String?,
        azureMode: Bool = false
    ) {
        guard let db else { return }
        let sql = """
            INSERT OR REPLACE INTO provider_instances
            (id, label, provider_type, credential_type, custom_base_url,
             append_v1_suffix, image_endpoint_mode, image_endpoint_resolved,
             is_enabled, sort_order, secret_blob, secret_kind, secret_updated_at,
             created_at, updated_at, extras_json, custom_user_agent, azure_mode)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, label, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, providerType, -1, Self.SQLITE_TRANSIENT)
        Self.bindOpt(stmt, 4, credentialType)
        Self.bindOpt(stmt, 5, customBaseURL)
        sqlite3_bind_int(stmt, 6, appendV1Suffix ? 1 : 0)
        Self.bindOpt(stmt, 7, imageEndpointMode)
        Self.bindOpt(stmt, 8, imageEndpointResolved)
        sqlite3_bind_int(stmt, 9, isEnabled ? 1 : 0)
        sqlite3_bind_int(stmt, 10, Int32(sortOrder))
        Self.bindOpt(stmt, 11, secretBlob)
        Self.bindOpt(stmt, 12, secretKind)
        Self.bindOptDouble(stmt, 13, secretUpdatedAt)
        sqlite3_bind_double(stmt, 14, createdAt)
        sqlite3_bind_double(stmt, 15, updatedAt)
        Self.bindOpt(stmt, 16, extrasJson)
        Self.bindOpt(stmt, 17, customUserAgent)
        sqlite3_bind_int(stmt, 18, azureMode ? 1 : 0)
        sqlite3_step(stmt)
    }

    private func upsertEntryRow(
        id: String, providerInstanceId: String,
        baseModelJson: String, overridesJson: String?,
        isCustom: Bool, isHidden: Bool, userModifiedAt: Double?,
        sortOrder: Int, updatedAt: Double, extrasJson: String?
    ) {
        guard let db else { return }
        let sql = """
            INSERT OR REPLACE INTO provider_model_entries
            (id, provider_instance_id, base_model_json, overrides_json,
             is_custom, is_hidden, user_modified_at, sort_order, updated_at, extras_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, providerInstanceId, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, baseModelJson, -1, Self.SQLITE_TRANSIENT)
        Self.bindOpt(stmt, 4, overridesJson)
        sqlite3_bind_int(stmt, 5, isCustom ? 1 : 0)
        sqlite3_bind_int(stmt, 6, isHidden ? 1 : 0)
        Self.bindOptDouble(stmt, 7, userModifiedAt)
        sqlite3_bind_int(stmt, 8, Int32(sortOrder))
        sqlite3_bind_double(stmt, 9, updatedAt)
        Self.bindOpt(stmt, 10, extrasJson)
        sqlite3_step(stmt)
    }

    private func setLocalKVRow(_ key: String, value: String) {
        guard let db else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO provider_local_kv (key, value) VALUES (?, ?)", -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, key, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, value, -1, Self.SQLITE_TRANSIENT)
        sqlite3_step(stmt)
    }

    /// [T-provider-entry-composite-key] Persist the legacyUuid→compositeKey map
    /// (JSON) into provider_local_kv so deferred normalization survives restarts.
    func setLegacyUuidMapKV(_ json: String) {
        setLocalKVRow("legacyUuidMap", value: json)
    }

    private func upsertSessionBindingRow(sessionId: String, bindingJson: String, updatedAt: Double) {
        guard let db else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "INSERT OR REPLACE INTO provider_session_bindings (session_id, binding_json, updated_at) VALUES (?, ?, ?)"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, sessionId, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, bindingJson, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 3, updatedAt)
        sqlite3_step(stmt)
    }

    private func upsertSessionInferenceConfigRow(sessionId: String, configJson: String, updatedAt: Double) {
        guard let db else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "INSERT OR REPLACE INTO provider_session_inference_configs (session_id, config_json, updated_at) VALUES (?, ?, ?)"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, sessionId, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, configJson, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 3, updatedAt)
        sqlite3_step(stmt)
    }

    private func insertAgentLoopIdRow(kind: String, targetId: String, sortOrder: Int) {
        guard let db else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "INSERT OR REPLACE INTO provider_agent_loop_ids (kind, target_id, sort_order) VALUES (?, ?, ?)"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, kind, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, targetId, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 3, Int32(sortOrder))
        sqlite3_step(stmt)
    }

    private func loadAllSessionBindings() -> [String: SessionModelBinding] {
        guard let db else { return [:] }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT session_id, binding_json FROM provider_session_bindings", -1, &stmt, nil) == SQLITE_OK else { return [:] }
        var result: [String: SessionModelBinding] = [:]
        let decoder = JSONDecoder()
        while sqlite3_step(stmt) == SQLITE_ROW {
            let sid = Self.text(stmt, 0)
            let json = Self.text(stmt, 1)
            if let data = json.data(using: .utf8),
               let binding = try? decoder.decode(SessionModelBinding.self, from: data) {
                result[sid] = binding
            }
        }
        return result
    }

    private func loadAllSessionInferenceConfigs() -> [String: SessionInferenceConfig] {
        guard let db else { return [:] }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT session_id, config_json FROM provider_session_inference_configs", -1, &stmt, nil) == SQLITE_OK else { return [:] }
        var result: [String: SessionInferenceConfig] = [:]
        let decoder = JSONDecoder()
        while sqlite3_step(stmt) == SQLITE_ROW {
            let sid = Self.text(stmt, 0)
            let json = Self.text(stmt, 1)
            if let data = json.data(using: .utf8),
               let cfg = try? decoder.decode(SessionInferenceConfig.self, from: data) {
                result[sid] = cfg
            }
        }
        return result
    }

    /// [T-icloud-agentloop-wipe] Row count of the local-only agent-loop table.
    /// Returns 0 when the table is missing or unreadable — callers use this
    /// only to decide whether an empty inbound list would DESTROY something, so
    /// failing to 0 is the safe direction (it just skips the preserve guard and
    /// behaves as before).
    private func agentLoopRowCount() -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM provider_agent_loop_ids", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
    }

    /// [T-icloud-agentloop-wipe] Idempotent creation backstop.
    ///
    /// `provider_agent_loop_ids` was only ever created inside the `if current < 1`
    /// migration block, with no `ensure…` counterpart — the exact shape of the
    /// documented add-column trap in this file, where a table that exists only
    /// in a version-gated branch goes missing on a DB that skipped that branch
    /// and every read/write against it then fails silently. Called on open so
    /// the table is guaranteed present regardless of migration history.
    static func ensureAgentLoopTable(db: OpaquePointer) {
        exec(db: db, """
            CREATE TABLE IF NOT EXISTS provider_agent_loop_ids (
                kind       TEXT NOT NULL,
                target_id  TEXT NOT NULL,
                sort_order INTEGER NOT NULL,
                PRIMARY KEY (kind, target_id)
            )
        """)
    }

    /// [T-thinking-rules-phase2] User-authored thinking rules, one row per rule.
    ///
    /// A SEPARATE TABLE rather than a column on `provider_instances`, for three reasons:
    ///   1. It is a one-to-many relation with an explicit order — exactly what the other
    ///      ordered local-only state (`provider_agent_loop_ids`) already models this way.
    ///   2. `bulkReplace` DELETEs the seven config tables and rewrites them from an
    ///      inbound sync payload. This table is deliberately NOT in that list, so a
    ///      provider-config sync from another device cannot wipe rules the peer's build
    ///      does not know about — the failure mode that erased agent-loop selections in
    ///      Psyche#98 and cost days to characterise.
    ///   3. Adding a column would have to be written into BOTH the `CREATE TABLE` DDL and
    ///      an idempotent ensure*, and forgetting either half is precisely how
    ///      `custom_user_agent` made every provider vanish. A new table has one
    ///      creation site and no such asymmetry.
    ///
    /// Called unconditionally on every open, BEFORE the version-gated early return, for
    /// the same reason the three ensures above it are: a DB already at the current
    /// user_version would otherwise skip creation entirely and every read/write against
    /// this table would fail silently.
    ///
    /// `wire_format_json` stores the encoded `ThinkingWireFormat`; keeping it as JSON
    /// rather than exploding it into typed columns means adding a wire-format case later
    /// is a pure code change with no migration.
    static func ensureThinkingRulesTable(db: OpaquePointer) {
        exec(db: db, """
            CREATE TABLE IF NOT EXISTS provider_thinking_rules (
                id                TEXT PRIMARY KEY,
                instance_id       TEXT NOT NULL,
                sort_order        INTEGER NOT NULL,
                scope_kind        TEXT NOT NULL,
                scope_pattern     TEXT,
                wire_format_json  TEXT NOT NULL,
                echo_field        TEXT,
                echo_timing       TEXT,
                label             TEXT NOT NULL DEFAULT '',
                is_builtin        INTEGER NOT NULL DEFAULT 0,
                created_at        REAL NOT NULL DEFAULT 0,
                updated_at        REAL NOT NULL DEFAULT 0
            )
        """)
        // Ordered reads are the hot path (every request resolves rules for one instance).
        exec(db: db, """
            CREATE INDEX IF NOT EXISTS idx_thinking_rules_instance
            ON provider_thinking_rules (instance_id, sort_order)
        """)
    }

    /// [T-icloud-agentloop-wipe] Returns nil when the READ ITSELF failed, and
    /// `[]` only for a successful scan that found no rows.
    ///
    /// This distinction is load-bearing. `provider_agent_loop_ids` is local-only
    /// state, but every inbound V3 provider record triggers a whole-config
    /// replace (`dumpProviderConfig` → `applyMergedConfigFromSync` →
    /// `bulkReplace`), and `bulkReplace` DELETEs this table before rewriting it
    /// from `config.agentLoopModelEntryIds`. When this function swallowed a
    /// prepare failure as `[]`, that empty list round-tripped into the DELETE
    /// and silently erased the user's agent-loop selection — indistinguishable
    /// from "the user really had none". Callers now preserve their in-memory
    /// state on nil instead. (Psyche#98 defect 2.)
    private func loadAgentLoopIds(kind: String) -> [String]? {
        guard let db else {
            logger.error("[AgentLoopIds] read FAILED (db not open) kind=\(kind) — preserving in-memory state")
            return nil
        }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT target_id FROM provider_agent_loop_ids WHERE kind = ? ORDER BY sort_order ASC", -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.error("[AgentLoopIds] read FAILED (prepare) kind=\(kind) err=\(msg) — preserving in-memory state")
            return nil
        }
        sqlite3_bind_text(stmt, 1, kind, -1, Self.SQLITE_TRANSIENT)
        var result: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(Self.text(stmt, 0))
        }
        return result
    }

    // MARK: - Bind helpers

    private static func bindOpt(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String?) {
        if let v = value {
            sqlite3_bind_text(stmt, idx, v, -1, Self.SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, idx)
        }
    }

    private static func bindOptInt(_ stmt: OpaquePointer?, _ idx: Int32, _ value: Int?) {
        if let v = value {
            sqlite3_bind_int64(stmt, idx, Int64(v))
        } else {
            sqlite3_bind_null(stmt, idx)
        }
    }

    private static func bindOptDouble(_ stmt: OpaquePointer?, _ idx: Int32, _ value: Double?) {
        if let v = value {
            sqlite3_bind_double(stmt, idx, v)
        } else {
            sqlite3_bind_null(stmt, idx)
        }
    }

    private static func jsonString<T: Encodable>(_ value: T) throws -> String {
        let data = try JSONEncoder().encode(value)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    /// Convenience: counts across the four sync-domain tables. Helpful for
    /// debug RPC + post-migration sanity checks.
    func counts() -> (instances: Int, entries: Int) {
        guard let db else { return (0, 0) }
        func one(_ sql: String) -> Int {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int(stmt, 0))
        }
        return (
            one("SELECT COUNT(*) FROM provider_instances"),
            one("SELECT COUNT(*) FROM provider_model_entries")
        )
    }

    // MARK: - Helpers

    static let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func text(_ stmt: OpaquePointer?, _ col: Int32) -> String {
        guard let cString = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: cString)
    }

    private static func optText(_ stmt: OpaquePointer?, _ col: Int32) -> String? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL,
              let cString = sqlite3_column_text(stmt, col) else { return nil }
        let s = String(cString: cString)
        return s.isEmpty ? nil : s
    }

    private static func optInt(_ stmt: OpaquePointer?, _ col: Int32) -> Int? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, col))
    }

    private static func optDouble(_ stmt: OpaquePointer?, _ col: Int32) -> Double? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, col)
    }
}

enum ProviderConfigDBError: Error {
    case openFailed(path: String, code: Int32)
    case migrationFailed(code: Int32)
}
