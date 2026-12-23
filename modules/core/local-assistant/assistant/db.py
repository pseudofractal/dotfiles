"""SQLite storage for the local assistant (WAL, single writer)."""

from __future__ import annotations

import json
import sqlite3
import time
from pathlib import Path

from . import config as C

SCHEMA = """
CREATE TABLE IF NOT EXISTS conversations (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  channel TEXT NOT NULL DEFAULT 'cli',
  title TEXT,
  created_at REAL NOT NULL,
  updated_at REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS messages (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  conversation_id INTEGER NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  role TEXT NOT NULL,
  content TEXT NOT NULL DEFAULT '',
  reasoning TEXT NOT NULL DEFAULT '',
  tool_calls TEXT,
  tool_call_id TEXT,
  name TEXT,
  tokens INTEGER NOT NULL DEFAULT 0,
  created_at REAL NOT NULL,
  meta TEXT
);
CREATE INDEX IF NOT EXISTS idx_messages_conv ON messages(conversation_id, id);

CREATE TABLE IF NOT EXISTS summaries (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  conversation_id INTEGER NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  through_message_id INTEGER NOT NULL,
  text TEXT NOT NULL,
  tokens INTEGER NOT NULL DEFAULT 0,
  created_at REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS memories (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL DEFAULT 'fact',
  text TEXT NOT NULL,
  tags TEXT NOT NULL DEFAULT '',
  importance REAL NOT NULL DEFAULT 0.5,
  source TEXT NOT NULL DEFAULT '',
  source_message_id INTEGER,
  created_at REAL NOT NULL,
  updated_at REAL NOT NULL,
  last_used_at REAL,
  use_count INTEGER NOT NULL DEFAULT 0,
  pinned INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_memories_text ON memories(text);

CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(
  text, tags, content='memories', content_rowid='id'
);
CREATE TRIGGER IF NOT EXISTS memories_ai AFTER INSERT ON memories BEGIN
  INSERT INTO memories_fts(rowid, text, tags) VALUES (new.id, new.text, new.tags);
END;
CREATE TRIGGER IF NOT EXISTS memories_ad AFTER DELETE ON memories BEGIN
  INSERT INTO memories_fts(memories_fts, rowid, text, tags) VALUES ('delete', old.id, old.text, old.tags);
END;
CREATE TRIGGER IF NOT EXISTS memories_au AFTER UPDATE ON memories BEGIN
  INSERT INTO memories_fts(memories_fts, rowid, text, tags) VALUES ('delete', old.id, old.text, old.tags);
  INSERT INTO memories_fts(rowid, text, tags) VALUES (new.id, new.text, new.tags);
END;

CREATE TABLE IF NOT EXISTS reminders (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  conversation_id INTEGER,
  text TEXT NOT NULL,
  due_at REAL NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending',
  created_at REAL NOT NULL,
  sent_at REAL
);

CREATE TABLE IF NOT EXISTS tool_catalog (
  name TEXT PRIMARY KEY,
  server TEXT,
  tool_name TEXT,
  description TEXT,
  schema_json TEXT,
  tags TEXT,
  enabled INTEGER NOT NULL DEFAULT 1,
  last_seen_at REAL,
  last_used_at REAL,
  use_count INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS tool_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  conversation_id INTEGER,
  tool TEXT NOT NULL,
  args_json TEXT,
  status TEXT NOT NULL,
  error TEXT,
  result_preview TEXT,
  duration_ms REAL,
  created_at REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS page_cache (
  url TEXT PRIMARY KEY,
  fetched_at REAL NOT NULL,
  content_type TEXT,
  title TEXT,
  text TEXT NOT NULL,
  tokens INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS jobs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL,
  payload TEXT NOT NULL DEFAULT '{}',
  status TEXT NOT NULL DEFAULT 'pending',
  attempts INTEGER NOT NULL DEFAULT 0,
  run_after REAL NOT NULL,
  created_at REAL NOT NULL,
  finished_at REAL
);

CREATE TABLE IF NOT EXISTS settings (
  key TEXT PRIMARY KEY,
  value TEXT
);
"""


def connect(path: Path | None = None) -> sqlite3.Connection:
    db_path = path or C.DB_PATH
    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(db_path, timeout=30)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA foreign_keys=ON")
    conn.executescript(SCHEMA)
    conn.commit()
    return conn


def est_tokens(text: str | None) -> int:
    if not text:
        return 0
    return max(1, int(len(text) / 3.5) + 1)


def get_or_create_conversation(conn: sqlite3.Connection, channel: str = "cli", new: bool = False) -> int:
    if not new:
        row = conn.execute(
            "SELECT id FROM conversations WHERE channel=? ORDER BY updated_at DESC, id DESC LIMIT 1",
            (channel,),
        ).fetchone()
        if row:
            return int(row["id"])
    now = time.time()
    cur = conn.execute(
        "INSERT INTO conversations(channel, created_at, updated_at) VALUES (?,?,?)",
        (channel, now, now),
    )
    conn.commit()
    return int(cur.lastrowid)


def touch_conversation(conn: sqlite3.Connection, conv_id: int) -> None:
    conn.execute("UPDATE conversations SET updated_at=? WHERE id=?", (time.time(), conv_id))


def add_message(
    conn: sqlite3.Connection,
    conv_id: int,
    role: str,
    content: str = "",
    *,
    reasoning: str = "",
    tool_calls: list | None = None,
    tool_call_id: str | None = None,
    name: str | None = None,
    meta: dict | None = None,
) -> int:
    now = time.time()
    tc_json = json.dumps(tool_calls, ensure_ascii=False) if tool_calls else None
    tokens = est_tokens(content) + est_tokens(reasoning)
    cur = conn.execute(
        """INSERT INTO messages(conversation_id, role, content, reasoning, tool_calls,
                                tool_call_id, name, tokens, created_at, meta)
           VALUES (?,?,?,?,?,?,?,?,?,?)""",
        (
            conv_id,
            role,
            content or "",
            reasoning or "",
            tc_json,
            tool_call_id,
            name,
            tokens,
            now,
            json.dumps(meta, ensure_ascii=False) if meta else None,
        ),
    )
    touch_conversation(conn, conv_id)
    conn.commit()
    return int(cur.lastrowid)


def latest_summary(conn: sqlite3.Connection, conv_id: int) -> sqlite3.Row | None:
    return conn.execute(
        "SELECT * FROM summaries WHERE conversation_id=? ORDER BY through_message_id DESC, id DESC LIMIT 1",
        (conv_id,),
    ).fetchone()


def save_summary(conn: sqlite3.Connection, conv_id: int, through_message_id: int, text: str) -> int:
    cur = conn.execute(
        "INSERT INTO summaries(conversation_id, through_message_id, text, tokens, created_at) VALUES (?,?,?,?,?)",
        (conv_id, through_message_id, text, est_tokens(text), time.time()),
    )
    conn.commit()
    return int(cur.lastrowid)


def enqueue_job(conn: sqlite3.Connection, kind: str, payload: dict, delay_s: float = 0.0) -> int:
    now = time.time()
    cur = conn.execute(
        "INSERT INTO jobs(kind, payload, status, run_after, created_at) VALUES (?,?, 'pending', ?, ?)",
        (kind, json.dumps(payload, ensure_ascii=False), now + delay_s, now),
    )
    conn.commit()
    return int(cur.lastrowid)


def pending_jobs(conn: sqlite3.Connection, limit: int = 5) -> list[sqlite3.Row]:
    return conn.execute(
        "SELECT * FROM jobs WHERE status='pending' AND run_after <= ? ORDER BY id LIMIT ?",
        (time.time(), limit),
    ).fetchall()


def log_tool_event(
    conn: sqlite3.Connection,
    conversation_id: int | None,
    tool: str,
    args: dict,
    status: str,
    *,
    error: str | None = None,
    result_preview: str | None = None,
    duration_ms: float | None = None,
) -> None:
    conn.execute(
        """INSERT INTO tool_events(conversation_id, tool, args_json, status, error,
                                   result_preview, duration_ms, created_at)
           VALUES (?,?,?,?,?,?,?,?)""",
        (
            conversation_id,
            tool,
            json.dumps(args, ensure_ascii=False)[:4000],
            status,
            (error or "")[:1000] or None,
            (result_preview or "")[:1000] or None,
            duration_ms,
            time.time(),
        ),
    )
    conn.commit()
