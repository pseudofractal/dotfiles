"""Core assistant loop: context, tool calling, memory jobs, reminders."""

from __future__ import annotations

import json
import re
import subprocess
import time

from . import config as C
from . import context as CTX
from . import db as D
from . import memory as M
from . import persona as P
from . import supervisor_client as SUP
from . import web as W
from .config import ToolPolicy
from .llm import LLMError, LlamaClient
from .mcp import MCPError, MCPManager
from .registry import ToolRegistry
from .sandbox import Sandbox

MAX_TOOL_CONTENT_CHARS = 8000
CORE_TOOLS = {"remember", "recall", "web_search", "web_fetch", "search_tools"}
TOOL_CUE_RE = re.compile(
    r"(?i)(?:\b(?:search|look\s?up|google|web|online|internet|latest|news|weather|price|"
    r"current|today|remember|note that|save|store|recall|memory|forget|file|files|sandbox|"
    r"directory|folder|read|write|append|mkdir|delete|remove|move|rename|grep|remind|"
    r"reminder|timer|schedule|gpu|vram|status|tool|tools|arxiv|nix|paper|url|http|https|www|"
    r"persona|personality)\b|"
    r"[./~])"
)


class Assistant:
    def __init__(self, cfg: dict | None = None):
        self.cfg = cfg or C.load_config()
        self.persona_path = P.ensure(self.cfg)
        C.LOG_DIR.mkdir(parents=True, exist_ok=True)
        self.conn = D.connect()
        self.llm = LlamaClient(self.cfg["llm"]["base_url"], float(self.cfg["llm"]["timeout_s"]))
        self.policy = ToolPolicy(self.cfg["policy"]["allowed_tools"])
        self.sandbox = Sandbox(self.cfg["sandbox"]["root"])
        self.mcp = MCPManager(self.conn, self.cfg, C.LOG_DIR)
        self.registry = ToolRegistry(self)
        self._register_builtins()
        self.registry.reload_mcp_catalog()

    def close(self) -> None:
        try:
            self.mcp.close_all()
        finally:
            self.conn.close()

    def log(self, message: str) -> None:
        C.LOG_DIR.mkdir(parents=True, exist_ok=True)
        with open(C.LOG_DIR / "assistant.log", "a", encoding="utf-8") as fh:
            fh.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {message}\n")

    # ---------- built-in tool handlers ----------
    def _register_builtins(self) -> None:
        r = self.registry
        r.register_builtin(
            "remember",
            "Store a durable memory about the user, or about Julia when the user explicitly tells you something to remember about her (fact, preference, profile, project, note, self).",
            {
                "type": "object",
                "properties": {
                    "text": {"type": "string", "description": "Memory text"},
                    "kind": {"type": "string", "description": "fact|preference|profile|project|event|note|self"},
                    "tags": {"type": "string", "description": "Comma-separated tags"},
                    "importance": {"type": "number", "description": "0.0 to 1.0"},
                },
                "required": ["text"],
            },
            self.tool_remember,
            danger="read",
            tags="memory store save remember personal",
        )
        r.register_builtin(
            "recall",
            "Search stored memories about the user by keywords.",
            {
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "Search keywords"},
                    "k": {"type": "integer", "description": "Max results (default 5)"},
                },
                "required": ["query"],
            },
            self.tool_recall,
            tags="memory search recall lookup",
        )
        r.register_builtin(
            "forget",
            "Delete one stored memory by its id.",
            {
                "type": "object",
                "properties": {"id": {"type": "integer", "description": "Memory id"}},
                "required": ["id"],
            },
            self.tool_forget,
            tags="memory delete remove forget",
        )
        r.register_builtin(
            "web_search",
            "Search the web with a free search engine. Returns titles, URLs and snippets.",
            {
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "Search query"},
                    "count": {"type": "integer", "description": "Number of results (1-8, default 5)"},
                },
                "required": ["query"],
            },
            self.tool_web_search,
            danger="network",
            tags="web internet google bing search lookup query",
        )
        r.register_builtin(
            "web_fetch",
            "Fetch a web page or PDF and return readable text. Use for details after web_search.",
            {
                "type": "object",
                "properties": {
                    "url": {"type": "string", "description": "Full http(s) URL"},
                    "max_chars": {"type": "integer", "description": "Max characters to return"},
                },
                "required": ["url"],
            },
            self.tool_web_fetch,
            danger="network",
            tags="web page url fetch read article retrieve",
        )
        r.register_builtin(
            "gpu_status",
            "Show the local model supervisor state: GPU/VRAM use, context size, and active state.",
            {"type": "object", "properties": {}},
            self.tool_gpu_status,
            tags="gpu vram status state llama supervisor memory",
        )
        r.register_builtin(
            "search_tools",
            "Search the extended tool catalog (files, reminders, MCP tools) and expose matching tools for the next step.",
            {
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "What capability you need"},
                    "k": {"type": "integer", "description": "Max tools (default 5)"},
                },
                "required": ["query"],
            },
            self.tool_search_tools,
            tags="tools catalog discover find capability mcp",
        )
        # Sandbox file tools (all file operations confined to the sandbox root).
        r.register_builtin(
            "file_list",
            "List files and directories inside the user's sandbox directory.",
            {
                "type": "object",
                "properties": {
                    "path": {"type": "string", "description": "Relative path (default '.')"},
                    "recursive": {"type": "boolean", "description": "List recursively"},
                },
            },
            self.tool_file_list,
            danger="sandbox",
            tags="file sandbox directory folder list ls",
        )
        r.register_builtin(
            "file_read",
            "Read a text file inside the sandbox directory.",
            {
                "type": "object",
                "properties": {
                    "path": {"type": "string", "description": "Relative path inside sandbox"},
                    "max_chars": {"type": "integer", "description": "Max characters (default 12000)"},
                },
                "required": ["path"],
            },
            self.tool_file_read,
            danger="sandbox",
            tags="file sandbox read open cat view text",
        )
        r.register_builtin(
            "file_write",
            "Write or overwrite a text file inside the sandbox directory.",
            {
                "type": "object",
                "properties": {
                    "path": {"type": "string", "description": "Relative path inside sandbox"},
                    "content": {"type": "string", "description": "File content"},
                },
                "required": ["path", "content"],
            },
            self.tool_file_write,
            danger="sandbox",
            tags="file sandbox write save create",
        )
        r.register_builtin(
            "file_append",
            "Append text to a file inside the sandbox directory.",
            {
                "type": "object",
                "properties": {
                    "path": {"type": "string", "description": "Relative path inside sandbox"},
                    "content": {"type": "string", "description": "Text to append"},
                },
                "required": ["path", "content"],
            },
            self.tool_file_append,
            danger="sandbox",
            tags="file sandbox append add",
        )
        r.register_builtin(
            "file_mkdir",
            "Create a directory inside the sandbox directory.",
            {
                "type": "object",
                "properties": {"path": {"type": "string", "description": "Directory path"}},
                "required": ["path"],
            },
            self.tool_file_mkdir,
            danger="sandbox",
            tags="file sandbox mkdir folder create directory",
        )
        r.register_builtin(
            "file_delete",
            "Delete a file or directory inside the sandbox directory.",
            {
                "type": "object",
                "properties": {"path": {"type": "string", "description": "Path inside sandbox"}},
                "required": ["path"],
            },
            self.tool_file_delete,
            danger="sandbox",
            tags="file sandbox delete remove",
        )
        r.register_builtin(
            "file_move",
            "Move or rename a file or directory inside the sandbox directory.",
            {
                "type": "object",
                "properties": {
                    "src": {"type": "string", "description": "Existing path"},
                    "dst": {"type": "string", "description": "New path"},
                },
                "required": ["src", "dst"],
            },
            self.tool_file_move,
            danger="sandbox",
            tags="file sandbox move rename",
        )
        r.register_builtin(
            "file_search",
            "Search for text inside files in the sandbox directory.",
            {
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "Text to find"},
                    "path": {"type": "string", "description": "Directory (default '.')"},
                },
                "required": ["query"],
            },
            self.tool_file_search,
            danger="sandbox",
            tags="file sandbox search find grep text",
        )
        r.register_builtin(
            "update_persona",
            "Read or update your own persona/personality instructions (append, replace, or reset to the managed default).",
            {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": ["show", "append", "replace", "reset"],
                        "description": "show current persona, append/replace text, or reset to the base prompt",
                    },
                    "text": {"type": "string", "description": "Persona text for append or replace"},
                },
                "required": ["action"],
            },
            self.tool_update_persona,
            danger="write",
            tags="persona personality identity self update edit append replace reset",
        )
        r.register_builtin(
            "set_reminder",
            "Set a reminder that will be sent after a number of minutes.",
            {
                "type": "object",
                "properties": {
                    "text": {"type": "string", "description": "Reminder text"},
                    "minutes": {"type": "number", "description": "Minutes from now"},
                },
                "required": ["text", "minutes"],
            },
            self.tool_set_reminder,
            tags="reminder remind schedule timer",
        )
        r.register_builtin(
            "list_reminders",
            "List pending reminders.",
            {"type": "object", "properties": {}},
            self.tool_list_reminders,
            tags="reminder list pending",
        )
        r.register_builtin(
            "cancel_reminder",
            "Cancel a pending reminder by id.",
            {
                "type": "object",
                "properties": {"id": {"type": "integer", "description": "Reminder id"}},
                "required": ["id"],
            },
            self.tool_cancel_reminder,
            tags="reminder cancel delete",
        )

    def tool_remember(self, args: dict) -> dict:
        mem_id = M.remember(
            self.conn,
            args["text"],
            kind=args.get("kind") or "fact",
            tags=args.get("tags") or "",
            importance=args.get("importance", 0.5),
            source="tool",
        )
        return {"id": mem_id, "stored": True}

    def tool_recall(self, args: dict) -> dict:
        rows = M.search(self.conn, args["query"], k=int(args.get("k") or 5))
        return {"memories": [
            {"id": r["id"], "kind": r["kind"], "text": r["text"], "tags": r["tags"], "importance": r["importance"]}
            for r in rows
        ]}

    def tool_forget(self, args: dict) -> dict:
        cur = self.conn.execute("DELETE FROM memories WHERE id=?", (int(args["id"]),))
        self.conn.commit()
        return {"deleted": cur.rowcount > 0, "id": int(args["id"])}

    def tool_update_persona(self, args: dict) -> dict:
        action = str(args.get("action") or "show").strip().lower()
        text = args.get("text") or ""
        try:
            if action == "show":
                target = P.ensure(self.cfg)
            elif action == "append":
                target = P.append(self.cfg, text)
            elif action == "replace":
                target = P.set_text(self.cfg, text)
            elif action == "reset":
                target = P.reset(self.cfg)
            else:
                return {"ok": False, "error": f"unknown persona action: {action}"}
        except Exception as exc:
            return {"ok": False, "error": str(exc)}
        current = P.load(self.cfg)
        return {
            "ok": True,
            "action": action,
            "path": str(target),
            "chars": len(current),
            "preview": current[:500],
        }

    def tool_web_search(self, args: dict) -> dict:
        count = int(args.get("count") or 5)
        count = max(1, min(8, count))
        results = W.search(args["query"], count=count, timeout=float(self.cfg["web"]["timeout_s"]))
        return {"query": args["query"], "results": results}

    def tool_web_fetch(self, args: dict) -> dict:
        url = args["url"].strip()
        max_chars = min(
            int(args.get("max_chars") or self.cfg["web"]["max_chars"]),
            int(self.cfg["web"]["max_chars"]),
        )
        ttl = float(self.cfg["web"]["cache_ttl_h"]) * 3600
        row = self.conn.execute("SELECT * FROM page_cache WHERE url=?", (url,)).fetchone()
        if row and time.time() - float(row["fetched_at"]) < ttl:
            return {
                "url": row["url"], "title": row["title"] or "", "content_type": row["content_type"],
                "text": (row["text"] or "")[:max_chars], "truncated": len(row["text"] or "") > max_chars,
                "cached": True,
            }
        page = W.fetch(
            url,
            timeout=float(self.cfg["web"]["timeout_s"]),
            max_chars=int(self.cfg["web"]["max_chars"]),
        )
        self.conn.execute(
            """INSERT INTO page_cache(url, fetched_at, content_type, title, text, tokens)
               VALUES (?,?,?,?,?,?)
               ON CONFLICT(url) DO UPDATE SET fetched_at=excluded.fetched_at,
                 content_type=excluded.content_type, title=excluded.title,
                 text=excluded.text, tokens=excluded.tokens""",
            (page["url"], time.time(), page["content_type"], page["title"], page["text"], D.est_tokens(page["text"])),
        )
        self.conn.commit()
        return {
            "url": page["url"], "title": page["title"], "content_type": page["content_type"],
            "text": page["text"][:max_chars], "truncated": page["truncated"] or len(page["text"]) > max_chars,
            "cached": False,
        }

    def tool_gpu_status(self, args: dict) -> dict:
        st = SUP.status()
        if not st:
            raise RuntimeError("supervisor socket unreachable; is llm-supervisor running?")
        return {
            "state": st.get("state"), "context": st.get("context"), "reason": st.get("reason"),
            "pinned": st.get("pinned"), "server_pid": st.get("server_pid"),
            "gpu": st.get("gpu"), "cap_mib": st.get("cap_mib"),
        }

    def tool_search_tools(self, args: dict) -> dict:
        rows = self.registry.search_tools(args["query"], k=int(args.get("k") or 5))
        return {"tools": rows, "_tool_names": [r["name"] for r in rows]}

    def tool_file_list(self, args: dict) -> dict:
        return self.sandbox.list_dir(args.get("path") or ".", bool(args.get("recursive")))

    def tool_file_read(self, args: dict) -> dict:
        return self.sandbox.read_file(args["path"], int(args.get("max_chars") or 12000))

    def tool_file_write(self, args: dict) -> dict:
        return self.sandbox.write_file(args["path"], args["content"], append=False)

    def tool_file_append(self, args: dict) -> dict:
        return self.sandbox.write_file(args["path"], args["content"], append=True)

    def tool_file_mkdir(self, args: dict) -> dict:
        return self.sandbox.mkdir(args["path"])

    def tool_file_delete(self, args: dict) -> dict:
        return self.sandbox.delete(args["path"])

    def tool_file_move(self, args: dict) -> dict:
        return self.sandbox.move(args["src"], args["dst"])

    def tool_file_search(self, args: dict) -> dict:
        return self.sandbox.search(args["query"], args.get("path") or ".")

    def tool_set_reminder(self, args: dict) -> dict:
        minutes = float(args["minutes"])
        if minutes <= 0:
            raise ValueError("minutes must be positive")
        due = time.time() + minutes * 60.0
        cur = self.conn.execute(
            "INSERT INTO reminders(conversation_id, text, due_at, status, created_at) VALUES (NULL,?,?, 'pending', ?)",
            (str(args["text"]).strip(), due, time.time()),
        )
        self.conn.commit()
        return {"id": int(cur.lastrowid), "text": str(args["text"]).strip(), "due_at": due, "minutes": minutes}

    def tool_list_reminders(self, args: dict) -> dict:
        rows = self.conn.execute("SELECT * FROM reminders WHERE status='pending' ORDER BY due_at").fetchall()
        return {"reminders": [
            {"id": r["id"], "text": r["text"], "due_at": r["due_at"], "in_minutes": round((r["due_at"] - time.time()) / 60, 1)}
            for r in rows
        ]}

    def tool_cancel_reminder(self, args: dict) -> dict:
        cur = self.conn.execute(
            "UPDATE reminders SET status='cancelled' WHERE id=? AND status='pending'", (int(args["id"]),)
        )
        self.conn.commit()
        return {"cancelled": cur.rowcount > 0, "id": int(args["id"])}

    def tool_mcp_call(self, row: dict, args: dict) -> dict:
        result = self.mcp.call_tool(row["server"], row["tool_name"], args)
        if result["is_error"]:
            raise MCPError(result["text"] or "MCP tool returned an error")
        self.conn.execute(
            "UPDATE tool_catalog SET use_count=use_count+1, last_used_at=? WHERE name=?",
            (time.time(), row["name"]),
        )
        self.conn.commit()
        return {"server": row["server"], "tool": row["tool_name"], "text": result["text"]}

    # ---------- helpers ----------
    def ensure_awake(self) -> tuple[dict | None, str | None]:
        st = SUP.status()
        if st is None:
            return None, "supervisor not running; start it with 'llm up'"
        if st.get("state") == "OFF":
            resp = SUP.wake()
            if resp is None:
                return None, "could not reach supervisor to wake the model"
            if resp.get("state") == "OFF":
                return resp, resp.get("message") or "GPU busy; assistant is paused. Run 'llm up'."
            return resp, None
        return st, None

    def choose_thinking(self, override, has_tools: bool, toolish: bool = True) -> tuple[bool, str | None]:
        if override in (False, "off", "none", "false", "0"):
            return False, None
        if override in (True, "on"):
            return True, "high"
        if override in ("low", "high"):
            return True, str(override)
        if has_tools and toolish and self.cfg["thinking"]["tools"]:
            return True, str(self.cfg["thinking"]["tools_effort"])
        if self.cfg["thinking"]["chat"]:
            return True, "high"
        return False, None

    # ---------- main loop ----------
    def respond(
        self,
        user_text: str,
        *,
        conversation_id: int | None = None,
        new_conversation: bool = False,
        think=None,
        on_event=None,
        max_steps: int | None = None,
        stream: bool = False,
    ) -> dict:
        user_text = (user_text or "").strip()
        if not user_text:
            return {"ok": False, "error": "empty message"}
        st, err = self.ensure_awake()
        if err:
            return {"ok": False, "paused": True, "message": err, "state": st}

        def emit(kind: str, **data):
            if on_event:
                try:
                    on_event(kind, data)
                except Exception:
                    pass

        do_stream = bool(stream and on_event)

        def emit_delta(kind: str, text: str):
            if kind == "reasoning":
                emit("reasoning_delta", text=text)
            else:
                emit("content_delta", text=text)

        conv_id = int(conversation_id) if conversation_id else D.get_or_create_conversation(
            self.conn, "cli", new=new_conversation
        )
        D.add_message(self.conn, conv_id, "user", user_text)
        emit("state", state=st)

        max_total = int(self.cfg["context"]["max_exposed_tools"])
        selected = self.registry.select_tools(user_text, max_total=max_total)
        toolish = bool(TOOL_CUE_RE.search(user_text)) or any(n not in CORE_TOOLS for n in selected)
        messages, info = CTX.build_context(self, conv_id, user_text, st, selected)
        exposed = [n for n in selected if self.registry.has(n)]
        steps_limit = max_steps or int(self.cfg["context"]["max_steps"])
        last_content = ""
        usage_total = {"prompt_tokens": 0, "completion_tokens": 0}
        started = time.time()
        seen_calls: dict[tuple, int] = {}
        tool_counts: dict[str, int] = {}

        for step in range(1, steps_limit + 1):
            emit("step_start", step=step)
            tools_payload = []
            for name in exposed:
                sch = self.registry.schema(name)
                if sch:
                    tools_payload.append(sch)
            has_tools = bool(tools_payload)
            enable_thinking, effort = self.choose_thinking(think, has_tools, toolish)
            temp = (
                float(self.cfg["llm"]["temperature_tools"]) if has_tools
                else float(self.cfg["llm"]["temperature_chat"])
            )
            try:
                res = self.llm.chat(
                    messages,
                    tools=tools_payload or None,
                    temperature=temp,
                    max_tokens=int(self.cfg["llm"]["max_output_tokens"]),
                    enable_thinking=enable_thinking,
                    reasoning_effort=effort,
                    stream=do_stream,
                    on_delta=emit_delta if do_stream else None,
                )
            except LLMError as exc:
                emit("error", error=str(exc))
                return {"ok": False, "error": str(exc), "conversation_id": conv_id}

            for k in ("prompt_tokens", "completion_tokens"):
                usage_total[k] = usage_total.get(k, 0) + int((res.get("usage") or {}).get(k, 0))
            content = (res.get("content") or "").strip()
            reasoning = (res.get("reasoning") or "").strip()
            tool_calls = res.get("tool_calls") or []

            if not tool_calls:
                last_content = content
                emit("step_end", step=step, final=True)
                D.add_message(
                    self.conn, conv_id, "assistant", content, reasoning=reasoning,
                    meta={"state": (st or {}).get("state"), "usage": res.get("usage"),
                          "timings": res.get("timings"), "context": info},
                )
                break

            normalized = []
            for i, tc in enumerate(tool_calls):
                fn = tc.get("function") or {}
                tc_id = tc.get("id") or f"call_{step}_{i}"
                normalized.append({
                    "id": tc_id,
                    "type": "function",
                    "function": {
                        "name": fn.get("name") or "",
                        "arguments": fn.get("arguments") or "{}",
                    },
                })
            assistant_msg: dict = {"role": "assistant", "content": content}
            assistant_msg["tool_calls"] = normalized
            messages.append(assistant_msg)
            D.add_message(
                self.conn, conv_id, "assistant", content, reasoning=reasoning,
                tool_calls=normalized, meta={"state": (st or {}).get("state")},
            )

            dynamic: list[str] = []
            for tc in normalized:
                name = tc["function"]["name"]
                args_raw = tc["function"]["arguments"]
                emit("tool_start", name=name, args=args_raw)
                try:
                    args_key = json.dumps(json.loads(args_raw or "{}"), sort_keys=True, ensure_ascii=False)
                except Exception:
                    args_key = str(args_raw)
                call_key = (name, args_key)
                tool_counts[name] = tool_counts.get(name, 0) + 1
                per_tool_cap = 4 if name in ("web_search", "web_fetch") else 6
                if seen_calls.get(call_key):
                    result = {
                        "ok": False,
                        "error": "duplicate tool call blocked: this exact call was already made. "
                                 "Use the earlier result, answer with what you have, or change the query.",
                    }
                elif tool_counts[name] > per_tool_cap:
                    result = {
                        "ok": False,
                        "error": f"tool call limit reached for {name} this turn ({per_tool_cap}). "
                                 "Answer with the information you already have.",
                    }
                else:
                    seen_calls[call_key] = seen_calls.get(call_key, 0) + 1
                    result = self.registry.call(name, args_raw, conversation_id=conv_id)
                extra_names = result.pop("_tool_names", None)
                ok = bool(result.get("ok"))
                emit("tool_end", name=name, ok=ok, result=result)
                content_str = json.dumps(result, ensure_ascii=False)
                if len(content_str) > MAX_TOOL_CONTENT_CHARS:
                    content_str = content_str[:MAX_TOOL_CONTENT_CHARS] + "…[truncated]"
                tool_msg = {
                    "role": "tool",
                    "tool_call_id": tc["id"],
                    "name": name,
                    "content": content_str,
                }
                messages.append(tool_msg)
                D.add_message(
                    self.conn, conv_id, "tool", content_str, tool_call_id=tc["id"], name=name,
                    meta={"ok": ok},
                )
                if extra_names:
                    for nm in extra_names:
                        if nm not in exposed and self.registry.has(nm) and nm not in dynamic:
                            dynamic.append(nm)
            for nm in dynamic:
                if len(exposed) < max_total + 4:
                    exposed.append(nm)
        else:
            # Tool budget exhausted: force a final answer without tools.
            messages.append({
                "role": "user",
                "content": "Tool step limit reached. Give your best final answer now using only the "
                           "information already gathered. If the results were insufficient or irrelevant, say so plainly.",
            })
            emit("step_start", step=steps_limit + 1)
            try:
                final_res = self.llm.chat(
                    messages, tools=None,
                    temperature=float(self.cfg["llm"]["temperature_chat"]),
                    max_tokens=int(self.cfg["llm"]["max_output_tokens"]),
                    enable_thinking=False,
                    stream=do_stream,
                    on_delta=emit_delta if do_stream else None,
                )
            except LLMError as exc:
                emit("error", error=str(exc))
                return {"ok": False, "error": str(exc), "conversation_id": conv_id, "state": st}
            last_content = (final_res.get("content") or "").strip()
            emit("step_end", step=steps_limit + 1, final=True)
            D.add_message(
                self.conn, conv_id, "assistant", last_content,
                reasoning=(final_res.get("reasoning") or "").strip(),
                meta={"state": (st or {}).get("state"), "forced_final": True, "usage": final_res.get("usage")},
            )

        # Post-turn: enqueue automatic memory extraction and maybe compact.
        if self.cfg["memory"]["auto_extract"] and last_content:
            D.enqueue_job(self.conn, "memory_extract", {"user": user_text, "assistant": last_content})
        CTX.compact_if_needed(self, conv_id, int(info["input_budget"]))

        return {
            "ok": True,
            "content": last_content,
            "conversation_id": conv_id,
            "state": st,
            "context": info,
            "usage": usage_total,
            "elapsed_s": round(time.time() - started, 1),
            "exposed_tools": exposed,
            "steps": step,
        }

    # ---------- background jobs ----------
    def process_jobs(self, limit: int = 10) -> dict:
        rows = D.pending_jobs(self.conn, limit=limit)
        done = failed = retried = 0
        for job in rows:
            kind = job["kind"]
            payload = json.loads(job["payload"] or "{}")
            if kind == "memory_extract":
                try:
                    stored = M.extract_memories(self.llm, self.conn, payload.get("user", ""), payload.get("assistant", ""))
                    self.conn.execute(
                        "UPDATE jobs SET status='done', finished_at=?, attempts=attempts+1 WHERE id=?",
                        (time.time(), job["id"]),
                    )
                    self.conn.commit()
                    done += 1
                    self.log(f"memory_extract job {job['id']}: stored {len(stored)}")
                except Exception as exc:
                    attempts = int(job["attempts"]) + 1
                    if attempts >= 3:
                        self.conn.execute(
                            "UPDATE jobs SET status='failed', attempts=?, finished_at=? WHERE id=?",
                            (attempts, time.time(), job["id"]),
                        )
                        failed += 1
                    else:
                        self.conn.execute(
                            "UPDATE jobs SET attempts=?, run_after=? WHERE id=?",
                            (attempts, time.time() + 60, job["id"]),
                        )
                        retried += 1
                    self.conn.commit()
                    self.log(f"memory_extract job {job['id']} error: {exc}")
            else:
                self.conn.execute(
                    "UPDATE jobs SET status='failed', finished_at=? WHERE id=?",
                    (time.time(), job["id"]),
                )
                self.conn.commit()
                failed += 1
        return {"done": done, "failed": failed, "retried": retried}

    def process_due_reminders(self, notify: bool = True) -> list[dict]:
        now = time.time()
        rows = self.conn.execute(
            "SELECT * FROM reminders WHERE status='pending' AND due_at<=? ORDER BY due_at",
            (now,),
        ).fetchall()
        sent = []
        for r in rows:
            self.conn.execute(
                "UPDATE reminders SET status='sent', sent_at=? WHERE id=?", (now, r["id"])
            )
            sent.append({"id": r["id"], "text": r["text"], "due_at": r["due_at"]})
            if notify:
                try:
                    subprocess.run(
                        ["notify-send", "-u", "critical", "-a", "Local assistant", "Reminder", r["text"]],
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5, check=False,
                    )
                except Exception:
                    pass
        if sent:
            self.conn.commit()
            with open(C.LOG_DIR / "reminders.log", "a", encoding="utf-8") as fh:
                for s in sent:
                    fh.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} REMINDER: {s['text']}\n")
        return sent
