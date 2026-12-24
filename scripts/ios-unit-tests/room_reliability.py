"""Exercise the app's room schema and writes in SQLite, with no device data."""
from pathlib import Path
import re
import sqlite3
import unittest
import sys

SRC = Path(__file__).resolve().parents[2] / "src/ios/Agent"
SCHEMA = (SRC / "Chat/ChatStore+Schema.swift").read_text(encoding="utf-8")
ROOMS = (SRC / "Bots/ChatStore+Rooms.swift").read_text(encoding="utf-8")


def block(source, name):
    return source.split(name, 1)[1].split('"""', 2)[1]


class RoomReliability(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.execute("PRAGMA foreign_keys=ON")
        for sql in re.findall(r'exec\("""(.*?)"""\)', SCHEMA, re.S):
            if re.match(r'\s*CREATE (?:TABLE|TRIGGER) IF NOT EXISTS (?:bot_room|bots\b)', sql):
                self.db.execute(sql)
        self.db.execute("ALTER TABLE bot_rooms ADD COLUMN room_settings_json TEXT")
        self.upsert = block(ROOMS, "let upsertSQL").replace(
            r"\(Self.roomSelectColumns)", block(ROOMS, "let roomSelectColumns"))
        self.insert = block(ROOMS, "let insertSQL").replace(
            r"\(Self.roomMessageSelectColumns)", block(ROOMS, "let roomMessageSelectColumns"))
        self.room = ["demo", "Demo", "", "", "{}", 1, "{}", "{}", None, 1, 1, "{}"]
        self.db.execute(self.upsert, self.room)
        self.message = ["m", "demo", "person", "user", "User", "Hello", "[]", 1, 2, "[]"]

    def test_late_delivery_cannot_outlive_room(self):
        self.db.execute("DELETE FROM bot_rooms WHERE id='demo'")
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(self.insert, self.message)

    def test_delayed_room_snapshot_cannot_undo_delete(self):
        self.db.execute("DELETE FROM bot_rooms WHERE id='demo'")
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(self.upsert, self.room)

    def test_duplicate_id_never_replaces_original(self):
        self.db.execute(self.insert, self.message)
        self.message[5] = "overwritten"
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(self.insert, self.message)
        self.assertEqual(self.db.execute("SELECT text FROM bot_room_messages").fetchone(), ("Hello",))


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--schema":
        statements = [s for s in re.findall(r'exec\("""(.*?)"""\)', SCHEMA, re.S)
                      if re.match(r'\s*CREATE (?:TABLE|TRIGGER) IF NOT EXISTS (?:bot_room|bots\b)', s)]
        Path(sys.argv[2]).write_text(";\n".join(statements) + ";\n", encoding="utf-8")
    else:
        unittest.main()
