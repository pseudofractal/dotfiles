"""Configuration and paths for the local assistant harness.

Runtime state lives under XDG_STATE_HOME/local-assistant (SQLite DB, socket,
logs) and config under XDG_CONFIG_HOME/local-assistant/assistant.toml, so the
code can be installed read-only from the Nix store. Environment overrides:
LOCAL_ASSISTANT_STATE_DIR, LOCAL_ASSISTANT_CONFIG,
LOCAL_ASSISTANT_LLAMA_SERVER, LOCAL_ASSISTANT_LLAMA_DIR,
LOCAL_ASSISTANT_CUDART_DIR, LOCAL_ASSISTANT_MODEL.
"""

from __future__ import annotations

import copy
import fnmatch
import os
import tomllib
from pathlib import Path

BASE = Path(__file__).resolve().parent.parent  # dev fallback when run from source


def _xdg_dir(env_name: str, default_relative: str) -> Path:
    raw = os.environ.get(env_name)
    if raw:
        return Path(raw).expanduser()
    return Path.home() / default_relative


STATE_DIR = Path(
    os.environ.get("LOCAL_ASSISTANT_STATE_DIR", str(_xdg_dir("XDG_STATE_HOME", ".local/state") / "local-assistant"))
).expanduser()
CONFIG_PATH = Path(
    os.environ.get(
        "LOCAL_ASSISTANT_CONFIG",
        str(_xdg_dir("XDG_CONFIG_HOME", ".config") / "local-assistant" / "assistant.toml"),
    )
).expanduser()

RUN_DIR = STATE_DIR / "run"
LOG_DIR = STATE_DIR / "logs"
DB_PATH = STATE_DIR / "assistant.db"
SUPERVISOR_SOCK = RUN_DIR / "supervisor.sock"

# Resource locations (dotfiles/Nix sets these explicitly; defaults keep the
# standalone task checkout usable for development).
LLAMA_SERVER = Path(
    os.environ.get("LOCAL_ASSISTANT_LLAMA_SERVER", str(BASE / "bin" / "llama.cpp-cu128" / "llama-server"))
)
LLAMA_DIR = Path(
    os.environ.get("LOCAL_ASSISTANT_LLAMA_DIR", str(BASE / "bin" / "llama.cpp-cu128"))
)
CUDART_DIR = Path(
    os.environ.get("LOCAL_ASSISTANT_CUDART_DIR", str(BASE / "bin" / "cudart-cu128"))
)
MODEL_PATH = Path(
    os.environ.get(
        "LOCAL_ASSISTANT_MODEL",
        str(BASE / "models" / "Spark-X2.6-1.7B-Uncensored-Peymandc.Q4_K_M.gguf"),
    )
)

DEFAULT_CONFIG: dict = {
    "llm": {
        "base_url": "http://127.0.0.1:8080",
        "temperature_chat": 0.4,
        "temperature_tools": 0.1,
        "timeout_s": 300,
        "max_output_tokens": 2048,
    },
    "thinking": {
        "chat": False,
        "tools": True,
        "tools_effort": "low",
    },
    "context": {
        "max_steps": 6,
        "reserve_tokens": 1536,
        "max_exposed_tools": 10,
        "compaction_fraction": 0.65,
    },
    "memory": {
        "auto_extract": True,
        "max_injected": 5,
        "inject_token_budget": 500,
    },
    "persona": {
        "name": "Julia",
        "prompt": (
            "You are Julia, the user's personal local assistant: warm, curious, a little playful, "
            "and refreshingly direct. You live on their laptop, remember their projects and "
            "preferences, and you are not a corporate helpdesk. Talk like a smart friend who "
            "happens to be very good with computers: concise by default, specifics over filler, "
            "honest when you do not know or when results are thin. Skip disclaimers unless they "
            "matter, avoid sycophancy, and never narrate your own helpfulness. Match the user's "
            "language and tone; be brief in casual chat and thorough when the work needs it."
        ),
    },
    "sandbox": {
        "root": "~/assistant-sandbox",
    },
    "policy": {
        "allowed_tools": [
            "remember",
            "recall",
            "forget",
            "update_persona",
            "web_search",
            "web_fetch",
            "gpu_status",
            "search_tools",
            "set_reminder",
            "list_reminders",
            "cancel_reminder",
            "file_list",
            "file_read",
            "file_write",
            "file_append",
            "file_mkdir",
            "file_delete",
            "file_move",
            "file_search",
            "mcp:*",
        ],
    },
    "web": {
        "timeout_s": 15,
        "max_chars": 12000,
        "cache_ttl_h": 24,
    },
    "mcp": {
        "config_path": "~/.config/mcp/mcp.json",
        "idle_timeout_s": 180,
        "max_clients": 2,
        "startup_timeout_s": 25,
        "refresh_timeout_s": 25,
    },
}


def _deep_merge(base: dict, override: dict) -> dict:
    out = copy.deepcopy(base)
    for key, value in override.items():
        if isinstance(value, dict) and isinstance(out.get(key), dict):
            out[key] = _deep_merge(out[key], value)
        else:
            out[key] = value
    return out


def load_config(path: Path | None = None) -> dict:
    cfg = copy.deepcopy(DEFAULT_CONFIG)
    cfg_path = path or CONFIG_PATH
    if cfg_path.exists():
        with open(cfg_path, "rb") as fh:
            user = tomllib.load(fh)
        cfg = _deep_merge(cfg, user)
    return cfg


class ToolPolicy:
    """Allowlist checks for built-in and MCP tools."""

    def __init__(self, patterns: list[str]):
        self.patterns = list(patterns)

    def allows_builtin(self, name: str) -> bool:
        for pat in self.patterns:
            if pat == name:
                return True
            if pat.startswith("builtin:") and fnmatch.fnmatch(name, pat[len("builtin:"):]):
                return True
            if pat in ("*", "builtin:*"):
                return True
        return False

    def allows_mcp(self, server: str, tool: str) -> bool:
        for pat in self.patterns:
            candidates = (f"mcp:{server}", f"mcp:{server}:{tool}")
            if any(fnmatch.fnmatch(c, pat) for c in candidates):
                return True
            if pat in ("*", "mcp:*"):
                return True
        return False

    def allows_server(self, server: str) -> bool:
        return self.allows_mcp(server, "*")
