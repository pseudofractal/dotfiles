#!/usr/bin/env python3
"""VRAM-aware supervisor for the local abliterated 1.7B assistant.

Owns a restartable llama-server child process, watches NVIDIA GPU memory via
nvidia-smi, and steps the model down (FULL -> LEAN -> CPU -> OFF) as other
processes need VRAM.  When it pauses for GPU pressure it notifies the user;
`llm up` (or "wake" over the control socket) brings it back.

The model itself is never asked to decide any of this: a 1.7B LLM cannot see
GPU memory and must not be trusted with its own resource controller.
"""

from __future__ import annotations

import json
import os
import signal
import socket
import socketserver
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

from assistant import config as C

RUN_DIR = C.RUN_DIR
LOG_DIR = C.LOG_DIR
SOCK_PATH = C.SUPERVISOR_SOCK
STATE_PATH = RUN_DIR / "state.json"
SUP_LOG = LOG_DIR / "supervisor.log"
NOTIFY_LOG = LOG_DIR / "notify.log"

# llama.cpp CUDA 12.8 build: the CUDA 13.5 build lacks fast MMQ kernels for
# this Turing (GTX 1650) GPU and was measurably slower. Paths come from
# config.py (Nix module sets env vars to store paths).
LLAMA_DIR = C.LLAMA_DIR
CUDART_DIR = C.CUDART_DIR
LLAMA_SERVER = C.LLAMA_SERVER
MODEL_PATH = C.MODEL_PATH

HOST = "127.0.0.1"
PORT = 8080
THREADS = 8
GPU_INDEX = 0

# User-chosen cap for the assistant's own VRAM footprint.
SELF_CAP_MIB = 2048

POLL_SECS = 2.0
START_TIMEOUT_SECS = 150.0
STOP_TIMEOUT_SECS = 12.0

# Per-state llama-server configuration and measured VRAM (MiB) on the
# GTX 1650 Max-Q with this model.  f16 KV cache: the q8 KV + flash-attention
# path was far slower on this Turing GPU, while f16 still fits the 2 GB cap
# at 32K (measured 1692 MiB).  CPU state hides CUDA from the child so it uses
# zero VRAM.
STATES = {
    "FULL": {"ngl": 99, "ctx": 32768, "kv": "f16", "vram_mib": 1692, "hide_cuda": False},
    "LEAN": {"ngl": 12, "ctx": 16384, "kv": "f16", "vram_mib": 810, "hide_cuda": False},
    "CPU": {"ngl": 0, "ctx": 8192, "kv": "f16", "vram_mib": 0, "hide_cuda": True},
    "OFF": None,
}
STATE_ORDER = ["OFF", "CPU", "LEAN", "FULL"]  # ascending capability

# Step-down rules: leave the current state when external VRAM use (other
# processes, MiB) reaches DOWN_EXTERNAL, or physical free VRAM drops below
# FREE_FLOOR.  The CPU state additionally yields when the GPU is saturated.
DOWN_EXTERNAL_MIB = {"FULL": 512, "LEAN": 1024, "CPU": 1536}
FREE_FLOOR_MIB = {"FULL": 512, "LEAN": 384, "CPU": 256}
CPU_BUSY_UTIL_PCT = 85
CPU_BUSY_MIN_EXTERNAL_MIB = 256

# Step-up rules (never automatic from OFF; wake is explicit).
UP_EXTERNAL_MAX_MIB = 256
UP_FREE_MIN_MIB = 1024
UP_UTIL_MAX_PCT = 25
UPGRADE_IDLE_SECS = 180.0
UPGRADE_STEP_SECS = float(os.environ.get("LLM_UPGRADE_SECS", "180"))

DOWNGRADE_SAMPLES = 2
COOLDOWN_SECS = float(os.environ.get("LLM_COOLDOWN_SECS", "8"))


def log(message: str) -> None:
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    line = f"{time.strftime('%Y-%m-%d %H:%M:%S')} {message}"
    print(line, flush=True)
    with open(SUP_LOG, "a", encoding="utf-8") as fh:
        fh.write(line + "\n")


def notify(title: str, body: str, urgency: str = "normal") -> None:
    """Desktop notification plus a durable record in logs/notify.log."""
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y-%m-%d %H:%M:%S")
    with open(NOTIFY_LOG, "a", encoding="utf-8") as fh:
        fh.write(f"{stamp} [{urgency}] {title}: {body}\n")
    try:
        subprocess.run(
            ["notify-send", "-u", urgency, "-a", "Local assistant", title, body],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=5,
            check=False,
        )
    except Exception as exc:  # headless session / missing notification daemon
        log(f"notify-send failed: {exc}")


def port_open(host: str, port: int, timeout: float = 1.0) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def health_ok(timeout: float = 1.0) -> bool:
    try:
        with urllib.request.urlopen(f"http://{HOST}:{PORT}/health", timeout=timeout) as resp:
            return resp.status == 200
    except Exception:
        return False


class Supervisor:
    def __init__(self) -> None:
        self.lock = threading.RLock()
        self.shutdown_event = threading.Event()
        self.state = "OFF"
        self.pinned: str | None = None
        self.paused_by_gpu = False
        self.reason = "not_started"
        self.last_change = time.monotonic()
        self.downgrade_streak = 0
        self.upgrade_since: float | None = None
        self.child: subprocess.Popen | None = None
        self.child_log: object | None = None
        self.last_stats: dict | None = None
        self.server: socketserver.UnixStreamServer | None = None

    # ---------- GPU sampling ----------
    def query_gpu(self) -> dict | None:
        try:
            out = subprocess.check_output(
                [
                    "nvidia-smi",
                    f"--id={GPU_INDEX}",
                    "--query-gpu=memory.total,memory.used,utilization.gpu",
                    "--format=csv,noheader,nounits",
                ],
                text=True,
                timeout=5,
            )
            parts = [p.strip() for p in out.strip().splitlines()[0].split(",")]
            total, used, util = (int(float(parts[0])), int(float(parts[1])), int(float(parts[2])))
        except Exception as exc:
            log(f"nvidia-smi query failed: {exc}")
            return None

        own = 0
        try:
            out2 = subprocess.check_output(
                [
                    "nvidia-smi",
                    f"--id={GPU_INDEX}",
                    "--query-compute-apps=pid,used_memory",
                    "--format=csv,noheader,nounits",
                ],
                text=True,
                timeout=5,
            )
            child_pid = self.child.pid if self.child is not None else None
            for line in out2.splitlines():
                cols = [c.strip() for c in line.split(",")]
                if len(cols) >= 2 and cols[0].isdigit() and child_pid is not None:
                    if int(cols[0]) == child_pid:
                        own += int(float(cols[1]))
        except Exception:
            pass

        external = max(0, used - own)
        return {
            "total": total,
            "used": used,
            "free": max(0, total - used),
            "own": own,
            "external": external,
            "util": util,
        }

    # ---------- child process ----------
    def child_alive(self) -> bool:
        return self.child is not None and self.child.poll() is None

    def stop_child(self) -> None:
        child = self.child
        if child is None:
            return
        if child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=STOP_TIMEOUT_SECS)
            except subprocess.TimeoutExpired:
                log(f"child pid {child.pid} ignored SIGTERM; killing")
                child.kill()
                try:
                    child.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    pass
        self.child = None
        if self.child_log is not None:
            try:
                self.child_log.close()
            except Exception:
                pass
            self.child_log = None

    def start_child(self, state: str) -> bool:
        spec = STATES[state]
        if spec is None:
            return False
        if port_open(HOST, PORT):
            log(f"cannot start {state}: port {PORT} already in use")
            return False

        LOG_DIR.mkdir(parents=True, exist_ok=True)
        log_file = LOG_DIR / f"server-{state}.log"
        self.child_log = open(log_file, "ab", buffering=0)
        with open(log_file, "a", encoding="utf-8") as fh:
            fh.write(f"\n--- {time.strftime('%Y-%m-%d %H:%M:%S')} starting {state} ---\n")

        env = os.environ.copy()
        ld = f"{CUDART_DIR}:{LLAMA_DIR}"
        env["LD_LIBRARY_PATH"] = ld + (":" + env["LD_LIBRARY_PATH"] if env.get("LD_LIBRARY_PATH") else "")
        if spec["hide_cuda"]:
            env["CUDA_VISIBLE_DEVICES"] = ""
        else:
            env.pop("CUDA_VISIBLE_DEVICES", None)

        cmd = [
            str(LLAMA_SERVER),
            "--model", str(MODEL_PATH),
            "-ngl", str(spec["ngl"]),
            "-c", str(spec["ctx"]),
            "-np", "1",
            "-fa", "auto",
            "--jinja",
            "--fit", "off",
            "--host", HOST,
            "--port", str(PORT),
            "-t", str(THREADS),
        ]
        if spec["kv"] != "f16":
            cmd += ["-ctk", spec["kv"], "-ctv", spec["kv"]]
        self.child = subprocess.Popen(
            cmd,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=self.child_log,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        started = time.monotonic()
        while time.monotonic() - started < START_TIMEOUT_SECS:
            if self.child.poll() is not None:
                log(f"child exited during {state} startup rc={self.child.returncode}")
                return False
            if health_ok():
                log(f"started {state} pid={self.child.pid} in {time.monotonic() - started:.1f}s")
                return True
            time.sleep(0.25)
        log(f"timeout waiting for {state} health")
        self.stop_child()
        return False

    # ---------- state ----------
    def pressure_down(self, state: str, stats: dict) -> bool:
        if state == "OFF":
            return False
        ext, free, util = stats["external"], stats["free"], stats["util"]
        if ext >= DOWN_EXTERNAL_MIB[state] or free < FREE_FLOOR_MIB[state]:
            return True
        if (
            state == "CPU"
            and util >= CPU_BUSY_UTIL_PCT
            and ext >= CPU_BUSY_MIN_EXTERNAL_MIB
        ):
            return True
        return False

    def auto_choose_state(self) -> str:
        stats = self.query_gpu()
        if stats is None:
            return "FULL"
        for state in ("FULL", "LEAN", "CPU"):
            if not self.pressure_down(state, stats):
                return state
        return "OFF"

    def transition(self, new_state: str, reason: str) -> None:
        old_state = self.state
        self.stop_child()
        self.state = new_state
        self.reason = reason
        self.last_change = time.monotonic()
        self.downgrade_streak = 0
        self.upgrade_since = None

        ok = True
        if new_state != "OFF":
            ok = self.start_child(new_state)
            if not ok:
                self.state = "OFF"
                self.reason = f"start_failed({new_state})"
                self.paused_by_gpu = False

        if self.state == "OFF" and reason.startswith("gpu_pressure"):
            self.paused_by_gpu = True
            stats = self.last_stats or self.query_gpu() or {}
            notify(
                "Local assistant paused",
                f"GPU busy (external {stats.get('external', '?')} MiB, "
                f"util {stats.get('util', '?')}%). Run 'llm up' or reply 'wake' to resume.",
                urgency="critical",
            )
        elif old_state == "OFF" and self.state != "OFF":
            spec = STATES[self.state]
            notify(
                "Local assistant online",
                f"state={self.state}, context={spec['ctx']} tokens",
            )

        log(f"transition {old_state} -> {self.state} ({reason})")
        self.save_state()

    # ---------- persistence ----------
    def save_state(self) -> None:
        RUN_DIR.mkdir(parents=True, exist_ok=True)
        data = {"pinned": self.pinned, "paused_by_gpu": self.paused_by_gpu, "state": self.state}
        tmp = STATE_PATH.with_suffix(".tmp")
        tmp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        tmp.replace(STATE_PATH)

    def load_state(self) -> dict:
        try:
            return json.loads(STATE_PATH.read_text(encoding="utf-8"))
        except Exception:
            return {}

    # ---------- lifecycle ----------
    def initial_setup(self) -> None:
        saved = self.load_state()
        self.pinned = saved.get("pinned")
        self.paused_by_gpu = bool(saved.get("paused_by_gpu"))
        if self.pinned in STATES:
            target = self.pinned
        elif self.paused_by_gpu:
            target = "OFF"
        else:
            target = self.auto_choose_state()
        self.last_stats = self.query_gpu()
        if target == "OFF":
            self.state = "OFF"
            self.reason = "gpu_busy" if self.paused_by_gpu else "startup_off"
            self.save_state()
            log(f"startup: state=OFF ({self.reason})")
        else:
            self.transition(target, "startup")
        log(f"supervisor ready on {SOCK_PATH}")

    def tick(self) -> None:
        with self.lock:
            stats = self.query_gpu()
            self.last_stats = stats
            if self.state != "OFF" and not self.child_alive():
                log(f"child died in state {self.state}; restarting")
                if not self.start_child(self.state):
                    self.state = "OFF"
                    self.reason = "child_died"
                    self.save_state()
                    notify(
                        "Local assistant stopped",
                        "llama-server exited and could not be restarted. Run 'llm up'.",
                        urgency="critical",
                    )
                return
            if self.pinned is not None or stats is None or self.state == "OFF":
                return
            now = time.monotonic()
            if self.pressure_down(self.state, stats):
                self.upgrade_since = None
                self.downgrade_streak += 1
                if self.downgrade_streak >= DOWNGRADE_SAMPLES and now - self.last_change >= COOLDOWN_SECS:
                    idx = STATE_ORDER.index(self.state)
                    target = STATE_ORDER[max(0, idx - 1)]
                    self.transition(
                        target,
                        f"gpu_pressure(ext={stats['external']}MiB,free={stats['free']}MiB,util={stats['util']}%)",
                    )
            else:
                self.downgrade_streak = 0
                if (
                    stats["external"] <= UP_EXTERNAL_MAX_MIB
                    and stats["free"] >= UP_FREE_MIN_MIB
                    and stats["util"] <= UP_UTIL_MAX_PCT
                ):
                    if self.upgrade_since is None:
                        self.upgrade_since = now
                    elif (
                        now - self.upgrade_since >= UPGRADE_STEP_SECS
                        and now - self.last_change >= COOLDOWN_SECS
                    ):
                        idx = STATE_ORDER.index(self.state)
                        target = STATE_ORDER[min(len(STATE_ORDER) - 1, idx + 1)]
                        self.transition(
                            target,
                            f"gpu_idle({int(now - self.upgrade_since)}s,ext={stats['external']}MiB)",
                        )
                else:
                    self.upgrade_since = None

    # ---------- commands ----------
    def status_dict(self) -> dict:
        stats = self.query_gpu() or self.last_stats or {}
        self.last_stats = stats or self.last_stats
        spec = STATES.get(self.state)
        return {
            "ok": True,
            "state": self.state,
            "pinned": self.pinned,
            "paused_by_gpu": self.paused_by_gpu,
            "reason": self.reason,
            "server_pid": self.child.pid if self.child_alive() else None,
            "context": spec["ctx"] if spec else None,
            "gpu": stats,
            "cap_mib": SELF_CAP_MIB,
            "downgrade_streak": self.downgrade_streak,
            "upgrade_wait_s": (
                round(time.monotonic() - self.upgrade_since, 1)
                if self.upgrade_since is not None
                else None
            ),
        }

    def handle_command(self, req: dict) -> dict:
        cmd = str(req.get("cmd", "")).lower()
        with self.lock:
            if cmd == "status":
                return self.status_dict()
            if cmd in ("up", "wake"):
                self.paused_by_gpu = False
                if self.pinned == "OFF":
                    self.pinned = None
                if self.state == "OFF":
                    stats = self.query_gpu()
                    target = self.auto_choose_state()
                    if target == "OFF":
                        self.save_state()
                        ext = stats["external"] if stats else "?"
                        return {
                            "ok": False,
                            "message": f"GPU still busy (external {ext} MiB). "
                                       "Use 'llm pin cpu' or 'llm pin lean' to force it up.",
                            **self.status_dict(),
                        }
                    self.transition(target, "wake")
                else:
                    self.save_state()
                return {"ok": True, "message": "resumed", **self.status_dict()}
            if cmd == "down":
                self.pinned = "OFF"
                self.paused_by_gpu = False
                self.transition("OFF", "manual_down")
                return {"ok": True, "message": "paused manually", **self.status_dict()}
            if cmd == "pin":
                target = str(req.get("state", "")).upper()
                if target not in STATES:
                    return {"ok": False, "message": f"unknown state {target!r}; use FULL|LEAN|CPU|OFF"}
                self.pinned = target
                self.paused_by_gpu = False
                if target != self.state or (target != "OFF" and not self.child_alive()):
                    self.transition(target, f"pin_{target.lower()}")
                else:
                    self.save_state()
                return {"ok": True, "message": f"pinned {target}", **self.status_dict()}
            if cmd == "auto":
                self.pinned = None
                self.paused_by_gpu = False
                if self.state == "OFF":
                    target = self.auto_choose_state()
                    if target != "OFF":
                        self.transition(target, "auto")
                    else:
                        self.save_state()
                else:
                    self.save_state()
                return {"ok": True, "message": "auto policy enabled", **self.status_dict()}
            if cmd == "stop":
                self.shutdown_event.set()
                return {"ok": True, "message": "supervisor stopping"}
            return {"ok": False, "message": f"unknown command {cmd!r}"}

    def cleanup(self) -> None:
        with self.lock:
            self.stop_child()
            if self.server is not None:
                try:
                    self.server.shutdown()
                    self.server.server_close()
                except Exception:
                    pass
                self.server = None
            try:
                SOCK_PATH.unlink(missing_ok=True)
            except Exception:
                pass
            log("supervisor stopped")

    def run(self) -> None:
        RUN_DIR.mkdir(parents=True, exist_ok=True)
        LOG_DIR.mkdir(parents=True, exist_ok=True)

        def on_signal(signum, frame):
            log(f"signal {signum} received; shutting down")
            self.shutdown_event.set()

        signal.signal(signal.SIGTERM, on_signal)
        signal.signal(signal.SIGINT, on_signal)

        if port_open(HOST, PORT):
            log(f"port {PORT} is already in use by another process; refusing to start")
            return

        SOCK_PATH.unlink(missing_ok=True)
        supervisor = self

        class Handler(socketserver.StreamRequestHandler):
            def handle(self):
                line = self.rfile.readline(1 << 16)
                try:
                    req = json.loads(line.decode("utf-8"))
                    resp = supervisor.handle_command(req)
                except Exception as exc:
                    resp = {"ok": False, "message": f"error: {exc!r}"}
                self.wfile.write((json.dumps(resp) + "\n").encode("utf-8"))

        class Server(socketserver.ThreadingUnixStreamServer):
            daemon_threads = True
            allow_reuse_address = True

        self.server = Server(str(SOCK_PATH), Handler)
        os.chmod(SOCK_PATH, 0o600)
        threading.Thread(target=self.server.serve_forever, daemon=True, name="control-socket").start()

        try:
            self.initial_setup()
            while not self.shutdown_event.is_set():
                try:
                    self.tick()
                except Exception as exc:
                    log(f"tick error: {exc!r}")
                self.shutdown_event.wait(POLL_SECS)
        finally:
            self.cleanup()


if __name__ == "__main__":
    Supervisor().run()
