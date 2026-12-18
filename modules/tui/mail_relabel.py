#!/usr/bin/env python3
"""Apply Gemini email-classification tags to Gmail in bulk and pull them locally.

Uses Gmail's ``users.messages.batchModify`` (up to 1,000 IDs per call) to:

1. clear existing classification labels from every local message;
2. add the labels from the classifier JSONL.

It then runs ``gmi pull`` (history-based partial pull) so Lieer updates notmuch
from the remote label state, and verifies local notmuch tag counts match the
classification ledger.
"""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import random
import subprocess
import sys
import time
from collections import defaultdict, deque
from pathlib import Path
from urllib import error as urlerror
from urllib import parse as urlparse
from urllib import request as urlrequest

BATCH_SIZE = 1000
BATCH_MODIFY_UNITS = 50
GMAIL_UNITS_PER_MINUTE = 5700.0
MAX_RETRIES = 8


class FatalError(RuntimeError):
    """Unrecoverable local, authentication or API error."""


class GmailBadRequest(RuntimeError):
    """HTTP 400 from Gmail, used by batchModify callers to isolate bad IDs."""


class ProgressBar:
    def __init__(self, label: str, total: int, enabled: bool = True):
        self.label = label
        self.total = max(total, 0)
        self.value = 0
        self.enabled = enabled and self.total > 0
        self.stream = sys.stderr
        self.tty = self.stream.isatty()
        self.started = time.monotonic()
        self.last_draw = 0.0
        self.last_bucket = -1
        self.finished = False

    def update(self, amount: int = 1) -> None:
        self.value = min(self.value + amount, self.total)
        if not self.enabled or self.finished:
            return
        if self.value >= self.total:
            if self.tty:
                self._draw(final=True)
            else:
                self._draw_plain()
            self.finished = True
            return
        now = time.monotonic()
        if self.tty:
            if now - self.last_draw >= 0.1:
                self._draw()
        else:
            bucket = int(self.value * 10 / self.total)
            if bucket != self.last_bucket:
                self.last_bucket = bucket
                self._draw_plain()

    def _draw(self, final: bool = False) -> None:
        fraction = self.value / self.total if self.total else 1.0
        width = 28
        filled = int(round(width * fraction))
        bar = "█" * filled + "░" * (width - filled)
        elapsed = max(time.monotonic() - self.started, 0.001)
        rate = self.value / elapsed
        remaining = (self.total - self.value) / rate if rate > 0 else 0
        eta = ""
        if remaining > 0:
            eta = f" eta {int(remaining) // 60}:{int(remaining) % 60:02d}"
        line = (
            f"\r{self.label} [{bar}] {self.value}/{self.total} "
            f"({fraction * 100:3.0f}%) {rate:.0f}/s{eta}\x1b[K"
        )
        if final:
            line += "\n"
        self.stream.write(line)
        self.stream.flush()
        self.last_draw = time.monotonic()

    def _draw_plain(self) -> None:
        fraction = self.value / self.total if self.total else 1.0
        self.stream.write(
            f"{self.label}: {self.value}/{self.total} ({fraction * 100:.0f}%)\n"
        )
        self.stream.flush()


def resolve_state_dir(override: str | None) -> Path:
    if override:
        return Path(override).expanduser()
    base = os.environ.get("XDG_STATE_HOME") or str(Path.home() / ".local" / "state")
    return Path(base) / "lieer" / "classify"


def resolve_notmuch_config() -> str:
    return os.environ.get("NOTMUCH_CONFIG") or str(
        Path.home() / ".config" / "notmuch" / "default" / "config"
    )


def taxonomy_tags(config: dict, account: str) -> list[str]:
    categories = config["accounts"][account]["categories"]
    return list(categories) + list(config["flags"])


def chunks(items: list[str], size: int):
    for start in range(0, len(items), size):
        yield items[start : start + size]


def scan_maildir(mail_root: Path, account: str) -> dict[str, Path]:
    messages: dict[str, Path] = {}
    mail_base = mail_root / account / "mail"
    for leaf in ("cur", "new"):
        directory = mail_base / leaf
        if not directory.is_dir():
            continue
        for entry in os.scandir(directory):
            if entry.name.startswith("."):
                continue
            gid = entry.name.split(":", 1)[0]
            if not gid:
                continue
            path = Path(entry.path)
            if gid not in messages or str(path) < str(messages[gid]):
                messages[gid] = path
    return messages


def load_classifications(path: Path, version: int) -> dict[str, list[str]]:
    if not path.is_file():
        raise FatalError(f"classification file is missing: {path}")
    records: dict[str, list[str]] = {}
    with path.open("r", encoding="utf-8") as handle:
        for line_number, line in enumerate(handle, 1):
            line = line.strip()
            if not line:
                continue
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                print(
                    f"mail-relabel: ignoring malformed line {line_number} in {path}",
                    file=sys.stderr,
                )
                continue
            if record.get("taxonomy_version") != version:
                continue
            gid = record.get("gid")
            if not gid:
                continue
            tags = record.get("tags")
            records[gid] = (
                [tag for tag in tags if isinstance(tag, str)]
                if isinstance(tags, list)
                else []
            )
    return records


class GmailClient:
    def __init__(self, account: str, credentials_path: Path):
        self.account = account
        try:
            credentials = json.loads(credentials_path.read_text(encoding="utf-8"))
        except OSError as exc:
            raise FatalError(
                f"cannot read Gmail credentials {credentials_path}: {exc}"
            ) from exc
        self.client_id = credentials.get("client_id")
        self.client_secret = credentials.get("client_secret")
        self.refresh_token = credentials.get("refresh_token")
        self.token_uri = (
            credentials.get("token_uri") or "https://oauth2.googleapis.com/token"
        )
        if not (self.client_id and self.client_secret and self.refresh_token):
            raise FatalError(
                f"{credentials_path} lacks OAuth fields; run lieer-auth all --force"
            )
        self.base_url = "https://gmail.googleapis.com/gmail/v1/users/me"
        self.access_token: str | None = None
        self.units_window: deque[list[float | int]] = deque()
        self.refresh_access_token()

    def refresh_access_token(self) -> None:
        data = urlparse.urlencode(
            {
                "client_id": self.client_id,
                "client_secret": self.client_secret,
                "refresh_token": self.refresh_token,
                "grant_type": "refresh_token",
            }
        ).encode("utf-8")
        request = urlrequest.Request(
            self.token_uri,
            data=data,
            headers={"Content-Type": "application/x-www-form-urlencoded"},
            method="POST",
        )
        try:
            with urlrequest.urlopen(request, timeout=60) as response:
                payload = json.loads(response.read().decode("utf-8"))
        except urlerror.HTTPError as exc:
            detail = exc.read().decode("utf-8", errors="replace")[:400]
            raise FatalError(
                f"OAuth refresh failed for {self.account} (HTTP {exc.code}): {detail}; "
                "run lieer-auth all --force"
            ) from exc
        except urlerror.URLError as exc:
            raise FatalError(f"OAuth refresh failed for {self.account}: {exc}") from exc
        access_token = payload.get("access_token")
        if not access_token:
            raise FatalError(f"OAuth refresh returned no access token: {payload}")
        self.access_token = access_token

    def _acquire_units(self, units: int) -> None:
        while True:
            now = time.monotonic()
            while self.units_window and now - self.units_window[0][0] >= 60:
                self.units_window.popleft()
            used = sum(event[1] for event in self.units_window)
            if used + units <= GMAIL_UNITS_PER_MINUTE:
                self.units_window.append([now, units])
                return
            wait_for = self.units_window[0][0] + 60 - now
            time.sleep(min(max(wait_for, 0.05), 5.0))

    def request(
        self,
        method: str,
        path: str,
        *,
        params: dict | None = None,
        body: dict | None = None,
        units: int = 1,
    ):
        url = self.base_url + path
        if params:
            url += "?" + urlparse.urlencode(params)
        data = None if body is None else json.dumps(body).encode("utf-8")
        last_error = "unknown error"
        refreshed_after_401 = False
        for attempt in range(MAX_RETRIES):
            self._acquire_units(units)
            request = urlrequest.Request(
                url,
                data=data,
                headers={
                    "Authorization": f"Bearer {self.access_token}",
                    "Content-Type": "application/json",
                },
                method=method,
            )
            try:
                with urlrequest.urlopen(request, timeout=120) as response:
                    raw = response.read()
                if not raw:
                    return None
                return json.loads(raw.decode("utf-8"))
            except urlerror.HTTPError as exc:
                raw_error = exc.read().decode("utf-8", errors="replace")
                if exc.code == 401 and not refreshed_after_401:
                    refreshed_after_401 = True
                    self.refresh_access_token()
                    continue
                if exc.code == 400:
                    raise GmailBadRequest(raw_error[:500]) from exc
                if exc.code in (429, 500, 502, 503, 504) or (
                    exc.code == 403
                    and ("rate" in raw_error.lower() or "quota" in raw_error.lower())
                ):
                    last_error = f"HTTP {exc.code}: {raw_error[:300]}"
                    delay = min(64.0, 2.0**attempt) + random.uniform(0, 1.0)
                    time.sleep(delay)
                    continue
                raise FatalError(
                    f"Gmail API {method} {path} failed with HTTP {exc.code}: {raw_error[:500]}"
                ) from exc
            except (urlerror.URLError, TimeoutError, ConnectionError) as exc:
                last_error = str(exc)
                time.sleep(min(64.0, 2.0**attempt) + random.uniform(0, 1.0))
        raise FatalError(
            f"Gmail API {method} {path} failed after retries: {last_error}"
        )

    def list_labels(self) -> list[dict]:
        payload = self.request("GET", "/labels", units=1) or {}
        return payload.get("labels") or []

    def create_label(self, name: str) -> dict:
        return self.request(
            "POST",
            "/labels",
            body={
                "name": name,
                "labelListVisibility": "labelShow",
                "messageListVisibility": "show",
            },
            units=5,
        )

    def batch_modify(
        self,
        ids: list[str],
        *,
        add_label_ids: list[str] | None = None,
        remove_label_ids: list[str] | None = None,
    ) -> None:
        body: dict = {"ids": ids}
        if add_label_ids:
            body["addLabelIds"] = add_label_ids
        if remove_label_ids:
            body["removeLabelIds"] = remove_label_ids
        self.request(
            "POST", "/messages/batchModify", body=body, units=BATCH_MODIFY_UNITS
        )


def batch_modify_safe(
    client: GmailClient,
    ids: list[str],
    *,
    add_label_ids: list[str] | None = None,
    remove_label_ids: list[str] | None = None,
) -> tuple[int, list[str]]:
    """Run batchModify; split a failing batch to isolate bad message IDs."""
    try:
        client.batch_modify(
            ids, add_label_ids=add_label_ids, remove_label_ids=remove_label_ids
        )
        return 1, []
    except GmailBadRequest as exc:
        if len(ids) == 1:
            print(
                f"mail-relabel: skipping message {ids[0]}: {exc}",
                file=sys.stderr,
            )
            return 0, ids
        middle = len(ids) // 2
        calls_left, failed_left = batch_modify_safe(
            client,
            ids[:middle],
            add_label_ids=add_label_ids,
            remove_label_ids=remove_label_ids,
        )
        calls_right, failed_right = batch_modify_safe(
            client,
            ids[middle:],
            add_label_ids=add_label_ids,
            remove_label_ids=remove_label_ids,
        )
        return calls_left + calls_right, failed_left + failed_right


def count_notmuch_tag(notmuch_config: str, account: str, tag: str) -> int:
    query = f"(path:{account}/mail/cur or path:{account}/mail/new) and tag:{tag}"
    result = subprocess.run(
        ["notmuch", f"--config={notmuch_config}", "count", query],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise FatalError(f"notmuch count failed for tag {tag}: {result.stderr.strip()}")
    try:
        return int(result.stdout.strip())
    except ValueError:
        return 0


def advance_lieer_lastmod(account: str, mail_root: Path, quiet: bool) -> None:
    """Advance Lieer's lastmod after a pull that mirrors remote label state.

    Lieer's partial pull updates notmuch tags from remote history without
    updating state.lastmod; the next push would otherwise re-fetch metadata for
    every pulled message. Only call this when there are no unpushed local edits.
    """
    state_path = mail_root / account / ".state.gmailieer.json"
    if not state_path.is_file():
        return
    notmuch_config = resolve_notmuch_config()
    result = subprocess.run(
        ["notmuch", f"--config={notmuch_config}", "count", "--lastmod", "*"],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise FatalError(f"notmuch count --lastmod failed: {result.stderr.strip()}")
    parts = result.stdout.split()
    if len(parts) < 3:
        raise FatalError(f"unexpected notmuch --lastmod output: {result.stdout!r}")
    revision = int(parts[2])
    state = json.loads(state_path.read_text(encoding="utf-8"))
    state["lastmod"] = revision
    temporary = state_path.with_name(state_path.name + ".tmp")
    temporary.write_text(json.dumps(state) + "\n", encoding="utf-8")
    os.chmod(temporary, 0o600)
    temporary.replace(state_path)
    if not quiet:
        print(
            f"mail-relabel [{account}]: advanced Lieer lastmod to {revision}",
            file=sys.stderr,
        )


def run_gmi_pull(account: str, mail_root: Path, gmi_bin: str, quiet: bool) -> None:
    env = os.environ.copy()
    env["NOTMUCH_CONFIG"] = resolve_notmuch_config()
    if not quiet:
        print(f"mail-relabel [{account}]: running gmi pull ...", file=sys.stderr)
    if quiet:
        result = subprocess.run(
            [gmi_bin, "pull"],
            cwd=str(mail_root / account),
            env=env,
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            tail = (result.stderr or result.stdout or "").strip()[-800:]
            raise FatalError(f"gmi pull failed for {account}: {tail}")
        return
    result = subprocess.run([gmi_bin, "pull"], cwd=str(mail_root / account), env=env)
    if result.returncode != 0:
        raise FatalError(
            f"gmi pull failed for {account} (exit status {result.returncode})"
        )


def migrate_account(args, config: dict, account: str) -> bool:
    version = int(config["version"])
    mail_root = Path(args.mail_root).expanduser()
    account_root = mail_root / account
    classification_path = resolve_state_dir(args.state_dir) / f"{account}.jsonl"
    taxonomy = set(taxonomy_tags(config, account))
    records = load_classifications(classification_path, version)
    local_messages = scan_maildir(mail_root, account)
    missing = sorted(gid for gid in local_messages if gid not in records)
    if missing:
        raise FatalError(
            f"{account}: {len(missing)} local messages have no classification for "
            f"taxonomy v{version}; run mail-classify --account {account} first"
        )
    targets = sorted(local_messages)
    partial = args.limit is not None
    if partial:
        targets = targets[: args.limit]
    tags_by_gid: dict[str, list[str]] = {}
    for gid in targets:
        records_tags = [tag for tag in records.get(gid, []) if tag in taxonomy]
        tags_by_gid[gid] = sorted(set(records_tags))

    lock_handle = None
    if not args.dry_run:
        lock_path = account_root / ".gmi.lock"
        lock_handle = lock_path.open("a+")
        try:
            fcntl.flock(lock_handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise FatalError(
                f"{account}: another sync holds {lock_path}; wait for it to finish"
            ) from exc

    try:
        credentials_path = account_root / ".credentials.gmailieer.json"
        client = GmailClient(account, credentials_path)
        labels = client.list_labels()
        name_to_id = {
            label["name"]: label["id"] for label in labels if label.get("name")
        }
        user_label_names = {
            label["name"]
            for label in labels
            if label.get("name") and label.get("type") == "user"
        }
        needed_tags = sorted({tag for tags in tags_by_gid.values() for tag in tags})
        missing_labels = [tag for tag in needed_tags if tag not in name_to_id]
        remove_label_ids = [
            name_to_id[tag]
            for tag in sorted(taxonomy)
            if tag in name_to_id and tag in user_label_names
        ]
        by_tag: dict[str, list[str]] = defaultdict(list)
        for gid, tags in tags_by_gid.items():
            for tag in tags:
                by_tag[tag].append(gid)
        by_tag = {tag: sorted(ids) for tag, ids in by_tag.items()}
        remove_calls = (
            (len(targets) + BATCH_SIZE - 1) // BATCH_SIZE if remove_label_ids else 0
        )
        add_calls = sum(
            (len(ids) + BATCH_SIZE - 1) // BATCH_SIZE for ids in by_tag.values()
        )
        total_calls = remove_calls + add_calls
        planned_units = total_calls * BATCH_MODIFY_UNITS + len(missing_labels) * 5
        print(
            f"mail-relabel [{account}]: local={len(local_messages)} targets={len(targets)} "
            f"taxonomy={len(taxonomy)} labels_to_clear={len(remove_label_ids)} "
            f"labels_to_create={len(missing_labels)} remove_calls={remove_calls} "
            f"add_calls={add_calls} quota_units={planned_units}",
            file=sys.stderr,
        )
        if args.dry_run:
            if missing_labels:
                print(
                    f"mail-relabel [{account}]: would create labels: "
                    + ", ".join(missing_labels),
                    file=sys.stderr,
                )
            top_tags = sorted(
                by_tag.items(), key=lambda item: (-len(item[1]), item[0])
            )[:10]
            print(
                f"mail-relabel [{account}]: top desired tags: "
                + ", ".join(f"{tag}={len(ids)}" for tag, ids in top_tags),
                file=sys.stderr,
            )
            if partial:
                print(
                    f"mail-relabel [{account}]: partial limit={args.limit}; "
                    "no changes made (dry-run)",
                    file=sys.stderr,
                )
            return False

        label_bar = ProgressBar(
            f"mail-relabel [{account}] creating labels",
            len(missing_labels),
            not args.quiet,
        )
        for tag in missing_labels:
            created = client.create_label(tag)
            name_to_id[tag] = created["id"]
            user_label_names.add(tag)
            label_bar.update()

        started = time.monotonic()
        calls_done = 0
        failed_gids: set[str] = set()
        if remove_label_ids:
            clear_bar = ProgressBar(
                f"mail-relabel [{account}] clearing labels",
                len(targets),
                not args.quiet,
            )
            for chunk in chunks(targets, BATCH_SIZE):
                calls, failed = batch_modify_safe(
                    client, chunk, remove_label_ids=remove_label_ids
                )
                calls_done += calls
                failed_gids.update(failed)
                clear_bar.update(len(chunk))
        add_total = sum(len(ids) for ids in by_tag.values())
        add_bar = ProgressBar(
            f"mail-relabel [{account}] adding labels",
            add_total,
            not args.quiet,
        )
        for tag in sorted(by_tag):
            label_id = name_to_id[tag]
            for chunk in chunks(by_tag[tag], BATCH_SIZE):
                calls, failed = batch_modify_safe(
                    client, chunk, add_label_ids=[label_id]
                )
                calls_done += calls
                failed_gids.update(failed)
                add_bar.update(len(chunk))
        elapsed = time.monotonic() - started
        print(
            f"mail-relabel [{account}]: applied {calls_done} batchModify calls "
            f"in {elapsed:.1f}s"
            + (f"; failed_ids={len(failed_gids)}" if failed_gids else ""),
            file=sys.stderr,
        )

        if not args.skip_pull:
            run_gmi_pull(account, mail_root, args.gmi_bin, args.quiet)
            advance_lieer_lastmod(account, mail_root, args.quiet)

        if not partial and not args.skip_pull:
            notmuch_config = resolve_notmuch_config()
            mismatches: list[tuple[str, int, int]] = []
            checked = 0
            for tag in sorted(by_tag):
                desired = len(by_tag[tag])
                actual = count_notmuch_tag(notmuch_config, account, tag)
                checked += 1
                if desired != actual:
                    mismatches.append((tag, desired, actual))
            if mismatches:
                details = ", ".join(
                    f"{tag}: desired={desired} actual={actual}"
                    for tag, desired, actual in mismatches
                )
                print(
                    f"mail-relabel [{account}]: warning: {len(mismatches)} of "
                    f"{checked} tag counts differ after gmi pull ({details}); "
                    "unindexed local files or duplicate Message-IDs can cause small diffs",
                    file=sys.stderr,
                )
            else:
                print(
                    f"mail-relabel [{account}]: verified {checked} tag counts "
                    f"against notmuch",
                    file=sys.stderr,
                )
        elif partial:
            print(
                f"mail-relabel [{account}]: partial limit={args.limit}; "
                "rerun without --limit to finish",
                file=sys.stderr,
            )
        return True
    finally:
        if lock_handle is not None:
            fcntl.flock(lock_handle, fcntl.LOCK_UN)
            lock_handle.close()


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--account", choices=["iiser", "personal", "all"], default="all"
    )
    parser.add_argument("--config", required=True, help="path to mail-taxonomy.json")
    parser.add_argument("--mail-root", default="~/mails", help="Lieer mail root")
    parser.add_argument("--state-dir", help="directory with classification JSONL files")
    parser.add_argument(
        "--gmi", dest="gmi_bin", default=os.environ.get("GMI_BIN", "gmi")
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="show planned work without modifying Gmail",
    )
    parser.add_argument(
        "--limit",
        type=int,
        help="only modify the first N messages (testing; leaves the rest for a full rerun)",
    )
    parser.add_argument(
        "--skip-pull", action="store_true", help="skip gmi pull and verification"
    )
    parser.add_argument("--quiet", action="store_true")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv if argv is not None else sys.argv[1:])
    try:
        config = json.loads(Path(args.config).read_text(encoding="utf-8"))
        for account, settings in config["accounts"].items():
            if (
                not isinstance(settings.get("categories"), dict)
                or not settings["categories"]
            ):
                raise FatalError(f"invalid taxonomy config for account {account!r}")
        accounts = list(config["accounts"]) if args.account == "all" else [args.account]
        if args.account != "all" and args.account not in config["accounts"]:
            raise FatalError(f"unknown account {args.account!r} in taxonomy config")
        for account in accounts:
            migrate_account(args, config, account)
        return 0
    except FatalError as exc:
        print(f"mail-relabel: {exc}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
