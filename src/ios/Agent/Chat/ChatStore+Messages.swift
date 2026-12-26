//
//  ChatStore+Messages.swift
//  Psyche - chat persistence (Agent/Chat)
//
//  ChatStore, message CRUD: append (single / batch), load, interrupted-tail
//  detection, delete, update parts, delete after a point.
//
//  Map of the ChatStore files: ChatStore.swift.
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

private let logger = AppLogger(category: "ChatStore")

/// Latest unresolved model/turn error persisted on a session's tail message.
/// `error_info` is device-local and lives only on the row where a turn ended
/// with an error; retrying or starting a new turn clears it, so a hit means
/// the session's most recent turn is still in a failed state.
struct PersistedSessionError: Sendable, Equatable {
    let sessionId: String
    let error: String
    let createdAt: Date
}

extension ChatStore {
    // MARK: - Message CRUD

    @discardableResult
    func appendMessage(_ message: RawMessage, replacingTail: [String] = []) -> Bool {
        appendMessages([message], replacingTail: replacingTail)
    }

    /// Batch-insert multiple messages in a single SQLite transaction.
    /// This reduces disk I/O by coalescing multiple writes into one fsync.
    @discardableResult
    func appendMessages(_ messages: [RawMessage], replacingTail: [String] = []) -> Bool {
        guard !messages.isEmpty else { return true }
        // Drop assistant messages that carry no content the model could echo back —
        // a stream that aborts before producing any text or tool_use leaves an
        // assistant row with empty parts. On the next turn DeepSeek/OpenAI-compat
        // servers reject that history with `400 content or tool_calls must be set`.
        let messages = messages.filter { msg in
            guard msg.role == .assistant else { return true }
            return msg.parts.contains { part in
                switch part {
                case .text(let s): return !s.isEmpty
                case .toolUse, .toolResult, .mediaRef: return true
                }
            }
        }
        guard !messages.isEmpty else {
            logger.info("[Store] appendMessages: all messages dropped after empty-assistant filter")
            return false
        }
        let dbOK = (db != nil)
        let firstSid = messages.first?.sessionId.prefix(8) ?? "?"
        logger.info("[Store] appendMessages enter count=\(messages.count) dbOpen=\(dbOK) sid=\(firstSid)")

        let sql = """
            INSERT INTO messages (id, session_id, role, parts_json, created_at, token_usage, sort_order, reasoning_content, stream_interrupt_count, updated_at, error_info, part_flags, model_id, model_display_name, provider_type, provider_instance_id, reasoning_echo)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """

        guard let db, sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return false }
        let priorPeers = peerPreviewSessions
        var committed = false
        defer {
            if !committed {
                sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
                peerPreviewSessions = priorPeers
            }
        }
        if !replacingTail.isEmpty {
            guard messages.count == 1, let first = messages.first,
                  removeVerifiedTail(sessionId: first.sessionId, ids: replacingTail) else { return false }
        }

        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK else {
            logger.error("[Store] INSERT prepare failed rc=\(prepRC) sid=\(firstSid) err=\(String(cString: sqlite3_errmsg(db)))")
            return false
        }

        // BEGIN IMMEDIATE holds the writer for the batch. After the first
        // MAX lookup for a session, the preceding successful INSERT tells
        // us the next order even for interleaved sessions.
        var lastOrders: [String: Int] = [:]
        let encoder = JSONEncoder()
        for message in messages {
            let sortOrder: Int
            if let last = lastOrders[message.sessionId], last < Int.max {
                sortOrder = last + 1
            } else {
                sortOrder = nextSortOrder(sessionId: message.sessionId)
            }
            let partsJSON: Data
            do {
                partsJSON = try encoder.encode(message.parts)
            } catch {
                logger.error("Failed to encode message parts: \(error)")
                return false
            }
            // [T-ios-listsessions-part-flags] derived from the parts we just encoded.
            let partFlags = Self.partFlags(for: message.parts)

            let usageJSON: String?
            if let usage = message.tokenUsage {
                usageJSON = (try? encoder.encode(usage)).flatMap { String(data: $0, encoding: .utf8) }
            } else {
                usageJSON = nil
            }

            bindText(stmt, index: 1, value: message.id)
            bindText(stmt, index: 2, value: message.sessionId)
            bindText(stmt, index: 3, value: message.role.rawValue)
            let bound = Self.bindJSON(partsJSON, to: stmt, at: 4)
            guard bound == SQLITE_OK else {
                logger.error("[Store] INSERT bind parts failed rc=\(bound) sid=\(message.sessionId.prefix(8))")
                return false
            }
            sqlite3_bind_double(stmt, 5, message.createdAt.timeIntervalSince1970)
            bindOptionalText(stmt, index: 6, value: usageJSON)
            sqlite3_bind_int64(stmt, 7, Int64(sortOrder))
            bindOptionalText(stmt, index: 8, value: message.reasoningContent)
            sqlite3_bind_int64(stmt, 9, Int64(message.streamInterruptCount))
            sqlite3_bind_double(stmt, 10, message.createdAt.timeIntervalSince1970)
            bindOptionalText(stmt, index: 11, value: message.errorInfo)  // [T-error-persist-ios]
            sqlite3_bind_int64(stmt, 12, Int64(partFlags))  // [T-ios-listsessions-part-flags]
            // [T-token-attribution-snapshot] Written from the message the
            // caller built, which carries the model that actually served
            // the turn. Never re-read from the session here — failover can
            // already have repointed it.
            bindOptionalText(stmt, index: 13, value: message.modelId)
            bindOptionalText(stmt, index: 14, value: message.modelDisplayName)
            bindOptionalText(stmt, index: 15, value: message.providerType)
            bindOptionalText(stmt, index: 16, value: message.providerInstanceId)
            // [T-responses-echo-persist]
            bindOptionalText(stmt, index: 17, value: message.reasoningEchoJSON)
            let stepRC = sqlite3_step(stmt)
            if stepRC != SQLITE_DONE || sqlite3_changes(db) != 1 {
                let errMsg = String(cString: sqlite3_errmsg(db))
                logger.error("[Store] INSERT step failed rc=\(stepRC) sid=\(message.sessionId.prefix(8)) mid=\(message.id.prefix(8)) so=\(sortOrder) err=\(errMsg)")
                return false
            }
            // Every value is rebound on the next row. Release large tool
            // payloads before preparing the rest of this transaction.
            guard sqlite3_reset(stmt) == SQLITE_OK, sqlite3_clear_bindings(stmt) == SQLITE_OK else { return false }
            logger.verbose("[Store] INSERT ok sid=\(message.sessionId.prefix(8)) mid=\(message.id.prefix(8)) so=\(sortOrder) role=\(message.role.rawValue)")

            // [T-ios-listsessions-perf] Fold this message into the session's
            // stored preview while its parts and sort_order are in hand — the
            // work listSessions used to redo for every session on every
            // refresh. Inside the same transaction as the INSERT, so the row
            // and its preview can never disagree after a crash.
            guard updateStoredPreview(
                sessionId: message.sessionId, parts: message.parts, flags: partFlags,
                role: message.role, sortOrder: sortOrder
            ) else { return false }

            lastOrders[message.sessionId] = sortOrder
            // Always write dirty mark to DB immediately (crash-safe).
            // Only the CloudKit upload trigger (scheduleSend) is deferred.
            markDirty(recordType: "Message", recordId: message.id)
        }

        let touchedSessions = lastOrders.keys
        for sessionId in touchedSessions {
            guard touchSession(sessionId) else { return false }
            markDirty(recordType: "Session", recordId: sessionId)
        }
        guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { return false }
        committed = true
        pendingSyncSessionIds.formUnion(touchedSessions)

        // Post notifications after commit
        for sessionId in touchedSessions {
            NotificationCenter.default.post(name: .sessionDidUpdate, object: sessionId)
        }
        return true
    }

    /// Validate the selected user row and the entire suffix under the same lock.
    func truncateForRetry(sessionId: String, expectedTail: [String],
                          replacement: (original: [ContentPart], updated: [ContentPart])? = nil) -> Bool {
        guard let target = expectedTail.first, let db,
              sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return false }
        var committed = false
        defer { if !committed { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) } }

        // Even an otherwise identical tail can have a concurrent attachment edit.
        // Preserve the original question and its replies if the replacement fails.
        if let replacement {
            var select: OpaquePointer?
            let query = "SELECT parts_json FROM messages WHERE id = ? AND session_id = ? AND role = 'user'"
            guard sqlite3_prepare_v2(db, query, -1, &select, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(select) }
            bindText(select, index: 1, value: target)
            bindText(select, index: 2, value: sessionId)
            guard sqlite3_step(select) == SQLITE_ROW,
                  let original = Self.decodeJSONColumn([ContentPart].self, from: select, at: 0, using: JSONDecoder()),
                  original == replacement.original, !replacement.updated.isEmpty,
                  let data = try? JSONEncoder().encode(replacement.updated) else { return false }

            var update: OpaquePointer?
            let sql = "UPDATE messages SET parts_json = ?, updated_at = ?, part_flags = ? WHERE id = ?"
            guard sqlite3_prepare_v2(db, sql, -1, &update, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(update) }
            guard Self.bindJSON(data, to: update, at: 1) == SQLITE_OK else { return false }
            sqlite3_bind_double(update, 2, Date().timeIntervalSince1970)
            sqlite3_bind_int64(update, 3, Int64(Self.partFlags(for: replacement.updated)))
            bindText(update, index: 4, value: target)
            guard sqlite3_step(update) == SQLITE_DONE, sqlite3_changes(db) == 1 else { return false }
            markDirty(recordType: "Message", recordId: target)
        }
        guard removeVerifiedTail(sessionId: sessionId, ids: expectedTail, keepFirst: true),
              touchSession(sessionId),
              sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { return false }
        committed = true
        pendingSyncSessionIds.insert(sessionId)
        invalidateSessionListCache(sessionId: sessionId)
        return true
    }

    /// Never truncate by a stale UI offset. Compare every persisted identity
    /// under the same write transaction as the replacement message.
    private func removeVerifiedTail(sessionId: String, ids: [String], keepFirst: Bool = false) -> Bool {
        let query = """
            SELECT id FROM messages WHERE session_id = ?
            ORDER BY sort_order DESC, created_at DESC, id DESC LIMIT ?
            """
        var select: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &select, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(select) }
        bindText(select, index: 1, value: sessionId)
        sqlite3_bind_int64(select, 2, Int64(ids.count))
        for id in ids.reversed() {
            guard sqlite3_step(select) == SQLITE_ROW, Self.colText(select, 0) == id else { return false }
        }
        guard sqlite3_step(select) == SQLITE_DONE else { return false }
        var delete: OpaquePointer?
        let sql = "DELETE FROM messages WHERE session_id = ? AND id = ?"
        guard sqlite3_prepare_v2(db, sql, -1, &delete, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(delete) }
        for id in ids.dropFirst(keepFirst ? 1 : 0) {
            sqlite3_reset(delete)
            bindText(delete, index: 1, value: sessionId)
            bindText(delete, index: 2, value: id)
            markDirty(recordType: "Message", recordId: id, operation: "delete")
            guard sqlite3_step(delete) == SQLITE_DONE, sqlite3_changes(db) == 1 else { return false }
        }
        recomputeStoredPreview(sessionId: sessionId)
        return true
    }

    /// Diagnostic helper: returns (count, maxSortOrder) for a session. Used to detect
    /// silent write failures where appendMessage returns but the DB row never lands.
    func sessionWriteStats(sessionId: String) -> (count: Int, maxSortOrder: Int) {
        let sql = "SELECT COUNT(*), COALESCE(MAX(sort_order), -1) FROM messages WHERE session_id = ?"
        var stmt: OpaquePointer?
        var count = 0
        var maxSo = -1
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
            if sqlite3_step(stmt) == SQLITE_ROW {
                count = Int(sqlite3_column_int64(stmt, 0))
                maxSo = Int(sqlite3_column_int64(stmt, 1))
            }
        }
        sqlite3_finalize(stmt)
        return (count, maxSo)
    }

    /// A bounded, read-only transcript excerpt for the history context menu.
    func loadSessionMenuExcerpt(sessionId: String, deviceId: String?) -> [SessionMenuExcerpt] {
        let sql: String
        if deviceId != nil {
            sql = """
                SELECT role, parts_json FROM remote_messages WHERE session_id = ? AND device_id = ?
                AND role IN ('user','assistant') ORDER BY sort_order DESC, created_at DESC, id DESC LIMIT 16
            """
        } else {
            sql = """
                SELECT role, parts_json FROM messages WHERE session_id = ?
                AND role IN ('user','assistant') ORDER BY sort_order DESC, created_at DESC, id DESC LIMIT 16
            """
        }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = sessionId.withCString { sqlite3_bind_text(statement, 1, $0, -1, transient) }
        if let deviceId {
            _ = deviceId.withCString { sqlite3_bind_text(statement, 2, $0, -1, transient) }
        }

        let decoder = JSONDecoder()
        var excerpts: [SessionMenuExcerpt] = []
        while excerpts.count < 2, sqlite3_step(statement) == SQLITE_ROW {
            guard let role = sqlite3_column_text(statement, 0),
                  let parts = Self.decodeJSONColumn([ContentPart].self, from: statement, at: 1, using: decoder)
            else { continue }
            let text = parts.compactMap { part -> String? in
                if case .text(let text) = part { return text }
                return nil
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            excerpts.append(SessionMenuExcerpt(isUser: String(cString: role) == "user", text: String(text.prefix(1400))))
        }
        return Array(excerpts.reversed())
    }

    /// Returns the persisted error for every session whose newest message row
    /// still carries `error_info` (the transcript's tail ordering).
    func loadLatestSessionErrors() -> [PersistedSessionError] {
        let sql = """
            SELECT m.session_id, m.error_info, m.created_at
            FROM messages m
            WHERE m.error_info IS NOT NULL
              AND TRIM(m.error_info) != ''
              AND m.id = (
                  SELECT m2.id FROM messages m2
                  WHERE m2.session_id = m.session_id
                  ORDER BY m2.sort_order DESC, m2.created_at DESC, m2.id DESC
                  LIMIT 1
              )
            ORDER BY m.created_at DESC
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let errMsg = sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown"
            logger.error("[ChatStore.loadLatestSessionErrors] sqlite3_prepare_v2 FAILED: \(errMsg)")
            sqlite3_finalize(stmt)
            return []
        }
        defer { sqlite3_finalize(stmt) }
        var results: [PersistedSessionError] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let sidC = sqlite3_column_text(stmt, 0),
                  let errC = sqlite3_column_text(stmt, 1) else { continue }
            let error = String(cString: errC).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !error.isEmpty else { continue }
            let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
            results.append(PersistedSessionError(
                sessionId: String(cString: sidC),
                error: error,
                createdAt: createdAt
            ))
        }
        return results
    }

    /// The API cache only needs the latest non-bridge answer. Step backwards
    /// on the role index, skipping protocol messages without loading history.
    func latestBotReply(sessionId: String) -> String? {
        let sql = """
            SELECT parts_json FROM messages WHERE session_id = ? AND role = 'assistant'
            ORDER BY sort_order DESC, created_at DESC, id DESC
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        bindText(stmt, index: 1, value: sessionId)
        let decoder = JSONDecoder()
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let parts = Self.decodeJSONColumn([ContentPart].self, from: stmt, at: 0, using: decoder) else { return nil }
            if parts.count == 1, case .text(let text) = parts[0],
               RawMessage.isInternalBridgeText(text) || RawMessage.isBotHandoffAckText(text) { continue }
            let text = parts.compactMap { part -> String? in
                if case .text(let value) = part { return value }
                return nil
            }.joined()
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        }
        return nil
    }

    enum StoredToolPart: Sendable {
        case use(String)
        case result(String)

        func matches(_ part: ContentPart) -> Bool {
            switch (self, part) {
            case (.use(let id), .toolUse(let use)): return use.toolUseId == id
            case (.result(let id), .toolResult(let result)): return result.toolUseId == id
            default: return false
            }
        }
    }

    enum ToolRowSelection { case first, latest, all }

    /// Both Codable payloads have a toolUseId key. Permit escaped JSON keys
    /// too. Only a decoded part with the matching kind and ID counts.
    func storedToolRows(sessionId: String, matching target: StoredToolPart,
                        userOnly: Bool = false, selection: ToolRowSelection)
        -> [(id: String, parts: [ContentPart])] {
        let role = userOnly ? "role = 'user'" : "role IN ('user', 'assistant')"
        let order = selection == .latest ? "DESC" : "ASC"
        let sql = """
            SELECT id, parts_json FROM messages WHERE session_id = ? AND \(role)
              AND (instr(parts_json, 'toolUseId') OR instr(parts_json, '\\u'))
            ORDER BY sort_order \(order), created_at \(order), id \(order)
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        bindText(stmt, index: 1, value: sessionId)
        let decoder = JSONDecoder()
        var rows: [(id: String, parts: [ContentPart])] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let parts = Self.decodeJSONColumn([ContentPart].self, from: stmt, at: 1, using: decoder),
                  parts.contains(where: target.matches) else { continue }
            rows.append((Self.colText(stmt, 0), parts))
            if selection != .all { break }
        }
        return rows
    }

    /// Read and patch on the same store turn so a second completion cannot
    /// overwrite a sibling tool's result in the interval between two awaits.
    @discardableResult
    func replaceStoredToolResult(sessionId: String, toolUseId: String, output: String,
                                 userOnly: Bool = false, success: Bool? = nil, status: String? = nil) -> String? {
        guard let row = storedToolRows(sessionId: sessionId, matching: .result(toolUseId),
                                       userOnly: userOnly, selection: .first).first else { return nil }
        let parts: [ContentPart] = row.parts.map { part in
            guard case .toolResult(let tr) = part, tr.toolUseId == toolUseId else { return part }
            return .toolResult(ToolResult(toolUseId: tr.toolUseId, output: output, success: success ?? tr.success,
                                          mediaRef: tr.mediaRef, snapshot: tr.snapshot, pageURL: tr.pageURL,
                                          status: status ?? tr.status))
        }
        updateMessageParts(messageId: row.id, parts: parts)
        return row.id
    }

    /// A tool-only last turn makes earlier text a fallback, not a final answer.
    /// Keep that distinction even when the last row has unreadable parts.
    func latestJobAnswer(sessionId: String) -> (text: String, isFinal: Bool)? {
        let sql = """
            SELECT parts_json FROM messages WHERE session_id = ? AND role = 'assistant'
            ORDER BY sort_order DESC, created_at DESC, id DESC
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        bindText(stmt, index: 1, value: sessionId)
        let decoder = JSONDecoder()
        var isFinal = true
        while sqlite3_step(stmt) == SQLITE_ROW {
            let parts = Self.decodeJSONColumn([ContentPart].self, from: stmt, at: 0, using: decoder) ?? []
            let text = parts.compactMap { part -> String? in
                if case .text(let value) = part { return value }
                return nil
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return (text, isFinal) }
            isFinal = false
        }
        return nil
    }

    /// Use the same role filter and tie-breakers as loadMessages, without
    /// reading message bodies. Never publish a partially stepped ordering.
    private func visitMessageOrder(sessionId: String, _ visit: (String, Int) -> Void) -> Bool {
        let sql = """
            SELECT id, sort_order FROM messages
            WHERE session_id = ? AND role IN ('user', 'assistant')
            ORDER BY sort_order ASC, created_at ASC, id ASC
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        bindText(stmt, index: 1, value: sessionId)
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                visit(Self.colText(stmt, 0), Int(sqlite3_column_int64(stmt, 1)))
            case SQLITE_DONE: return true
            default: return false
            }
        }
    }

    func messageOrderBaseline(sessionId: String) -> (count: Int, last: Int?, hash: Int)? {
        var hasher = Hasher()
        var count = 0
        var last: Int?
        let complete = visitMessageOrder(sessionId: sessionId) { id, order in
            hasher.combine(id)
            hasher.combine(order)
            count += 1
            last = order
        }
        return complete ? (count, last, hasher.finalize()) : nil
    }

    /// Keep a single pre-summary snapshot for both compaction anchors. The
    /// model call can take long enough for the persisted tail to change.
    func compactionOrder(sessionId: String, boundary: Int?)
        -> (boundaryID: String?, orderByID: [String: Int], last: Int?)? {
        var boundaryID: String?
        var orderByID: [String: Int] = [:]
        var last: Int?
        let complete = visitMessageOrder(sessionId: sessionId) { id, order in
            if boundaryID == nil, order == boundary { boundaryID = id }
            orderByID[id] = order
            last = order
        }
        return complete ? (boundaryID, orderByID, last) : nil
    }

    /// Bind TEXT directly from JSONEncoder's UTF-8 bytes. SQLite takes
    /// its own copy before the pointer leaves this closure.
    private static func bindJSON(_ json: Data, to stmt: OpaquePointer?, at index: Int32) -> Int32 {
        json.withUnsafeBytes { bytes in
            sqlite3_bind_text64(stmt, index, bytes.bindMemory(to: CChar.self).baseAddress,
                                UInt64(bytes.count), Self.sqliteTransient, UInt8(SQLITE_UTF8))
        }
    }

    /// Copy SQLite's UTF-8 bytes directly. The owning Data remains valid
    /// independently of the lifetime of the statement and its current row.
    static func decodeJSONColumn<T: Decodable>(
        _ type: T.Type, from stmt: OpaquePointer?, at index: Int32, using decoder: JSONDecoder
    ) -> T? {
        guard let bytes = sqlite3_column_text(stmt, index) else { return nil }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, index)))
        return try? decoder.decode(type, from: data)
    }

    func loadMessages(sessionId: String) -> [RawMessage] {
        let totalStart = CFAbsoluteTimeGetCurrent()
        let sql = """
            SELECT id, session_id, role, parts_json, created_at, token_usage, reasoning_content, stream_interrupt_count, sort_order, error_info, model_id, model_display_name, provider_type, provider_instance_id, reasoning_echo
            FROM messages WHERE session_id = ? ORDER BY sort_order ASC, created_at ASC, id ASC
        """
        var stmt: OpaquePointer?
        var messages: [RawMessage] = []
        var jsonDecodeTime: Double = 0
        let decoder = JSONDecoder()
        var sortOrders: [Int] = []
        var duplicateCount = 0
        func noteOrder(_ order: Int) {
            if sortOrders.last == order { duplicateCount += 1 }
            sortOrders.append(order)
        }

        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        if prepareResult == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)

            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = String(cString: sqlite3_column_text(stmt, 0))
                let sessId = String(cString: sqlite3_column_text(stmt, 1))
                let roleStr = String(cString: sqlite3_column_text(stmt, 2))
                let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                let sortOrder = Int(sqlite3_column_int64(stmt, 8))
                noteOrder(sortOrder)

                guard let role = MessageRole(rawValue: roleStr) else { continue }

                let decodeStart = CFAbsoluteTimeGetCurrent()
                let parts = Self.decodeJSONColumn([ContentPart].self, from: stmt, at: 3, using: decoder) ?? []
                let tokenUsage = Self.decodeJSONColumn(StoredTokenUsage.self, from: stmt, at: 5, using: decoder)
                jsonDecodeTime += CFAbsoluteTimeGetCurrent() - decodeStart

                let reasoningContent = sqlite3_column_text(stmt, 6).map { String(cString: $0) }

                let streamInterruptCount = Int(sqlite3_column_int64(stmt, 7))
                let errorInfo = sqlite3_column_text(stmt, 9).map { String(cString: $0) }  // [T-error-persist-ios]
                var msg = RawMessage(
                    id: id, sessionId: sessId, role: role, parts: parts,
                    createdAt: createdAt, tokenUsage: tokenUsage,
                    reasoningContent: reasoningContent,
                    streamInterruptCount: streamInterruptCount
                )
                msg.sortOrder = sortOrder
                msg.errorInfo = errorInfo
                // [T-token-attribution-snapshot] Hydrated because backup export
                // serializes RawMessage straight through — dropping these here
                // would silently strip attribution from every exported package.
                msg.modelId = sqlite3_column_text(stmt, 10).map { String(cString: $0) }
                msg.modelDisplayName = sqlite3_column_text(stmt, 11).map { String(cString: $0) }
                // [T-responses-echo-persist] Rehydrate the native reasoning
                // head so a reopened session can replay REAL server-minted ids
                // instead of falling back to the id-less placeholder.
                msg.reasoningEchoJSON = sqlite3_column_text(stmt, 14).map { String(cString: $0) }
                msg.providerType = sqlite3_column_text(stmt, 12).map { String(cString: $0) }
                msg.providerInstanceId = sqlite3_column_text(stmt, 13).map { String(cString: $0) }
                messages.append(msg)
            }
        } else {
            let errMsg = sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown"
            logger.error("[ChatStore.loadMessages] sqlite3_prepare_v2 FAILED for session \(sessionId): \(errMsg) (code=\(prepareResult))")
            // Fallback: try simpler query without newer migration columns
            sqlite3_finalize(stmt)
            stmt = nil
            let fallbackSql = """
                SELECT id, session_id, role, parts_json, created_at, token_usage, sort_order
                FROM messages WHERE session_id = ? ORDER BY sort_order ASC, created_at ASC, id ASC
            """
            if sqlite3_prepare_v2(db, fallbackSql, -1, &stmt, nil) == SQLITE_OK {
                logger.info("[ChatStore.loadMessages] Fallback query succeeded for session \(sessionId)")
                sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let id = String(cString: sqlite3_column_text(stmt, 0))
                    let sessId = String(cString: sqlite3_column_text(stmt, 1))
                    let roleStr = String(cString: sqlite3_column_text(stmt, 2))
                    let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                    noteOrder(Int(sqlite3_column_int64(stmt, 6)))

                    guard let role = MessageRole(rawValue: roleStr) else { continue }

                    let decodeStart = CFAbsoluteTimeGetCurrent()
                    let parts = Self.decodeJSONColumn([ContentPart].self, from: stmt, at: 3, using: decoder) ?? []
                    let tokenUsage = Self.decodeJSONColumn(StoredTokenUsage.self, from: stmt, at: 5, using: decoder)
                    jsonDecodeTime += CFAbsoluteTimeGetCurrent() - decodeStart

                    messages.append(RawMessage(
                        id: id, sessionId: sessId, role: role, parts: parts,
                        createdAt: createdAt, tokenUsage: tokenUsage,
                        reasoningContent: nil,
                        streamInterruptCount: 0
                    ))
                }
            } else {
                let fallbackErr = sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown"
                logger.error("[ChatStore.loadMessages] Fallback query ALSO FAILED for session \(sessionId): \(fallbackErr)")
            }
        }
        sqlite3_finalize(stmt)

        let totalElapsed = (CFAbsoluteTimeGetCurrent() - totalStart) * 1000
        let jsonElapsed = jsonDecodeTime * 1000
        // Only report loads that are actually slow. This fired on every
        // loadMessages regardless of duration, and the overwhelming majority are
        // a few milliseconds — noise that buries the outliers worth seeing.
        if totalElapsed > 20 {
            logger.info("[ChatStore.loadMessages] \(sessionId) — \(messages.count) messages in \(String(format: "%.1f", totalElapsed))ms (JSON decode: \(String(format: "%.1f", jsonElapsed))ms, SQL+IO: \(String(format: "%.1f", totalElapsed - jsonElapsed))ms)")
        }

        // Both SELECTs already order by sort_order. Count adjacent ties
        // while reading instead of issuing a second query over the session.
        if let minSo = sortOrders.first, let maxSo = sortOrders.last {
            let dupCount = duplicateCount
            let expectedIfDense = maxSo - minSo + 1
            let gaps = expectedIfDense - sortOrders.count
            if dupCount > 0 || gaps > 0 {
                // Count duplicates per sortOrder value
                var counts: [Int: Int] = [:]
                for so in sortOrders { counts[so, default: 0] += 1 }
                let dupSamples = counts.filter { $0.value > 1 }.sorted(by: { $0.key < $1.key }).prefix(20)
                let dupStr = dupSamples.map { "\($0.key)×\($0.value)" }.joined(separator: ",")
                logger.error("[SortOrder] ANOMALY sid=\(sessionId.prefix(8)) count=\(sortOrders.count) uniq=\(sortOrders.count - dupCount) dup=\(dupCount) min=\(minSo) max=\(maxSo) gaps=\(gaps)")
                logger.error("[SortOrder] duplicates (first 20): \(dupStr)")
                // Dump first 15 and last 5 sortOrder values to see structure
                let headSO = sortOrders.prefix(15).map(String.init).joined(separator: ",")
                let tailSO = sortOrders.suffix(5).map(String.init).joined(separator: ",")
                logger.error("[SortOrder] head 15: \(headSO)")
                logger.error("[SortOrder] tail 5:  \(tailSO)")
            }
            // The healthy branch used to log an "[SortOrder] OK …" line on every
            // loadMessages — 6,628 lines in a single day (2026-08-11), the
            // largest single source of log noise. The ANOMALY branch above is
            // what carries signal: duplicates and gaps are real data problems.
        }

        return messages
    }

    /// [T-ios-session-paused-badge-hardkill] Returns the set of session ids whose
    /// agent loop was left interrupted, derived purely from the persisted message
    /// tail — so it survives a hard kill (jetsam/SIGKILL) where the background-
    /// task expiry handler never ran to push the `.paused` badge.
    ///
    /// Fetches only the last message per session using an indexed tail lookup.
    /// Applies the same predicate as `AIChatViewModel.loadSession`'s interrupted-agent-loop
    /// detection (kept in sync intentionally):
    ///   - last row is a user message of ALL toolResult parts (tools ran, the
    ///     next model call never happened), OR
    ///   - last row is the synthetic "Continue" stop message, OR
    ///   - last row is an assistant message containing a toolUse (model asked for
    ///     tools that never executed).
    func interruptedSessionIds() -> Set<String> {
        Set(interruptedSessionsWithTailDate().keys)
    }

    /// [T-ios-group-pause-badge-reconcile-stamp] Same scan as
    /// `interruptedSessionIds`, but each id carries the `created_at` of the
    /// interrupted tail message — i.e. WHEN the session was left hanging.
    ///
    /// The badge store needs this because reconcile is the only writer that can
    /// see a session's paused state without having witnessed the interruption:
    /// after a hard kill (or on the first launch after the freshness window
    /// shipped) it restores the marker for sessions interrupted arbitrarily long
    /// ago. Stamping those `Date()` declares a days-old pause "just happened",
    /// which is exactly what kept stale badges lighting their group cards. The
    /// tail's own timestamp is the real entry time and is already in the row we
    /// read, so recovering it costs one extra column, not another query.
    func interruptedSessionsWithTailDate() -> [String: Date] {
        // Drive the lookup from sessions. idx_messages_session can seek to
        // the tail once per session, even when a chat has thousands of rows.
        // Break equal sort orders the same way loadMessages does.
        let sql = """
            SELECT s.id, m.role, m.parts_json, m.created_at
            FROM sessions s
            JOIN messages m ON m.rowid = (
                SELECT tail.rowid FROM messages tail
                WHERE tail.session_id = s.id
                ORDER BY tail.sort_order DESC, tail.created_at DESC, tail.id DESC
                LIMIT 1
            )
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let err = sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown"
            logger.error("[ChatStore.interruptedSessionIds] prepare failed: \(err)")
            return [:]
        }

        var result: [String: Date] = [:]
        let decoder = JSONDecoder()
        var scanned = 0
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let role = MessageRole(rawValue: Self.colText(stmt, 1)) else { continue }
            scanned += 1
            let parts = Self.decodeJSONColumn([ContentPart].self, from: stmt, at: 2, using: decoder) ?? []
            guard Self.isInterruptedTail(role: role, parts: parts) else { continue }
            let createdAt = sqlite3_column_double(stmt, 3)
            result[Self.colText(stmt, 0)] = createdAt > 0 ? Date(timeIntervalSince1970: createdAt) : Date()
        }
        logger.info("[ChatStore.interruptedSessionIds] scanned \(scanned) sessions → \(result.count) interrupted")
        return result
    }

    /// [T-ios-session-paused-badge-hardkill] The interrupted-tail predicate,
    /// factored out so it stays identical to `loadSession`'s inline logic. Keep
    /// the two in sync if either changes.
    static func isInterruptedTail(role: MessageRole, parts: [ContentPart]) -> Bool {
        if role == .user {
            let allToolResults = !parts.isEmpty && parts.allSatisfy {
                if case .toolResult = $0 { return true }; return false
            }
            let isContinueMessage = parts.count == 1 && {
                if case .text(let t) = parts.first,
                   t.contains("The user stopped the previous response") {
                    return true
                }
                return false
            }()
            return allToolResults || isContinueMessage
        } else if role == .assistant {
            return parts.contains {
                if case .toolUse = $0 { return true }; return false
            }
        }
        return false
    }

    func deleteMessages(sessionId: String) {
        discardConversationInputs(sessionId: sessionId)
        // PER-SESSION: empties one session's messages, changing its preview.
        // The session row itself stays in the list.
        invalidateSessionListCache(sessionId: sessionId)
        // [T-ios-listsessions-perf] Every message is going, so the stored
        // preview must go with it — otherwise the sidebar keeps showing the
        // text of a message that no longer exists. Empty string, not NULL:
        // NULL means "never computed" and would send this row back through
        // the slow backfill path on the next refresh (see listSessions).
        defer { storePreview(sessionId: sessionId, text: "", sortOrder: nil) }
        // Mark every message dirty for cloud deletion BEFORE the DELETE so other
        // devices remove them on next sync. Without this, Clear Chat wipes
        // locally but iCloud re-hydrates the rows on the next pull.
        let selSql = "SELECT id FROM messages WHERE session_id = ?"
        var selStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, selSql, -1, &selStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(selStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(selStmt) == SQLITE_ROW {
                let msgId = String(cString: sqlite3_column_text(selStmt, 0))
                markDirty(recordType: "Message", recordId: msgId, operation: "delete")
            }
        }
        sqlite3_finalize(selStmt)

        let sql = "DELETE FROM messages WHERE session_id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    /// [T-ios-rerun-from-tool-block-position] Rewrite a single message row's
    /// parts in place. Used by retryFromToolBlock's sub-message cut: when the
    /// re-run anchor is a tool_use that is NOT the first block of its assistant
    /// turn, we keep the earlier blocks and must persist the trimmed parts back
    /// to that exact row (deleteMessagesAfter only drops whole rows after the
    /// boundary; it does not rewrite a kept row). Mirrors appendMessage's
    /// parts_json encoding.
    func updateMessageParts(messageId: String, parts: [ContentPart]) {
        // PER-SESSION: the row's session is resolved here once and reused by
        // the preview recompute at the end. This runs on every assistant-turn
        // finalize — the hottest path after appendMessages — and a FULL
        // rebuild here would re-mint every ChatSession value each turn,
        // undoing the incremental patch on exactly the path it exists for.
        // Falls back to FULL only if the row cannot be resolved.
        let previewSession = sessionIdForMessage(messageId)
        if let sid = previewSession {
            // PER-SESSION: parts rewrite on a known session.
            invalidateSessionListCache(sessionId: sid)
        } else {
            // FULL: row could not be resolved — conservative fallback.
            invalidateSessionListCache()
        }
        let partsJSON: Data
        do {
            partsJSON = try JSONEncoder().encode(parts)
        } catch {
            logger.error("[updateMessageParts] encode failed id=\(messageId.prefix(8)): \(error)")
            return
        }
        // [T-ios-listsessions-part-flags] keep the bitmask in lockstep with parts_json.
        let partFlags = Self.partFlags(for: parts)
        let sql = "UPDATE messages SET parts_json = ?, updated_at = ?, part_flags = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            guard Self.bindJSON(partsJSON, to: stmt, at: 1) == SQLITE_OK else {
                sqlite3_finalize(stmt)
                logger.error("[updateMessageParts] failed to bind message JSON")
                return
            }
            sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970)
            sqlite3_bind_int64(stmt, 3, Int64(partFlags))
            sqlite3_bind_text(stmt, 4, (messageId as NSString).utf8String, -1, nil)
            let rc = sqlite3_step(stmt)
            logger.info("[updateMessageParts] id=\(messageId.prefix(8)) parts=\(parts.count) stepRC=\(rc)")
        }
        sqlite3_finalize(stmt)
        // Mark dirty so the rewritten row syncs to iCloud.
        markDirty(recordType: "Message", recordId: messageId)
        // [T-ios-listsessions-perf] Rewriting a message's parts can change the
        // preview in either direction (text replaced, or emptied out), so
        // recompute rather than fold forward.
        if let sid = previewSession { recomputeStoredPreview(sessionId: sid) }
    }

    /// Delete all message rows AFTER the first `keepCount` rows (ordered by
    /// sort_order). Callers pass `agentHistory.count` meaning "keep the first N
    /// rows"; they do NOT pass a sort_order value.
    ///
    /// [T-19-chat-content-lost-34328] This used to treat `keepCount` directly as
    /// the sort_order cutoff (`DELETE WHERE sort_order >= keepCount`). That is
    /// only correct when sort_order is dense and 0-based (0..count-1). After a
    /// prune drops the oldest rows, min(sort_order) > 0 and the live range
    /// shifts right, so `keepCount` (a row COUNT) no longer equals
    /// `max(sort_order)+1`. A real session hit this: keepCount=2048 while
    /// maxSortOrder=2703 → the old `>= 2048` predicate nuked 656 still-live
    /// recent messages (count 2048→1392) — silent user-data loss on resend/edit.
    ///
    /// Fix: resolve the ACTUAL boundary sort_order = the sort_order of the
    /// keepCount-th row (ascending, 1-based), then delete strictly AFTER it.
    /// This is correct regardless of whether sort_order is dense or shifted.
    func deleteMessagesAfter(sessionId: String, keepCount: Int) {
        // PER-SESSION: truncates one session's tail, changing its preview only.
        invalidateSessionListCache(sessionId: sessionId)
        // [T-ios-listsessions-perf] A truncation can delete the very message
        // the preview came from, so the preview has to move BACKWARDS. The
        // incremental rule only ever moves it forward, so recompute here.
        defer { recomputeStoredPreview(sessionId: sessionId) }
        // DIAG: snapshot state before delete
        let beforeStats = sessionWriteStats(sessionId: sessionId)
        logger.warning("[EditSync] [DeleteAfter] ENTER sid=\(sessionId.prefix(8)) keepCount=\(keepCount) — before: count=\(beforeStats.count) maxSortOrder=\(beforeStats.maxSortOrder)")

        // keepCount <= 0 → keep nothing: delete every row. Use a boundary of
        // Int64.min so `sort_order > boundary` matches all rows.
        // Otherwise resolve the keepCount-th row's sort_order (OFFSET keepCount-1,
        // ascending). If there are <= keepCount rows, the SELECT returns no row
        // and we delete nothing.
        var boundarySortOrder: Int64? = nil  // nil → no row to delete after; keep all
        var deleteAll = false
        if keepCount <= 0 {
            deleteAll = true
        } else {
            // ORDER BY must match loadMessages / the repair canonical order
            // (sort_order ASC, created_at ASC, id ASC). sort_order CAN have
            // duplicates between repairs (remote-merge races; the prune path
            // even documents itself as "immune to sort_order duplicates"), so a
            // single-key sort could pick a different keepCount-th row than the
            // one the caller counted in agentHistory. Tie-breaking on
            // (created_at, id) keeps the boundary row identical to the caller's
            // view. The DELETE below still filters on `sort_order >`, so if the
            // boundary row shares its sort_order with later rows those rows are
            // NOT deleted — i.e. duplicates make truncation conservative (keep
            // more), never destructive.
            let boundarySql = """
                SELECT sort_order FROM messages
                WHERE session_id = ?
                ORDER BY sort_order ASC, created_at ASC, id ASC
                LIMIT 1 OFFSET ?
                """
            var bStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, boundarySql, -1, &bStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(bStmt, 1, (sessionId as NSString).utf8String, -1, nil)
                sqlite3_bind_int64(bStmt, 2, Int64(keepCount - 1))
                if sqlite3_step(bStmt) == SQLITE_ROW {
                    boundarySortOrder = sqlite3_column_int64(bStmt, 0)
                }
            }
            sqlite3_finalize(bStmt)
            // No keepCount-th row exists (session has <= keepCount rows): nothing
            // is after the kept set, so there is nothing to delete.
            if boundarySortOrder == nil {
                logger.warning("[EditSync] [DeleteAfter] DONE sid=\(sessionId.prefix(8)) keepCount=\(keepCount) — session has \(beforeStats.count) rows (<= keepCount), nothing to delete")
                return
            }
        }

        // Mark deleted messages for iCloud sync removal before deleting locally.
        let selectSql = deleteAll
            ? "SELECT id FROM messages WHERE session_id = ?"
            : "SELECT id FROM messages WHERE session_id = ? AND sort_order > ?"
        var selectStmt: OpaquePointer?
        var toDelete: [String] = []
        if sqlite3_prepare_v2(db, selectSql, -1, &selectStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(selectStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            if let boundary = boundarySortOrder {
                sqlite3_bind_int64(selectStmt, 2, boundary)
            }
            while sqlite3_step(selectStmt) == SQLITE_ROW {
                let msgId = String(cString: sqlite3_column_text(selectStmt, 0))
                toDelete.append(msgId)
                markDirty(recordType: "Message", recordId: msgId, operation: "delete")
                logger.warning("[EditSync] markDirty Message id=\(msgId.prefix(8)) op=delete — will push tombstone")
            }
        }
        sqlite3_finalize(selectStmt)

        let sql = deleteAll
            ? "DELETE FROM messages WHERE session_id = ?"
            : "DELETE FROM messages WHERE session_id = ? AND sort_order > ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
            if let boundary = boundarySortOrder {
                sqlite3_bind_int64(stmt, 2, boundary)
            }
            sqlite3_step(stmt)
        }
        let deletedRows = Int(sqlite3_changes(db))
        sqlite3_finalize(stmt)

        let afterStats = sessionWriteStats(sessionId: sessionId)
        let boundaryDesc = deleteAll ? "ALL" : String(boundarySortOrder ?? -1)
        logger.warning("[EditSync] [DeleteAfter] DONE sid=\(sessionId.prefix(8)) keepCount=\(keepCount) boundarySortOrder=\(boundaryDesc) deletedRows=\(deletedRows) toDeleteMarked=\(toDelete.count) — after: count=\(afterStats.count) maxSortOrder=\(afterStats.maxSortOrder)")
        if deletedRows > 0 {
            let idSample = toDelete.prefix(10).map { String($0.prefix(8)) }.joined(separator: ",")
            logger.warning("[EditSync] [DeleteAfter] deleted msg ids (first 10): \(idSample) — these tombstones should appear in next SyncCore outbound batch.deletes")
        }
    }
}

extension ChatStore {
    func stageConversationInput(_ message: RawMessage) -> Bool {
        guard sessionExists(id: message.sessionId),
              let payload = try? JSONEncoder().encode(message) else { return false }
        var stmt: OpaquePointer?
        let sql = "INSERT INTO conversation_inputs(id, session_id, payload) VALUES(?,?,?)"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: message.id)
        bindText(stmt, index: 2, value: message.sessionId)
        bindText(stmt, index: 3, value: String(decoding: payload, as: UTF8.self))
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func discardConversationInputs(sessionId: String) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM conversation_inputs WHERE session_id=?", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: sessionId)
        sqlite3_step(stmt)
    }

    func discardConversationInput(id: String) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM conversation_inputs WHERE id=?", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        sqlite3_step(stmt)
    }

    /// The actor serializes writers. Reuse the staged UUID so a crash between
    /// appending to history and removing the staging row cannot duplicate it.
    func commitConversationInput(_ message: RawMessage) -> Bool {
        if sessionIdForMessage(message.id) == nil {
            var stmt: OpaquePointer?
            let sql = "SELECT 1 FROM conversation_inputs WHERE id=? AND session_id=?"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
            bindText(stmt, index: 1, value: message.id)
            bindText(stmt, index: 2, value: message.sessionId)
            let staged = sqlite3_step(stmt) == SQLITE_ROW
            sqlite3_finalize(stmt)
            guard staged, sessionExists(id: message.sessionId) else { return false }
            guard appendMessage(message) else { return false }
        }
        guard sessionIdForMessage(message.id) == message.sessionId else { return false }
        discardConversationInput(id: message.id)
        return true
    }

    func recoverConversationInputs(sessionId: String) {
        var stmt: OpaquePointer?
        let sql = "SELECT payload FROM conversation_inputs WHERE session_id=? ORDER BY rowid"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        bindText(stmt, index: 1, value: sessionId)
        var saved: [RawMessage] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let data = Data(Self.colText(stmt, 0).utf8)
            if let message = try? JSONDecoder().decode(RawMessage.self, from: data),
               message.sessionId == sessionId, message.role == .user { saved.append(message) }
        }
        sqlite3_finalize(stmt)
        for message in saved { _ = commitConversationInput(message) }
    }
}
