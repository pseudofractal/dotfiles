"""Long-term memory: FTS5 store, retrieval, prompt injection and extraction."""

from __future__ import annotations

import json
import re
import sqlite3
import time

from . import db as D
from .llm import LLMError


def _norm(text: str) -> str:
    return re.sub(r"\s+", " ", text).strip()


_FILLER = {
    "a", "an", "the", "is", "are", "am", "and", "or", "to", "of", "in", "on", "at", "for",
    "my", "i", "me", "user", "users", "he", "she", "they", "it", "this", "that", "with",
    "be", "has", "have", "had", "was", "were", "prefers", "prefer", "likes", "like",
}


def _canon(text: str) -> str:
    words = re.findall(r"[a-z0-9_]+", text.lower())
    return " ".join(sorted(w for w in words if w not in _FILLER))


def remember(
    conn: sqlite3.Connection,
    text: str,
    *,
    kind: str = "fact",
    tags: str = "",
    importance: float = 0.5,
    source: str = "tool",
    source_message_id: int | None = None,
    pinned: int = 0,
) -> int:
    text = _norm(text)
    if not text:
        raise ValueError("memory text is empty")
    kind = _norm(kind or "fact").lower()[:32]
    tags = _norm(tags or "")[:200]
    try:
        importance = max(0.0, min(1.0, float(importance)))
    except Exception:
        importance = 0.5
    now = time.time()
    canon = _canon(text)
    row = conn.execute("SELECT id FROM memories WHERE lower(text)=lower(?)", (text,)).fetchone()
    if not row and canon:
        for existing in conn.execute("SELECT id, text FROM memories").fetchall():
            if _canon(existing["text"]) == canon:
                row = existing
                break
    if row:
        mem_id = int(row["id"])
        conn.execute(
            """UPDATE memories SET kind=?, tags=?, importance=MAX(importance, ?),
               updated_at=?, pinned=MAX(pinned, ?) WHERE id=?""",
            (kind, tags, importance, now, int(bool(pinned)), mem_id),
        )
        conn.commit()
        return mem_id
    cur = conn.execute(
        """INSERT INTO memories(kind, text, tags, importance, source, source_message_id,
                                created_at, updated_at, pinned)
           VALUES (?,?,?,?,?,?,?,?,?)""",
        (kind, text, tags, importance, source, source_message_id, now, now, int(bool(pinned))),
    )
    conn.commit()
    return int(cur.lastrowid)


def _fts_query(text: str) -> str | None:
    words = re.findall(r"[A-Za-z0-9][A-Za-z0-9_'-]*", text.lower())
    words = [w for w in words if len(w) >= 2][:10]
    if not words:
        return None
    return " OR ".join('"' + w.replace('"', "") + '"' for w in words)


def search(conn: sqlite3.Connection, query: str, k: int = 5) -> list[dict]:
    now = time.time()
    q = _fts_query(query)
    rows: list[sqlite3.Row] = []
    if q:
        try:
            rows = conn.execute(
                """SELECT m.*, bm25(memories_fts) AS rank
                   FROM memories_fts JOIN memories m ON m.id = memories_fts.rowid
                   WHERE memories_fts MATCH ?
                   ORDER BY rank LIMIT ?""",
                (q, max(k * 4, 12)),
            ).fetchall()
        except sqlite3.OperationalError:
            rows = []
    scored = []
    for r in rows:
        recency = 1.0 / (1.0 + (now - float(r["updated_at"])) / (30 * 86400))
        score = -float(r["rank"]) + 0.14 * float(r["importance"]) + 0.03 * recency
        scored.append((score, r))
    scored.sort(key=lambda x: x[0], reverse=True)
    out = []
    for _, r in scored[:k]:
        conn.execute(
            "UPDATE memories SET use_count=use_count+1, last_used_at=? WHERE id=?",
            (now, r["id"]),
        )
        d = dict(r)
        d.pop("rank", None)
        out.append(d)
    if out:
        conn.commit()
    return out


def inject(conn: sqlite3.Connection, query: str, *, max_items: int = 5, token_budget: int = 500) -> str:
    """Auto-retrieved memory block: pinned profile + relevant snippets."""
    selected: list[dict] = []
    seen: set[int] = set()
    for r in conn.execute("SELECT * FROM memories WHERE pinned=1 ORDER BY importance DESC, updated_at DESC LIMIT 8"):
        d = dict(r)
        selected.append(d)
        seen.add(int(d["id"]))
    for d in search(conn, query, k=max_items):
        if int(d["id"]) not in seen:
            selected.append(d)
            seen.add(int(d["id"]))
    # Newest/important first after pinned, then cap by approximate tokens
    lines, used = [], 0
    char_budget = max(200, int(token_budget * 3.8))
    for d in selected[: max_items + 4]:
        line = f"- [{d['kind']}] {d['text']}"
        if d.get("tags"):
            line += f" (tags: {d['tags']})"
        if used + len(line) > char_budget and lines:
            break
        lines.append(line)
        used += len(line)
    return "\n".join(lines)


_STOPWORDS = {
    "the", "and", "for", "that", "this", "with", "from", "have", "has", "had", "was", "were",
    "are", "you", "your", "yours", "user", "users", "about", "into", "onto", "they", "them",
    "their", "there", "here", "what", "when", "where", "which", "who", "why", "how", "just",
    "like", "want", "wants", "wanted", "would", "could", "should", "will", "can", "not",
    "but", "also", "very", "much", "some", "any", "all", "more", "most", "than", "then",
    "been", "being", "does", "did", "doing", "done", "said", "says", "tell", "told",
    "remember", "memory", "memories", "thing", "things", "something", "anything", "please",
    "assistant", "julia", "persona", "model", "local", "private", "personal", "help",
}


def _content_tokens(text: str) -> list[str]:
    return [w for w in re.findall(r"[^\W_]+", (text or "").lower()) if len(w) >= 4 and w not in _STOPWORDS]


def _memory_is_grounded(text: str, user_text: str) -> bool:
    """Keep only user-grounded memories, not generic model self-description.

    The extractor only sees the user's message, so anything it returns should
    be supported by words the user actually wrote. A short prefix overlap allows
    normal inflection (study/studies, like/likes).
    """
    low = re.sub(r"\s+", " ", text or "").strip().lower()
    if len(low) < 6:
        return False
    user_tokens = _content_tokens(user_text)
    if not user_tokens:
        return False
    user_prefixes = {w[:4] for w in user_tokens}
    words = _content_tokens(low)
    if not words:
        return False
    return any(w in user_tokens or w[:4] in user_prefixes for w in words)


def extract_memories(llm, conn: sqlite3.Connection, user_text: str, assistant_text: str) -> list[str]:
    """Ask the local model to extract durable memories from the user's turn."""
    # Deliberately omit assistant_text: the small model used to echo its own
    # replies into memory ("I'm Julia, a local assistant..."). Only what the
    # user wrote is evidence for what should be remembered.
    _ = assistant_text
    prompt = (
        "You extract durable memories from ONE user message. Store two kinds of things:\n"
        "1. Facts ABOUT THE USER worth recalling later: identity/profile, preferences, routines, "
        "relationships, projects, decisions, plans, important events, strong opinions. Kinds: "
        "fact, preference, profile, project, event, note.\n"
        "2. Facts the user EXPLICITLY tells you to remember about YOU (Julia): your name, persona "
        "traits, preferences, boundaries, how you should behave or respond. Kind: self. Only store "
        "these when the user actually states them about you; never infer them from small talk or "
        "invent them.\n"
        "Write every memory as a concise third-person fact: for the user, 'User's favorite tea is "
        "masala chai'; for Julia, 'Julia's name is Julia' or 'User wants Julia to be blunt and use "
        "light Hinglish'. Do not store greetings, small talk, questions, temporary moods, task "
        "requests, or generic statements. If nothing durable was shared, return an empty list. "
        "Return ONLY JSON of the form "
        '{"memories":[{"kind":"fact|preference|profile|event|project|note|self","text":"...","tags":"...","importance":0.5}]}.\n\n'
        f"USER: {user_text[:4000]}"
    )
    try:
        res = llm.chat(
            [{"role": "user", "content": prompt}],
            temperature=0.1,
            max_tokens=400,
            enable_thinking=False,
        )
    except LLMError:
        raise
    raw = res["content"].strip()
    match = re.search(r"\{.*\}", raw, re.S)
    if not match:
        return []
    try:
        data = json.loads(match.group(0))
    except Exception:
        return []
    items = data.get("memories") if isinstance(data, dict) else None
    if not isinstance(items, list):
        return []
    stored: list[str] = []
    for item in items:
        if not isinstance(item, dict):
            continue
        text = _norm(str(item.get("text") or ""))
        if len(text) < 3 or not _memory_is_grounded(text, user_text):
            continue
        remember(
            conn,
            text,
            kind=str(item.get("kind") or "fact"),
            tags=str(item.get("tags") or ""),
            importance=float(item.get("importance") or 0.5),
            source="auto_extract",
        )
        stored.append(text)
    return stored
