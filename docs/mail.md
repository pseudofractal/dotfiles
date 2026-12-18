# Mail

Local mail lives under `~/mails/{iiser,personal}`, synced with Gmail through Lieer and indexed by notmuch. aerc reads the notmuch database; one database covers both accounts.

## Sync

Each account has a Lieer timer firing every 5 minutes:

- `lieer-iiser.service` / `lieer-personal.service` (triggered by matching `.timer` units).
- One run is: `gmi push` (upload pending local tag edits first, usually a no-op), `gmi pull` (fetch new mail and remote label changes), `lieer-mark-synced <account>` (advance Lieer's `state.lastmod` to the current notmuch revision), `mail-classify --account <account> --apply-tags --quiet` (classify new mail into the JSONL ledger and tag notmuch), then `gmi push` (upload classifier tags and create missing Gmail labels).
- Lieer's partial pull updates local tags from remote history but does not advance `state.lastmod`; without the reset the next push re-fetches metadata for every pulled message, which is very slow under Gmail rate limits after bulk label/trash changes. Pushing first preserves any local tag edits (for example from aerc), then marking synced after the pull is safe because all local edits are already pushed. If Gmail reports a message changed since the locally recorded history point, Lieer can refuse that message's local update; a later pull may then replace the local tag state with Gmail's state. This can leave an archive or delete action unapplied remotely, or restore a label locally. Check the sync log and Gmail before retrying; do not use `gmi push -f` unless you are prepared to overwrite a concurrent remote label change.
- After any manual Gmail API bulk change (bulk trash, relabel, etc.), finish with `gmi pull` and then `lieer-mark-synced <account>` (with timers stopped or the account lock held) so the next sync doesn't trigger the slow push-reconcile path.

OAuth authorization is interactive. The client JSON is stored privately at
`~/.config/lieer/oauth-client.json`; `lieer-auth` uses it instead of Lieer's
retired built-in OAuth client. The app is External and In production
(unverified, with GitHub Pages branding), so its Gmail refresh tokens do not
carry the seven-day Testing expiry; they normally last until Google invalidates
them (account password change, revoked access, or a Workspace admin restricting
third-party access). Reauthorize both accounts with one command:

```bash
lieer-auth all --force
```

`lieer-auth all --force` starts both accounts at once on separate local
callback ports: IISER uses `8080` (falling back to `8090`) and personal Gmail
uses `8081` (falling back to `8091`). Each Google sign-in URL also includes that
mailbox's `login_hint`, so Google preselects or prefills the expected email.
Still verify the account shown by Google before approving access: the hint guides
account selection but does not lock the sign-in to that account. Google shows
the "Google hasn't verified this app" warning on the consent screen; continue
through Advanced to approve access. For a single mailbox, use
`lieer-auth iiser --force` or `lieer-auth personal --force`. The helper keeps
the token files private and waits for any sync holding that mailbox's lock
before reauthorizing it.

`~/mails` is the local Lieer store. There is no second local mail copy configured or
maintained by this setup. The former mbsync download at `~/Maildir` was discarded on
2026-11-15; messages that existed only there were not migrated. Gmail is the remote
source of truth: messages still present in Gmail can be synced again, while messages
deleted from Gmail are no longer available to resync.

## Classification

Mail is classified with Gemini Decision 2 (`gemini-decision-2`) through the Google Cloud Decisions API (project `email-classification-515815`, ADC/IAM auth, `$0.10/M` input tokens, output always free). The taxonomy and per-account criteria live in `modules/tui/mail-taxonomy.json` (v3): each category is an independent `noul` yes/no question plus the `action`, `deadline` and `urgent` flags. Multiple categories can apply to one email; categories apply when probability >= `category_probability` (0.85) and flags when >= `flag_probability` (0.7). No category above threshold leaves mail untagged in the triage queue.

`mail-classify` writes resumable per-account results to `~/.local/state/lieer/classify/<account>.jsonl` keyed by Gmail message ID; existing entries with the current taxonomy version are skipped. Safety-blocked messages are recorded with `status: blocked` and empty `tags` (two old IISER messages about a 2024 communal mail thread and a 2024 lost-earbuds dispute), so they stay untagged and are not retried. The classifier handles Cloud preview 429 capacity contention with a global cooldown (`--capacity-timeout`, default 1800s), smooth request spacing (default 12 workers, 260 RPM, 800k TPM), and retries; progress prints every 15s. `--limit N`, `--gids ...`, `--dry-run`, and `--validate-config` support testing; `--apply-tags` applies results to notmuch with `id:` queries scoped to the account's cur/new leaf dirs.

Tags sync both ways with Gmail as labels: all taxonomy categories and flags sync as normal labels; `ai-classified` stays in `ignore_tags` as a legacy local-only marker. The two blocked messages have their old labels cleared during the bulk migration and remain untagged. A bulk Gmail relabel is done once with `mail-relabel` (creates missing labels, clears taxonomy labels in 1k-ID `batchModify` batches, adds desired labels, runs `gmi pull`, and compares notmuch counts).

Mail gets classified on two paths, both using the same JSONL ledger:

- Each Lieer run calls `mail-classify --account <account> --apply-tags --quiet` after `gmi pull` and before `gmi push`, so new mail is classified and its tags pushed to Gmail.
- `email-classify-backfill.service` (every 10 minutes) does the same over all accounts; cheap enough to run unconditionally.

All gmi access for one account goes through `~/mails/<account>/.gmi.lock` (`flock -n`). If a run finds the lock taken it skips quietly and the next timer tick retries, so timer units never fail into a degraded session. Backfill also skips on battery (`ConditionACPower`) and under 4 GiB free memory.

## Query gotchas (notmuch)

These cost real debugging time; don't "simplify" them away:

- `or` must repeat the field prefix: `(from:a or from:b)`, never `from:(a or b)` (silently matches nothing).
- No stemming: `subject:ticket` misses `Tickets`; use trailing wildcards (`ticket*`) for morphology. Whole-word matching is free: `subject:fee` does not match `feedback`.
- `path:` with a `/**` wildcard is silently ignored by `notmuch tag` (tags everything globally); use exact leaf dirs: `(path:acct/mail/cur or path:acct/mail/new)`. Quoted `/**` works in `search` (aerc folders) but keep both forms identical anyway.
- `from:` matches sender names and address parts, not just domains; verify short/bare terms (`from:x.com` only matches 3 mails, enumerate `verify@x.com`-style addresses instead). `to:` covers Cc, never Bcc.

## Resource budget

Two inference servers share port 8013 (never both at once). Classification doesn't use them right now; they're kept for ad-hoc work:

- `email-classifier.service` (CPU, default): 5% CPU cap, lowest scheduling priority. Daytime mode.
- `email-classifier-gpu.service` (NVIDIA GPU): 200% CPU cap for the feed threads. Night/backlog mode. The display hangs off the integrated GPU so the NVIDIA card idles otherwise; still, switch everything off while gaming (`email-toggle off`), scheduling priority doesn't reach the GPU.

These are llama.cpp inference servers kept for ad-hoc work; mail classification now uses the Gemini Decision 2 Decisions API and does not call either model server. The CPU service runs the model without GPU layers and is capped at 5% CPU. The GPU service puts model layers on the NVIDIA GPU and allows up to 200% CPU for its feed threads. Both expose the same local endpoint on port 8013, so they must not run at the same time. `email-toggle` starts/stops them alongside mail timers anyway.

The CPU server gets `TimeoutStopSec = 5min`: a swapped-out server needs minutes to die, otherwise the stop times out and the unit fails. The CUDA build compiles once against the pinned `nixpkgs-llama` input and routine updates never rebuild it.

## email-toggle

```bash
email-toggle on      # CPU inference server (5%) + fetching (default state)
email-toggle off     # stop everything (timers, running syncs, both classifiers)
email-toggle full    # GPU inference server + kick off syncs now
email-toggle         # flip between on and off
```

`full` stops the CPU service and starts the GPU one; `on` reverses that. Run `full` overnight for the backlog, `on` again in the morning. No timer behind this; it's a manual switch.

## Querying

Used by aerc sidebar folders, `:search`, `:cf`, and the `notmuch` CLI.

- `tag:inbox`, `tag:unread`, `tag:flagged`: the standard tags.
- Account-specific tags include `tag:dev`, `tag:news`, and `tag:faculty`; see the lists above.
- `path:iiser/mail/**`, `path:personal/mail/**`: one account only.
- `and`, `or`, `not` with parentheses: `(a or b) and not c`.
- `from:`, `to:`, `subject:` match headers; `from:example.com` matches the domain.
- `date:` ranges: `date:2w..` (last two weeks), `date:2023-01-01..2023-06-01`, `date:..6m` (older than six months).
- `*` wildcards: `subject:invoice*`.
- `thread:{id}` selects a whole thread; `id:` selects one message.

```text
tag:inbox and tag:unread
tag:finance and date:6m..
path:personal/mail/** and tag:trips
(from:example.com or from:example.org) and subject:invoice*
tag:security and date:1w..
tag:spam and not tag:trash
```

CLI (`NOTMUCH_CONFIG` is already exported in interactive shells):

```bash
notmuch search --output=summary --limit=10 'tag:dev and date:1m..'
notmuch count 'tag:inbox and not tag:unread'
notmuch tag +flagged -- 'subject: boarding pass* and date:1m..'
```

## Troubleshooting

- Gmail API rate limits during bulk sync are normal. Lieer backs off, and a later timer run can resume syncing. This covers rate-limited transfers only; it does not protect messages deleted from Gmail or resolve label conflicts described above.
- A Lieer service sitting in `failed` after a rate error just needs its next timer tick (or a manual `systemctl --user start`).
- `notmuch search` needs `NOTMUCH_CONFIG`, already exported in interactive shells.
- Deletes/archives that never land remotely show up in the service log as `update: remote has changed, will not update: <gid> (add: [...] ... )`. That's the stale-history conflict from Sync above, not auth or API trouble. `gmi push -f` forces local tags through at the cost of overwriting concurrent remote edits; normal runs stay non-forced.
