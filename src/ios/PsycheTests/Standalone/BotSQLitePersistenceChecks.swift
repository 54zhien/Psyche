//
//  BotSQLitePersistenceChecks.swift
//  PsycheTests - standalone real on-disk SQLite persistence regression checks for Bots
//
//  Compiles & runs with:
//    xcrun swiftc -parse-as-library src/ios/Agent/Bots/BotModels.swift \
//      src/ios/PsycheTests/Standalone/BotSQLitePersistenceChecks.swift \
//      -lsqlite3 \
//      -o "$RUNNER_TEMP/psyche-bot-sqlite-checks"
//    "$RUNNER_TEMP/psyche-bot-sqlite-checks"
//

import Foundation
import SQLite3

@main
enum BotSQLitePersistenceChecks {
    nonisolated(unsafe) static var failures = 0
    static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func readRepoFile(_ relativePath: String) -> String {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(relativePath)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            expect(false, "Could not read \(relativePath)")
            return ""
        }
        return text
    }

    static func exec(_ db: OpaquePointer?, _ sql: String) -> Bool {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errMsg)
            expect(false, "SQLite exec failed (\(rc)): \(msg) for SQL: \(sql)")
            return false
        }
        return true
    }

    static func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        value.withCString { cStr in
            sqlite3_bind_text(stmt, index, cStr, -1, sqliteTransient)
        }
    }

    static func bindOptionalText(_ stmt: OpaquePointer?, index: Int32, value: String?) {
        if let value {
            bindText(stmt, index: index, value: value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    static func colText(_ stmt: OpaquePointer?, _ col: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: ptr)
    }

    static func colTextOpt(_ stmt: OpaquePointer?, _ col: Int32) -> String? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, col) else { return nil }
        return String(cString: ptr)
    }

    static func encodeJSON<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeJSON<T: Decodable>(_ type: T.Type, from json: String) -> T? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    @discardableResult
    static func upsertBot(_ bot: BotProfile, into db: OpaquePointer?) -> Bool {
        let executionTargetJSON = encodeJSON(bot.executionTarget) ?? "{\"kind\":\"localIOS\"}"
        let toolPolicyJSON = encodeJSON(bot.toolPolicy)
            ?? "{\"shellEnabled\":true,\"browserEnabled\":true,\"memoryEnabled\":true,\"subAgentsEnabled\":true}"
        let sql = """
            INSERT INTO bots (
                id, name, icon, accent_hex, role_summary, is_main, is_private,
                pinned_at, execution_target_json, model_group_id,
                model_id_override, thinking_level_override, tool_policy_json,
                active_session_id, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                icon = excluded.icon,
                accent_hex = excluded.accent_hex,
                role_summary = excluded.role_summary,
                is_main = excluded.is_main,
                is_private = excluded.is_private,
                pinned_at = excluded.pinned_at,
                execution_target_json = excluded.execution_target_json,
                model_group_id = excluded.model_group_id,
                model_id_override = excluded.model_id_override,
                thinking_level_override = excluded.thinking_level_override,
                tool_policy_json = excluded.tool_policy_json,
                active_session_id = excluded.active_session_id,
                updated_at = excluded.updated_at
            """
        var stmt: OpaquePointer?
        var succeeded = false
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: bot.id)
            bindText(stmt, index: 2, value: bot.name)
            bindText(stmt, index: 3, value: bot.icon)
            bindOptionalText(stmt, index: 4, value: bot.accentHex)
            bindText(stmt, index: 5, value: bot.roleSummary)
            sqlite3_bind_int(stmt, 6, bot.isMain ? 1 : 0)
            sqlite3_bind_int(stmt, 7, bot.isPrivate ? 1 : 0)
            if let pinnedAt = bot.pinnedAt {
                sqlite3_bind_double(stmt, 8, pinnedAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 8)
            }
            bindText(stmt, index: 9, value: executionTargetJSON)
            bindOptionalText(stmt, index: 10, value: bot.modelGroupId)
            bindOptionalText(stmt, index: 11, value: bot.modelIdOverride)
            bindOptionalText(stmt, index: 12, value: bot.thinkingLevelOverrideRaw)
            bindText(stmt, index: 13, value: toolPolicyJSON)
            bindOptionalText(stmt, index: 14, value: bot.activeSessionId)
            sqlite3_bind_double(stmt, 15, bot.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 16, bot.updatedAt.timeIntervalSince1970)
            succeeded = sqlite3_step(stmt) == SQLITE_DONE
        }
        sqlite3_finalize(stmt)
        return succeeded
    }

    static func listBots(from db: OpaquePointer?) -> [BotProfile] {
        let sql = """
            SELECT id, name, icon, accent_hex, role_summary, is_main, is_private,
                   pinned_at, execution_target_json, model_group_id,
                   model_id_override, thinking_level_override, tool_policy_json,
                   active_session_id, created_at, updated_at
            FROM bots
            ORDER BY is_main DESC, (pinned_at IS NOT NULL) DESC, pinned_at DESC, updated_at DESC
            """
        var stmt: OpaquePointer?
        var bots: [BotProfile] = []
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = colText(stmt, 0)
                guard !id.isEmpty else { continue }
                let executionTarget = decodeJSON(BotExecutionTarget.self, from: colText(stmt, 8)) ?? .localIOS
                let toolPolicy = decodeJSON(BotToolPolicy.self, from: colText(stmt, 12)) ?? .default
                let pinnedAt: Date? = sqlite3_column_type(stmt, 7) != SQLITE_NULL
                    ? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)) : nil
                bots.append(BotProfile(
                    id: id,
                    name: colText(stmt, 1),
                    icon: colText(stmt, 2),
                    accentHex: colTextOpt(stmt, 3),
                    roleSummary: colText(stmt, 4),
                    isMain: sqlite3_column_int(stmt, 5) != 0,
                    isPrivate: sqlite3_column_int(stmt, 6) != 0,
                    pinnedAt: pinnedAt,
                    executionTarget: executionTarget,
                    modelGroupId: colTextOpt(stmt, 9),
                    modelIdOverride: colTextOpt(stmt, 10),
                    thinkingLevelOverrideRaw: colTextOpt(stmt, 11),
                    toolPolicy: toolPolicy,
                    activeSessionId: colTextOpt(stmt, 13),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 14)),
                    updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 15))
                ))
            }
        } else {
            expect(false, "listBots prepare failed")
        }
        sqlite3_finalize(stmt)
        return bots
    }

    static func main() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("psyche-bot-sqlite-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("bots-test.sqlite")
        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        expect(openRC == SQLITE_OK && db != nil, "Opened temp on-disk SQLite DB")

        let schemaOK = exec(db, """
            CREATE TABLE IF NOT EXISTS bots (
                id                      TEXT PRIMARY KEY,
                name                    TEXT NOT NULL,
                icon                    TEXT NOT NULL DEFAULT '',
                accent_hex              TEXT,
                role_summary            TEXT NOT NULL DEFAULT '',
                is_main                 INTEGER NOT NULL DEFAULT 0,
                is_private              INTEGER NOT NULL DEFAULT 0,
                pinned_at               REAL,
                execution_target_json   TEXT NOT NULL,
                model_group_id          TEXT,
                model_id_override       TEXT,
                thinking_level_override TEXT,
                tool_policy_json        TEXT NOT NULL,
                active_session_id       TEXT,
                created_at              REAL NOT NULL,
                updated_at              REAL NOT NULL
            )
            """)
        expect(schemaOK, "Created exact 16-column bots table")
        expect(exec(db, "CREATE INDEX IF NOT EXISTS idx_bots_updated_at ON bots(updated_at DESC)"), "Created bots index")

        let baseTime: TimeInterval = 1_700_000_000
        let mainBot = BotProfile(
            id: BotProfile.defaultMainId,
            name: "Psyche",
            icon: "✨",
            roleSummary: "Main assistant & coordinator",
            isMain: true,
            isPrivate: false,
            executionTarget: .localIOS,
            toolPolicy: .default,
            createdAt: Date(timeIntervalSince1970: baseTime),
            updatedAt: Date(timeIntervalSince1970: baseTime + 10)
        )

        let regularId = UUID().uuidString
        let regularPolicy = BotToolPolicy(
            shellEnabled: true,
            browserEnabled: false,
            memoryEnabled: true,
            subAgentsEnabled: true,
            allowedMCPServerIds: ["filesystem-\(UUID().uuidString.prefix(6))"],
            allowedSkillIds: ["code-review"]
        )
        let regularBot = BotProfile(
            id: regularId,
            name: "代码助手",
            icon: "💻",
            accentHex: "#7C5CFF",
            roleSummary: "Swift & Rust coding helper",
            isMain: false,
            isPrivate: false,
            executionTarget: .localIOS,
            modelGroupId: "grp-\(UUID().uuidString.prefix(8))",
            thinkingLevelOverrideRaw: "high",
            toolPolicy: regularPolicy,
            createdAt: Date(timeIntervalSince1970: baseTime + 1),
            updatedAt: Date(timeIntervalSince1970: baseTime + 100)
        )

        let pinnedId = UUID().uuidString
        let pinnedBot = BotProfile(
            id: pinnedId,
            name: "Pinned Researcher",
            icon: "🔬",
            roleSummary: "Deep research",
            isMain: false,
            isPrivate: false,
            pinnedAt: Date(timeIntervalSince1970: baseTime + 50),
            executionTarget: .localIOS,
            toolPolicy: .default,
            createdAt: Date(timeIntervalSince1970: baseTime + 2),
            updatedAt: Date(timeIntervalSince1970: baseTime + 20)
        )

        let privateId = UUID().uuidString
        let privateTarget = BotExecutionTarget.remoteHost(hostId: "host-\(UUID().uuidString.prefix(8))", agentKind: "opencode")
        let privatePolicy = BotToolPolicy(
            shellEnabled: false,
            browserEnabled: false,
            memoryEnabled: true,
            subAgentsEnabled: false,
            allowedMCPServerIds: [],
            allowedSkillIds: nil
        )
        let privateBot = BotProfile(
            id: privateId,
            name: "Private Vault",
            icon: "🔐",
            roleSummary: "Isolated private bot",
            isMain: false,
            isPrivate: true,
            executionTarget: privateTarget,
            modelIdOverride: "claude-sonnet",
            toolPolicy: privatePolicy,
            activeSessionId: "sess-\(UUID().uuidString.prefix(8))",
            createdAt: Date(timeIntervalSince1970: baseTime + 3),
            updatedAt: Date(timeIntervalSince1970: baseTime + 300)
        )

        expect(upsertBot(mainBot, into: db), "Upserted Main Bot")
        expect(upsertBot(regularBot, into: db), "Upserted Chinese + emoji Bot")
        expect(upsertBot(pinnedBot, into: db), "Upserted Pinned Bot")
        expect(upsertBot(privateBot, into: db), "Upserted Private Bot")

        expect(sqlite3_close(db) == SQLITE_OK, "Closed SQLite DB cleanly")
        db = nil

        var reopened: OpaquePointer?
        let reopenRC = sqlite3_open_v2(dbURL.path, &reopened, SQLITE_OPEN_READWRITE, nil)
        expect(reopenRC == SQLITE_OK && reopened != nil, "Reopened exact SQLite DB file from disk")
        defer { if reopened != nil { sqlite3_close(reopened) } }

        let loaded = listBots(from: reopened)
        expect(loaded.count == 4, "Loaded all 4 Bot rows after reopen (got \(loaded.count))")
        if loaded.count == 4 {
            expect(loaded.map(\.id) == [BotProfile.defaultMainId, pinnedId, privateId, regularId],
                   "Ordering is [Main, Pinned, newest non-pinned, oldest non-pinned]")
            expect(loaded[0].isMain && !loaded[0].isPrivate, "Main Bot flags round-tripped")
            expect(loaded[1].isPinned && loaded[1].id == pinnedId, "Pinned Bot round-tripped")
            expect(loaded[2].isPrivate && loaded[2].executionTarget == privateTarget && loaded[2].toolPolicy == privatePolicy,
                   "Private Bot isPrivate, executionTarget, and toolPolicy JSON round-tripped")
            expect(loaded[3].name == "代码助手" && loaded[3].icon == "💻" && loaded[3].toolPolicy == regularPolicy && loaded[3].executionTarget == .localIOS,
                   "Chinese name, emoji icon, and custom toolPolicy JSON round-tripped")
        }

        expect(exec(reopened, """
            INSERT INTO bots (id, name, icon, role_summary, is_main, is_private, execution_target_json, tool_policy_json, created_at, updated_at)
            VALUES ('', 'broken-empty', '', '', 0, 0, '{"kind":"localIOS"}', '{}', 1, 1)
            """), "Inserted empty-id row for purge check")
        expect(exec(reopened, "DELETE FROM bots WHERE id IS NULL OR TRIM(id) = ''"),
               "purgeUnusableBotRows SQL succeeded")

        var countStmt: OpaquePointer?
        var rawCount = -1
        if sqlite3_prepare_v2(reopened, "SELECT COUNT(*) FROM bots", -1, &countStmt, nil) == SQLITE_OK,
           sqlite3_step(countStmt) == SQLITE_ROW {
            rawCount = Int(sqlite3_column_int64(countStmt, 0))
        }
        sqlite3_finalize(countStmt)
        expect(rawCount == 4, "Empty-id row purged while keeping all 4 valid rows (count=\(rawCount))")

        // Source-level regression guards
        let sqliteFiles = [
            "src/ios/Agent/Chat/ChatStore+Helpers.swift",
            "src/ios/Agent/Chat/ChatStore+Bots.swift",
            "src/ios/Agent/Bots/ChatStore+Rooms.swift",
            "src/ios/Agent/Bots/ChatStore+Handoffs.swift",
        ]
        for path in sqliteFiles {
            let src = readRepoFile(path)
            expect(!src.contains(", -1, nil)"), "\(path) has zero SQLITE_STATIC sqlite3_bind_text calls")
        }

        let helpers = readRepoFile("src/ios/Agent/Chat/ChatStore+Helpers.swift")
        expect(helpers.contains("sqliteTransient") && helpers.contains("func bindText("),
               "ChatStore+Helpers.swift defines sqliteTransient and bindText")

        let botStore = readRepoFile("src/ios/Agent/Bots/BotStore.swift")
        expect(botStore.contains("lastPersistenceError"),
               "BotStore.swift defines lastPersistenceError")

        if failures > 0 {
            print("\(failures) BotSQLitePersistence check(s) failed.")
            exit(1)
        }
        print("BotSQLitePersistence checks passed.")
    }
}
