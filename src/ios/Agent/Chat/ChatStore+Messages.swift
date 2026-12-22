//
//  ChatStore+Messages.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

private let logger = AppLogger(category: "ChatStore")

/// Latest unresolved model/turn error persisted on a session's tail message.
struct PersistedSessionError: Sendable, Equatable {
    let sessionId: String
    let error: String
    let createdAt: Date
}

extension ChatStore {
    // MARK: - Message CRUD

    func appendMessage(_ message: RawMessage) {
        appendMessages([message])
    }

    /// Batch-insert multiple messages in a single SQLite transaction.
    func appendMessages(_ messages: [RawMessage]) {
        guard !messages.isEmpty else { return }
        for sessionId in Set(messages.map(\.sessionId)) {
            invalidateSessionListCache(sessionId: sessionId)
        }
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
            return
        }
        let dbOK = (db != nil)
        let firstSid = messages.first?.sessionId.prefix(8) ?? "?"
        logger.info("[Store] appendMessages enter count=\(messages.count) dbOpen=\(dbOK) sid=\(firstSid)")

        let sql = """
            INSERT INTO messages (id, session_id, role, parts_json, created_at, token_usage, sort_order, reasoning_content, stream_interrupt_count, updated_at, error_info, part_flags, model_id, model_display_name, provider_type, provider_instance_id, reasoning_echo)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """

        exec("BEGIN TRANSACTION")

        var touchedSessions = Set<String>()
        for message in messages {
            let sortOrder = nextSortOrder(sessionId: message.sessionId)

            let partsJSON: String
            do {
                let data = try JSONEncoder().encode(message.parts)
                partsJSON = String(data: data, encoding: .utf8) ?? "[]"
            } catch {
                logger.error("Failed to encode message parts: \(error)")
                continue
            }
            let partFlags = Self.partFlags(for: message.parts)

            let usageJSON: String?
            if let usage = message.tokenUsage {
                usageJSON = (try? JSONEncoder().encode(usage)).flatMap { String(data: $0, encoding: .utf8) }
            } else {
                usageJSON = nil
            }

            var stmt: OpaquePointer?
            let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
            if prepRC == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (message.id as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 2, (message.sessionId as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 3, (message.role.rawValue as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 4, (partsJSON as NSString).utf8String, -1, nil)
                sqlite3_bind_double(stmt, 5, message.createdAt.timeIntervalSince1970)
                bindOptionalText(stmt, index: 6, value: usageJSON)
                sqlite3_bind_int64(stmt, 7, Int64(sortOrder))
                bindOptionalText(stmt, index: 8, value: message.reasoningContent)
                sqlite3_bind_int64(stmt, 9, Int64(message.streamInterruptCount))
                sqlite3_bind_double(stmt, 10, message.createdAt.timeIntervalSince1970)
                bindOptionalText(stmt, index: 11, value: message.errorInfo)
                sqlite3_bind_int64(stmt, 12, Int64(partFlags))
                bindOptionalText(stmt, index: 13, value: message.modelId)
                bindOptionalText(stmt, index: 14, value: message.modelDisplayName)
                bindOptionalText(stmt, index: 15, value: message.providerType)
                bindOptionalText(stmt, index: 16, value: message.providerInstanceId)
                bindOptionalText(stmt, index: 17, value: message.reasoningEchoJSON)
                let stepRC = sqlite3_step(stmt)
                if stepRC != SQLITE_DONE {
                    let errMsg = String(cString: sqlite3_errmsg(db))
                    logger.error("[Store] INSERT step failed rc=\(stepRC) sid=\(message.sessionId.prefix(8)) mid=\(message.id.prefix(8)) so=\(sortOrder) err=\(errMsg)")
                } else {
                    logger.info("[Store] INSERT ok sid=\(message.sessionId.prefix(8)) mid=\(message.id.prefix(8)) so=\(sortOrder) role=\(message.role.rawValue)")
                }
            } else {
                let errMsg = String(cString: sqlite3_errmsg(db))
                logger.error("[Store] INSERT prepare failed rc=\(prepRC) sid=\(message.sessionId.prefix(8)) err=\(errMsg)")
            }
            sqlite3_finalize(stmt)

            updateStoredPreview(
                sessionId: message.sessionId, parts: message.parts,
                partsJSON: partsJSON, role: message.role, sortOrder: sortOrder
            )

            touchedSessions.insert(message.sessionId)
            markDirty(recordType: "Message", recordId: message.id)
        }

        for sessionId in touchedSessions {
            touchSession(sessionId)
            markDirty(recordType: "Session", recordId: sessionId)
            pendingSyncSessionIds.insert(sessionId)
        }

        exec("COMMIT")

        for sessionId in touchedSessions {
            pruneOldMessages(sessionId: sessionId)
        }

        for sessionId in touchedSessions {
            NotificationCenter.default.post(name: .sessionDidUpdate, object: sessionId)
        }
    }

    /// Diagnostic helper: returns (count, maxSortOrder) for a session.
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
            guard let role = sqlite3_column_text(statement, 0), let json = sqlite3_column_text(statement, 1),
                  let parts = try? decoder.decode([ContentPart].self, from: Data(String(cString: json).utf8))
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

    /// Returns the persisted error for every session whose newest message row still carries `error_info`
    /// (the transcript's tail ordering).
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

    func loadMessages(sessionId: String) -> [RawMessage] {
        let totalStart = CFAbsoluteTimeGetCurrent()
        let sql = """
            SELECT id, session_id, role, parts_json, created_at, token_usage, reasoning_content, stream_interrupt_count, sort_order, error_info, model_id, model_display_name, provider_type, provider_instance_id, reasoning_echo
            FROM messages WHERE session_id = ? ORDER BY sort_order ASC, created_at ASC, id ASC
        """
        var stmt: OpaquePointer?
        var messages: [RawMessage] = []
        var jsonDecodeTime: Double = 0

        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        if prepareResult == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)

            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = String(cString: sqlite3_column_text(stmt, 0))
                let sessId = String(cString: sqlite3_column_text(stmt, 1))
                let roleStr = String(cString: sqlite3_column_text(stmt, 2))
                let partsStr = String(cString: sqlite3_column_text(stmt, 3))
                let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                let usageStr = sqlite3_column_text(stmt, 5).map { String(cString: $0) }

                guard let role = MessageRole(rawValue: roleStr) else { continue }

                let decodeStart = CFAbsoluteTimeGetCurrent()
                let parts: [ContentPart]
                if let data = partsStr.data(using: .utf8) {
                    parts = (try? JSONDecoder().decode([ContentPart].self, from: data)) ?? []
                } else {
                    parts = []
                }

                let tokenUsage: StoredTokenUsage?
                if let usageData = usageStr?.data(using: .utf8) {
                    tokenUsage = try? JSONDecoder().decode(StoredTokenUsage.self, from: usageData)
                } else {
                    tokenUsage = nil
                }
                jsonDecodeTime += CFAbsoluteTimeGetCurrent() - decodeStart

                let reasoningContent = sqlite3_column_text(stmt, 6).map { String(cString: $0) }

                let streamInterruptCount = Int(sqlite3_column_int64(stmt, 7))
                let sortOrder = Int(sqlite3_column_int64(stmt, 8))
                let errorInfo = sqlite3_column_text(stmt, 9).map { String(cString: $0) }
                var msg = RawMessage(
                    id: id, sessionId: sessId, role: role, parts: parts,
                    createdAt: createdAt, tokenUsage: tokenUsage,
                    reasoningContent: reasoningContent,
                    streamInterruptCount: streamInterruptCount
                )
                msg.sortOrder = sortOrder
                msg.errorInfo = errorInfo
                msg.modelId = sqlite3_column_text(stmt, 10).map { String(cString: $0) }
                msg.modelDisplayName = sqlite3_column_text(stmt, 11).map { String(cString: $0) }
                msg.reasoningEchoJSON = sqlite3_column_text(stmt, 14).map { String(cString: $0) }
                msg.providerType = sqlite3_column_text(stmt, 12).map { String(cString: $0) }
                msg.providerInstanceId = sqlite3_column_text(stmt, 13).map { String(cString: $0) }
                messages.append(msg)
            }
        } else {
            let errMsg = sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown"
            logger.error("[ChatStore.loadMessages] sqlite3_prepare_v2 FAILED for session \(sessionId): \(errMsg) (code=\(prepareResult))")
            sqlite3_finalize(stmt)
            stmt = nil
            let fallbackSql = """
                SELECT id, session_id, role, parts_json, created_at, token_usage
                FROM messages WHERE session_id = ? ORDER BY sort_order ASC, created_at ASC, id ASC
            """
            if sqlite3_prepare_v2(db, fallbackSql, -1, &stmt, nil) == SQLITE_OK {
                logger.info("[ChatStore.loadMessages] Fallback query succeeded for session \(sessionId)")
                sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, nil)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let id = String(cString: sqlite3_column_text(stmt, 0))
                    let sessId = String(cString: sqlite3_column_text(stmt, 1))
                    let roleStr = String(cString: sqlite3_column_text(stmt, 2))
                    let partsStr = String(cString: sqlite3_column_text(stmt, 3))
                    let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                    let usageStr = sqlite3_column_text(stmt, 5).map { String(cString: $0) }

                    guard let role = MessageRole(rawValue: roleStr) else { continue }

                    let decodeStart = CFAbsoluteTimeGetCurrent()
                    let parts: [ContentPart]
                    if let data = partsStr.data(using: .utf8) {
                        parts = (try? JSONDecoder().decode([ContentPart].self, from: data)) ?? []
                    } else {
                        parts = []
                    }
                    let tokenUsage: StoredTokenUsage?
                    if let usageData = usageStr?.data(using: .utf8) {
                        tokenUsage = try? JSONDecoder().decode(StoredTokenUsage.self, from: usageData)
                    } else {
                        tokenUsage = nil
                    }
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
        if totalElapsed > 20 {
            logger.info("[ChatStore.loadMessages] \(sessionId) — \(messages.count) messages in \(String(format: "%.1f", totalElapsed))ms (JSON decode: \(String(format: "%.1f", jsonElapsed))ms, SQL+IO: \(String(format: "%.1f", totalElapsed - jsonElapsed))ms)")
        }

        var sortOrders: [Int] = []
        let soSql = "SELECT sort_order FROM messages WHERE session_id = ? ORDER BY sort_order ASC, created_at ASC, id ASC"
        var soStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, soSql, -1, &soStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(soStmt, 1, (sessionId as NSString).utf8String, -1, nil)
            while sqlite3_step(soStmt) == SQLITE_ROW {
                sortOrders.append(Int(sqlite3_column_int64(soStmt, 0)))
            }
        }
        sqlite3_finalize(soStmt)
        if !sortOrders.isEmpty {
            let uniq = Set(sortOrders)
            let dupCount = sortOrders.count - uniq.count
            let minSo = sortOrders.first!
            let maxSo = sortOrders.last!
            let expectedIfDense = maxSo - minSo + 1
            let gaps = expectedIfDense - sortOrders.count
            if dupCount > 0 || gaps > 0 {
                var counts: [Int: Int] = [:]
                for so in sortOrders { counts[so, default: 0] += 1 }
                let dupSamples = counts.filter { $0.value > 1 }.sorted(by: { $0.key < $1.key }).prefix(20)
                let dupStr = dupSamples.map { "\($0.key)×\($0.value)" }.joined(separator: ",")
                logger.error("[SortOrder] ANOMALY sid=\(sessionId.prefix(8)) count=\(sortOrders.count) uniq=\(uniq.count) dup=\(dupCount) min=\(minSo) max=\(maxSo) gaps=\(gaps)")
                logger.error("[SortOrder] duplicates (first 20): \(dupStr)")
                let headSO = sortOrders.prefix(15).map(String.init).joined(separator: ",")
                let tailSO = sortOrders.suffix(5).map(String.init).joined(separator: ",")
                logger.error("[SortOrder] head 15: \(headSO)")
                logger.error("[SortOrder] tail 5:  \(tailSO)")
            }
        }

        return messages
    }

    /// Returns the set of session ids whose agent loop was left interrupted, derived purely from the
    /// persisted message tail.
    func interruptedSessionIds() -> Set<String> {
        Set(interruptedSessionsWithTailDate().keys)
    }

    /// Same scan as `interruptedSessionIds`, but each id carries the `created_at` of the interrupted tail
    /// message - i.e.
    func interruptedSessionsWithTailDate() -> [String: Date] {
        let sql = """
            SELECT m.session_id, m.role, m.parts_json, m.created_at
            FROM messages m
            WHERE m.sort_order = (
                SELECT MAX(m2.sort_order) FROM messages m2 WHERE m2.session_id = m.session_id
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
        var lastBySession: [String: (role: MessageRole, parts: [ContentPart], createdAt: Double)] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let sid = String(cString: sqlite3_column_text(stmt, 0))
            let roleStr = String(cString: sqlite3_column_text(stmt, 1))
            let partsStr = String(cString: sqlite3_column_text(stmt, 2))
            let createdAt = sqlite3_column_double(stmt, 3)
            guard let role = MessageRole(rawValue: roleStr) else { continue }
            let parts: [ContentPart] = partsStr.data(using: .utf8)
                .flatMap { try? JSONDecoder().decode([ContentPart].self, from: $0) } ?? []
            lastBySession[sid] = (role, parts, createdAt)
        }

        for (sid, entry) in lastBySession {
            if Self.isInterruptedTail(role: entry.role, parts: entry.parts) {
                result[sid] = entry.createdAt > 0
                    ? Date(timeIntervalSince1970: entry.createdAt)
                    : Date()
            }
        }
        logger.info("[ChatStore.interruptedSessionIds] scanned \(lastBySession.count) sessions → \(result.count) interrupted")
        return result
    }

    /// The interrupted-tail predicate, factored out so it stays identical to `loadSession`'s inline logic.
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
        invalidateSessionListCache(sessionId: sessionId)
        defer { storePreview(sessionId: sessionId, text: "", sortOrder: nil) }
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

    /// Rewrite a single message row's parts in place.
    func updateMessageParts(messageId: String, parts: [ContentPart]) {
        let previewSession = sessionIdForMessage(messageId)
        if let sid = previewSession {
            invalidateSessionListCache(sessionId: sid)
        } else {
            invalidateSessionListCache()
        }
        let partsJSON: String
        do {
            let data = try JSONEncoder().encode(parts)
            partsJSON = String(data: data, encoding: .utf8) ?? "[]"
        } catch {
            logger.error("[updateMessageParts] encode failed id=\(messageId.prefix(8)): \(error)")
            return
        }
        let partFlags = Self.partFlags(for: parts)
        let sql = "UPDATE messages SET parts_json = ?, updated_at = ?, part_flags = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (partsJSON as NSString).utf8String, -1, nil)
            sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970)
            sqlite3_bind_int64(stmt, 3, Int64(partFlags))
            sqlite3_bind_text(stmt, 4, (messageId as NSString).utf8String, -1, nil)
            let rc = sqlite3_step(stmt)
            logger.info("[updateMessageParts] id=\(messageId.prefix(8)) parts=\(parts.count) stepRC=\(rc)")
        }
        sqlite3_finalize(stmt)
        markDirty(recordType: "Message", recordId: messageId)
        if let sid = previewSession { recomputeStoredPreview(sessionId: sid) }
    }

    /// Delete all message rows AFTER the first `keepCount` rows (ordered by sort_order).
    func deleteMessagesAfter(sessionId: String, keepCount: Int) {
        invalidateSessionListCache(sessionId: sessionId)
        defer { recomputeStoredPreview(sessionId: sessionId) }
        let beforeStats = sessionWriteStats(sessionId: sessionId)
        logger.warning("[EditSync] [DeleteAfter] ENTER sid=\(sessionId.prefix(8)) keepCount=\(keepCount) — before: count=\(beforeStats.count) maxSortOrder=\(beforeStats.maxSortOrder)")

        var boundarySortOrder: Int64? = nil
        var deleteAll = false
        if keepCount <= 0 {
            deleteAll = true
        } else {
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
            if boundarySortOrder == nil {
                logger.warning("[EditSync] [DeleteAfter] DONE sid=\(sessionId.prefix(8)) keepCount=\(keepCount) — session has \(beforeStats.count) rows (<= keepCount), nothing to delete")
                return
            }
        }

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
