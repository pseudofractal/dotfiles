"""Local OpenAI-compatible HTTP bridge for Julia.

This keeps the assistant harness (persona, memory, tools, supervisor) as the
single brain and exposes a small standard API for the Noctalia Julia panel
(and any future OpenAI-compatible client).
"""

from __future__ import annotations

import json
import os
import sys
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from . import config as C
from . import db as D
from . import persona as P
from .agent import Assistant
from .supervisor_client import status as supervisor_status

HOST = os.environ.get("LOCAL_ASSISTANT_API_HOST", "127.0.0.1")
PORT = int(os.environ.get("LOCAL_ASSISTANT_API_PORT", "8081"))
MODEL_ID = "julia"


def _content_text(content) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts: list[str] = []
        for part in content:
            if isinstance(part, str):
                parts.append(part)
            elif isinstance(part, dict):
                if part.get("type") in (None, "text", "input_text") and isinstance(part.get("text"), str):
                    parts.append(part["text"])
                elif isinstance(part.get("content"), str):
                    parts.append(part["content"])
        return "\n".join(parts)
    return ""


def _openai_chunk(content: str | None = None, *, role: str | None = None, finish: str | None = None, model: str = MODEL_ID) -> bytes:
    delta: dict = {}
    if role:
        delta["role"] = role
    if content:
        delta["content"] = content
    payload = {
        "id": f"chatcmpl-{uuid.uuid4().hex[:16]}",
        "object": "chat.completion.chunk",
        "created": int(time.time()),
        "model": model,
        "choices": [{"index": 0, "delta": delta, "finish_reason": finish}],
    }
    return f"data: {json.dumps(payload, ensure_ascii=False)}\n\n".encode("utf-8")


def _ui_state() -> dict:
    cfg = C.load_config()
    st = supervisor_status(timeout=1.5)
    conn = D.connect()
    try:
        conv = conn.execute(
            "SELECT id, created_at, updated_at FROM conversations WHERE channel='api' ORDER BY updated_at DESC, id DESC LIMIT 1"
        ).fetchone()
        if conv is None:
            conv_id = D.get_or_create_conversation(conn, "api", new=False)
            conv = conn.execute("SELECT id, created_at, updated_at FROM conversations WHERE id=?", (conv_id,)).fetchone()
        conv_id = int(conv["id"])
        rows = conn.execute(
            "SELECT id, role, content, created_at FROM messages "
            "WHERE conversation_id=? AND role IN ('user','assistant') ORDER BY id ASC",
            (conv_id,),
        ).fetchall()
        messages = [
            {"id": int(r["id"]), "role": r["role"], "content": r["content"] or "", "created_at": float(r["created_at"])}
            for r in rows
        ]
        summary = conn.execute(
            "SELECT text FROM summaries WHERE conversation_id=? ORDER BY id DESC LIMIT 1", (conv_id,)
        ).fetchone()
        mem_rows = conn.execute(
            "SELECT id, kind, text, pinned, updated_at FROM memories "
            "ORDER BY pinned DESC, updated_at DESC LIMIT 8"
        ).fetchall()
        memories = [
            {"id": int(r["id"]), "kind": r["kind"], "text": r["text"], "pinned": bool(r["pinned"]), "updated_at": float(r["updated_at"])}
            for r in mem_rows
        ]
        memory_count = int(conn.execute("SELECT COUNT(*) FROM memories").fetchone()[0])
        conv_count = int(conn.execute("SELECT COUNT(*) FROM conversations").fetchone()[0])
    finally:
        conn.close()
    sup = None
    if st:
        g = st.get("gpu") or {}
        sup = {
            "state": st.get("state"),
            "context": st.get("context"),
            "reason": st.get("reason"),
            "pinned": st.get("pinned"),
            "gpu_own": g.get("own"),
            "gpu_external": g.get("external"),
            "gpu_free": g.get("free"),
            "gpu_util": g.get("util"),
        }
    return {
        "ok": True,
        "model": MODEL_ID,
        "persona": {"name": P.name(cfg), "editable": True},
        "supervisor": sup,
        "conversation": {
            "id": conv_id,
            "messages": messages,
            "summary": (summary["text"] if summary else ""),
            "message_count": len(messages),
        },
        "memories": memories,
        "memory_count": memory_count,
        "conversation_count": conv_count,
        "generated_at": time.time(),
    }


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt: str, *args) -> None:  # keep journal concise
        sys.stderr.write(f"assistant-api: {self.address_string()} {fmt % args}\n")

    def _send_json(self, status: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)
        self.wfile.flush()

    def _error(self, status: int, message: str) -> None:
        self._send_json(status, {"error": {"message": message, "type": "assistant_error"}})

    def do_GET(self) -> None:
        path = self.path.split("?", 1)[0]
        if path in ("/v1/models", "/models"):
            self._send_json(200, {
                "object": "list",
                "data": [{
                    "id": MODEL_ID,
                    "object": "model",
                    "created": int(time.time()),
                    "owned_by": "local-assistant",
                }],
            })
        elif path in ("/health", "/v1/health"):
            st = supervisor_status(timeout=3)
            self._send_json(200, {"ok": True, "model": MODEL_ID, "supervisor": (st or {}).get("state")})
        elif path == "/ui/state":
            try:
                self._send_json(200, _ui_state())
            except Exception as exc:
                self._error(500, f"ui state failed: {exc}")
        else:
            self._error(404, "not found")

    def do_OPTIONS(self) -> None:
        self.send_response(204)
        self.send_header("Allow", "GET, POST, OPTIONS")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_POST(self) -> None:
        path = self.path.split("?", 1)[0]
        if path == "/ui/new":
            try:
                conn = D.connect()
                try:
                    conv_id = D.get_or_create_conversation(conn, "api", new=True)
                finally:
                    conn.close()
                self._send_json(200, {"ok": True, "conversation_id": conv_id})
            except Exception as exc:
                self._error(500, f"new conversation failed: {exc}")
            return
        if path not in ("/v1/chat/completions", "/chat/completions", "/ui/memory/forget"):
            self._error(404, "not found")
            return
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except ValueError:
            length = 0
        if length <= 0 or length > 8 * 1024 * 1024:
            self._error(400, "invalid request body size")
            return
        try:
            payload = json.loads(self.rfile.read(length))
        except (ValueError, UnicodeDecodeError):
            self._error(400, "invalid JSON")
            return
        if not isinstance(payload, dict):
            self._error(400, "expected JSON object")
            return

        if path == "/ui/memory/forget":
            try:
                memory_id = int(payload.get("id"))
            except (TypeError, ValueError):
                self._error(400, "memory id is required")
                return
            try:
                conn = D.connect()
                try:
                    cur = conn.execute("DELETE FROM memories WHERE id=?", (memory_id,))
                    conn.commit()
                    deleted = cur.rowcount > 0
                finally:
                    conn.close()
                self._send_json(200, {"ok": True, "deleted": deleted, "id": memory_id})
            except Exception as exc:
                self._error(500, f"forget memory failed: {exc}")
            return

        messages = payload.get("messages")
        if not isinstance(messages, list):
            self._error(400, "messages must be a list")
            return
        convo = [m for m in messages if isinstance(m, dict) and m.get("role") in ("user", "assistant", "tool")]
        last_user = next((m for m in reversed(convo) if m.get("role") == "user"), None)
        if last_user is None:
            self._error(400, "no user message")
            return
        user_text = _content_text(last_user.get("content")).strip()
        if not user_text:
            self._error(400, "empty user message")
            return
        stream = bool(payload.get("stream"))
        model = str(payload.get("model") or MODEL_ID)
        reset_requested = user_text.strip().lower() in ("/new", ".new", "/new-chat", "/reset-conversation")

        assistant = Assistant()
        try:
            if reset_requested:
                D.get_or_create_conversation(assistant.conn, "api", new=True)
                reply = "Started a new conversation."
                if not stream:
                    self._send_json(200, {
                        "id": f"chatcmpl-{uuid.uuid4().hex[:16]}",
                        "object": "chat.completion",
                        "created": int(time.time()),
                        "model": model,
                        "choices": [{"index": 0, "message": {"role": "assistant", "content": reply}, "finish_reason": "stop"}],
                        "usage": {"prompt_tokens": 0, "completion_tokens": 0, "total_tokens": 0},
                    })
                    return
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream; charset=utf-8")
                self.send_header("Cache-Control", "no-cache")
                self.send_header("Transfer-Encoding", "chunked")
                self.send_header("Connection", "close")
                self.end_headers()
                for data in (
                    _openai_chunk("", role="assistant", model=model),
                    _openai_chunk(reply, model=model),
                    _openai_chunk("", finish="stop", model=model),
                    b"data: [DONE]\n\n",
                ):
                    self.wfile.write(f"{len(data):x}\r\n".encode("ascii") + data + b"\r\n")
                self.wfile.write(b"0\r\n\r\n")
                self.wfile.flush()
                return
            st, awake_err = assistant.ensure_awake()
            if awake_err:
                self._error(503, awake_err)
                return
            # Persist across client restarts: all OpenAI-compatible clients share
            # the newest "api" conversation in SQLite, so a reboot/Noctalia restart
            # does not lose Julia's background context. Send /new to start fresh.
            conv_id = D.get_or_create_conversation(assistant.conn, "api", new=False)

            if not stream:
                res = assistant.respond(user_text, conversation_id=conv_id, stream=False)
                if not res.get("ok"):
                    self._error(503, str(res.get("message") or res.get("error") or "assistant error"))
                    return
                content = res.get("content") or ""
                usage = res.get("usage") or {}
                prompt_tokens = int(usage.get("prompt_tokens") or 0)
                completion_tokens = int(usage.get("completion_tokens") or 0)
                total_tokens = int(usage.get("total_tokens") or (prompt_tokens + completion_tokens))
                self._send_json(200, {
                    "id": f"chatcmpl-{uuid.uuid4().hex[:16]}",
                    "object": "chat.completion",
                    "created": int(time.time()),
                    "model": model,
                    "choices": [{
                        "index": 0,
                        "message": {"role": "assistant", "content": content},
                        "finish_reason": "stop",
                    }],
                    "usage": {
                        "prompt_tokens": prompt_tokens,
                        "completion_tokens": completion_tokens,
                        "total_tokens": total_tokens,
                    },
                })
                return

            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Transfer-Encoding", "chunked")
            self.send_header("Connection", "close")
            self.end_headers()

            def write_chunk(data: bytes) -> None:
                if not data:
                    return
                self.wfile.write(f"{len(data):x}\r\n".encode("ascii") + data + b"\r\n")
                self.wfile.flush()

            def sse(data: bytes) -> None:
                write_chunk(data)

            def on_event(kind: str, data: dict) -> None:
                if kind == "content_delta":
                    piece = data.get("text") or ""
                    if piece:
                        sse(_openai_chunk(piece, model=model))

            try:
                sse(_openai_chunk("", role="assistant", model=model))
                res = assistant.respond(
                    user_text,
                    conversation_id=conv_id,
                    stream=True,
                    on_event=on_event,
                )
                if not res.get("ok"):
                    msg = str(res.get("message") or res.get("error") or "assistant error")
                    sse(_openai_chunk(f"[assistant error: {msg}]", model=model))
                sse(_openai_chunk("", finish="stop", model=model))
                sse(b"data: [DONE]\n\n")
            except (BrokenPipeError, ConnectionResetError):
                return
            finally:
                try:
                    write_chunk(b"")
                    self.wfile.write(b"0\r\n\r\n")
                    self.wfile.flush()
                except Exception:
                    pass
        finally:
            try:
                assistant.close()
            except Exception:
                pass


def main() -> int:
    C.LOG_DIR.mkdir(parents=True, exist_ok=True)
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    server.daemon_threads = True
    sys.stderr.write(f"assistant-api: serving Julia on http://{HOST}:{PORT}/v1\n")
    sys.stderr.flush()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
