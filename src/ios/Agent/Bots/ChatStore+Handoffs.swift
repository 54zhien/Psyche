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
        executions, created_at, started_at, last_activity_at, finished_at, reported_at, dialogue_json
        """

    /// Resolve the *actual* source of a tool call or callback. An active
    /// one-to-one chat is never a fallback for a deleted or closed room.
    func handoffEndpoint(botId: String, threadId: String) -> (bot: BotProfile, roomId: String?)? {
        guard let session = getSession(threadId), session.botId == botId,
              !session.isArchivedBotSegment,
              let bot = getBot(botId), !bot.isPrivate else { return nil }
        if session.source == "bot" { return (bot, nil) }
        guard session.source == "room",
              let roomId = BotRoom.roomId(sessionId: threadId, botId: botId),
              let room = getRoom(roomId), !room.threadClosed,
              room.memberBotIds.contains(botId) else { return nil }
        return (bot, roomId)
    }

    /// Only the requesting member speaks in the room. Do not broadcast the
    /// outside Bot's assignment or turn its reply into new @mention triggers.
    func appendHandoffRoomReply(parent: BotHandoffRecord, text: String) -> Bool {
        guard parent.parentId == nil, let roomId = parent.roomId,
              let origin = handoffEndpoint(botId: parent.assigneeBotId, threadId: parent.assigneeThreadId),
              origin.roomId == roomId else { return false }
        let reply = BotRoomEngine.roomTurnReply([text])
        guard !reply.isEmpty else { return false }
        appendRoomMessage(BotRoomMessage(
            id: "handoff-\(parent.id)-\(parent.executions)",
            roomId: roomId,
            senderKind: .bot,
            senderId: origin.bot.id,
            senderName: origin.bot.name,
            text: reply
        ))
        return true
    }

    /// Keep provider errors and internal envelopes out of the public room.
    func appendHandoffRoomFailure(parent: BotHandoffRecord) -> Bool {
        guard parent.parentId == nil, let roomId = parent.roomId,
              let origin = handoffEndpoint(botId: parent.assigneeBotId, threadId: parent.assigneeThreadId),
              origin.roomId == roomId else { return false }
        appendRoomMessage(BotRoomMessage(
            id: "handoff-\(parent.id)-\(parent.executions)",
            roomId: roomId,
            senderKind: .system,
            senderId: origin.bot.id,
            senderName: origin.bot.name,
            text: AppLocalized("Unable to deliver the reply. Please try again.")
        ))
        return true
    }

    // MARK: - Writes

    /// Save a fan-out and its waiting parent in the same SQLite snapshot.
    /// Neither a tick nor a fast reply can see a partially admitted batch.
    func saveHandoffBatch(_ records: [BotHandoffRecord]) -> Bool {
        guard sqlite3_exec(db, "SAVEPOINT handoff_batch", nil, nil, nil) == SQLITE_OK else { return false }
        if records.allSatisfy({ upsertHandoff($0) }),
           sqlite3_exec(db, "RELEASE handoff_batch", nil, nil, nil) == SQLITE_OK {
            return true
        }
        exec("ROLLBACK TO handoff_batch")
        exec("RELEASE handoff_batch")
        return false
    }

    @discardableResult
    func upsertHandoff(_ record: BotHandoffRecord) -> Bool {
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
                ?, ?, ?, ?, ?, ?, ?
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
                reported_at = excluded.reported_at,
                dialogue_json = excluded.dialogue_json
            """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            logger.error("[Handoffs] upsertHandoff prepare failed: \(err)")
            sqlite3_finalize(stmt)
            return false
        }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: record.id)
        bindText(stmt, index: 2, value: record.rootId)
        bindOptionalText(stmt, index: 3, value: record.parentId)
        sqlite3_bind_int(stmt, 4, Int32(record.depth))
        bindText(stmt, index: 5, value: originKindRaw)
        bindOptionalText(stmt, index: 6, value: record.originQuote)

        bindText(stmt, index: 7, value: record.requesterBotId)
        bindText(stmt, index: 8, value: record.requesterThreadId)
        sqlite3_bind_int(stmt, 9, record.requesterIsChief ? 1 : 0)

        bindText(stmt, index: 10, value: record.assigneeBotId)
        bindText(stmt, index: 11, value: record.assigneeThreadId)
        bindText(stmt, index: 12, value: destinationKindRaw)
        bindOptionalText(stmt, index: 13, value: record.roomId)

        bindText(stmt, index: 14, value: modeRaw)
        bindText(stmt, index: 15, value: replyRaw)
        bindText(stmt, index: 16, value: record.brief)
        bindOptionalText(stmt, index: 17, value: record.doneWhen)
        sqlite3_bind_int(stmt, 18, record.rework ? 1 : 0)
        bindOptionalText(stmt, index: 19, value: record.fanOut)

        bindText(stmt, index: 20, value: statusRaw)
        bindOptionalText(stmt, index: 21, value: outcomeRaw)
        bindOptionalText(stmt, index: 22, value: record.outcomeDetail)
        bindText(stmt, index: 23, value: record.result)

        bindOptionalText(stmt, index: 24, value: record.question)
        bindOptionalText(stmt, index: 25, value: record.answer)
        bindOptionalText(stmt, index: 26, value: record.answeredByBotId)

        sqlite3_bind_int(stmt, 27, Int32(record.executions))
        sqlite3_bind_double(stmt, 28, record.createdAt)
        bindOptionalDouble(stmt, index: 29, value: record.startedAt)
        sqlite3_bind_double(stmt, 30, record.lastActivityAt)
        bindOptionalDouble(stmt, index: 31, value: record.finishedAt)
        bindOptionalDouble(stmt, index: 32, value: record.reportedAt)
        let dialogue = record.dialogue.flatMap { try? JSONEncoder().encode($0) }
        bindOptionalText(stmt, index: 33, value: dialogue.flatMap { String(data: $0, encoding: .utf8) })

        if sqlite3_step(stmt) != SQLITE_DONE {
            let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            logger.error("[Handoffs] upsertHandoff step failed for \(record.id): \(err)")
            return false
        }
        return true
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
        bindText(stmt, index: 1, value: id)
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
        bindText(stmt, index: 1, value: rootId)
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
        bindText(stmt, index: 1, value: parentId)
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
        bindText(stmt, index: 1, value: threadId)
        bindText(stmt, index: 2, value: threadId)
        return collectHandoffRows(stmt)
    }

    func peerExchanges(sessionId: String) -> [BotPeerExchange] {
        guard let session = getSession(sessionId), session.source == "bot", let botId = session.botId else { return [] }
        return peerExchanges(filter: "requester_thread_id = ? OR assignee_thread_id = ?", ids: [sessionId, sessionId])
            .filter { $0.requesterBotId == botId || $0.assigneeBotId == botId }
    }

    func peerExchanges(roomId: String) -> [BotPeerExchange] {
        guard let room = getRoom(roomId), !room.memberBotIds.isEmpty else { return [] }
        let sessions = room.memberBotIds.map { BotRoom.sessionId(roomId: roomId, botId: $0) }
        let placeholders = Array(repeating: "?", count: sessions.count).joined(separator: ",")
        return peerExchanges(filter: "requester_thread_id IN (\(placeholders))", ids: sessions)
    }

    private func peerExchanges(filter: String, ids: [String]) -> [BotPeerExchange] {
        let sql = """
            SELECT \(Self.handoffSelectColumns)
            FROM bot_handoffs
            WHERE parent_id IS NOT NULL AND (\(filter))
              AND requester_bot_id IN (SELECT id FROM bots WHERE is_private = 0)
              AND assignee_bot_id IN (SELECT id FROM bots WHERE is_private = 0)
            ORDER BY created_at ASC, id ASC
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        for (index, id) in ids.enumerated() {
            bindText(stmt, index: Int32(index + 1), value: id)
        }
        return BotPeerExchange.summaries(collectHandoffRows(stmt), forThreads: Set(ids))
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

        var record = BotHandoffRecord(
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
        if let json = Self.colTextOpt(stmt, 32) {
            record.dialogue = try? JSONDecoder().decode([BotPeerMessage].self, from: Data(json.utf8))
        }
        return record
    }
}
