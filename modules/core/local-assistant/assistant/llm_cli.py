#!/usr/bin/env python3
"""Control CLI for the local assistant supervisor.

Usage:
  llm status
  llm up             resume after a GPU pause
  llm down           pause and stay off until `llm up` / `llm pin`
  llm pin full|lean|cpu|off
  llm auto           return to automatic GPU-pressure policy
  llm stop           stop supervisor (systemd unit stays installed)
"""

from __future__ import annotations

import json
import socket
import subprocess
import sys
import time
from pathlib import Path

from .config import LOG_DIR, SUPERVISOR_SOCK

SOCK_PATH = SUPERVISOR_SOCK
SERVICE = "llm-supervisor.service"


def send(req: dict, timeout: float = 200.0) -> dict:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(timeout)
        sock.connect(str(SOCK_PATH))
        sock.sendall((json.dumps(req) + "\n").encode("utf-8"))
        buf = b""
        while not buf.endswith(b"\n"):
            chunk = sock.recv(65536)
            if not chunk:
                break
            buf += chunk
    return json.loads(buf.decode("utf-8"))


def print_status(resp: dict) -> None:
    if not resp.get("ok", False):
        print(f"note: {resp.get('message')}")
    g = resp.get("gpu") or {}
    state = resp.get("state", "?")
    ctx = resp.get("context")
    pinned = resp.get("pinned") or "-"
    pid = resp.get("server_pid") or "-"
    print(f"state={state} pinned={pinned} ctx={ctx} pid={pid} reason={resp.get('reason')}")
    if g:
        print(
            f"GPU: own={g.get('own', '?')} MiB (cap {resp.get('cap_mib', '?')} MiB)  "
            f"external={g.get('external', '?')} MiB  used={g.get('used', '?')}/{g.get('total', '?')} MiB  "
            f"free={g.get('free', '?')} MiB  util={g.get('util', '?')}%"
        )
    if resp.get("upgrade_wait_s") is not None:
        print(f"upgrade_wait={resp['upgrade_wait_s']}s")


def ensure_supervisor() -> bool:
    if SOCK_PATH.exists():
        return True
    try:
        subprocess.run(
            ["systemctl", "--user", "start", SERVICE],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=20,
            check=False,
        )
    except Exception:
        pass
    for _ in range(80):  # up to 20 s
        if SOCK_PATH.exists():
            time.sleep(0.2)
            return True
        time.sleep(0.25)
    return False


def main(argv: list[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if not args or args[0] in ("-h", "--help", "help"):
        print(__doc__.strip())
        return 0
    cmd = args[0].lower()

    if cmd in ("up", "wake", "auto"):
        if not ensure_supervisor():
            print(
                "could not reach llm-supervisor; check: systemctl --user status llm-supervisor.service"
            )
            return 1
        resp = send({"cmd": cmd})
        if resp.get("message"):
            print(resp["message"])
        print_status(resp)
        return 0 if resp.get("ok") else 2

    if cmd == "status":
        if not SOCK_PATH.exists():
            print(
                "supervisor not running (assistant OFF). Run 'llm up' or "
                "'systemctl --user start llm-supervisor.service'."
            )
            return 0
        print_status(send({"cmd": "status"}, timeout=15))
        return 0

    if cmd in ("down", "stop"):
        if not SOCK_PATH.exists():
            print("supervisor not running")
            return 0
        resp = send({"cmd": cmd})
        print(resp.get("message", ""))
        if cmd == "down":
            print_status(resp)
        return 0 if resp.get("ok") else 2

    if cmd == "pin":
        if len(args) < 2:
            print("usage: llm pin full|lean|cpu|off")
            return 1
        if not ensure_supervisor():
            print("supervisor not running; try: systemctl --user start llm-supervisor.service")
            return 1
        resp = send({"cmd": "pin", "state": args[1]})
        print(resp.get("message", ""))
        print_status(resp)
        return 0 if resp.get("ok") else 2

    print(f"unknown command {args[0]!r}; see 'llm --help'")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
