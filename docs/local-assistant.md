# Local assistant (Spark-X2.6-1.7B abliterated)

A private, always-on local assistant around an abliterated 1.7B model with a
VRAM-aware supervisor and a CLI harness (memory, web search, sandbox files,
MCP tools). Wired in `modules/core/local-assistant.nix` and
`modules/core/local-assistant/`.

## Services and commands

```bash
llm status                  # supervisor state, VRAM use, context size
llm up | llm down           # resume after pause / pause and stay off
llm pin full|lean|cpu|off   # manual override (disables auto policy)
llm auto                    # automatic GPU-pressure policy

assistant                   # shows CLI help (the desktop panel is the main UI)
assistant chat              # plain line-based fallback
assistant send "..."        # one-shot; --stream prints deltas live
assistant status            # supervisor + model + DB + tools
assistant memory list|search|add|forget|pin
assistant tools list|builtins|servers|refresh
assistant history | jobs run | reminders
assistant persona show|path|edit|set|append|reset   # editable runtime persona
```

## Backup to Google Drive

- The existing `dotfiles.backup` rclone module backs up the assistant as
  `gdrive:backups/assistant` four times a day (00:30, 06:30, 12:30, 18:30).
- Before each sync, `assistant-backup-snapshot` writes a consistent snapshot
  into `~/.local/state/local-assistant/backup/`:
  - `assistant.db` — SQLite online-backup copy of memories, conversations,
    summaries, jobs, and settings (safe under WAL).
  - `assistant.toml` — the Nix-managed base config/persona.
  - `persona.md` — the editable runtime persona (plus optional `persona.txt` /
    `persona.toml` if used later).
- Manual backup: `backup-assistant` (fish) or
  `systemctl --user start rclone-backup-assistant.service`.
- Restore: `rclone copy gdrive:backups/assistant ~/assistant-restore`, then
  copy `assistant.db` to `~/.local/state/local-assistant/assistant.db` while
  no assistant process is writing. Restore `persona.md` to
  `~/.local/state/local-assistant/persona.md` to recover persona edits.
- The timer must be enabled once per machine because
  `systemd.user.startServices = false` in the host config:
  `systemctl --user enable --now rclone-backup-assistant.timer`.

## Personality and streaming

- Base persona lives in `[persona]` of `assistantConfig` in
  `modules/core/local-assistant.nix` (`name = "Julia"`, `prompt = """…"""`).
  It seeds the editable runtime file `~/.local/state/local-assistant/persona.md`
  on first run and `assistant persona reset` restores it from that Nix default.
- Edit the runtime persona live via `assistant persona edit` (uses
  `$EDITOR`), `assistant persona set|append|reset`, or directly editing
  `persona.md`. The assistant can
  also update itself through the allowlisted `update_persona` tool. The file
  is included in Google Drive backups.
- The operational rules are appended separately in `context.py`, after the
  persona prompt.
- Replies stream token-by-token via SSE in the `pseudofractal/julia` desktop
  panel through the local OpenAI-compatible bridge, plain `chat` (when attached
  to a TTY), and `assistant send --stream`.
- `pseudofractal/julia` is a minimal, from-scratch local Noctalia plugin:
  full-output panel, clean bubbles, big type with an in-panel text-size slider
  (`Aa` button, persisted in plugin data), an opt-in **Stats & memory** drawer
  (info button or Ctrl+I: supervisor/context/VRAM metrics, memory list with
  per-item forget), live bar orb, `Mod+Shift+A` shortcut. Terminal TUI/aichat
  support was removed; the desktop panel is the main UI.
  It calls `assistant-api` on `127.0.0.1:8081` (model `julia`), which keeps
  persona/memory/tools/supervisor in this harness.

## HTTP bridge for reuse UIs

- `assistant-api.service` runs a small OpenAI-compatible HTTP server on
  `127.0.0.1:8081` (`GET /v1/models`, `POST /v1/chat/completions`, streaming
  SSE). `assistant-api` maps each client request to the harness's `respond`
  loop, stores turns in the `api` conversation channel, and uses the editable
  persona, memory, tools and supervisor. `assistant-jobs.timer` processes
  memory extraction and reminders every minute.
- The `pseudofractal/julia` panel shares the newest `api` conversation in
  SQLite with any other OpenAI-compatible client, so Julia's background
  context survives computer reboots and Noctalia restarts. Send `/new` (or
  Ctrl+N in the panel) to start a fresh conversation. Long conversations
  auto-compact: once >10 messages exceed 65% of the input token budget, older
  turns are summarized into `summaries` (SQLite) and the most recent 6 turns
  are kept.
- Noctalia's local `pseudofractal/julia` plugin is written from scratch:
  - `panel.luau`: minimal full-output (`fill` x `fill`) chat surface with
    orb header, status, message bubbles, streaming indicator, error/retry,
    composer, and a toggleable `Aa` typography bar with a font-size slider
    (12–28 px, persisted).
  - `service.luau`: background stream owner talking to `assistant-api`
    (`/ui/state`, `/ui/new`, `/v1/chat/completions` SSE); keeps the reply
    streaming even if the panel closes and publishes state for widget/panel.
    New conversation: Ctrl+N or `/new`.
  - `widget.luau`: compact pulsing Julia orb in the bar; click opens the panel.
  - The plugin stores no chat state itself; the bridge/SQLite `api`
    conversation is the single persistent source of truth across restarts.

## How it works

- `llm-supervisor.service` (systemd user) owns `llama-server` on
  `127.0.0.1:8080` and watches `nvidia-smi` every 2 s. It steps down
  `FULL` (32K ctx, ~1.7 GiB VRAM) -> `LEAN` (16K, 12/28 GPU layers) -> `CPU`
  (0 VRAM) -> `OFF` when other work uses VRAM, notifies on pause, and steps
  back up after 180 s idle. `OFF` requires `llm up`.
- Model: Peymandc Spark-X2.6-1.7B-Uncensored (Heretic 2.1 ARA, Q4_K_M),
  fetched into the Nix store. `llama.cpp` b13638 CUDA 12.8 release binaries
  are fetched the same way (the CUDA 13.5 build lacks fast MMQ kernels on the
  GTX 1650 / Turing).
- Harness: SQLite + FTS5 memory with automatic post-turn extraction, rolling
  context summaries, free Bing web search + fetch (24 h cache), sandboxed
  file tools (`~/assistant-sandbox`, configurable in
  `~/.config/local-assistant/assistant.toml`), and a lazy stdio MCP client
  reading the existing `~/.config/mcp/mcp.json`.
- Tool access is allowlisted in `~/.config/local-assistant/assistant.toml`
  (`policy.allowed_tools`); MCP entries use `mcp:<server>` or globs.
- Chat turns use thinking off; tool-ish turns use reasoning effort `low`.
- Runtime data lives in `~/.local/state/local-assistant/` (`assistant.db`,
  `run/supervisor.sock`, `logs/`). Conversation memory survives state changes
  and restarts because every message is stored in SQLite.

## Rebuild / first-time setup

After changing the module, run from `~/dotfiles`:

```bash
rebuild
systemctl --user daemon-reload
systemctl --user restart llm-supervisor.service
```

`systemd.user.startServices` is false in this repo, so the unit is installed
but not automatically (re)started by a switch. On first run, populate the MCP
catalog from the existing config:

```bash
assistant tools refresh
```

The sandbox directory defaults to `~/assistant-sandbox` and is created on
first file operation. Free web search uses Bing (no API key); to use another
provider later, edit `web.py` or add a key-based provider.
