import Foundation
import SQLite3

private let logger = AppLogger(category: "ProviderConfigDB")

/// SQLite-backed persistence for ProviderConfig (v3 sync architecture).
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

    static let schemaVersion: Int32 = 2

    private let dbURL: URL
    var db: OpaquePointer?

    /// Set by the most recent `dumpProviderConfig()` when the local-only agent-loop table could not be
    /// READ.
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

    /// Applies any pending schema migrations up to `schemaVersion`.
    private static func runMigrations(db: OpaquePointer) throws {
        var current: Int32 = 0
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil) == SQLITE_OK,
           sqlite3_step(stmt) == SQLITE_ROW {
            current = sqlite3_column_int(stmt, 0)
        }
        sqlite3_finalize(stmt)

        Self.ensureInstanceCustomUAColumn(db: db)
        Self.ensureGroupTombstoneColumns(db: db)
        Self.ensureAgentLoopTable(db: db)
        Self.ensureThinkingRulesTable(db: db)

        if current >= schemaVersion {
            logger.info("[v3] schema up-to-date at version \(current)")
            return
        }

        logger.info("[v3] migrating schema \(current) → \(schemaVersion)")
        exec(db: db, "BEGIN IMMEDIATE")

        if current < 1 {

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

            exec(db: db, """
                CREATE TABLE provider_model_groups (
                    id                       TEXT PRIMARY KEY,
                    name                     TEXT NOT NULL,
                    strategy                 TEXT NOT NULL,
                    fallback_strategy        TEXT NOT NULL,
                    default_thinking_level   TEXT,
                    context_limit_tokens     INTEGER,
                    context_limit_remembered INTEGER,
                    member_entry_ids_json    TEXT NOT NULL,
                    sort_order               INTEGER NOT NULL DEFAULT 0,
                    updated_at               REAL NOT NULL,
                    extras_json              TEXT
                )
            """)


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

            exec(db: db, """
                CREATE TABLE provider_agent_loop_ids (
                    kind       TEXT NOT NULL,
                    target_id  TEXT NOT NULL,
                    sort_order INTEGER NOT NULL,
                    PRIMARY KEY (kind, target_id)
                )
            """)
        }

        if current < 2 {
        }

        exec(db: db, "PRAGMA user_version = \(schemaVersion)")
        exec(db: db, "COMMIT")
        logger.info("[v3] schema migration complete")

    }

    /// Add `custom_user_agent` to provider_instances if absent.
    private static func ensureInstanceCustomUAColumn(db: OpaquePointer) {
        var existing = Set<String>()
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(provider_instances)", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 1) { existing.insert(String(cString: c)) }
            }
        }
        sqlite3_finalize(stmt)
        guard !existing.isEmpty else { return }
        if !existing.contains("custom_user_agent") {
            exec(db: db, "ALTER TABLE provider_instances ADD COLUMN custom_user_agent TEXT")
            logger.info("[v3] schema repair: added missing column custom_user_agent")
        }
        if !existing.contains("azure_mode") {
            exec(db: db, "ALTER TABLE provider_instances ADD COLUMN azure_mode INTEGER NOT NULL DEFAULT 0")
            logger.info("[v3] schema repair: added missing column azure_mode")
        }
    }

    /// Add `removed_members_json` / `added_members_json` to provider_model_groups if absent.
    private static func ensureGroupTombstoneColumns(db: OpaquePointer) {
        var existing = Set<String>()
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(provider_model_groups)", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 1) { existing.insert(String(cString: c)) }
            }
        }
        sqlite3_finalize(stmt)
        if !existing.contains("removed_members_json") {
            exec(db: db, "ALTER TABLE provider_model_groups ADD COLUMN removed_members_json TEXT NOT NULL DEFAULT '{}'")
            logger.info("[v3] schema repair: added missing column removed_members_json")
        }
        if !existing.contains("added_members_json") {
            exec(db: db, "ALTER TABLE provider_model_groups ADD COLUMN added_members_json TEXT NOT NULL DEFAULT '{}'")
            logger.info("[v3] schema repair: added missing column added_members_json")
        }
    }

    // MARK: - Member-timestamp map JSON codec

    static func decodeMemberTimestamps(_ json: String?) -> [String: Date] {
        guard let json, !json.isEmpty, json != "{}",
              let data = json.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Double]
        else { return [:] }
        var out: [String: Date] = [:]
        for (k, v) in raw { out[k] = Date(timeIntervalSince1970: v) }
        return out
    }

    static func encodeMemberTimestamps(_ map: [String: Date]) -> String {
        guard !map.isEmpty else { return "{}" }
        var raw: [String: Double] = [:]
        for (k, v) in map { raw[k] = v.timeIntervalSince1970 }
        guard let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8)
        else { return "{}" }
        return s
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

    /// Whether the DB has been populated.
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

    /// Fetch every row in `provider_instances` ordered by `sort_order`, returning the raw SQL row dicts.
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

    func loadAllGroupRows() -> [[String: Any]] {
        guard let db else { return [] }
        Self.ensureGroupTombstoneColumns(db: db)

        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
            SELECT id, name, strategy, fallback_strategy, default_thinking_level,
                   context_limit_tokens, context_limit_remembered, member_entry_ids_json,
                   sort_order, updated_at, extras_json,
                   COALESCE(removed_members_json,'{}'), COALESCE(added_members_json,'{}')
            FROM provider_model_groups
            ORDER BY sort_order ASC
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            logger.error("[v3] loadAllGroupRows: full SELECT failed to prepare — falling back to core columns to avoid dropping groups")
            return loadAllGroupRowsCore()
        }
        var rows: [[String: Any]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append([
                "id": Self.text(stmt, 0),
                "name": Self.text(stmt, 1),
                "strategy": Self.text(stmt, 2),
                "fallback_strategy": Self.text(stmt, 3),
                "default_thinking_level": Self.optText(stmt, 4) as Any,
                "context_limit_tokens": Self.optInt(stmt, 5) as Any,
                "context_limit_remembered": Self.optInt(stmt, 6) as Any,
                "member_entry_ids_json": Self.text(stmt, 7),
                "sort_order": Int(sqlite3_column_int(stmt, 8)),
                "updated_at": sqlite3_column_double(stmt, 9),
                "extras_json": Self.optText(stmt, 10) as Any,
                "removed_members_json": Self.text(stmt, 11),
                "added_members_json": Self.text(stmt, 12),
            ])
        }
        return rows
    }

    /// Minimal group read using only columns present since schema v1.
    private func loadAllGroupRowsCore() -> [[String: Any]] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
            SELECT id, name, strategy, fallback_strategy, default_thinking_level,
                   context_limit_tokens, context_limit_remembered, member_entry_ids_json,
                   sort_order, updated_at, extras_json
            FROM provider_model_groups
            ORDER BY sort_order ASC
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        var rows: [[String: Any]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append([
                "id": Self.text(stmt, 0),
                "name": Self.text(stmt, 1),
                "strategy": Self.text(stmt, 2),
                "fallback_strategy": Self.text(stmt, 3),
                "default_thinking_level": Self.optText(stmt, 4) as Any,
                "context_limit_tokens": Self.optInt(stmt, 5) as Any,
                "context_limit_remembered": Self.optInt(stmt, 6) as Any,
                "member_entry_ids_json": Self.text(stmt, 7),
                "sort_order": Int(sqlite3_column_int(stmt, 8)),
                "updated_at": sqlite3_column_double(stmt, 9),
                "extras_json": Self.optText(stmt, 10) as Any,
                "removed_members_json": "{}",
                "added_members_json": "{}",
            ])
        }
        return rows
    }

    /// Returns the value previously set via `setLocalKV` for the given key, or nil if no row exists.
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

    /// Bulk-replace the entire sync-domain content of the DB from a `ProviderConfig` value.
    func bulkReplace(from config: ProviderConfig, preserveLocalOnlyStateIfEmpty: Bool = false) {
        guard let db else { return }
        let now = Date().timeIntervalSince1970

        Self.exec(db: db, "BEGIN IMMEDIATE")
        let storedInst = Dictionary(uniqueKeysWithValues: loadAllInstanceRows().compactMap { r in (r["id"] as? String).map { ($0, r) } })
        let storedEntry = Dictionary(uniqueKeysWithValues: loadAllEntryRows().compactMap { r in (r["id"] as? String).map { ($0, r) } })
        let storedGroup = Dictionary(uniqueKeysWithValues: loadAllGroupRows().compactMap { r in (r["id"] as? String).map { ($0, r) } })
        var instChanged = 0, entryChanged = 0, groupChanged = 0
        var groupRewriteNotes: [String] = []

        Self.exec(db: db, "DELETE FROM provider_local_kv")
        Self.exec(db: db, "DELETE FROM provider_session_bindings")
        Self.exec(db: db, "DELETE FROM provider_session_inference_configs")
        let incomingAgentLoop = config.agentLoopModelEntryIds.count + config.agentLoopGroupIds.count
        let existingAgentLoop = preserveLocalOnlyStateIfEmpty ? agentLoopRowCount() : 0
        let preserveAgentLoop = preserveLocalOnlyStateIfEmpty && incomingAgentLoop == 0 && existingAgentLoop > 0
        if preserveAgentLoop {
            logger.warning("[v3] bulkReplace PRESERVING agent-loop ids: incoming=0 existing=\(existingAgentLoop) — refusing to erase the user's selection (Psyche#98 defect 2)")
        } else {
            Self.exec(db: db, "DELETE FROM provider_agent_loop_ids")
        }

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
                continue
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

        for (idx, group) in config.modelGroups.enumerated() {
            let memberJSON = (try? Self.jsonString(group.memberEntryIds)) ?? "[]"
            let removedJSON = Self.encodeMemberTimestamps(group.removedMembers)
            let addedJSON = Self.encodeMemberTimestamps(group.addedMembers)
            if let r = storedGroup[group.id],
               (r["name"] as? String) == group.name,
               (r["strategy"] as? String) == group.strategy.rawValue,
               (r["fallback_strategy"] as? String) == group.fallbackStrategy.rawValue,
               (r["default_thinking_level"] as? String) == group.defaultThinkingLevel?.rawValue,
               (r["context_limit_tokens"] as? Int) == group.contextLimitTokens,
               (r["context_limit_remembered"] as? Int) == group.lastContextLimitTokens,
               (r["member_entry_ids_json"] as? String) == memberJSON,
               (r["sort_order"] as? Int) == idx,
               ((r["removed_members_json"] as? String) ?? "{}") == removedJSON,
               ((r["added_members_json"] as? String) ?? "{}") == addedJSON {
                continue
            }
            groupChanged += 1
            if let stored = storedGroup[group.id] {
                groupRewriteNotes.append(Self.groupRewriteNote(
                    stored: stored, group: group, sortOrder: idx, memberJSON: memberJSON,
                    removedJSON: removedJSON, addedJSON: addedJSON, now: now))
            }
            upsertGroupRow(
                id: group.id,
                name: group.name,
                strategy: group.strategy.rawValue,
                fallbackStrategy: group.fallbackStrategy.rawValue,
                defaultThinkingLevel: group.defaultThinkingLevel?.rawValue,
                contextLimitTokens: group.contextLimitTokens,
                contextLimitRemembered: group.lastContextLimitTokens,
                memberEntryIdsJson: memberJSON,
                sortOrder: idx,
                updatedAt: now,
                extrasJson: storedGroup[group.id]?["extras_json"] as? String,
                removedMembersJson: removedJSON,
                addedMembersJson: addedJSON
            )
        }
        let keepGroup = Set(config.modelGroups.map(\.id))
        for id in storedGroup.keys where !keepGroup.contains(id) { deleteGroupRow(id: id) }
        logger.info("[v3] bulkReplace row-level: changed inst=\(instChanged) entry=\(entryChanged) group=\(groupChanged) of \(config.instances.count)/\(config.modelEntries.count)/\(config.modelGroups.count)")

        if let v = config.defaultPrimaryGroupId {
            setLocalKVRow("defaultPrimaryGroupId", value: v)
        }
        if let v = config.defaultSubGroupId {
            setLocalKVRow("defaultSubGroupId", value: v)
        }
        if let v = config.voiceInputGroupId {
            setLocalKVRow("voiceInputGroupId", value: v)
        }
        if let v = config.voiceOutputGroupId {
            setLocalKVRow("voiceOutputGroupId", value: v)
        }
        if let v = config.visionGroupId {
            setLocalKVRow("visionGroupId", value: v)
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
        if !preserveAgentLoop {
            for (idx, eid) in config.agentLoopModelEntryIds.enumerated() {
                insertAgentLoopIdRow(kind: "entry", targetId: eid, sortOrder: idx)
            }
            for (idx, gid) in config.agentLoopGroupIds.enumerated() {
                insertAgentLoopIdRow(kind: "group", targetId: gid, sortOrder: idx)
            }
        }

        Self.exec(db: db, "COMMIT")
        for note in groupRewriteNotes { GroupOrderLog.emit(note) }
        let c = counts()
        logger.info("[v3] bulkReplace done: instances=\(c.instances) entries=\(c.entries) groups=\(c.groups)")
    }

    /// Why `bulkReplace` is about to rewrite an existing group row and stamp it `updated_at = now`: which
    /// of the compared fields differ from the stored row.
    // BEGIN GroupRewriteNote
    static func groupRewriteNote(stored r: [String: Any], group: ModelGroup, sortOrder idx: Int,
                                 memberJSON: String, removedJSON: String, addedJSON: String,
                                 now: Double) -> String {
        var fields: [String] = []
        if (r["name"] as? String) != group.name { fields.append("name") }
        if (r["strategy"] as? String) != group.strategy.rawValue { fields.append("strategy") }
        if (r["fallback_strategy"] as? String) != group.fallbackStrategy.rawValue { fields.append("fallback") }
        if (r["default_thinking_level"] as? String) != group.defaultThinkingLevel?.rawValue { fields.append("thinking") }
        if (r["context_limit_tokens"] as? Int) != group.contextLimitTokens
            || (r["context_limit_remembered"] as? Int) != group.lastContextLimitTokens { fields.append("ctx") }
        let storedMemberJSON = (r["member_entry_ids_json"] as? String) ?? "[]"
        if storedMemberJSON != memberJSON { fields.append("members") }
        let oldSort = r["sort_order"] as? Int
        if oldSort != idx { fields.append("sort_order") }
        if ((r["removed_members_json"] as? String) ?? "{}") != removedJSON { fields.append("removed") }
        if ((r["added_members_json"] as? String) ?? "{}") != addedJSON { fields.append("added") }

        let tag = GroupOrderDiff.groupTag(id: group.id, name: group.name)
        let sort = "sortOrder=\(oldSort.map(String.init) ?? "-")→\(idx)"
        let stamps = "updatedAt=\(GroupOrderLog.stamp(r["updated_at"] as? Double))→\(GroupOrderLog.stamp(now))"
        if fields == ["sort_order"] {
            return "reason=updatedAt-bump-sortorder-only group=\(tag) \(sort) \(stamps) members=\(group.memberEntryIds.count)(unchanged)"
        }
        var text = "reason=updatedAt-bump group=\(tag) fields=[\(fields.joined(separator: ","))] \(sort) \(stamps)"
        if fields.contains("members") {
            let before = (storedMemberJSON.data(using: .utf8)
                .flatMap { try? JSONDecoder().decode([String].self, from: $0) }) ?? []
            let s = GroupOrderDiff.summary(before: before, after: group.memberEntryIds)
            text += " membersChange=\(s.change) before=\(GroupOrderDiff.describe(before)) after=\(GroupOrderDiff.describe(group.memberEntryIds))"
        }
        return text
    }
    // END GroupRewriteNote

    /// Build a `ProviderConfig` value from the current DB contents.
    func dumpProviderConfig() -> ProviderConfig {
        let instanceRows = loadAllInstanceRows()
        let entryRows = loadAllEntryRows()
        let groupRows = loadAllGroupRows()

        var instances: [ProviderInstance] = []
        for row in instanceRows {
            guard let id = row["id"] as? String,
                  let label = row["label"] as? String,
                  let typeRaw = row["provider_type"] as? String else {
                logger.error("[v3] dumpProviderConfig: instance row missing id/label/provider_type — skipping (id=\((row["id"] as? String)?.prefix(8) ?? "nil"))")
                continue
            }
            let parsedType = ProviderType(rawValue: typeRaw)
            let providerType: ProviderType = parsedType ?? {
                logger.error("[v3] dumpProviderConfig: instance \(id.prefix(8)) has unknown provider_type='\(typeRaw)' — marking .unsupported (raw preserved) to avoid data loss")
                return .unsupported
            }()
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

        var groups: [ModelGroup] = []
        for row in groupRows {
            guard let id = row["id"] as? String,
                  let name = row["name"] as? String,
                  let stratRaw = row["strategy"] as? String,
                  let strategy = RoutingStrategy(rawValue: stratRaw),
                  let fbRaw = row["fallback_strategy"] as? String,
                  let fb = FallbackStrategy(rawValue: fbRaw),
                  let memberJSON = row["member_entry_ids_json"] as? String,
                  let memberData = memberJSON.data(using: .utf8),
                  let memberIds = try? decoder.decode([String].self, from: memberData) else { continue }
            let thinkingLevel: ThinkingLevel? = {
                if let s = row["default_thinking_level"] as? String {
                    return ThinkingLevel.decoded(s)
                }
                return nil
            }()
            let group = ModelGroup(
                id: id,
                name: name,
                memberEntryIds: memberIds,
                strategy: strategy,
                fallbackStrategy: fb,
                defaultThinkingLevel: thinkingLevel,
                contextLimitTokens: row["context_limit_tokens"] as? Int,
                lastContextLimitTokens: row["context_limit_remembered"] as? Int,
                addedMembers: Self.decodeMemberTimestamps(row["added_members_json"] as? String),
                removedMembers: Self.decodeMemberTimestamps(row["removed_members_json"] as? String)
            )
            groups.append(group)
        }

        let defaultPrimary = localKV("defaultPrimaryGroupId")
        let defaultSub = localKV("defaultSubGroupId")
        let bindings = loadAllSessionBindings()
        let inferCfgs = loadAllSessionInferenceConfigs()
        let agentLoopEntriesRead = loadAgentLoopIds(kind: "entry")
        let agentLoopGroupsRead = loadAgentLoopIds(kind: "group")
        agentLoopReadFailed = (agentLoopEntriesRead == nil || agentLoopGroupsRead == nil)
        let agentLoopEntries = agentLoopEntriesRead ?? []
        let agentLoopGroups = agentLoopGroupsRead ?? []
        let voiceInputGroup = localKV("voiceInputGroupId")
        let voiceOutputGroup = localKV("voiceOutputGroupId")
        let visionGroup = localKV("visionGroupId")

        return ProviderConfig(
            instances: instances,
            modelEntries: entries,
            modelGroups: groups,
            defaultPrimaryGroupId: defaultPrimary,
            defaultSubGroupId: defaultSub,
            sessionBindings: bindings,
            agentLoopModelEntryIds: agentLoopEntries,
            agentLoopGroupIds: agentLoopGroups,
            voiceInputGroupId: voiceInputGroup,
            voiceOutputGroupId: voiceOutputGroup,
            visionGroupId: visionGroup,
            sessionInferenceConfigs: inferCfgs
        )
    }

    /// One-shot migration from `provider-config.json` into DB.
    func migrateFromLegacyJSON(at jsonURL: URL) -> Bool {
        guard let data = try? Data(contentsOf: jsonURL),
              let config = try? JSONDecoder().decode(ProviderConfig.self, from: data) else {
            logger.warning("[v3] migrateFromLegacyJSON: failed to read/decode \(jsonURL.path)")
            return false
        }
        logger.info("[v3] migrateFromLegacyJSON: ingesting \(config.instances.count) instances / \(config.modelEntries.count) entries / \(config.modelGroups.count) groups")
        bulkReplace(from: config)
        return true
    }

    // MARK: - Per-record API (used by V3 hydrator inbound merges in S5)

    /// Fetch a single instance row.
    func instanceRow(id: String) -> [String: Any]? {
        return loadAllInstanceRows().first { ($0["id"] as? String) == id }
    }

    func entryRow(id: String) -> [String: Any]? {
        return loadAllEntryRows().first { ($0["id"] as? String) == id }
    }

    func groupRow(id: String) -> [String: Any]? {
        return loadAllGroupRows().first { ($0["id"] as? String) == id }
    }

    /// LWW-guarded upsert from an inbound V3 SyncedProviderInstanceV3.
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

    /// Inbound merge for a group record.
    func upsertGroupFromInbound(
        id: String, name: String, strategy: String, fallbackStrategy: String,
        defaultThinkingLevel: String?, contextLimitTokens: Int?,
        contextLimitRemembered: Int?, memberEntryIdsJson: String,
        sortOrder: Int, updatedAt: Double, extrasJson: String?,
        inboundAddedMembers: [String: Date] = [:],
        inboundRemovedMembers: [String: Date] = [:],
        inboundMeta: String = ""
    ) -> Bool {
        guard let db else { return false }

        var localTs: Double? = nil
        var localMemberJSON = "[]"
        var localAdded: [String: Date] = [:]
        var localRemoved: [String: Date] = [:]
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT updated_at, member_entry_ids_json, added_members_json, removed_members_json FROM provider_model_groups WHERE id = ?", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
            if sqlite3_step(stmt) == SQLITE_ROW {
                localTs = sqlite3_column_double(stmt, 0)
                localMemberJSON = Self.text(stmt, 1)
                localAdded = Self.decodeMemberTimestamps(Self.text(stmt, 2))
                localRemoved = Self.decodeMemberTimestamps(Self.text(stmt, 3))
            }
        }
        sqlite3_finalize(stmt)

        let scalarIsNewer = (localTs == nil) || (updatedAt > localTs!)

        let inboundMembers: [String] = {
            guard let d = memberEntryIdsJson.data(using: .utf8),
                  let a = try? JSONDecoder().decode([String].self, from: d) else { return [] }
            return a
        }()
        let localMembers: [String] = {
            guard let d = localMemberJSON.data(using: .utf8),
                  let a = try? JSONDecoder().decode([String].self, from: d) else { return [] }
            return a
        }()

        func backfill(_ members: [String], into map: inout [String: Date]) {
            for m in members where map[m] == nil { map[m] = .distantPast }
        }
        backfill(localMembers, into: &localAdded)

        func mergeMax(_ a: [String: Date], _ b: [String: Date]) -> [String: Date] {
            var out = a
            for (k, v) in b { if let cur = out[k] { out[k] = max(cur, v) } else { out[k] = v } }
            return out
        }
        var inboundAdded = inboundAddedMembers
        backfill(inboundMembers, into: &inboundAdded)
        let addedMerged = mergeMax(localAdded, inboundAdded)
        let removedMerged = mergeMax(localRemoved, inboundRemovedMembers)

        func isPresent(_ m: String) -> Bool {
            let a = addedMerged[m] ?? .distantPast
            let r = removedMerged[m] ?? .distantPast
            return a >= r
        }
        let primaryOrder = scalarIsNewer ? inboundMembers : localMembers
        let secondaryOrder = scalarIsNewer ? localMembers : inboundMembers
        var finalMembers: [String] = []
        var seen = Set<String>()
        for m in primaryOrder where isPresent(m) && !seen.contains(m) { finalMembers.append(m); seen.insert(m) }
        for m in secondaryOrder where isPresent(m) && !seen.contains(m) { finalMembers.append(m); seen.insert(m) }
        for m in addedMerged.keys where isPresent(m) && !seen.contains(m) { finalMembers.append(m); seen.insert(m) }

        let referenced = Set(finalMembers)
        let finalAdded = addedMerged.filter { referenced.contains($0.key) }
        let finalRemoved = removedMerged.filter { !referenced.contains($0.key) }

        let memberChanged = finalMembers != localMembers
            || Self.encodeMemberTimestamps(finalAdded) != Self.encodeMemberTimestamps(localAdded.filter { referenced.contains($0.key) })
            || Self.encodeMemberTimestamps(finalRemoved) != Self.encodeMemberTimestamps(localRemoved.filter { !referenced.contains($0.key) })

        if localTs != nil, finalMembers != localMembers {
            let s = GroupOrderDiff.summary(before: localMembers, after: finalMembers)
            if !s.isUnchanged {
                let tombstoned = localMembers.filter { !isPresent($0) }
                var text = "reason=sync-inbound change=\(s.change) group=\(GroupOrderDiff.groupTag(id: id, name: name))"
                    + " local=\(GroupOrderDiff.describe(localMembers)) inbound=\(GroupOrderDiff.describe(inboundMembers))"
                    + " final=\(GroupOrderDiff.describe(finalMembers)) winner=\(scalarIsNewer ? "inbound" : "local")"
                    + " localUpdatedAt=\(GroupOrderLog.stamp(localTs)) inboundUpdatedAt=\(GroupOrderLog.stamp(updatedAt))"
                    + " scalarIsNewer=\(scalarIsNewer) inboundSortOrder=\(sortOrder)"
                if !s.added.isEmpty { text += " added=\(GroupOrderDiff.describe(s.added)) addedAtTail=\(s.addedOnlyAtTail)" }
                if !s.removed.isEmpty { text += " removed=\(GroupOrderDiff.describe(s.removed))" }
                if !tombstoned.isEmpty { text += " droppedByRemovalTombstone=\(GroupOrderDiff.describe(tombstoned))" }
                if !inboundMeta.isEmpty { text += " \(inboundMeta)" }
                GroupOrderLog.emit(text, warning: s.reordered)
            }
        }

        if !scalarIsNewer && !memberChanged {
            return false  // nothing to do
        }

        var useName = name, useStrategy = strategy, useFallback = fallbackStrategy
        var useThinking = defaultThinkingLevel, useCtx = contextLimitTokens
        var useCtxRem = contextLimitRemembered, useSort = sortOrder
        var useUpdatedAt = updatedAt, useExtras = extrasJson
        if !scalarIsNewer {
            var s2: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT name, strategy, fallback_strategy, default_thinking_level, context_limit_tokens, context_limit_remembered, sort_order, updated_at, extras_json FROM provider_model_groups WHERE id = ?", -1, &s2, nil) == SQLITE_OK {
                sqlite3_bind_text(s2, 1, id, -1, Self.SQLITE_TRANSIENT)
                if sqlite3_step(s2) == SQLITE_ROW {
                    useName = Self.text(s2, 0)
                    useStrategy = Self.text(s2, 1)
                    useFallback = Self.text(s2, 2)
                    useThinking = Self.optText(s2, 3)
                    useCtx = Self.optInt(s2, 4)
                    useCtxRem = Self.optInt(s2, 5)
                    useSort = Int(sqlite3_column_int(s2, 6))
                    useUpdatedAt = sqlite3_column_double(s2, 7)
                    useExtras = Self.optText(s2, 8)
                }
            }
            sqlite3_finalize(s2)
        }

        let finalMemberJSON = (try? Self.jsonString(finalMembers)) ?? "[]"
        upsertGroupRow(
            id: id, name: useName, strategy: useStrategy, fallbackStrategy: useFallback,
            defaultThinkingLevel: useThinking,
            contextLimitTokens: useCtx,
            contextLimitRemembered: useCtxRem,
            memberEntryIdsJson: finalMemberJSON,
            sortOrder: useSort, updatedAt: useUpdatedAt, extrasJson: useExtras,
            removedMembersJson: Self.encodeMemberTimestamps(finalRemoved),
            addedMembersJson: Self.encodeMemberTimestamps(finalAdded)
        )
        return true
    }

    /// Delete a row by id.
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

    func deleteGroupRow(id: String) {
        guard let db else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "DELETE FROM provider_model_groups WHERE id = ?", -1, &stmt, nil) == SQLITE_OK else { return }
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

    private func upsertGroupRow(
        id: String, name: String, strategy: String, fallbackStrategy: String,
        defaultThinkingLevel: String?, contextLimitTokens: Int?,
        contextLimitRemembered: Int?, memberEntryIdsJson: String,
        sortOrder: Int, updatedAt: Double, extrasJson: String?,
        removedMembersJson: String = "{}",
        addedMembersJson: String = "{}"
    ) {
        guard let db else { return }
        let sql = """
            INSERT OR REPLACE INTO provider_model_groups
            (id, name, strategy, fallback_strategy, default_thinking_level,
             context_limit_tokens, context_limit_remembered, member_entry_ids_json,
             sort_order, updated_at, extras_json, removed_members_json, added_members_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, name, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, strategy, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, fallbackStrategy, -1, Self.SQLITE_TRANSIENT)
        Self.bindOpt(stmt, 5, defaultThinkingLevel)
        Self.bindOptInt(stmt, 6, contextLimitTokens)
        Self.bindOptInt(stmt, 7, contextLimitRemembered)
        sqlite3_bind_text(stmt, 8, memberEntryIdsJson, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 9, Int32(sortOrder))
        sqlite3_bind_double(stmt, 10, updatedAt)
        Self.bindOpt(stmt, 11, extrasJson)
        sqlite3_bind_text(stmt, 12, removedMembersJson, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 13, addedMembersJson, -1, Self.SQLITE_TRANSIENT)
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

    /// Persist the legacyUuid→compositeKey map (JSON) into provider_local_kv so deferred normalization
    /// survives restarts.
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

    /// Row count of the local-only agent-loop table.
    private func agentLoopRowCount() -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM provider_agent_loop_ids", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
    }

    /// Idempotent creation backstop.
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

    /// User-authored thinking rules, one row per rule.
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
        exec(db: db, """
            CREATE INDEX IF NOT EXISTS idx_thinking_rules_instance
            ON provider_thinking_rules (instance_id, sort_order)
        """)
    }

    /// Returns nil when the READ ITSELF failed, and `[]` only for a successful scan that found no rows.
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

    /// Convenience: counts across the four sync-domain tables.
    func counts() -> (instances: Int, entries: Int, groups: Int) {
        guard let db else { return (0, 0, 0) }
        func one(_ sql: String) -> Int {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int(stmt, 0))
        }
        return (
            one("SELECT COUNT(*) FROM provider_instances"),
            one("SELECT COUNT(*) FROM provider_model_entries"),
            one("SELECT COUNT(*) FROM provider_model_groups")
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
}
