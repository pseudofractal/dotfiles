"""Thin client for llm-supervisor.sock."""

from __future__ import annotations

import json
import socket

from .config import SUPERVISOR_SOCK


def command(req: dict, timeout: float = 30.0) -> dict | None:
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
            sock.settimeout(timeout)
            sock.connect(str(SUPERVISOR_SOCK))
            sock.sendall((json.dumps(req) + "\n").encode("utf-8"))
            buf = b""
            while not buf.endswith(b"\n"):
                chunk = sock.recv(65536)
                if not chunk:
                    break
                buf += chunk
        return json.loads(buf.decode("utf-8"))
    except OSError:
        return None
    except Exception:
        return None


def status(timeout: float = 10.0) -> dict | None:
    return command({"cmd": "status"}, timeout=timeout)


def wake() -> dict | None:
    return command({"cmd": "up"}, timeout=180)


def pin(state: str) -> dict | None:
    return command({"cmd": "pin", "state": state.upper()}, timeout=180)


def auto() -> dict | None:
    return command({"cmd": "auto"}, timeout=180)
