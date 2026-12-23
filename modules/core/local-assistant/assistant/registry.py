"""Tool definitions, allowlist policy, selection for the local model, and invocation."""

from __future__ import annotations

import json
import re
import time
from dataclasses import dataclass, field
from typing import Callable

from . import db as D
from .mcp import MCPError, compress_schema


STOPWORDS = {
    "the", "and", "for", "with", "that", "this", "what", "how", "why", "can", "you", "your",
    "are", "was", "were", "have", "has", "had", "not", "but", "from", "into", "about", "please",
    "give", "tell", "make", "use", "using", "need", "want", "would", "could", "should", "will",
    "does", "did", "there", "here", "they", "them", "then", "than", "when", "where", "which",
    "who", "whom", "its", "it's", "a", "an", "to", "of", "in", "on", "at", "by", "be", "is",
    "i", "me", "my", "we", "us", "our", "do", "if", "or", "as", "up", "out", "so", "no", "yes",
    "find", "look", "show", "read", "write", "save", "search", "get", "list", "check", "open",
    "create", "delete", "remove", "move", "run", "call", "make", "add", "try", "help", "know",
    "tell", "explain", "using", "used", "need", "want", "please", "something", "anything",
}


@dataclass
class Tool:
    name: str
    description: str
    parameters: dict
    handler: Callable[[dict], dict]
    source: str = "builtin"
    server: str | None = None
    tool_name: str | None = None
    danger: str = "read"
    tags: str = ""
    enabled: bool = True
    _extra: dict = field(default_factory=dict)

    def openai(self) -> dict:
        return {
            "type": "function",
            "function": {
                "name": self.name,
                "description": self.description[:320],
                "parameters": self.parameters,
            },
        }


def _tokens(text: str) -> list[str]:
    words = re.findall(r"[A-Za-z0-9_]+", (text or "").lower())
    return [w for w in words if len(w) >= 2 and w not in STOPWORDS]


def validate_args(schema: dict, args) -> list[str]:
    """Small, forgiving JSON-schema validator (types/required/enum/items)."""
    errors: list[str] = []

    def check(sch, val, path):
        if not isinstance(sch, dict):
            return
        if "anyOf" in sch and isinstance(sch["anyOf"], list):
            if not any(not validate_args(x, val) for x in sch["anyOf"]):
                errors.append(f"{path or 'arguments'} does not match any allowed type")
            return
        typ = sch.get("type")
        types = typ if isinstance(typ, list) else ([typ] if typ else [])
        if types:
            ok = False
            for t in types:
                if t == "string" and isinstance(val, str):
                    ok = True
                elif t == "integer" and isinstance(val, int) and not isinstance(val, bool):
                    ok = True
                elif t == "number" and isinstance(val, (int, float)) and not isinstance(val, bool):
                    ok = True
                elif t == "boolean" and isinstance(val, bool):
                    ok = True
                elif t == "array" and isinstance(val, list):
                    ok = True
                elif t == "object" and isinstance(val, dict):
                    ok = True
                elif t == "null" and val is None:
                    ok = True
            if not ok:
                errors.append(f"{path or 'value'} must be of type {'/'.join(types)}")
                return
        if "enum" in sch and isinstance(sch["enum"], list) and val not in sch["enum"]:
            errors.append(f"{path} must be one of {sch['enum']}")
        if typ == "object" and isinstance(val, dict):
            for req in sch.get("required") or []:
                if req not in val:
                    errors.append(f"missing required field '{req}'")
            props = sch.get("properties") or {}
            for k, v in val.items():
                if k in props:
                    check(props[k], v, f"{path}.{k}" if path else k)
        if typ == "array" and isinstance(val, list) and isinstance(sch.get("items"), dict):
            for i, item in enumerate(val[:30]):
                check(sch["items"], item, f"{path}[{i}]")

    if not isinstance(args, dict):
        return ["arguments must be a JSON object"]
    check(schema or {}, args, "")
    return errors


class ToolRegistry:
    def __init__(self, runtime):
        self.runtime = runtime
        self.policy = runtime.policy
        self.tools: dict[str, Tool] = {}
        self._mcp_tools: list[Tool] = []

    # ---------- registration ----------
    def add(self, tool: Tool) -> None:
        self.tools[tool.name] = tool

    def register_builtin(
        self,
        name: str,
        description: str,
        parameters: dict,
        handler: Callable[[dict], dict],
        *,
        danger: str = "read",
        tags: str = "",
    ) -> None:
        self.add(Tool(name=name, description=description, parameters=parameters, handler=handler,
                      source="builtin", danger=danger, tags=tags))

    def reload_mcp_catalog(self) -> None:
        rows = self.runtime.conn.execute(
            "SELECT * FROM tool_catalog WHERE enabled=1 ORDER BY name"
        ).fetchall()
        out = []
        for row in rows:
            server = row["server"] or ""
            if not self.policy.allows_mcp(server, row["tool_name"] or ""):
                continue
            try:
                schema = json.loads(row["schema_json"] or "{}")
            except Exception:
                schema = {"type": "object", "properties": {}}
            schema = compress_schema(schema)
            desc = (row["description"] or "").strip() or f"MCP tool {row['tool_name']} from {server}"
            row_copy = dict(row)

            def handler(args, _row=row_copy):
                return self.runtime.tool_mcp_call(_row, args)

            out.append(
                Tool(
                    name=row["name"],
                    description=desc[:400],
                    parameters=schema,
                    handler=handler,
                    source="mcp",
                    server=server,
                    tool_name=row["tool_name"],
                    danger="mcp",
                    tags=row["tags"] or "",
                )
            )
        self._mcp_tools = out
        self.runtime.log(f"tool registry: loaded {len(out)} MCP tools from catalog")

    def all_tools(self) -> list[Tool]:
        return list(self.tools.values()) + list(self._mcp_tools)

    def allowed_tools(self) -> list[Tool]:
        return [t for t in self.all_tools() if self.is_allowed(t)]

    def is_allowed(self, tool: Tool) -> bool:
        if not tool.enabled:
            return False
        if tool.source == "builtin":
            return self.policy.allows_builtin(tool.name)
        return self.policy.allows_mcp(tool.server or "", tool.tool_name or "")

    def get(self, name: str) -> Tool | None:
        t = self.tools.get(name)
        if t is not None:
            return t if self.is_allowed(t) else None
        for t in self._mcp_tools:
            if t.name == name:
                return t if self.is_allowed(t) else None
        return None

    def has(self, name: str) -> bool:
        return self.get(name) is not None

    def schema(self, name: str) -> dict | None:
        t = self.get(name)
        return t.openai() if t else None

    # ---------- selection ----------
    def _score(self, tool: Tool, query_tokens: set[str], raw_query: str) -> float:
        name_tokens = set(_tokens(tool.name))
        desc_tokens = set(_tokens(tool.description + " " + tool.tags))
        score = 0.0
        score += 2.5 * len(name_tokens & query_tokens)
        score += 1.0 * len(desc_tokens & query_tokens)
        q = raw_query.lower()
        if re.search(r"(file|directory|folder|sandbox|read|write|save|append|delete|remove|move|rename|mkdir|ls |list files|cat |edit|notes?\.)", q):
            if tool.name.startswith("file_"):
                score += 3.0
                if "list" in q or "files" in q:
                    score += 2.0 if tool.name == "file_list" else 0
                if any(w in q for w in ("read", "open", "show", "cat", "view")):
                    score += 2.0 if tool.name == "file_read" else 0
                if any(w in q for w in ("write", "save", "create", "make")):
                    score += 2.0 if tool.name in ("file_write", "file_mkdir") else 0
                if any(w in q for w in ("append", "add")):
                    score += 2.0 if tool.name == "file_append" else 0
                if any(w in q for w in ("delete", "remove")):
                    score += 2.0 if tool.name == "file_delete" else 0
                if any(w in q for w in ("move", "rename")):
                    score += 2.0 if tool.name == "file_move" else 0
                if "search" in q or "find" in q or "grep" in q:
                    score += 2.0 if tool.name == "file_search" else 0
        if any(w in q for w in ("gpu", "vram", "llama", "graphics", "supervisor")):
            if tool.name == "gpu_status":
                score += 3.0
        if any(w in q for w in ("remind", "reminder", "schedule", "timer", "wake me")):
            if tool.name in ("set_reminder", "list_reminders", "cancel_reminder"):
                score += 2.5
        if tool.source == "mcp":
            score += 0.2  # tiny tie-break for MCP when matched
        return score

    def select_tools(self, query: str, max_total: int = 10) -> list[str]:
        allowed = self.allowed_tools()
        by_name = {t.name: t for t in allowed}
        core = ["remember", "recall", "web_search", "web_fetch", "search_tools"]
        selected = [n for n in core if n in by_name]
        slots = max(0, max_total - len(selected))
        q_tokens = set(_tokens(query))
        scored = []
        for t in allowed:
            if t.name in selected:
                continue
            s = self._score(t, q_tokens, query)
            if s > 0:
                scored.append((s, t.name))
        scored.sort(key=lambda x: (-x[0], x[1]))
        added = 0
        for score, name in scored:
            if added >= slots:
                break
            tool = by_name.get(name)
            threshold = 2.0 if (tool and tool.source == "mcp") else 1.5
            if score < threshold:
                continue
            if name not in selected:
                selected.append(name)
                added += 1
        return selected

    def search_tools(self, query: str, k: int = 5) -> list[dict]:
        allowed = self.allowed_tools()
        q_tokens = set(_tokens(query))
        scored = []
        for t in allowed:
            s = self._score(t, q_tokens, query)
            if t.name in ("remember", "recall", "web_search", "web_fetch", "search_tools"):
                s -= 1.0
            if s > 0:
                scored.append((s, t))
        scored.sort(key=lambda x: (-x[0], x[1].name))
        out = []
        for _, t in scored[: max(1, k)]:
            out.append({
                "name": t.name,
                "description": t.description[:180],
                "source": t.source,
                "server": t.server,
            })
        return out

    # ---------- invocation ----------
    def call(self, name: str, args_raw, *, conversation_id: int | None = None) -> dict:
        start = time.monotonic()
        tool = self.get(name)
        args_preview: dict = {}
        if tool is None:
            raw_known = [t.name for t in self.allowed_tools()][:25]
            res = {"ok": False, "error": f"unknown or disallowed tool '{name}'. Available: {', '.join(raw_known)}"}
            D.log_tool_event(self.runtime.conn, conversation_id, name, {}, "denied", error=res["error"])
            return res
        # parse arguments
        if isinstance(args_raw, dict):
            args = args_raw
        else:
            raw = str(args_raw or "").strip()
            if not raw:
                args = {}
            else:
                try:
                    args = json.loads(raw)
                except Exception as exc:
                    res = {"ok": False, "error": f"arguments were not valid JSON: {exc}"}
                    D.log_tool_event(self.runtime.conn, conversation_id, name, {}, "bad_args", error=res["error"])
                    return res
        args_preview = args if isinstance(args, dict) else {"value": args}
        errs = validate_args(tool.parameters, args)
        if errs:
            res = {"ok": False, "error": "invalid arguments: " + "; ".join(errs)}
            D.log_tool_event(self.runtime.conn, conversation_id, name, args_preview, "bad_args", error=res["error"])
            return res
        try:
            data = tool.handler(args) or {}
            special = None
            if isinstance(data, dict) and "_tool_names" in data:
                data = dict(data)
                special = data.pop("_tool_names")
            res = {"ok": True, "data": data}
            if special:
                res["_tool_names"] = special
            D.log_tool_event(
                self.runtime.conn,
                conversation_id,
                name,
                args_preview,
                "ok",
                result_preview=json.dumps(data, ensure_ascii=False)[:900],
                duration_ms=(time.monotonic() - start) * 1000,
            )
            return res
        except Exception as exc:
            message = str(exc) or exc.__class__.__name__
            res = {"ok": False, "error": message}
            D.log_tool_event(
                self.runtime.conn,
                conversation_id,
                name,
                args_preview,
                "error",
                error=message,
                duration_ms=(time.monotonic() - start) * 1000,
            )
            return res
