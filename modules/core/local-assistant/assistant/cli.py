"""CLI for the local assistant harness."""

from __future__ import annotations

import argparse
import json
import os
import shlex
import subprocess
import sys
import threading
import time
from pathlib import Path

from . import config as C
from . import db as D
from . import memory as M
from . import persona as P
from . import supervisor_client as SUP
from .agent import Assistant

HERE = Path(__file__).resolve().parent.parent


def _spawn_jobs_worker() -> None:
    env = os.environ.copy()
    env["PYTHONPATH"] = str(HERE) + (":" + env["PYTHONPATH"] if env.get("PYTHONPATH") else "")
    try:
        subprocess.Popen(
            [sys.executable, "-m", "assistant.cli", "jobs", "run"],
            cwd=str(HERE), env=env,
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except Exception:
        pass


def _print_state_line(st: dict | None) -> None:
    if not st:
        print("[supervisor unavailable]")
        return
    g = st.get("gpu") or {}
    print(
        f"[{st.get('state')} {st.get('context') or '-'} ctx | GPU {g.get('own', '?')} MiB own, "
        f"{g.get('external', '?')} MiB other]"
    )


def _make_event_handler(stream_out: bool, prefix: str = ""):
    state = {"streamed": False, "started": False}

    def on_event(kind: str, data: dict) -> None:
        if kind == "content_delta":
            piece = data.get("text") or ""
            if stream_out and piece:
                if prefix and not state["started"]:
                    sys.stdout.write(prefix)
                    state["started"] = True
                sys.stdout.write(piece)
                sys.stdout.flush()
                state["streamed"] = True
        elif kind == "tool_start":
            print(f"  → {data.get('name')}({str(data.get('args'))[:160]})", file=sys.stderr)
        elif kind == "tool_end":
            status = "ok" if data.get("ok") else "error"
            res = data.get("result") or {}
            preview = ""
            if not data.get("ok"):
                preview = str(res.get("error", ""))[:160]
            print(f"  ← {data.get('name')}: {status} {preview}", file=sys.stderr)

    return on_event, state


def _on_event(kind: str, data: dict) -> None:
    _make_event_handler(False)[0](kind, data)


def _job_thread(assistant: Assistant, stop: threading.Event) -> None:
    while not stop.is_set():
        try:
            assistant.process_due_reminders(notify=True)
            assistant.process_jobs(limit=3)
        except Exception:
            pass
        stop.wait(20.0)


def cmd_chat(args: argparse.Namespace) -> int:
    a = Assistant()
    st = SUP.status()
    _print_state_line(st)
    st2, err = a.ensure_awake()
    if err:
        print(f"assistant unavailable: {err}")
        a.close()
        return 2
    _print_state_line(st2)
    stop = threading.Event()
    threading.Thread(target=_job_thread, args=(a, stop), daemon=True).start()
    conv_id = D.get_or_create_conversation(a.conn, "cli", new=args.new)
    think = args.think
    stream = sys.stdout.isatty()
    print("Commands: /new /think off|low|high /state /quit")
    try:
        while True:
            try:
                text = input("you> ").strip()
            except EOFError:
                print()
                break
            if not text:
                continue
            if text in ("/quit", "/exit"):
                break
            if text == "/new":
                conv_id = D.get_or_create_conversation(a.conn, "cli", new=True)
                print("[new conversation]")
                continue
            if text == "/state":
                _print_state_line(SUP.status())
                continue
            if text.startswith("/think"):
                parts = text.split()
                think = parts[1] if len(parts) > 1 else None
                print(f"[thinking mode: {think or 'default'}]")
                continue
            on_event, state = _make_event_handler(stream, prefix="assistant> ")
            res = a.respond(text, conversation_id=conv_id, think=think, on_event=on_event, stream=stream)
            if not res.get("ok"):
                print(f"error: {res.get('message') or res.get('error')}")
                if res.get("paused"):
                    break
                continue
            if stream and state["streamed"]:
                print("\n")
            else:
                print(f"assistant> {res.get('content', '')}\n")
    except KeyboardInterrupt:
        print()
    finally:
        stop.set()
        a.close()
    return 0


def cmd_send(args: argparse.Namespace) -> int:
    a = Assistant()
    text = " ".join(args.text).strip()
    stream = args.stream if args.stream is not None else (not args.json and sys.stdout.isatty())
    on_event, state = _make_event_handler(stream)
    res = a.respond(
        text, new_conversation=args.new, think=args.think,
        on_event=on_event, stream=stream,
    )
    if args.json:
        print(json.dumps(res, ensure_ascii=False, indent=2, default=str))
    elif res.get("ok"):
        if stream and state["streamed"]:
            print()
        else:
            print(res.get("content", ""))
    else:
        print(f"error: {res.get('message') or res.get('error')}", file=sys.stderr)
    a.close()
    if res.get("ok"):
        _spawn_jobs_worker()
    return 0 if res.get("ok") else 2


def cmd_persona(args: argparse.Namespace) -> int:
    cfg = C.load_config()
    cmd = args.persona_cmd
    if cmd == "show":
        print(f"# {P.name(cfg)} — {P.path()}\n\n{P.load(cfg)}")
    elif cmd == "path":
        print(P.path())
    elif cmd == "edit":
        target = P.ensure(cfg)
        editor = os.environ.get("VISUAL") or os.environ.get("EDITOR") or "nano"
        subprocess.run([*shlex.split(editor), str(target)], check=True)
        print(f"persona saved: {target}")
    elif cmd == "set":
        target = P.set_text(cfg, " ".join(args.text))
        print(f"persona replaced: {target}")
    elif cmd == "append":
        target = P.append(cfg, " ".join(args.text))
        print(f"persona updated: {target}")
    elif cmd == "reset":
        target = P.reset(cfg)
        print(f"persona reset to managed default: {target}")
    return 0


def cmd_status(args: argparse.Namespace) -> int:
    st = SUP.status()
    print("== supervisor")
    if st:
        _print_state_line(st)
        print(f"  reason={st.get('reason')} pinned={st.get('pinned')} pid={st.get('server_pid')}")
    else:
        print("  supervisor not reachable")
    a = Assistant()
    print("== assistant")
    print(f"  llm health: {a.llm.health()}")
    print(f"  sandbox root: {a.sandbox.root} (exists={a.sandbox.root.exists()})")
    cfg = a.cfg
    print(f"  persona: {P.name(cfg)} ({a.persona_path})")
    print(f"  db: {C.DB_PATH}")
    print(f"  conversations: {a.conn.execute('SELECT COUNT(*) FROM conversations').fetchone()[0]}")
    print(f"  messages: {a.conn.execute('SELECT COUNT(*) FROM messages').fetchone()[0]}")
    print(f"  memories: {a.conn.execute('SELECT COUNT(*) FROM memories').fetchone()[0]}")
    pending_jobs = a.conn.execute("SELECT COUNT(*) FROM jobs WHERE status='pending'").fetchone()[0]
    cached_tools = a.conn.execute("SELECT COUNT(*) FROM tool_catalog WHERE enabled=1").fetchone()[0]
    print(f"  pending jobs: {pending_jobs}")
    print(f"  mcp servers configured: {len(a.mcp.servers)}")
    print(f"  MCP tools cached: {cached_tools}")
    print(f"  allowed tools: {len(a.registry.allowed_tools())} (of {len(a.registry.all_tools())} registered)")
    print(f"  thinking: chat={cfg['thinking']['chat']} tools={cfg['thinking']['tools']} effort={cfg['thinking']['tools_effort']}")
    due = a.conn.execute("SELECT COUNT(*) FROM reminders WHERE status='pending' AND due_at<=?", (time.time(),)).fetchone()[0]
    if due:
        print(f"  due reminders: {due} (run 'assistant reminders' to deliver)")
    a.close()
    return 0


def cmd_memory(args: argparse.Namespace) -> int:
    a = Assistant()
    try:
        if args.mem_cmd == "list":
            rows = a.conn.execute("SELECT * FROM memories ORDER BY updated_at DESC LIMIT ?", (args.limit,)).fetchall()
            for r in rows:
                print(f"#{r['id']} [{r['kind']}] {r['text']}  (tags={r['tags']}, imp={r['importance']}, src={r['source']})")
            print(f"{len(rows)} shown; total {a.conn.execute('SELECT COUNT(*) FROM memories').fetchone()[0]}")
        elif args.mem_cmd == "search":
            for r in M.search(a.conn, " ".join(args.query), k=args.limit):
                print(f"#{r['id']} [{r['kind']}] {r['text']} (tags={r['tags']}, imp={r['importance']})")
        elif args.mem_cmd == "add":
            text = " ".join(args.text)
            mid = M.remember(a.conn, text, kind=args.kind, tags=args.tags, importance=args.importance, source="cli", pinned=args.pin)
            print(f"stored #{mid}")
        elif args.mem_cmd == "forget":
            cur = a.conn.execute("DELETE FROM memories WHERE id=?", (args.id,))
            a.conn.commit()
            print("deleted" if cur.rowcount else "not found")
        elif args.mem_cmd == "pin":
            cur = a.conn.execute("UPDATE memories SET pinned=? WHERE id=?", (0 if args.unpin else 1, args.id))
            a.conn.commit()
            print("updated" if cur.rowcount else "not found")
    finally:
        a.close()
    return 0


def cmd_tools(args: argparse.Namespace) -> int:
    a = Assistant()
    try:
        if args.tools_cmd == "list":
            rows = a.conn.execute(
                "SELECT * FROM tool_catalog WHERE enabled=1 ORDER BY server, name"
            ).fetchall()
            for r in rows:
                print(f"{r['name']}  [{r['server']}]  {(r['description'] or '')[:110]}")
            print(f"{len(rows)} cached MCP tools")
        elif args.tools_cmd == "builtins":
            for t in a.registry.tools.values():
                flag = "allowed" if a.registry.is_allowed(t) else "BLOCKED"
                print(f"{t.name:20s} [{flag}] {t.description[:100]}")
        elif args.tools_cmd == "refresh":
            servers = args.servers or None
            print("refreshing:", ", ".join(servers) if servers else "all configured servers")
            report = a.mcp.refresh_catalog(servers=servers)
            for name, count in report["servers"].items():
                print(f"  {name}: {count} tools")
            for name, err in report["errors"].items():
                print(f"  {name}: ERROR {err}")
            a.registry.reload_mcp_catalog()
        elif args.tools_cmd == "servers":
            for name in a.mcp.server_names():
                e = a.mcp.servers[name]
                cmdtxt = " ".join(e.get("command") or []) if e.get("command") else str(e.get("url"))
                print(f"{name:24s} type={e.get('transport')} disabled={e.get('disabled')} :: {cmdtxt[:120]}")
    finally:
        a.close()
    return 0


def cmd_jobs(args: argparse.Namespace) -> int:
    a = Assistant()
    try:
        if args.jobs_cmd == "run":
            res = a.process_jobs(limit=20)
            rem = a.process_due_reminders(notify=True)
            if args.verbose or res["done"] or res["failed"] or rem:
                print(f"jobs done={res['done']} retried={res['retried']} failed={res['failed']} reminders={len(rem)}")
        elif args.jobs_cmd == "list":
            rows = a.conn.execute("SELECT id, kind, status, attempts, created_at FROM jobs ORDER BY id DESC LIMIT 20").fetchall()
            for r in rows:
                print(f"#{r['id']} {r['kind']} {r['status']} attempts={r['attempts']}")
    finally:
        a.close()
    return 0


def cmd_history(args: argparse.Namespace) -> int:
    a = Assistant()
    try:
        conv_id = D.get_or_create_conversation(a.conn, "cli")
        rows = a.conn.execute(
            "SELECT * FROM messages WHERE conversation_id=? ORDER BY id DESC LIMIT ?", (conv_id, args.limit)
        ).fetchall()
        for r in reversed(rows):
            content = (r["content"] or "").replace("\n", " ")
            extra = ""
            if r["tool_calls"]:
                try:
                    names = [x["function"]["name"] for x in json.loads(r["tool_calls"])]
                    extra = f" [calls: {', '.join(names)}]"
                except Exception:
                    pass
            print(f"#{r['id']} {r['role']}: {content[:240]}{extra}")
    finally:
        a.close()
    return 0


def cmd_reminders(args: argparse.Namespace) -> int:
    a = Assistant()
    try:
        sent = a.process_due_reminders(notify=True)
        for s in sent:
            print(f"DUE #{s['id']}: {s['text']}")
        rows = a.conn.execute("SELECT * FROM reminders WHERE status='pending' ORDER BY due_at").fetchall()
        for r in rows:
            print(f"#{r['id']} in {(r['due_at'] - time.time()) / 60:.1f} min: {r['text']}")
        if not rows and not sent:
            print("no pending reminders")
    finally:
        a.close()
    return 0


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="assistant", description="Local memory-bearing assistant CLI")
    sub = p.add_subparsers(dest="cmd", required=True)

    ch = sub.add_parser("chat", help="plain line-based interactive chat")
    ch.add_argument("--new", action="store_true", help="start a new conversation")
    ch.add_argument("--think", choices=["off", "low", "high"], default=None)
    ch.set_defaults(func=cmd_chat)

    se = sub.add_parser("send", help="send one message and print the reply")
    se.add_argument("text", nargs="+")
    se.add_argument("--new", action="store_true")
    se.add_argument("--think", choices=["off", "low", "high"], default=None)
    se.add_argument("--json", action="store_true")
    se.add_argument("--stream", dest="stream", action="store_true", default=None, help="stream reply deltas to stdout")
    se.add_argument("--no-stream", dest="stream", action="store_false")
    se.set_defaults(func=cmd_send)

    st = sub.add_parser("status", help="show supervisor, model, DB and tools status")
    st.set_defaults(func=cmd_status)

    mem = sub.add_parser("memory", help="inspect or edit memories")
    msub = mem.add_subparsers(dest="mem_cmd", required=True)
    ml = msub.add_parser("list"); ml.add_argument("--limit", type=int, default=40)
    ms = msub.add_parser("search"); ms.add_argument("query", nargs="+"); ms.add_argument("--limit", type=int, default=10)
    ma = msub.add_parser("add"); ma.add_argument("text", nargs="+"); ma.add_argument("--kind", default="fact")
    ma.add_argument("--tags", default=""); ma.add_argument("--importance", type=float, default=0.5); ma.add_argument("--pin", action="store_true")
    mf = msub.add_parser("forget"); mf.add_argument("id", type=int)
    mp = msub.add_parser("pin"); mp.add_argument("id", type=int); mp.add_argument("--unpin", action="store_true")
    mem.set_defaults(func=cmd_memory)

    tools = sub.add_parser("tools", help="inspect/refresh tools and MCP servers")
    tsub = tools.add_subparsers(dest="tools_cmd", required=True)
    tsub.add_parser("list")
    tsub.add_parser("builtins")
    tsub.add_parser("servers")
    tr = tsub.add_parser("refresh"); tr.add_argument("servers", nargs="*")
    tools.set_defaults(func=cmd_tools)

    jobs = sub.add_parser("jobs", help="background jobs")
    jsub = jobs.add_subparsers(dest="jobs_cmd", required=True)
    jr = jsub.add_parser("run"); jr.add_argument("--verbose", action="store_true")
    jsub.add_parser("list")
    jobs.set_defaults(func=cmd_jobs)

    hi = sub.add_parser("history", help="show recent messages")
    hi.add_argument("--limit", type=int, default=20)
    hi.set_defaults(func=cmd_history)

    pe = sub.add_parser("persona", help="inspect or edit the editable runtime persona")
    psub = pe.add_subparsers(dest="persona_cmd", required=True)
    psub.add_parser("show").set_defaults(func=cmd_persona)
    psub.add_parser("path").set_defaults(func=cmd_persona)
    psub.add_parser("edit").set_defaults(func=cmd_persona)
    psub.add_parser("reset").set_defaults(func=cmd_persona)
    pset = psub.add_parser("set"); pset.add_argument("text", nargs="+"); pset.set_defaults(func=cmd_persona)
    papp = psub.add_parser("append"); papp.add_argument("text", nargs="+"); papp.set_defaults(func=cmd_persona)

    rem = sub.add_parser("reminders", help="deliver due reminders and list pending")
    rem.set_defaults(func=cmd_reminders)
    return p


def main(argv: list[str] | None = None) -> int:
    if argv is None:
        argv = sys.argv[1:]
    if not argv:
        argv = ["--help"]
    args = build_parser().parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    raise SystemExit(main())
