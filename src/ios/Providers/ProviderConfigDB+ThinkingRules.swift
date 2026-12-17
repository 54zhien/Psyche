//
//  ProviderConfigDB+ThinkingRules.swift
//  PsycheApp (split from ProviderConfigDB.swift)
//

import Foundation
import SQLite3

private let logger = AppLogger(category: "ProviderConfigDB")

// MARK: - Thinking rules (Phase 2 §2)

extension ProviderConfigDB {

    /// User-authored rules for one provider instance, in evaluation order.
    ///
    /// Returns `[]` for "this instance has no custom rules" — the default state for every
    /// existing user. Unlike `loadAgentLoopIds`, a read failure ALSO returns `[]` rather
    /// than nil, and that is safe here for a specific reason: this list is only ever
    /// PREPENDED to the built-in registry. An empty result degrades to "built-in
    /// behaviour", which is exactly the pre-Phase-2 behaviour, so a failed read can
    /// never erase anything or change a request shape. Nothing writes back what it read,
    /// so there is no round-trip that could turn an empty read into a deletion — the
    /// mechanism behind Psyche#98.
    func loadThinkingRules(instanceId: String) -> [ThinkingRule] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
            SELECT id, scope_kind, scope_pattern, wire_format_json, echo_field, echo_timing, label
            FROM provider_thinking_rules
            WHERE instance_id = ? AND is_builtin = 0
            ORDER BY sort_order ASC
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            logger.error("[ThinkingRules] read FAILED (prepare) instance=\(instanceId) — falling back to built-ins only")
            return []
        }
        sqlite3_bind_text(stmt, 1, instanceId, -1, Self.SQLITE_TRANSIENT)
        var out: [ThinkingRule] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = Self.text(stmt, 0)
            let scope = ThinkingRule.Scope.fromPersisted(
                kind: Self.text(stmt, 1),
                pattern: sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : Self.text(stmt, 2)
            )
            let json = Self.text(stmt, 3)
            guard let data = json.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let fmt = ThinkingWireFormat.fromPersistedJSON(obj) else {
                // A rule written by a NEWER build, or corrupted. Skip this ROW only —
                // never fail the whole read, or one bad row would disable every rule.
                logger.warning("[ThinkingRules] skipping unreadable rule id=\(id) json=\(json.prefix(120))")
                continue
            }
            let echo = ReasoningEchoPolicy.fromPersisted(
                field: sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : Self.text(stmt, 4),
                timing: sqlite3_column_type(stmt, 5) == SQLITE_NULL ? nil : Self.text(stmt, 5)
            )
            out.append(ThinkingRule(kind: .custom, scope: scope, wireFormat: fmt,
                                    reasoningEcho: echo, label: Self.text(stmt, 6), id: id))
        }
        return out
    }

    /// Insert or update one rule. `sortOrder` is the caller's position in the list.
    @discardableResult
    func upsertThinkingRule(_ rule: ThinkingRule, instanceId: String, sortOrder: Int) -> Bool {
        guard let db else { return false }
        let payload = rule.wireFormat?.persistedJSON ?? ThinkingWireFormat.omitEverything.persistedJSON
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return false }

        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
            INSERT INTO provider_thinking_rules
                (id, instance_id, sort_order, scope_kind, scope_pattern, wire_format_json,
                 echo_field, echo_timing, label, is_builtin, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0,
                    COALESCE((SELECT created_at FROM provider_thinking_rules WHERE id = ?), ?), ?)
            ON CONFLICT(id) DO UPDATE SET
                instance_id = excluded.instance_id,
                sort_order = excluded.sort_order,
                scope_kind = excluded.scope_kind,
                scope_pattern = excluded.scope_pattern,
                wire_format_json = excluded.wire_format_json,
                echo_field = excluded.echo_field,
                echo_timing = excluded.echo_timing,
                label = excluded.label,
                updated_at = excluded.updated_at
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            logger.error("[ThinkingRules] upsert FAILED (prepare) id=\(rule.id)")
            return false
        }
        let now = Date().timeIntervalSince1970
        sqlite3_bind_text(stmt, 1, rule.id, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, instanceId, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 3, Int32(sortOrder))
        sqlite3_bind_text(stmt, 4, rule.scope.persistedKind, -1, Self.SQLITE_TRANSIENT)
        if let p = rule.scope.persistedPattern {
            sqlite3_bind_text(stmt, 5, p, -1, Self.SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 5)
        }
        sqlite3_bind_text(stmt, 6, json, -1, Self.SQLITE_TRANSIENT)
        if let e = rule.reasoningEcho {
            sqlite3_bind_text(stmt, 7, e.fieldName, -1, Self.SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 8, e.persistedTiming, -1, Self.SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 7)
            sqlite3_bind_null(stmt, 8)
        }
        sqlite3_bind_text(stmt, 9, rule.label, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 10, rule.id, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 11, now)
        sqlite3_bind_double(stmt, 12, now)
        let ok = sqlite3_step(stmt) == SQLITE_DONE
        if !ok { logger.error("[ThinkingRules] upsert FAILED (step) id=\(rule.id)") }
        return ok
    }

    @discardableResult
    func deleteThinkingRule(id: String) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "DELETE FROM provider_thinking_rules WHERE id = ?", -1, &stmt, nil) == SQLITE_OK else { return false }
        sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    // MARK: - V3 sync support (T-icloud-thinking-rules-sync)

    /// The owning instance of a rule, needed by the delete path: `markDirty` is
    /// keyed by rule id alone, but the caller must know which instance's cache to
    /// refresh. Read BEFORE deleting the row.
    func thinkingRuleInstanceId(id: String) -> String? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT instance_id FROM provider_thinking_rules WHERE id = ?", -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.text(stmt, 0)
    }

    /// One rule as a raw column dictionary, for the sync builder.
    ///
    /// Returns `wire_format_json` as the STORED STRING rather than a decoded
    /// `ThinkingWireFormat`. That is deliberate and is what makes the wire format
    /// forward-compatible: a rule written by a newer build using a `kind` this build
    /// has never heard of is copied through byte-for-byte instead of being dropped or
    /// coerced. Decoding happens only where the rule is USED (`loadThinkingRules`),
    /// which already skips unreadable rows one at a time.
    func thinkingRuleRow(id: String) -> [String: Any]? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
            SELECT id, instance_id, sort_order, scope_kind, scope_pattern, wire_format_json,
                   echo_field, echo_timing, label, created_at, updated_at
            FROM provider_thinking_rules
            WHERE id = ? AND is_builtin = 0
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        var row: [String: Any] = [
            "id": Self.text(stmt, 0),
            "instance_id": Self.text(stmt, 1),
            "sort_order": Int(sqlite3_column_int(stmt, 2)),
            "scope_kind": Self.text(stmt, 3),
            "wire_format_json": Self.text(stmt, 5),
            "label": Self.text(stmt, 8),
            "created_at": sqlite3_column_double(stmt, 9),
            "updated_at": sqlite3_column_double(stmt, 10),
        ]
        if sqlite3_column_type(stmt, 4) != SQLITE_NULL { row["scope_pattern"] = Self.text(stmt, 4) }
        if sqlite3_column_type(stmt, 6) != SQLITE_NULL { row["echo_field"] = Self.text(stmt, 6) }
        if sqlite3_column_type(stmt, 7) != SQLITE_NULL { row["echo_timing"] = Self.text(stmt, 7) }
        return row
    }

    /// LWW-guarded upsert from an inbound synced record, mirroring
    /// `upsertInstanceFromInbound`: skip when the local row is newer or equal.
    ///
    /// Takes `wireFormatJson` as an opaque string for the forward-compatibility
    /// reason described on `thinkingRuleRow`. `is_builtin` is hardcoded to 0 — built-in
    /// rules are code constants that each device computes for itself and must never
    /// arrive over the wire, so an inbound record can only ever create a custom rule.
    @discardableResult
    func upsertThinkingRuleFromInbound(
        id: String, instanceId: String, sortOrder: Int,
        scopeKind: String, scopePattern: String?, wireFormatJson: String,
        echoField: String?, echoTiming: String?, label: String,
        createdAt: Double, updatedAt: Double
    ) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT updated_at FROM provider_thinking_rules WHERE id = ?", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
            if sqlite3_step(stmt) == SQLITE_ROW {
                let localTs = sqlite3_column_double(stmt, 0)
                sqlite3_finalize(stmt)
                if localTs >= updatedAt { return false }
            } else {
                sqlite3_finalize(stmt)
            }
        }
        stmt = nil
        defer { sqlite3_finalize(stmt) }
        let sql = """
            INSERT INTO provider_thinking_rules
                (id, instance_id, sort_order, scope_kind, scope_pattern, wire_format_json,
                 echo_field, echo_timing, label, is_builtin, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                instance_id = excluded.instance_id,
                sort_order = excluded.sort_order,
                scope_kind = excluded.scope_kind,
                scope_pattern = excluded.scope_pattern,
                wire_format_json = excluded.wire_format_json,
                echo_field = excluded.echo_field,
                echo_timing = excluded.echo_timing,
                label = excluded.label,
                updated_at = excluded.updated_at
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            logger.error("[ThinkingRules] inbound upsert FAILED (prepare) id=\(id)")
            return false
        }
        sqlite3_bind_text(stmt, 1, id, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, instanceId, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 3, Int32(sortOrder))
        sqlite3_bind_text(stmt, 4, scopeKind, -1, Self.SQLITE_TRANSIENT)
        if let p = scopePattern { sqlite3_bind_text(stmt, 5, p, -1, Self.SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 5) }
        sqlite3_bind_text(stmt, 6, wireFormatJson, -1, Self.SQLITE_TRANSIENT)
        if let e = echoField { sqlite3_bind_text(stmt, 7, e, -1, Self.SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 7) }
        if let t = echoTiming { sqlite3_bind_text(stmt, 8, t, -1, Self.SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 8) }
        sqlite3_bind_text(stmt, 9, label, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 10, createdAt)
        sqlite3_bind_double(stmt, 11, updatedAt)
        let ok = sqlite3_step(stmt) == SQLITE_DONE
        if !ok { logger.error("[ThinkingRules] inbound upsert FAILED (step) id=\(id)") }
        return ok
    }

    /// Every custom rule id across all instances — used to enumerate what needs
    /// backfilling onto the sync queue for users who authored rules before sync existed.
    func allCustomThinkingRuleIds() -> [String] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT id FROM provider_thinking_rules WHERE is_builtin = 0", -1, &stmt, nil) == SQLITE_OK else { return [] }
        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.append(Self.text(stmt, 0)) }
        return out
    }

    /// Rewrite the whole ordering for one instance after a drag-reorder.
    @discardableResult
    func reorderThinkingRules(instanceId: String, orderedIds: [String]) -> Bool {
        guard let db else { return false }
        Self.exec(db: db, "BEGIN IMMEDIATE")
        for (idx, id) in orderedIds.enumerated() {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "UPDATE provider_thinking_rules SET sort_order = ? WHERE id = ? AND instance_id = ?", -1, &stmt, nil) == SQLITE_OK else {
                Self.exec(db: db, "ROLLBACK")
                return false
            }
            sqlite3_bind_int(stmt, 1, Int32(idx))
            sqlite3_bind_text(stmt, 2, id, -1, Self.SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, instanceId, -1, Self.SQLITE_TRANSIENT)
            if sqlite3_step(stmt) != SQLITE_DONE {
                Self.exec(db: db, "ROLLBACK")
                return false
            }
        }
        Self.exec(db: db, "COMMIT")
        return true
    }
}

