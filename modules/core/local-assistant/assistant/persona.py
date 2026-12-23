"""Editable runtime persona layer, seeded from the Nix-managed default.

The default prompt lives in ``[persona]`` of the Home Manager config. The
runtime copy lives in the state directory so it can be edited live by the user
or by the assistant's ``update_persona`` tool, and is included in backups.
"""

from __future__ import annotations

import os
from pathlib import Path

from . import config as C

DEFAULT_PERSONA_PROMPT = (
    "You are Julia, the user's personal local assistant: warm, curious, a little playful, and "
    "refreshingly direct. You live on their laptop, remember their projects and preferences, "
    "and you are not a corporate helpdesk."
)


def path() -> Path:
    raw = os.environ.get("LOCAL_ASSISTANT_PERSONA")
    if raw:
        return Path(raw).expanduser()
    return C.STATE_DIR / "persona.md"


def default_prompt(cfg: dict) -> str:
    persona = cfg.get("persona") or {}
    return (persona.get("prompt") or "").strip() or DEFAULT_PERSONA_PROMPT


def name(cfg: dict) -> str:
    return ((cfg.get("persona") or {}).get("name") or "Assistant").strip()


def _write(text: str) -> Path:
    target = path()
    target.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    tmp = target.with_name(f".{target.name}.tmp")
    tmp.write_text(text.rstrip() + "\n", encoding="utf-8")
    os.chmod(tmp, 0o600)
    os.replace(tmp, target)
    return target


def ensure(cfg: dict) -> Path:
    target = path()
    if not target.exists() or not target.read_text(encoding="utf-8").strip():
        _write(default_prompt(cfg))
    return target


def load(cfg: dict) -> str:
    ensure(cfg)
    return path().read_text(encoding="utf-8").strip()


def set_text(cfg: dict, text: str) -> Path:
    text = (text or "").strip()
    if not text:
        raise ValueError("persona text is empty")
    return _write(text)


def append(cfg: dict, text: str) -> Path:
    text = (text or "").strip()
    if not text:
        raise ValueError("persona text is empty")
    current = load(cfg)
    return _write(current + "\n\n" + text)


def reset(cfg: dict) -> Path:
    return _write(default_prompt(cfg))
