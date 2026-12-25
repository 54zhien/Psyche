"""Regression checks for storage changes. No app data or network is used.

The schema and ownership SQL are extracted from the Swift source. The
remaining checks guard wiring; device/CloudKit tests are still required.
"""
import re
import sqlite3
import unittest
from pathlib import Path


IOS = Path(__file__).resolve().parents[2] / "src" / "ios"


def source(path):
    return (IOS / path).read_text(encoding="utf-8")


class StorageSyncRegressionTests(unittest.TestCase):
    def test_sync_schema_new_and_existing_databases(self):
        schema = source("Agent/Chat/ChatStore+Schema.swift")
        operations = []
        for match in re.finditer(r'exec\("""(.*?)"""\)', schema, re.S):
            if re.match(r"\s*CREATE TABLE IF NOT EXISTS (sync_devices|sync_dirty_records)\s*\(", match[1]):
                operations.append((match.start(), "create", match[1], "", ""))
        for match in re.finditer(
            r'addColumnIfMissing\(table: "(sync_devices|sync_dirty_records)", column: "(\w+)", definition: "([^"]+)"\)',
            schema,
        ):
            operations.append((match.start(), "alter", match[1], match[2], match[3]))
        self.assertEqual(len(operations), 5)

        def initialize(db):
            for _, kind, sql, column, definition in sorted(operations):
                if kind == "create":
                    db.execute(sql)
                elif column not in {row[1] for row in db.execute(f"PRAGMA table_info({sql})")}:
                    db.execute(f"ALTER TABLE {sql} ADD COLUMN {column} {definition}")

        for existing in (False, True):
            with self.subTest(existing=existing), sqlite3.connect(":memory:") as db:
                if existing:
                    db.execute("CREATE TABLE sync_dirty_records (record_type TEXT NOT NULL, record_id TEXT NOT NULL, zone_name TEXT NOT NULL, operation TEXT NOT NULL DEFAULT 'upsert', PRIMARY KEY(record_type, record_id))")
                    db.execute("INSERT INTO sync_dirty_records VALUES ('Message', 'old', 'zone', 'upsert')")
                    db.execute("CREATE TABLE sync_devices (device_id TEXT PRIMARY KEY, device_name TEXT NOT NULL, zone_name TEXT NOT NULL, last_seen REAL NOT NULL, os_version TEXT NOT NULL DEFAULT '')")
                    db.execute("INSERT INTO sync_devices VALUES ('old', 'old', 'zone', 1, 'ios')")
                initialize(db)
                db.execute("INSERT OR REPLACE INTO sync_dirty_records (record_type, record_id, zone_name, operation, priority, created_at) VALUES (?, ?, ?, ?, ?, ?)", ("MessageV2", "m", "zone", "upsert", 0, 1))
                db.execute("INSERT OR REPLACE INTO sync_devices (device_id, device_name, zone_name, last_seen, os_version, upload_types) VALUES (?, ?, ?, ?, ?, ?)", ("new", "phone", "zone", 1, "ios", "chatSessions"))
                initialize(db)
                self.assertEqual(db.execute("SELECT count(*) FROM sync_dirty_records WHERE record_id='old'").fetchone()[0], int(existing))
                self.assertEqual(db.execute("SELECT count(*) FROM sync_devices WHERE device_id='old'").fetchone()[0], int(existing))

    def test_room_ownership_queries_cover_children(self):
        swift = source("Agent/Chat/ChatStore+SyncDirty.swift")
        body = swift.split("func ordinaryUploadScope(", 1)[1].split("/// Mark a record", 1)[0]
        queries = re.findall(r'sql = "([^"]+)"', body)
        self.assertEqual(len(queries), 4)
        with sqlite3.connect(":memory:") as db:
            db.executescript("""
                CREATE TABLE sessions(id TEXT PRIMARY KEY, source TEXT);
                CREATE TABLE messages(id TEXT PRIMARY KEY, session_id TEXT);
                CREATE TABLE compact_markers(id TEXT PRIMARY KEY, session_id TEXT);
                INSERT INTO sessions VALUES ('r', 'room'), ('s', 'bot'), ('n', NULL);
                INSERT INTO messages VALUES ('rm', 'r'), ('sm', 's');
                INSERT INTO compact_markers VALUES ('rc', 'r'), ('sc', 's');
            """)
            for query, room, ordinary in zip(queries, ("r", "rm", "rc", "r"), ("s", "sm", "sc", "s")):
                self.assertEqual(db.execute(query, (room,)).fetchone()[0], "room")
                self.assertNotEqual(db.execute(query, (ordinary,)).fetchone()[0], "room")
                self.assertIsNone(db.execute(query, ("missing",)).fetchone())
            self.assertIsNone(db.execute(queries[0], ("n",)).fetchone()[0])
        self.assertIn("case .roomExecution, .missing, .unavailable: return", swift)
        core = source("Agent/Sync/V2/SyncCore.swift")
        self.assertIn("await ChatStore.shared.ordinaryUploadScope(", core)
        self.assertIn("guard UploadPolicy.allowsRecordType(row.recordType)", core)

    def test_force_pull_keeps_local_records_and_checks_each_cloud_result(self):
        store = source("Agent/Chat/ChatStore+SyncDirty.swift")
        pull = store.split("func forcePullSession(", 1)[1].split("/// Drop all priority", 1)[0]
        self.assertNotIn("DELETE FROM", pull)
        self.assertNotIn("clearDirtyRecord", pull)
        self.assertIn('guard string(record, "sessionId") == sessionId', pull)
        self.assertIn("JSONDecoder().decode([ContentPart].self", pull)
        self.assertIn("could not be verified locally", pull)
        self.assertIn("!isSessionRunning(sessionId)", pull)
        self.assertIn("await SyncCore.shared.applyPortables", pull)
        transport = source("Agent/Sync/V2/ICloudSharedZoneTransport.swift")
        fetch = transport.split("func fetchSessionPortables(sessionId:", 1)[1].split("/// Direct CKDatabase", 1)[0]
        self.assertIn("try recResult.get()", fetch)
        self.assertIn("guard let portable = toPortable", fetch)
        self.assertIn("owner == sessionId", fetch)
        self.assertIn("await inboundTail?.value", source("Agent/Sync/V2/SyncCore.swift"))

    def test_restore_and_export_preserve_existing_data(self):
        importer = source("Agent/Backup/BackupImporter+Categories.swift")
        tree = importer.split("func restoreFileTree(root:", 1)[1].split("/// Read every shard", 1)[0]
        self.assertNotIn("replaceItemAt", tree)
        self.assertIn("if fm.fileExists(atPath: dest.path)", tree)
        self.assertIn("try fm.moveItem(at: staged, to: dest)", tree)
        memory = importer.split("private func importMemory(", 1)[1].split("// MARK: - Providers", 1)[0]
        self.assertNotIn("removeItem(at: to)", memory)
        exporter = source("Agent/Backup/BackupExporter.swift")
        chats = exporter.split("private func exportChats(", 1)[1].split("private func exportSharedFiles", 1)[0]
        self.assertIn("guard session.createdAt <= snapshotAt", chats)
        self.assertNotIn("guard session.updatedAt <= snapshotAt", chats)
        self.assertIn("includeChangesAfterSnapshot: true", chats)

    def test_message_restore_keeps_replay_fields_and_other_local_columns(self):
        swift = source("Agent/Chat/ChatStore+BackupRestore.swift")
        body = swift.split("func restoreMessage(", 1)[1].split("// MARK: - Compact markers", 1)[0]
        sql = re.search(r'let sql = """(.*?)"""', body, re.S)[1]
        sql = sql.replace(r'\(Self.partFlagsSQLExpr("?4"))', "1")
        with sqlite3.connect(":memory:") as db:
            db.execute("""CREATE TABLE messages (
                id TEXT PRIMARY KEY, session_id TEXT, role TEXT, parts_json TEXT,
                created_at REAL, token_usage TEXT, sort_order INTEGER, reasoning_content TEXT,
                stream_interrupt_count INTEGER, updated_at REAL, part_flags INTEGER,
                model_id TEXT, model_display_name TEXT, provider_type TEXT, provider_instance_id TEXT,
                error_info TEXT, reasoning_echo TEXT, extra_local TEXT DEFAULT 'keep'
            )""")
            values = ("m", "s", "assistant", "[]", 1, None, 0, "reason", 0, 2,
                      "model", "display", "provider", "instance", "failed", '{"id":"r"}')
            db.execute(sql, values)
            self.assertEqual(db.execute("SELECT error_info, reasoning_echo FROM messages").fetchone(),
                             ("failed", '{"id":"r"}'))
            db.execute("UPDATE messages SET extra_local='user change' WHERE id='m'")
            db.execute(sql, values[:10] + (None,) * 6)
            self.assertEqual(db.execute("SELECT model_id, error_info, reasoning_echo, extra_local FROM messages").fetchone(),
                             ("model", "failed", '{"id":"r"}', "user change"))
        importer = source("Agent/Backup/BackupImporter+Categories.swift")
        self.assertIn("errorInfo: msg.errorInfo", importer)
        self.assertIn("reasoningEchoJSON: msg.reasoningEchoJSON", importer)

    def test_room_revision_triggers_and_account_isolation(self):
        schema = source("Agent/Chat/ChatStore+Schema.swift")
        statements = [m[1] for m in re.finditer(r'exec\("""(.*?)"""\)', schema, re.S)]
        with sqlite3.connect(":memory:") as db:
            db.executescript("""
                CREATE TABLE bots(id TEXT PRIMARY KEY, name TEXT, role_summary TEXT, flat_color TEXT,
                    flat_shape TEXT, flat_expression TEXT, is_private INTEGER);
                CREATE TABLE bot_rooms(id TEXT PRIMARY KEY);
                CREATE TABLE bot_room_messages(id TEXT PRIMARY KEY, room_id TEXT);
                CREATE TABLE bot_room_members(room_id TEXT, bot_id TEXT);
            """)
            for table in ("bot_room_cloud_accounts", "bot_room_sync_revisions"):
                db.execute(next(s for s in statements if re.match(
                    r"\s*CREATE TABLE IF NOT EXISTS " + table + r"\s*\(", s)))
            events = re.findall(r'\("([a-z_]+)", "(AFTER [^"]+)", "([^"]+)"\)', schema)
            self.assertEqual(len(events), 8)
            for name, event, room in events:
                db.execute(f"""CREATE TRIGGER bot_room_revision_{name} {event} BEGIN
                    INSERT INTO bot_room_sync_revisions (room_id, revision) VALUES ({room}, 1)
                    ON CONFLICT(room_id) DO UPDATE SET revision = revision + 1;
                    END""")
            db.execute(next(s for s in statements if "CREATE TRIGGER IF NOT EXISTS bot_room_revision_profile" in s))
            db.executescript("""
                INSERT INTO bots VALUES ('b','old','role',NULL,'shape','expression',0);
                INSERT INTO bot_rooms VALUES ('r');
                INSERT INTO bot_room_members VALUES ('r','b');
                INSERT INTO bot_room_messages VALUES ('m','r');
                UPDATE bots SET name='new' WHERE id='b';
                UPDATE bots SET name='new' WHERE id='b';
            """)
            self.assertEqual(db.execute("SELECT revision FROM bot_room_sync_revisions WHERE room_id='r'").fetchone(), (4,))
            db.execute("INSERT INTO bot_room_cloud_accounts VALUES ('a','r','v1',4,10,'true:10')")
            db.execute("INSERT INTO bot_room_cloud_accounts VALUES ('b','r','v2',4,10,'true:10')")
            self.assertEqual(db.execute("SELECT last_version FROM bot_room_cloud_accounts WHERE account_id='a' AND room_id='r'").fetchone(), ("v1",))
            self.assertEqual(db.execute("SELECT last_version FROM bot_room_cloud_accounts WHERE account_id='b' AND room_id='r'").fetchone(), ("v2",))
        sync = source("Agent/Bots/RoomCloudSync.swift")
        self.assertIn("checkpoint.revision == revision", sync)
        self.assertIn("checkpoint.filePolicy == filePolicy", sync)
        self.assertIn("Date().timeIntervalSince1970 - checkpoint.verifiedAt < 86400", sync)
        self.assertIn("throw RoomCloudAccountError.changed", sync)
        self.assertIn("func rebindToCurrentAccount()", sync)


if __name__ == "__main__":
    unittest.main()
