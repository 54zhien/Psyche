//
//  ChatStore+SessionList.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

private let iCloudLogger = AppLogger(category: "iCloud")

extension ChatStore {
    // MARK: - Safe column readers


    /// Non-optional TEXT column → String.
    static func colText(_ stmt: OpaquePointer?, _ col: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, col) else { return "" }
        let len = Int(sqlite3_column_bytes(stmt, col))
        guard len > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
    }

    /// Nullable TEXT column → String?.
    static func colTextOpt(_ stmt: OpaquePointer?, _ col: Int32) -> String? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, col) else { return nil }
        let len = Int(sqlite3_column_bytes(stmt, col))
        guard len > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
    }

    /// Parameter limit: cap the number of rows returned, newest first. `nil` (the default) keeps the
    /// full-list behaviour every existing caller relies on, byte for byte.
    func listSessions(limit: Int? = nil) -> [ChatSession] {
        #if DEBUG
        let qLabel = String(cString: __dispatch_queue_get_label(nil))
        let tDesc = Thread.current.description
        let isMain = Thread.isMainThread
        iCloudLogger.info("[ChatStore.listSessions] ENTER queue='\(qLabel)' isMain=\(isMain) thread=\(tDesc.prefix(80))")
        defer {
            iCloudLogger.info("[ChatStore.listSessions] EXIT queue='\(qLabel)'")
        }
        #endif
        if limit == nil, !sessionListNeedsFullRebuild, let cached = sessionListCache {
            if dirtySessionIds.isEmpty { return cached }
            if let patched = patchedSessionList(cached, dirtyIds: dirtySessionIds) {
                sessionListCache = patched
                dirtySessionIds.removeAll()
                return patched
            }
        }
        let sql = Self.sessionListSQL(whereClause: "")
            + (limit.map { "\nLIMIT \(max(1, $0))" } ?? "")
        var stmt: OpaquePointer?
        var sessions: [ChatSession] = []
        var skippedRows = 0
        var previewBackfill: [(session: ChatSession, sortOrder: Int?)] = []

        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepareResult == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return sessionSnapshotAfterReadFailure(prepareResult, limit: limit)
        }
        var stepResult = sqlite3_step(stmt)
        while stepResult == SQLITE_ROW {
            defer { stepResult = sqlite3_step(stmt) }
            let id = Self.colText(stmt, 0)
            guard !id.isEmpty else {
                skippedRows += 1
                continue
            }
            let decoded = decodeSessionRow(stmt, id: id)
            sessions.append(decoded.session)
            if decoded.backfillPreview {
                previewBackfill.append((decoded.session, decoded.previewSortOrder))
            }
        }
        sqlite3_finalize(stmt)
        guard stepResult == SQLITE_DONE else {
            return sessionSnapshotAfterReadFailure(stepResult, limit: limit)
        }

        if !previewBackfill.isEmpty {
            exec("SAVEPOINT preview_backfill")
            for entry in previewBackfill {
                storePreview(sessionId: entry.session.id,
                             text: entry.session.lastMessage ?? "",
                             sortOrder: entry.sortOrder)
            }
            exec("RELEASE preview_backfill")
            iCloudLogger.info("[ChatStore.listSessions] backfilled \(previewBackfill.count) pre-upgrade session preview(s)")
        }

        if skippedRows > 0 {
            iCloudLogger.error("[ChatStore.listSessions] skipped \(skippedRows) unusable session row(s) with NULL/empty id — see T-ios-listsessions-cstring-trap")
        }

        if limit == nil {
            sessionListCache = sessions
            sessionListNeedsFullRebuild = false
            dirtySessionIds.removeAll()
        }
        return sessions
    }

    private func sessionSnapshotAfterReadFailure(_ result: Int32, limit: Int?) -> [ChatSession] {
        iCloudLogger.error("[ChatStore.listSessions] query failed with SQLite code \(result); keeping the last session snapshot")
        sessionListNeedsFullRebuild = true
        let snapshot = sessionListCache ?? []
        if let limit { return Array(snapshot.prefix(max(1, limit))) }
        return snapshot
    }


    /// The session-list SELECT, shared by the full rebuild (`whereClause` empty) and the incremental patch
    /// (`whereClause` = " WHERE s.id IN (?,?,…)").
    private static func sessionListSQL(whereClause: String) -> String {
        let asstMask = partFlagHasText | partFlagHasToolUse
        let userMask = partFlagHasText
        return """
            SELECT s.id, s.title, s.model_id, s.created_at, s.updated_at, s.category,
                   (SELECT m.parts_json FROM messages m
                     WHERE m.session_id = s.id
                       AND m.role = 'assistant'
                       AND (m.part_flags & \(asstMask)) != 0
                     ORDER BY m.sort_order DESC LIMIT 1),
                   (SELECT m.parts_json FROM messages m
                     WHERE m.session_id = s.id
                       AND m.role = 'user'
                       AND (m.part_flags & \(userMask)) != 0
                     ORDER BY m.sort_order DESC LIMIT 1),
                   s.source, s.last_synced_at,
                   s.remote_origin_device_id, s.pinned_at,
                   -- sort_order of the picked assistant/user rows, so the Swift
                   -- layer can prefer whichever is genuinely newer.
                   (SELECT m.sort_order FROM messages m
                     WHERE m.session_id = s.id
                       AND m.role = 'assistant'
                       AND (m.part_flags & \(asstMask)) != 0
                     ORDER BY m.sort_order DESC LIMIT 1),
                   (SELECT m.sort_order FROM messages m
                     WHERE m.session_id = s.id
                       AND m.role = 'user'
                       AND (m.part_flags & \(userMask)) != 0
                     ORDER BY m.sort_order DESC LIMIT 1),
                   -- Appended LAST on purpose: the decode below reads columns
                   -- by index, so a new column goes at the end to leave every
                   -- existing index untouched.
                   s.folder_id,
                   s.parent_session_id, s.parent_tool_use_id,
                   -- [T-ios-listsessions-perf] Appended LAST, same reason as
                   -- folder_id above: the decode reads by index.
                   s.preview_text, s.preview_sort_order,
                   -- WP-1: Bot segment columns, appended after 18 so every
                   -- existing column index (0..18) is untouched.
                   s.bot_id, s.segment_index, s.is_archived_segment
            FROM sessions s\(whereClause)
            ORDER BY s.updated_at DESC
            """
    }

    /// Decode one row of `sessionListSQL` into a ChatSession.
    private func decodeSessionRow(
        _ stmt: OpaquePointer?, id: String
    ) -> (session: ChatSession, backfillPreview: Bool, previewSortOrder: Int?) {
            let title = Self.colTextOpt(stmt, 1)
            let modelId = Self.colText(stmt, 2)
            let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
            let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
            let category = Self.colTextOpt(stmt, 5)
            let assistantRaw = Self.colTextOpt(stmt, 6)
            let userRaw = Self.colTextOpt(stmt, 7)
            let storedPreviewRaw = Self.colTextOpt(stmt, 17)
            let storedPreview = (storedPreviewRaw?.isEmpty ?? true) ? nil : storedPreviewRaw
            let hasStoredPreview = sqlite3_column_type(stmt, 17) != SQLITE_NULL

            let assistantText: String?
            let userText: String?
            if hasStoredPreview {
                assistantText = nil
                userText = nil
            } else {
                assistantText = assistantRaw.flatMap { extractTextFromPartsJSON($0) }
                userText = userRaw.flatMap { extractTextFromPartsJSON($0) }
            }
            let asstSortOrder: Int? = sqlite3_column_type(stmt, 12) != SQLITE_NULL
                ? Int(sqlite3_column_int64(stmt, 12)) : nil
            let userSortOrder: Int? = sqlite3_column_type(stmt, 13) != SQLITE_NULL
                ? Int(sqlite3_column_int64(stmt, 13)) : nil
            let lastMessage: String? = hasStoredPreview ? storedPreview : {
                switch (assistantText, userText) {
                case let (a?, u?):
                    if let ao = asstSortOrder, let uo = userSortOrder, uo > ao { return u }
                    return a
                case let (a?, nil): return a
                case let (nil, u?): return u
                default: return nil
                }
            }()
            let source = Self.colTextOpt(stmt, 8)
            let lastSyncedAt: Date? = sqlite3_column_type(stmt, 9) != SQLITE_NULL
                ? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9)) : nil
            let remoteDeviceId = Self.colTextOpt(stmt, 10)
            let pinnedAt: Date? = sqlite3_column_type(stmt, 11) != SQLITE_NULL
                ? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11)) : nil
            let folderId = Self.colTextOpt(stmt, 14)
            let parentSessionId = Self.colTextOpt(stmt, 15)
            let parentToolUseId = Self.colTextOpt(stmt, 16)
            let botId = Self.colTextOpt(stmt, 19)
            let segmentIndex: Int? = (botId != nil && sqlite3_column_type(stmt, 20) != SQLITE_NULL)
                ? Int(sqlite3_column_int64(stmt, 20)) : nil
            let isArchivedSegment: Bool? = (botId != nil && sqlite3_column_type(stmt, 21) != SQLITE_NULL)
                ? (sqlite3_column_int(stmt, 21) != 0) : nil

            var row = ChatSession(
                id: id, title: title, category: category, modelId: modelId,
                createdAt: createdAt, updatedAt: updatedAt, lastMessage: lastMessage,
                source: source, lastSyncedAt: lastSyncedAt,
                remoteDeviceId: remoteDeviceId, pinnedAt: pinnedAt,
                folderId: folderId
            )
            row.parentSessionId = parentSessionId
            row.parentToolUseId = parentToolUseId
            row.botId = botId
            row.segmentIndex = segmentIndex
            row.isArchivedSegment = isArchivedSegment
            let winningOrder: Int? = {
                guard !hasStoredPreview else { return nil }
                switch (assistantText, userText) {
                case (_?, _?):
                    if let ao = asstSortOrder, let uo = userSortOrder, uo > ao { return uo }
                    return asstSortOrder
                case (_?, nil): return asstSortOrder
                case (nil, _?): return userSortOrder
                default: return nil
                }
            }()
            return (row, !hasStoredPreview, winningOrder)
    }

    /// Re-query only `dirtyIds` and splice the results into `cached`, returning the re-sorted list - or nil
    /// if the statement could not be prepared.
    private func patchedSessionList(
        _ cached: [ChatSession], dirtyIds: Set<String>
    ) -> [ChatSession]? {
        let ids = Array(dirtyIds)
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let sql = Self.sessionListSQL(whereClause: " WHERE s.id IN (\(placeholders))")

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            iCloudLogger.error("[ChatStore.listSessions] incremental prepare failed — falling back to full rebuild")
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        for (i, id) in ids.enumerated() {
            sqlite3_bind_text(stmt, Int32(i + 1), (id as NSString).utf8String, -1, nil)
        }

        var refreshed: [String: ChatSession] = [:]
        var stepResult = sqlite3_step(stmt)
        while stepResult == SQLITE_ROW {
            defer { stepResult = sqlite3_step(stmt) }
            let id = Self.colText(stmt, 0)
            guard !id.isEmpty else { continue }
            refreshed[id] = decodeSessionRow(stmt, id: id).session
        }
        guard stepResult == SQLITE_DONE else { return nil }

        var out: [ChatSession] = []
        out.reserveCapacity(cached.count)
        for row in cached {
            guard dirtyIds.contains(row.id) else {
                out.append(row)
                continue
            }
            if let fresh = refreshed[row.id] { out.append(fresh) }
        }
        #if DEBUG
        let cachedIds = Set(cached.map(\.id))
        let unknown = dirtyIds.subtracting(cachedIds)
        if !unknown.isEmpty {
            iCloudLogger.error("[ChatStore.listSessions] incremental patch saw \(unknown.count) id(s) absent from the cache — a creation path is using the per-session invalidation it should not")
        }
        #endif

        out.sort {
            $0.updatedAt == $1.updatedAt ? $0.id > $1.id : $0.updatedAt > $1.updatedAt
        }
        return out
    }

    /// Query sync_devices table and check UserDefaults to find which remote devices have sync enabled.
    private func enabledRemoteDeviceIdsFromDefaults() -> Set<String> {
        let selfDeviceId = syncZoneName.replacingOccurrences(of: "device-", with: "")
        var ids = Set<String>()
        let sql = "SELECT device_id FROM sync_devices WHERE device_id != ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (selfDeviceId as NSString).utf8String, -1, nil)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let deviceId = String(cString: sqlite3_column_text(stmt, 0))
                if UserDefaults.standard.bool(forKey: "cloudSync.device.\(deviceId).enabled") {
                    ids.insert(deviceId)
                }
            }
        }
        sqlite3_finalize(stmt)
        return ids
    }


    /// Ordered, pre-compiled markdown-stripping regexes for session previews.
    func extractFullTextFromPartsJSON(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let parts = try? JSONDecoder().decode([ContentPart].self, from: data) else { return nil }
        var texts: [String] = []
        var hasMedia = false
        var toolUses: [ToolUse] = []
        var toolResults: [ToolResult] = []
        for part in parts {
            switch part {
            case .mediaRef:
                hasMedia = true
            case .toolUse(let tu):
                toolUses.append(tu)
            case .toolResult(let tr):
                toolResults.append(tr)
            case .text(var t) where !t.isEmpty:
                t = RawMessage.stripSystemReminders(t)
                if let start = t.range(of: "<user-attached-files>") {
                    let end = t.range(of: "</user-attached-files>")
                    let endBound = end?.upperBound ?? t.endIndex
                    t = String(t[t.startIndex..<start.lowerBound] + t[endBound...])
                }
                t = RawMessage.stripAttachmentMarkers(t)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { continue }
                texts.append(t)
            default:
                continue
            }
        }
        if !texts.isEmpty { return texts.joined(separator: "\n\n") }
        if hasMedia { return "[Image]" }
        if !toolUses.isEmpty {
            return toolUses.map { summarizeToolUse($0) }.joined(separator: ", ")
        }
        if !toolResults.isEmpty {
            return toolResults.map { tr in
                let preview = ToolTitleReminder.stripForDisplay(tr.output).prefix(200)
                return "[Tool result: \(preview)]"
            }.joined(separator: "\n")
        }
        return nil
    }

    func extractTextFromPartsJSON(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let parts = try? JSONDecoder().decode([ContentPart].self, from: data) else { return nil }
        var hasMedia = false
        var lastToolUse: ToolUse?
        var lastTextPreview: String?
        for part in parts {
            switch part {
            case .mediaRef:
                hasMedia = true
            case .toolUse(let tu):
                lastToolUse = tu
                continue
            case .text(var t) where !t.isEmpty:
                if !MarkdownStripper.utf8Contains(
                    t, "<\(AgentCallback.tag)", withinBytes: 4096
                ) {
                    t = MarkdownStripper.previewSource(t)
                }
                t = RawMessage.stripSystemReminders(t)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { continue }
                if let cb = AgentCallback.parse(t) {
                    lastTextPreview = String(cb.previewLine.prefix(100))
                    continue
                }
                if let start = t.range(of: "<user-attached-files>") {
                    let end = t.range(of: "</user-attached-files>")
                    let endBound = end?.upperBound ?? t.endIndex
                    t = String(t[t.startIndex..<start.lowerBound] + t[endBound...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                t = RawMessage.stripAttachmentMarkers(t)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { continue }
                let clean = MarkdownStripper.plainText(t, inlinePassCap: MarkdownStripper.inlinePassCap)
                    .trimmingCharacters(in: .whitespaces)
                guard !clean.isEmpty else { continue }
                lastTextPreview = String(clean.prefix(100))
            default:
                continue
            }
        }
        if let tu = lastToolUse { return summarizeToolUse(tu) }
        if let text = lastTextPreview { return text }
        if hasMedia { return "[Image]" }
        return nil
    }

    /// Build a short preview string for a tool_use block.
    private func summarizeToolUse(_ tu: ToolUse) -> String {
        let input: [String: Any] = {
            guard let d = tu.input.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            else { return [:] }
            return obj
        }()

        func str(_ key: String) -> String? {
            guard let v = input[key] as? String else { return nil }
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        func cap(_ s: String, _ n: Int = 100) -> String {
            return s.count > n ? String(s.prefix(n)) + "…" : s
        }

        if let title = str("tool_title") {
            return cap(title)
        }
        if let fixed = ToolDisplayTitle.fixed(forToolName: tu.name) {
            return cap(fixed)
        }

        switch tu.name {
        case "shell_execute":
            if let cmd = str("command") { return cap("$ " + cmd) }
        case "file_read":
            if let p = str("path") { return cap("Reading " + p) }
        case "file_write":
            if let p = str("path") { return cap("Writing " + p) }
        case "file_edit":
            if let p = str("path") { return cap("Editing " + p) }
        case "read_image":
            if let p = str("path") { return cap("Reading image " + p) }
        case "browser_use":
            let action = str("action") ?? "browse"
            if let url = str("url") { return cap("\(action) \(url)") }
            return cap("browser_use \(action)")
        case "memory_write":
            if let content = str("content") { return cap("memory_write: " + content) }
        case "memory_get":
            if let kw = input["keywords"] as? [Any] {
                let joined = kw.compactMap { $0 as? String }.joined(separator: ", ")
                if !joined.isEmpty { return cap("memory_get: " + joined) }
            }
            if let kw = str("keywords") { return cap("memory_get: " + kw) }
        case AIChatViewModel.listBotsToolName:
            return "list_bots"
        case AIChatViewModel.createBotToolName:
            if let name = str("name") { return cap("create_bot: " + name) }
            return "create_bot"
        case AIChatViewModel.updateBotProfileToolName:
            if let target = str("bot_id") ?? str("name") {
                return cap("update_bot_profile: " + target)
            }
            return "update_bot_profile"
        case AIChatViewModel.coordinateBotsToolName:
            if let bots = input["bot_ids"] as? [Any] {
                let names = bots.compactMap { $0 as? String }.joined(separator: ", ")
                if !names.isEmpty { return cap("coordinate_bots: " + names) }
            }
            return "coordinate_bots"
        case AIChatViewModel.handoffStatusToolName:
            if let hid = str("handoff_id") {
                return cap("handoff_status: " + hid)
            }
            return "handoff_status"
        case AIChatViewModel.listRoomsToolName:
            return "list_rooms"
        case AIChatViewModel.postToRoomToolName:
            if let rid = str("room_id") {
                return cap("post_to_room: " + rid)
            }
            return "post_to_room"
        case AIChatViewModel.createRoomToolName:
            if let name = str("name") {
                return cap("create_room: " + name)
            }
            return "create_room"
        case BotGuides.toolName:
            if let topic = str("topic") {
                return cap("read_guide: " + topic)
            }
            return "read_guide"
        default:
            break
        }

        return cap(Self.toolPreviewFallbackPrefix + tu.name)
    }

    /// "⚒︎ " = U+2692 HAMMER AND PICK + U+FE0E.
    static let toolPreviewFallbackPrefix = "\u{2692}\u{FE0E} "
}
