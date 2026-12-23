"""MCP stdio client manager: lazy sidecars, cached tool catalog, allowlist-ready."""

from __future__ import annotations

import json
import os
import re
import select
import sqlite3
import subprocess
import time
from pathlib import Path


class MCPError(RuntimeError):
    pass


def sanitize(name: str) -> str:
    s = re.sub(r"[^A-Za-z0-9_]", "_", name)
    return s[:48].strip("_") or "x"


def compress_schema(schema: dict | None, depth: int = 0) -> dict:
    """Trim MCP JSON schemas to what the local model needs."""
    if not isinstance(schema, dict):
        return {"type": "object", "properties": {}}
    if depth > 4:
        return {"type": "object", "properties": {}}
    out: dict = {}
    if "type" in schema:
        out["type"] = schema["type"]
    if "description" in schema and isinstance(schema["description"], str):
        out["description"] = schema["description"][:160]
    if "enum" in schema and isinstance(schema["enum"], list):
        out["enum"] = schema["enum"][:30]
    if out.get("type") == "array" and "items" in schema:
        out["items"] = compress_schema(schema["items"], depth + 1)
    if "properties" in schema and isinstance(schema["properties"], dict):
        props = {}
        for k, v in list(schema["properties"].items())[:30]:
            props[k] = compress_schema(v, depth + 1)
        out["properties"] = props
        if isinstance(schema.get("required"), list):
            out["required"] = [r for r in schema["required"] if isinstance(r, str)][:30]
    if "anyOf" in schema and isinstance(schema["anyOf"], list):
        out["anyOf"] = [compress_schema(x, depth + 1) for x in schema["anyOf"][:4]]
    if out.get("type") == "object" and "properties" not in out:
        out["properties"] = {}
    return out


def load_mcp_servers(cfg: dict) -> dict:
    """Read existing MCP config (Claude/standard mcpServers or opencode format)."""
    path = Path(cfg["mcp"]["config_path"]).expanduser()
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return {}
    raw = data.get("mcpServers")
    if not isinstance(raw, dict):
        raw = (data.get("mcp") or {}).get("servers") if isinstance(data.get("mcp"), dict) else None
    if not isinstance(raw, dict):
        return {}
    servers: dict = {}
    for name, entry in raw.items():
        if not isinstance(entry, dict):
            continue
        command = entry.get("command")
        if isinstance(command, list):
            cmd = [str(x) for x in command]
        elif isinstance(command, str):
            cmd = [command] + [str(a) for a in (entry.get("args") or [])]
        else:
            cmd = None
        transport = entry.get("type") or ("http" if entry.get("url") else "stdio")
        if transport in ("local", "stdio"):
            transport = "stdio"
        elif transport in ("remote", "http", "sse", "streamable-http"):
            transport = "http"
        servers[name] = {
            "name": name,
            "transport": transport,
            "command": cmd,
            "env": {str(k): str(v) for k, v in (entry.get("env") or {}).items()},
            "url": entry.get("url"),
            "disabled": bool(entry.get("disabled", False)),
        }
    return servers


class StdioMCPClient:
    def __init__(self, name: str, command: list[str], env: dict, log_path: Path, timeout: float):
        self.name = name
        self.log_path = log_path
        self.timeout = timeout
        log_path.parent.mkdir(parents=True, exist_ok=True)
        self._err_file = open(log_path, "ab", buffering=0)
        full_env = os.environ.copy()
        full_env.update(env)
        self.proc = subprocess.Popen(
            command,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=self._err_file,
            bufsize=0,
            env=full_env,
        )
        self._buf = b""
        self._next_id = 0
        try:
            self.request(
                "initialize",
                {
                    "protocolVersion": "2024-11-05",
                    "capabilities": {},
                    "clientInfo": {"name": "local-assistant", "version": "0.1"},
                },
                timeout=timeout,
            )
            self.notify("notifications/initialized", {})
        except Exception:
            self.close()
            raise

    def _send(self, obj: dict) -> None:
        if self.proc.poll() is not None:
            raise MCPError(f"MCP {self.name}: process exited")
        assert self.proc.stdin is not None
        self.proc.stdin.write((json.dumps(obj, ensure_ascii=False) + "\n").encode("utf-8"))
        self.proc.stdin.flush()

    def notify(self, method: str, params: dict | None = None) -> None:
        self._send({"jsonrpc": "2.0", "method": method, "params": params or {}})

    def request(self, method: str, params: dict | None = None, timeout: float | None = None) -> dict:
        self._next_id += 1
        req_id = self._next_id
        self._send({"jsonrpc": "2.0", "id": req_id, "method": method, "params": params or {}})
        deadline = time.monotonic() + (timeout or self.timeout)
        while time.monotonic() < deadline:
            msg = self._read_json(deadline - time.monotonic())
            if msg is None:
                continue
            if msg.get("id") == req_id:
                if "error" in msg:
                    err = msg["error"]
                    raise MCPError(f"MCP {self.name}: {err.get('message', err) if isinstance(err, dict) else err}")
                return msg.get("result") or {}
            # Ignore notifications/server messages; if the server sends a request, politely fail it.
            if "method" in msg and "id" in msg:
                try:
                    self._send({"jsonrpc": "2.0", "id": msg["id"], "error": {"code": -32601, "message": "not supported"}})
                except Exception:
                    pass
        raise MCPError(f"MCP {self.name}: timeout waiting for {method}")

    def _read_json(self, timeout: float) -> dict | None:
        deadline = time.monotonic() + max(0.05, timeout)
        while True:
            if b"\n" in self._buf:
                line, self._buf = self._buf.split(b"\n", 1)
                line = line.strip()
                if not line:
                    continue
                try:
                    return json.loads(line.decode("utf-8", errors="replace"))
                except Exception:
                    continue
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return None
            if self.proc.poll() is not None:
                raise MCPError(f"MCP {self.name}: process exited with code {self.proc.returncode}")
            assert self.proc.stdout is not None
            r, _, _ = select.select([self.proc.stdout], [], [], remaining)
            if not r:
                return None
            chunk = os.read(self.proc.stdout.fileno(), 65536)
            if not chunk:
                raise MCPError(f"MCP {self.name}: stdout closed")
            self._buf += chunk

    def list_tools(self) -> list[dict]:
        tools: list[dict] = []
        cursor = None
        for _ in range(5):
            params = {"cursor": cursor} if cursor else {}
            result = self.request("tools/list", params)
            tools.extend(result.get("tools") or [])
            cursor = result.get("nextCursor")
            if not cursor:
                break
        return tools

    def call_tool(self, tool_name: str, arguments: dict, timeout: float | None = None) -> dict:
        return self.request("tools/call", {"name": tool_name, "arguments": arguments}, timeout=timeout)

    def close(self) -> None:
        try:
            if self.proc.poll() is None:
                self.proc.terminate()
                try:
                    self.proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    self.proc.kill()
        except Exception:
            pass
        try:
            self._err_file.close()
        except Exception:
            pass


class MCPManager:
    def __init__(self, conn: sqlite3.Connection, cfg: dict, log_dir: Path):
        self.conn = conn
        self.cfg = cfg
        self.log_dir = log_dir
        self.servers = load_mcp_servers(cfg)
        self.clients: dict[str, StdioMCPClient] = {}
        self.last_used: dict[str, float] = {}
        self.idle_timeout = float(cfg["mcp"]["idle_timeout_s"])
        self.max_clients = int(cfg["mcp"]["max_clients"])
        self.startup_timeout = float(cfg["mcp"]["startup_timeout_s"])
        self.refresh_timeout = float(cfg["mcp"]["refresh_timeout_s"])

    def server_names(self) -> list[str]:
        return sorted(self.servers)

    def _get_client(self, server: str) -> StdioMCPClient:
        if server in self.clients:
            self.last_used[server] = time.monotonic()
            return self.clients[server]
        entry = self.servers.get(server)
        if not entry:
            raise MCPError(f"unknown MCP server: {server}")
        if entry.get("disabled"):
            raise MCPError(f"MCP server disabled: {server}")
        if entry["transport"] != "stdio" or not entry.get("command"):
            raise MCPError(f"MCP server {server}: only stdio transport is supported (got {entry['transport']})")
        self.reap_idle()
        while len(self.clients) >= self.max_clients:
            oldest = min(self.clients, key=lambda n: self.last_used.get(n, 0.0))
            self._close_server(oldest)
        client = StdioMCPClient(
            server,
            entry["command"],
            entry["env"],
            self.log_dir / f"mcp-{sanitize(server)}.log",
            self.startup_timeout,
        )
        self.clients[server] = client
        self.last_used[server] = time.monotonic()
        return client

    def _close_server(self, server: str) -> None:
        client = self.clients.pop(server, None)
        self.last_used.pop(server, None)
        if client is not None:
            client.close()

    def reap_idle(self) -> None:
        now = time.monotonic()
        stale = [n for n, t in list(self.last_used.items()) if now - t > self.idle_timeout]
        for n in stale:
            self._close_server(n)

    def close_all(self) -> None:
        for n in list(self.clients):
            self._close_server(n)

    def refresh_catalog(self, servers: list[str] | None = None, timeout: float | None = None) -> dict:
        """Connect briefly to servers, list tools, cache them in tool_catalog."""
        targets = servers or [n for n, e in self.servers.items() if not e.get("disabled")]
        timeout = timeout or self.refresh_timeout
        report: dict = {"servers": {}, "errors": {}}
        now = time.time()
        for server in targets:
            entry = self.servers.get(server)
            if not entry:
                report["errors"][server] = "unknown server"
                continue
            if entry.get("disabled"):
                report["errors"][server] = "disabled"
                continue
            if entry["transport"] != "stdio" or not entry.get("command"):
                report["errors"][server] = f"unsupported transport: {entry['transport']} (http not implemented yet)"
                continue
            client = None
            try:
                # Use a temporary client independent from the call pool, then close it.
                client = StdioMCPClient(
                    server,
                    entry["command"],
                    entry["env"],
                    self.log_dir / f"mcp-{sanitize(server)}.log",
                    min(timeout, self.startup_timeout),
                )
                tools = client.list_tools()
                for tool in tools:
                    tname = str(tool.get("name") or "")
                    if not tname:
                        continue
                    full = f"mcp__{sanitize(server)}__{sanitize(tname)}"[:64]
                    desc = " ".join(str(tool.get("description") or "").split())[:400]
                    schema = compress_schema(tool.get("inputSchema") or {})
                    tags = f"mcp {server} {tname.replace('_', ' ')}"
                    self.conn.execute(
                        """INSERT INTO tool_catalog(name, server, tool_name, description, schema_json, tags,
                                                     enabled, last_seen_at)
                           VALUES (?,?,?,?,?,?,1,?)
                           ON CONFLICT(name) DO UPDATE SET
                             server=excluded.server, tool_name=excluded.tool_name,
                             description=excluded.description, schema_json=excluded.schema_json,
                             tags=excluded.tags, enabled=1, last_seen_at=excluded.last_seen_at""",
                        (full, server, tname, desc, json.dumps(schema, ensure_ascii=False), tags, now),
                    )
                # Remove tools for this server that disappeared
                names = [f"mcp__{sanitize(server)}__{sanitize(str(t.get('name') or ''))}"[:64] for t in tools if t.get("name")]
                if names:
                    placeholders = ",".join("?" for _ in names)
                    self.conn.execute(
                        f"UPDATE tool_catalog SET enabled=0 WHERE server=? AND name NOT IN ({placeholders})",
                        [server, *names],
                    )
                self.conn.commit()
                report["servers"][server] = len(tools)
            except Exception as exc:
                report["errors"][server] = str(exc)
            finally:
                if client is not None:
                    client.close()
        return report

    def call_tool(self, server: str, tool_name: str, arguments: dict, timeout: float | None = None) -> dict:
        client = self._get_client(server)
        try:
            raw = client.call_tool(tool_name, arguments, timeout=timeout or self.startup_timeout)
        finally:
            self.last_used[server] = time.monotonic()
            self.reap_idle()
        texts: list[str] = []
        for item in raw.get("content") or []:
            if not isinstance(item, dict):
                continue
            typ = item.get("type")
            if typ == "text":
                texts.append(str(item.get("text") or ""))
            elif typ == "resource":
                res = item.get("resource") or {}
                texts.append(str(res.get("text") or f"[resource {res.get('uri', '')}]"))
            elif typ == "image":
                texts.append("[image omitted]")
            else:
                texts.append(json.dumps(item, ensure_ascii=False)[:400])
        text = "\n".join(t for t in texts if t)
        if not text and raw.get("structuredContent") is not None:
            text = json.dumps(raw["structuredContent"], ensure_ascii=False)
        return {"is_error": bool(raw.get("isError")), "text": text[:16000]}
