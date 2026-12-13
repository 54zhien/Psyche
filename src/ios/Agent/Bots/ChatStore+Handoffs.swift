//
//  ChatStore+Handoffs.swift
//  Psyche - Bot-to-Bot handoff ledger persistence (Agent/Bots)
//
//  SQLite CRUD & queries for `bot_handoffs` (extension on `ChatStore`
//  living inside the synchronized `Agent/Bots/` group).
//

import Foundation
import SQLite3
import os.log

private let logger = AppLogger(category: "ChatStore")

extension ChatStore {
    private static let handoffSelectColumns = """
        id, root_id, parent_id, depth, origin_kind, origin_quote,
        requester_bot_id, requester_thread_id, requester_is_chief,
        assignee_bot_id, assignee_thread_id, destination_kind, room_id,
        mode, reply, brief, done_when, rework, fan_out,
        status, outcome, outcome_detail, result,
        question, answer, answered_by_bot_id,
        executions, created_at, started_at, last_activity_at, finished_at, reported_at
        """

    // MARK: - Writes

    func upsertHandoff(_ record: BotHandoffRecord) {
        let originKindRaw = record.originKind.rawValue
        let destinationKindRaw = record.destinationKind.rawValue
        let modeRaw = record.mode.rawValue
        let replyRaw = record.reply.rawValue
        let statusRaw = record.status.rawValue
        let outcomeRaw = record.outcome?.rawValue

        let sql = """
            INSERT INTO bot_handoffs (
                \(Self.handoffSelectColumns)
            ) VALUES (
                ?, ?, ?, ?, ?, ?,
                ?, ?, ?,
                ?, ?, ?, ?,
                ?, ?, ?, ?, ?, ?,
                ?, ?, ?, ?,
                ?, ?, ?,
                ?, ?, ?, ?, ?, ?
            )
            ON CONFLICT(id) DO UPDATE SET
                root_id = excluded.root_id,
                parent_id = excluded.parent_id,
                depth = excluded.depth,
                origin_kind = excluded.origin_kind,
                origin_quote = excluded.origin_quote,
                requester_bot_id = excluded.requester_bot_id,
                requester_thread_id = excluded.requester_thread_id,
                requester_is_chief = excluded.requester_is_chief,
                assignee_bot_id = excluded.assignee_bot_id,
                assignee_thread_id = excluded.assignee_thread_id,
                destination_kind = excluded.destination_kind,
                room_id = excluded.room_id,
                mode = excluded.mode,
                reply = excluded.reply,
                brief = excluded.brief,
                done_when = excluded.done_when,
                rework = excluded.rework,
                fan_out = excluded.fan_out,
                status = excluded.status,
                outcome = excluded.outcome,
                outcome_detail = excluded.outcome_detail,
                result = excluded.result,
                question = excluded.question,
                answer = excluded.answer,
                answered_by_bot_id = excluded.answered_by_bot_id,
                executions = excluded.executions,
                started_at = excluded.started_at,
                last_activity_at = excluded.last_activity_at,
                finished_at = excluded.finished_at,
                reported_at = excluded.reported_at
            """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            logger.error("[Handoffs] upsertHandoff prepare failed: \(err)")
            sqlite3_finalize(stmt)
            return
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (record.id as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 2, (record.rootId as NSString).utf8String, -1, nil)
        bindOptionalText(stmt, index: 3, value: record.parentId)
        sqlite3_bind_int(stmt, 4, Int32(record.depth))
        sqlite3_bind_text(stmt, 5, (originKindRaw as NSString).utf8String, -1, nil)
        bindOptionalText(stmt, index: 6, value: record.originQuote)

        sqlite3_bind_text(stmt, 7, (record.requesterBotId as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 8, (record.requesterThreadId as NSString).utf8String, -1, nil)
        sqlite3_bind_int(stmt, 9, record.requesterIsChief ? 1 : 0)

        sqlite3_bind_text(stmt, 10, (record.assigneeBotId as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 11, (record.assigneeThreadId as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 12, (destinationKindRaw as NSString).utf8String, -1, nil)
        bindOptionalText(stmt, index: 13, value: record.roomId)

        sqlite3_bind_text(stmt, 14, (modeRaw as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 15, (replyRaw as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 16, (record.brief as NSString).utf8String, -1, nil)
        bindOptionalText(stmt, index: 17, value: record.doneWhen)
        sqlite3_bind_int(stmt, 18, record.rework ? 1 : 0)
        bindOptionalText(stmt, index: 19, value: record.fanOut)

        sqlite3_bind_text(stmt, 20, (statusRaw as NSString).utf8String, -1, nil)
        bindOptionalText(stmt, index: 21, value: outcomeRaw)
        bindOptionalText(stmt, index: 22, value: record.outcomeDetail)
        sqlite3_bind_text(stmt, 23, (record.result as NSString).utf8String, -1, nil)

        bindOptionalText(stmt, index: 24, value: record.question)
        bindOptionalText(stmt, index: 25, value: record.answer)
        bindOptionalText(stmt, index: 26, value: record.answeredByBotId)

        sqlite3_bind_int(stmt, 27, Int32(record.executions))
        sqlite3_bind_double(stmt, 28, record.createdAt)
        bindOptionalDouble(stmt, index: 29, value: record.startedAt)
        sqlite3_bind_double(stmt, 30, record.lastActivityAt)
        bindOptionalDouble(stmt, index: 31, value: record.finishedAt)
        bindOptionalDouble(stmt, index: 32, value: record.reportedAt)

        if sqlite3_step(stmt) != SQLITE_DONE {
            let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            logger.error("[Handoffs] upsertHandoff step failed for \(record.id): \(err)")
        }
    }

    @discardableResult
    func pruneTerminalHandoffs(olderThan cutoff: TimeInterval) -> Int {
        let sql = """
            DELETE FROM bot_handoffs
            WHERE status IN ('completed', 'failed', 'cancelled')
              AND COALESCE(finished_at, last_activity_at, created_at) < ?
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return 0
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, cutoff)
        guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
        return Int(sqlite3_changes(db))
    }

    // MARK: - Reads

    func getHandoff(_ id: String) -> BotHandoffRecord? {
        let sql = "SELECT \(Self.handoffSelectColumns) FROM bot_handoffs WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeHandoffRow(stmt)
    }

    func listHandoffs(rootId: String) -> [BotHandoffRecord] {
        let sql = """
            SELECT \(Self.handoffSelectColumns)
            FROM bot_handoffs
            WHERE root_id = ?
            ORDER BY created_at ASC
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return []
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (rootId as NSString).utf8String, -1, nil)
        return collectHandoffRows(stmt)
    }

    func listChildHandoffs(parentId: String) -> [BotHandoffRecord] {
        let sql = """
            SELECT \(Self.handoffSelectColumns)
            FROM bot_handoffs
            WHERE parent_id = ?
            ORDER BY created_at ASC
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return []
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (parentId as NSString).utf8String, -1, nil)
        return collectHandoffRows(stmt)
    }

    func listActiveHandoffs() -> [BotHandoffRecord] {
        let sql = """
            SELECT \(Self.handoffSelectColumns)
            FROM bot_handoffs
            WHERE status NOT IN ('completed', 'failed', 'cancelled')
            ORDER BY created_at ASC
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return []
        }
        defer { sqlite3_finalize(stmt) }
        return collectHandoffRows(stmt)
    }

    func listHandoffsInThread(_ threadId: String, openOnly: Bool = false) -> [BotHandoffRecord] {
        let openFilter = openOnly
            ? " AND status NOT IN ('completed', 'failed', 'cancelled')"
            : ""
        let sql = """
            SELECT \(Self.handoffSelectColumns)
            FROM bot_handoffs
            WHERE (requester_thread_id = ? OR assignee_thread_id = ?)\(openFilter)
            ORDER BY created_at ASC
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return []
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (threadId as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 2, (threadId as NSString).utf8String, -1, nil)
        return collectHandoffRows(stmt)
    }

    // MARK: - Helpers

    private func bindOptionalDouble(_ stmt: OpaquePointer?, index: Int32, value: TimeInterval?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func collectHandoffRows(_ stmt: OpaquePointer?) -> [BotHandoffRecord] {
        var rows: [BotHandoffRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let record = decodeHandoffRow(stmt) {
                rows.append(record)
            }
        }
        return rows
    }

    private func decodeHandoffRow(_ stmt: OpaquePointer?) -> BotHandoffRecord? {
        guard let stmt else { return nil }
        let id = Self.colText(stmt, 0)
        guard !id.isEmpty else { return nil }

        let startedAt: TimeInterval? = sqlite3_column_type(stmt, 28) != SQLITE_NULL
            ? sqlite3_column_double(stmt, 28) : nil
        let finishedAt: TimeInterval? = sqlite3_column_type(stmt, 30) != SQLITE_NULL
            ? sqlite3_column_double(stmt, 30) : nil
        let reportedAt: TimeInterval? = sqlite3_column_type(stmt, 31) != SQLITE_NULL
            ? sqlite3_column_double(stmt, 31) : nil

        return BotHandoffRecord(
            id: id,
            rootId: Self.colText(stmt, 1),
            parentId: Self.colTextOpt(stmt, 2),
            depth: Int(sqlite3_column_int64(stmt, 3)),
            originKind: BotHandoffOriginKind(rawValue: Self.colText(stmt, 4)) ?? .person,
            originQuote: Self.colTextOpt(stmt, 5),
            requesterBotId: Self.colText(stmt, 6),
            requesterThreadId: Self.colText(stmt, 7),
            requesterIsChief: sqlite3_column_int(stmt, 8) != 0,
            assigneeBotId: Self.colText(stmt, 9),
            assigneeThreadId: Self.colText(stmt, 10),
            destinationKind: BotHandoffDestinationKind(rawValue: Self.colText(stmt, 11)) ?? .workThread,
            roomId: Self.colTextOpt(stmt, 12),
            mode: BotHandoffMode(rawValue: Self.colText(stmt, 13)) ?? .work,
            reply: BotHandoffReply(rawValue: Self.colText(stmt, 14)) ?? .resume,
            brief: Self.colText(stmt, 15),
            doneWhen: Self.colTextOpt(stmt, 16),
            rework: sqlite3_column_int(stmt, 17) != 0,
            fanOut: Self.colTextOpt(stmt, 18),
            status: BotHandoffStatus(rawValue: Self.colText(stmt, 19)) ?? .queued,
            outcome: Self.colTextOpt(stmt, 20).flatMap(BotHandoffOutcome.init(rawValue:)),
            outcomeDetail: Self.colTextOpt(stmt, 21),
            result: Self.colText(stmt, 22),
            question: Self.colTextOpt(stmt, 23),
            answer: Self.colTextOpt(stmt, 24),
            answeredByBotId: Self.colTextOpt(stmt, 25),
            executions: Int(sqlite3_column_int64(stmt, 26)),
            createdAt: sqlite3_column_double(stmt, 27),
            startedAt: startedAt,
            lastActivityAt: sqlite3_column_double(stmt, 29),
            finishedAt: finishedAt,
            reportedAt: reportedAt
        )
    }
}
