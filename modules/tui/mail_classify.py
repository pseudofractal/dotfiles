#!/usr/bin/env python3
"""Classify local Gmail mail with Gemini Decision 2 through the Decisions API.

Reads the taxonomy JSON, classifies messages from the local Lieer maildir store
(cur/new), and appends resumable results to
``${XDG_STATE_HOME:-~/.local/state}/lieer/classify/<account>.jsonl``.

With ``--apply-tags`` it also applies the resulting classification tags (and
only those tags) to the matching notmuch messages through ``id:`` queries
scoped to the account's cur/new leaf directories, so a following Lieer
``gmi push`` propagates them to Gmail.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import email.policy
import json
import os
import random
import re
import subprocess
import sys
import threading
import time
from collections import deque
from email.parser import BytesParser
from html.parser import HTMLParser
from pathlib import Path
from urllib import error as urlerror
from urllib import parse as urlparse
from urllib import request as urlrequest

QUESTION_KEY_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
OPTION_KEY_RE = re.compile(r"^[A-Za-z0-9_-]{1,128}$")
SAFETY_CODES = {
    "safety",
    "prohibited_content",
    "blocklist",
    "image_safety",
    "content_blocked",
}
HEADER_FIELDS = (
    "From",
    "To",
    "Cc",
    "Bcc",
    "Reply-To",
    "Subject",
    "Date",
    "List-Id",
    "List-Unsubscribe",
)
MAX_BODY_CHARS = 400_000
PROGRESS_INTERVAL_SECONDS = 15.0
DEFAULT_WORKERS = 12
DEFAULT_RPM = 260
DEFAULT_TPM = 800_000
DEFAULT_CAPACITY_TIMEOUT = 1800.0


class FatalError(RuntimeError):
    """Unrecoverable configuration, authentication or API error."""


class BlockedInput(Exception):
    """The Decisions API safety filter rejected this input."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


class HTMLTextExtractor(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.parts: list[str] = []
        self.skip_depth = 0

    def handle_starttag(self, tag: str, attrs) -> None:
        if tag in ("script", "style", "head"):
            self.skip_depth += 1

    def handle_endtag(self, tag: str) -> None:
        if tag in ("script", "style", "head") and self.skip_depth:
            self.skip_depth -= 1

    def handle_data(self, data: str) -> None:
        if not self.skip_depth:
            self.parts.append(data)


def strip_html(text: str) -> str:
    parser = HTMLTextExtractor()
    try:
        parser.feed(text)
        parser.close()
    except Exception:
        pass
    return " ".join(parser.parts)


def decode_part(part) -> str:
    try:
        payload = part.get_payload(decode=True) or b""
        charset = part.get_content_charset() or "utf-8"
        return payload.decode(charset, errors="replace")
    except Exception:
        return ""


def extract_body(msg) -> str:
    plain: list[str] = []
    html: list[str] = []
    for part in msg.walk():
        if part.is_multipart():
            continue
        if (part.get_content_disposition() or "") == "attachment":
            continue
        content_type = part.get_content_type()
        if content_type == "text/plain":
            plain.append(decode_part(part))
        elif content_type == "text/html":
            html.append(strip_html(decode_part(part)))
    body = "\n".join(plain) if plain else "\n".join(html)
    body = re.sub(r"[ \t]+", " ", body)
    body = re.sub(r"\n{2,}", "\n", body)
    return body.strip()[:MAX_BODY_CHARS]


def extract_email(path: Path) -> tuple[str, str]:
    """Return (decision input text, RFC Message-ID without angle brackets)."""
    try:
        raw = path.read_bytes()
    except OSError as exc:
        raise FatalError(f"cannot read {path}: {exc}") from exc
    msg = BytesParser(policy=email.policy.default).parsebytes(raw)
    lines: list[str] = []
    for field in HEADER_FIELDS:
        value = msg.get(field)
        if value:
            value = re.sub(r"\s+", " ", str(value)).strip()
            lines.append(f"{field}: {value}")
    body = extract_body(msg)
    message_id = str(msg.get("Message-ID", "") or "").strip().strip("<>")
    text = "\n".join(lines)
    if body:
        text = f"{text}\n\n{body}" if text else body
    return text, message_id


def resolve_state_dir(override: str | None) -> Path:
    if override:
        return Path(override).expanduser()
    base = os.environ.get("XDG_STATE_HOME") or str(Path.home() / ".local" / "state")
    return Path(base) / "lieer" / "classify"


def resolve_notmuch_config() -> str:
    return os.environ.get("NOTMUCH_CONFIG") or str(
        Path.home() / ".config" / "notmuch" / "default" / "config"
    )


def resolve_api_key(api_key_file: str | None) -> str:
    if api_key_file:
        path = Path(api_key_file).expanduser()
        if path.is_file():
            value = path.read_text(encoding="utf-8").strip()
            if value:
                return value
    value = os.environ.get("GEMINI_API_KEY", "").strip()
    if not value:
        hint = f" ({api_key_file})" if api_key_file else ""
        raise FatalError(
            f"GEMINI_API_KEY is not set and no key file was readable{hint}"
        )
    if value == "REPLACE_ME":
        raise FatalError("GEMINI_API_KEY is still the REPLACE_ME placeholder")
    return value


CLOUD_HOSTS = {
    "global": "aiplatform.googleapis.com",
    "us": "aiplatform.us.rep.googleapis.com",
    "eu": "aiplatform.eu.rep.googleapis.com",
}


def validate_backend(config: dict) -> None:
    backend = config.get("backend", "ai-studio")
    if backend == "google-cloud":
        cloud = config.get("google_cloud") or {}
        project = cloud.get("project")
        location = cloud.get("location", "global")
        if not isinstance(project, str) or not project.strip():
            raise FatalError("google_cloud.project is missing from the taxonomy config")
        if location not in CLOUD_HOSTS:
            raise FatalError(
                f"google_cloud.location {location!r} is not one of {sorted(CLOUD_HOSTS)}"
            )
    elif backend == "ai-studio":
        endpoint = config.get("endpoint")
        if not isinstance(endpoint, str) or not endpoint.startswith("https://"):
            raise FatalError("taxonomy config has an invalid endpoint")
    else:
        raise FatalError(f"unknown backend {backend!r}")


def resolve_backend(config: dict, args) -> dict:
    backend = args.backend or config.get("backend", "ai-studio")
    if backend == "google-cloud":
        cloud = config.get("google_cloud") or {}
        project = args.project or cloud.get("project")
        location = args.location or cloud.get("location", "global")
        if not isinstance(project, str) or not project.strip():
            raise FatalError("google-cloud backend needs a project ID")
        if location not in CLOUD_HOSTS:
            raise FatalError(
                f"location {location!r} is not one of {sorted(CLOUD_HOSTS)}"
            )
        endpoint = (
            f"https://{CLOUD_HOSTS[location]}/v1beta1/projects/{project}/"
            f"locations/{location}/decisions"
        )
        return {
            "backend": backend,
            "endpoint": endpoint,
            "project": project,
            "location": location,
        }
    if backend == "ai-studio":
        endpoint = (
            config.get("endpoint")
            or "https://generativelanguage.googleapis.com/v1beta/decisions"
        )
        return {"backend": backend, "endpoint": endpoint}
    raise FatalError(f"unknown backend {backend!r}")


def validate_taxonomy(config: dict) -> None:
    if not isinstance(config.get("model"), str) or not config["model"]:
        raise FatalError("taxonomy config has no model")
    validate_backend(config)
    template = config.get("category_instructions_template")
    if (
        not isinstance(template, str)
        or "{tag}" not in template
        or "{description}" not in template
    ):
        raise FatalError(
            "taxonomy config needs category_instructions_template with "
            "{tag} and {description}"
        )
    flags = config.get("flags")
    if not isinstance(flags, dict):
        raise FatalError("taxonomy config has no flags map")
    for name, question in flags.items():
        if not QUESTION_KEY_RE.match(name):
            raise FatalError(f"invalid flag question key: {name!r}")
        if name.startswith("cat_"):
            raise FatalError(f"flag question key {name!r} collides with cat_ prefix")
        if question.get("type") != "noul":
            raise FatalError(f"flag {name!r} is not a noul question")
        if not question.get("instructions"):
            raise FatalError(f"flag {name!r} has no instructions")
        criteria = question.get("criteria") or {}
        if not criteria.get("true_description") or not criteria.get(
            "false_description"
        ):
            raise FatalError(f"flag {name!r} needs true/false descriptions")
    thresholds = config.get("thresholds") or {}
    for key in ("category_probability", "flag_probability"):
        value = thresholds.get(key)
        if not isinstance(value, (int, float)) or not 0 <= value <= 1:
            raise FatalError(f"threshold {key!r} must be between 0 and 1")
    related_groups = config.get("related_groups") or {}
    if not isinstance(related_groups, dict):
        raise FatalError("taxonomy config related_groups must be a map")
    for group_name, group in related_groups.items():
        if not QUESTION_KEY_RE.match(group_name):
            raise FatalError(f"invalid related group name {group_name!r}")
        members = group.get("categories")
        if (
            not isinstance(members, list)
            or not members
            or not all(isinstance(tag, str) for tag in members)
            or len(set(members)) != len(members)
        ):
            raise FatalError(
                f"related group {group_name!r} needs unique category names"
            )
        for key in ("sum_threshold", "member_floor"):
            value = group.get(key)
            if not isinstance(value, (int, float)) or not 0 <= value <= 1:
                raise FatalError(
                    f"related group {group_name!r} {key!r} must be between 0 and 1"
                )
        max_members = group.get("max_members")
        if not isinstance(max_members, int) or not 1 <= max_members <= len(members):
            raise FatalError(
                f"related group {group_name!r} max_members must be 1..{len(members)}"
            )
    accounts = config.get("accounts")
    if not isinstance(accounts, dict):
        raise FatalError("taxonomy config has no accounts map")
    for account, settings in accounts.items():
        categories = settings.get("categories")
        if not isinstance(categories, dict) or not categories:
            raise FatalError(f"account {account!r} has no categories")
        if len(categories) + len(flags) > 1000:
            raise FatalError(f"account {account!r} exceeds the 1000-question limit")
        for tag, description in categories.items():
            if not OPTION_KEY_RE.match(tag):
                raise FatalError(
                    f"account {account!r} has invalid category key {tag!r}"
                )
            if not QUESTION_KEY_RE.match(f"cat_{tag}"):
                raise FatalError(
                    f"account {account!r} category {tag!r} makes an invalid question key"
                )
            if not isinstance(description, str) or not description.strip():
                raise FatalError(
                    f"account {account!r} category {tag!r} has no criteria"
                )


def match_categories(
    config: dict, category_probabilities: dict[str, float]
) -> list[tuple[str, float]]:
    threshold = config["thresholds"]["category_probability"]
    matched = {
        tag
        for tag, probability in category_probabilities.items()
        if probability >= threshold
    }
    for group in (config.get("related_groups") or {}).values():
        members = [tag for tag in group["categories"] if tag in category_probabilities]
        if not members:
            continue
        combined = sum(category_probabilities[tag] for tag in members)
        if combined < group["sum_threshold"]:
            continue
        ordered = sorted(members, key=lambda tag: (-category_probabilities[tag], tag))
        matched.add(ordered[0])
        for tag in ordered[1 : group["max_members"]]:
            if category_probabilities[tag] >= group["member_floor"]:
                matched.add(tag)
    return sorted(
        ((tag, category_probabilities[tag]) for tag in matched),
        key=lambda item: (-item[1], item[0]),
    )


def taxonomy_tags(config: dict, account: str) -> list[str]:
    categories = config["accounts"][account]["categories"]
    return list(categories) + list(config["flags"])


def build_questions(config: dict, account: str) -> dict:
    template = config["category_instructions_template"]
    questions = {
        f"cat_{tag}": {
            "type": "noul",
            "instructions": template.format(tag=tag, description=description),
        }
        for tag, description in config["accounts"][account]["categories"].items()
    }
    questions.update(config["flags"])
    return questions


def question_token_estimate(config: dict, account: str) -> int:
    questions = build_questions(config, account)
    payload = {"model": config["model"], "input": "<EMAIL>", "questions": questions}
    # Rough proxy; the real token count comes back in the API usage block.
    return len(json.dumps(payload, ensure_ascii=False)) // 4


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
            previous = messages.get(gid)
            if previous is None or str(path) < str(previous):
                messages[gid] = path
    return messages


def load_processed(path: Path, version: int) -> dict[str, dict]:
    processed: dict[str, dict] = {}
    if not path.exists():
        return processed
    with path.open("r", encoding="utf-8") as handle:
        for line_number, line in enumerate(handle, 1):
            line = line.strip()
            if not line:
                continue
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                print(
                    f"mail-classify: ignoring malformed line {line_number} in {path}",
                    file=sys.stderr,
                )
                continue
            if record.get("taxonomy_version") != version:
                continue
            gid = record.get("gid")
            if gid:
                processed[gid] = record
    return processed


class SlidingWindowLimiter:
    """Smooths requests to at most rpm/min and limits input tokens per minute."""

    def __init__(self, rpm: int, tpm: int):
        self.rpm = max(rpm, 1)
        self.tpm = tpm
        self.min_interval = 60.0 / self.rpm
        self.next_slot = 0.0
        self.lock = threading.Lock()
        self.window: deque[list[float | int]] = deque()

    def acquire(self, estimated_tokens: int) -> list[float | int]:
        while True:
            wait_for = 0.0
            with self.lock:
                now = time.monotonic()
                while self.window and now - self.window[0][0] >= 60:
                    self.window.popleft()
                if len(self.window) >= self.rpm and self.window:
                    wait_for = max(wait_for, self.window[0][0] + 60 - now)
                tokens_in_window = sum(event[1] for event in self.window)
                if tokens_in_window + estimated_tokens > self.tpm and self.window:
                    excess = tokens_in_window + estimated_tokens - self.tpm
                    accumulated = 0
                    for event in self.window:
                        accumulated += event[1]
                        if accumulated >= excess:
                            wait_for = max(wait_for, event[0] + 60 - now)
                            break
                if now < self.next_slot:
                    wait_for = max(wait_for, self.next_slot - now)
                if wait_for <= 0:
                    scheduled = max(now, self.next_slot)
                    self.next_slot = scheduled + self.min_interval
                    event: list[float | int] = [scheduled, estimated_tokens]
                    self.window.append(event)
                    return event
            time.sleep(min(max(wait_for, 0.01), 1.0))

    def update_tokens(self, event: list[float | int], tokens: int) -> None:
        with self.lock:
            event[1] = max(0, tokens)


class CapacityGate:
    """Global 429/capacity cooldown so all workers back off together."""

    def __init__(self, initial_delay: float = 4.0, max_delay: float = 120.0):
        self.initial_delay = initial_delay
        self.max_delay = max_delay
        self.current_delay = initial_delay
        self.pause_until = 0.0
        self.last_decay = 0.0
        self.lock = threading.Lock()
        self.pauses = 0

    def wait(self) -> None:
        while True:
            with self.lock:
                remaining = self.pause_until - time.monotonic()
            if remaining <= 0:
                return
            time.sleep(min(remaining, 1.0))

    def note_rate_limit(self, retry_after: str | None) -> None:
        now = time.monotonic()
        with self.lock:
            if now < self.pause_until:
                return
            delay = 0.0
            if retry_after:
                try:
                    delay = float(retry_after)
                except ValueError:
                    delay = 0.0
            if delay <= 0:
                delay = self.current_delay
            delay = min(max(delay, 1.0), self.max_delay)
            self.current_delay = min(self.current_delay * 2, self.max_delay)
            self.pause_until = now + delay
            self.pauses += 1
            print(
                f"mail-classify: Gemini API 429/capacity contention; pausing all "
                f"workers for {delay:.0f}s",
                file=sys.stderr,
            )

    def note_success(self) -> None:
        now = time.monotonic()
        with self.lock:
            if now >= self.pause_until and now - self.last_decay >= 30.0:
                self.current_delay = max(self.initial_delay, self.current_delay * 0.85)
                self.last_decay = now


class AiStudioAuth:
    def __init__(self, api_key: str):
        self.api_key = api_key

    def headers(self) -> dict:
        return {"x-goog-api-key": self.api_key}


class GoogleCloudAuth:
    def __init__(self, project: str, adc_file: str | None):
        self.project = project
        self.lock = threading.Lock()
        try:
            import google.auth
            from google.auth.transport.requests import Request
            from google.oauth2 import service_account
        except ImportError as exc:
            raise FatalError(
                "google-auth is required for the google-cloud backend"
            ) from exc
        if adc_file:
            os.environ["GOOGLE_APPLICATION_CREDENTIALS"] = str(
                Path(adc_file).expanduser()
            )
        try:
            credentials, detected_project = google.auth.default(
                scopes=["https://www.googleapis.com/auth/cloud-platform"]
            )
        except Exception as exc:
            raise FatalError(
                "Google Cloud ADC is unavailable: "
                f"{exc}. Run 'gcloud auth application-default login' or point "
                "GOOGLE_APPLICATION_CREDENTIALS / --adc-file at a service-account "
                "JSON key."
            ) from exc
        self.credentials = credentials
        self.detected_project = detected_project
        self.refresh_request_cls = Request
        self.is_service_account = isinstance(credentials, service_account.Credentials)

    def headers(self) -> dict:
        with self.lock:
            try:
                if self.credentials.expired or not self.credentials.token:
                    self.credentials.refresh(self.refresh_request_cls())
            except Exception as exc:
                raise FatalError(
                    f"failed to refresh Google Cloud ADC token: {exc}"
                ) from exc
            token = self.credentials.token
        headers = {"Authorization": f"Bearer {token}"}
        if not self.is_service_account:
            headers["X-Goog-User-Project"] = self.project
        return headers


class DecisionsClient:
    def __init__(
        self,
        config: dict,
        backend: dict,
        auth,
        limiter: SlidingWindowLimiter,
        capacity_gate: CapacityGate,
        capacity_timeout: float,
    ):
        self.config = config
        self.endpoint = backend["endpoint"]
        self.backend_name = backend["backend"]
        self.auth = auth
        self.limiter = limiter
        self.capacity_gate = capacity_gate
        self.capacity_timeout = capacity_timeout
        self.model = config["model"]

    def classify(
        self,
        account: str,
        email_text: str,
        questions: dict,
        thresholds: dict,
        taxonomy_version: int,
    ) -> dict:
        payload = {
            "model": self.model,
            "input": email_text,
            "questions": questions,
        }
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        estimated_tokens = (
            question_token_estimate(self.config, account) + len(email_text) // 4 + 64
        )
        parsed, usage_tokens = self._request_with_retries(body, estimated_tokens)
        feedback = parsed.get("prompt_feedback") or {}
        block_reason = feedback.get("block_reason")
        if block_reason and str(block_reason).upper() != "BLOCK_REASON_UNSPECIFIED":
            raise BlockedInput(
                str(block_reason).lower(),
                str(
                    feedback.get("block_reason_message")
                    or f"input blocked: {block_reason}"
                ),
            )
        return self._record(parsed, usage_tokens, thresholds, taxonomy_version, account)

    @staticmethod
    def _is_capacity_error(
        exc: urlerror.HTTPError, error_status: str, error_body: str, message: str
    ) -> bool:
        lower_message = message.lower()
        if exc.code == 429:
            return True
        if exc.code == 503:
            return True
        if exc.code == 403:
            return (
                error_status == "RESOURCE_EXHAUSTED"
                or "ratelimitexceeded" in error_body.lower()
                or "rate limit" in lower_message
                or "quota exceeded" in lower_message
            )
        return False

    def _request_with_retries(self, body: bytes, estimated_tokens: int):
        max_transient_attempts = 8
        transient_attempt = 0
        capacity_started = time.monotonic()
        last_error = "unknown error"
        while True:
            self.capacity_gate.wait()
            event = self.limiter.acquire(estimated_tokens)
            headers = {"Content-Type": "application/json", **self.auth.headers()}
            request = urlrequest.Request(
                self.endpoint,
                data=body,
                headers=headers,
                method="POST",
            )
            try:
                with urlrequest.urlopen(request, timeout=180) as response:
                    raw = response.read().decode("utf-8")
                parsed = json.loads(raw)
                usage_tokens = int(
                    (parsed.get("usage") or {}).get("total_input_tokens")
                    or estimated_tokens
                )
                self.limiter.update_tokens(event, usage_tokens)
                self.capacity_gate.note_success()
                return parsed, usage_tokens
            except urlerror.HTTPError as exc:
                error_body = exc.read().decode("utf-8", errors="replace")
                error_payload = None
                try:
                    error_payload = json.loads(error_body)
                except json.JSONDecodeError:
                    pass
                error_info = (error_payload or {}).get("error") or {}
                error_code = error_info.get("code")
                error_status = error_info.get("status")
                error_message = str(error_info.get("message") or error_body[:500])
                lower_message = error_message.lower()
                if exc.code == 400 and (
                    error_code in SAFETY_CODES
                    or "safety" in lower_message
                    or "blocklist" in lower_message
                    or "content_blocked" in lower_message
                ):
                    code = error_code if isinstance(error_code, str) else "blocked"
                    raise BlockedInput(code, error_message) from exc
                if self._is_capacity_error(
                    exc, error_status or "", error_body, error_message
                ):
                    self.capacity_gate.note_rate_limit(exc.headers.get("Retry-After"))
                    if time.monotonic() - capacity_started > self.capacity_timeout:
                        raise FatalError(
                            "Gemini API capacity contention persisted for "
                            f"{self.capacity_timeout:.0f}s: HTTP {exc.code}: {error_message}"
                        ) from exc
                    self.limiter.update_tokens(event, 0)
                    continue
                retryable = exc.code in (500, 502, 504)
                if not retryable:
                    raise FatalError(
                        f"Gemini API HTTP {exc.code} ({error_status or 'error'}): "
                        f"{error_message}"
                    ) from exc
                last_error = f"HTTP {exc.code}: {error_message}"
                if transient_attempt + 1 >= max_transient_attempts:
                    raise FatalError(
                        f"Gemini API request failed after "
                        f"{max_transient_attempts} attempts: {last_error}"
                    ) from exc
                self._sleep_before_retry(
                    exc.headers.get("Retry-After"), transient_attempt
                )
                transient_attempt += 1
            except (urlerror.URLError, TimeoutError, ConnectionError) as exc:
                last_error = str(exc)
                if transient_attempt + 1 >= max_transient_attempts:
                    raise FatalError(
                        f"Gemini API request failed after "
                        f"{max_transient_attempts} attempts: {last_error}"
                    ) from exc
                self._sleep_before_retry(None, transient_attempt)
                transient_attempt += 1

    @staticmethod
    def _sleep_before_retry(retry_after: str | None, attempt: int) -> None:
        if retry_after:
            try:
                delay = float(retry_after)
            except ValueError:
                delay = 0.0
        else:
            delay = 0.0
        if delay <= 0:
            delay = min(64.0, 2.0**attempt)
        delay += random.uniform(0, 1.0)
        time.sleep(delay)

    def _record(
        self,
        parsed: dict,
        usage_tokens: int,
        thresholds: dict,
        taxonomy_version: int,
        account: str,
    ) -> dict:
        answers = parsed.get("answers") or {}
        raw_category_probabilities: dict[str, float] = {}
        category_probabilities: dict[str, float] = {}
        for tag in self.config["accounts"][account]["categories"]:
            answer = answers.get(f"cat_{tag}") or {}
            probability = float(answer.get("noul") or 0.0)
            raw_category_probabilities[tag] = probability
            category_probabilities[tag] = round(probability, 4)
        matched_categories = match_categories(self.config, raw_category_probabilities)
        applied_tags: list[str] = [tag for tag, _probability in matched_categories]
        flag_probabilities: dict[str, float] = {}
        for flag_name in self.config["flags"]:
            answer = answers.get(flag_name) or {}
            probability = float(answer.get("noul") or 0.0)
            flag_probabilities[flag_name] = round(probability, 4)
            if probability >= thresholds["flag_probability"]:
                applied_tags.append(flag_name)
        return {
            "status": "ok",
            "categories": [tag for tag, _probability in matched_categories],
            "category_probabilities": category_probabilities,
            "flag_probabilities": flag_probabilities,
            "tags": applied_tags,
            "total_input_tokens": usage_tokens,
            "model": self.model,
            "taxonomy_version": taxonomy_version,
            "timestamp": int(time.time()),
        }


def apply_notmuch_tags(
    notmuch_config: str,
    account: str,
    message_id: str,
    all_tags: list[str],
    new_tags: list[str],
) -> None:
    if not message_id:
        raise FatalError("cannot tag message without a Message-ID header")
    escaped_id = message_id.replace("\\", "\\\\").replace('"', '\\"')
    query = (
        f'(id:"{escaped_id}" and (path:{account}/mail/cur or path:{account}/mail/new))'
    )
    removals = [tag for tag in all_tags if tag not in new_tags]
    command = ["notmuch", f"--config={notmuch_config}", "tag"]
    command.extend(f"-{tag}" for tag in removals)
    command.extend(f"+{tag}" for tag in new_tags)
    command.extend(["--", query])
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        raise FatalError(
            f"notmuch tag failed for {message_id}: {result.stderr.strip() or result.stdout.strip()}"
        )


def classify_account(
    args,
    config: dict,
    account: str,
    backend: dict,
    auth,
    limiter: SlidingWindowLimiter,
    capacity_gate: CapacityGate,
) -> dict:
    version = int(config["version"])
    thresholds = config["thresholds"]
    taxonomy_version_tags = taxonomy_tags(config, account)
    questions = build_questions(config, account)
    mail_root = Path(args.mail_root).expanduser()
    state_dir = resolve_state_dir(args.state_dir)
    account_dir = state_dir
    account_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    jsonl_path = account_dir / f"{account}.jsonl"
    os.chmod(account_dir, 0o700)

    messages = scan_maildir(mail_root, account)
    processed = load_processed(jsonl_path, version)
    pending = sorted(gid for gid in messages if gid not in processed)
    if args.gids:
        wanted = set(args.gids)
        pending = [gid for gid in pending if gid in wanted]
    if args.limit is not None:
        pending = pending[: args.limit]

    summary = {
        "account": account,
        "local": len(messages),
        "already": len(processed),
        "pending_total": len([gid for gid in messages if gid not in processed]),
        "selected": len(pending),
        "classified": 0,
        "blocked": 0,
        "errors": 0,
        "tokens": 0,
        "tagged": 0,
    }
    if args.dry_run:
        sample_request = {
            "model": config["model"],
            "input": "<FULL EMAIL TEXT>",
            "questions": questions,
        }
        print(
            f"mail-classify dry-run [{account}]: local={summary['local']} "
            f"classified={summary['already']} pending={summary['pending_total']} "
            f"selected={summary['selected']} "
            f"question_tokens~{question_token_estimate(config, account)} "
            f"request_bytes~{len(json.dumps(sample_request))}",
            file=sys.stderr,
        )
        return summary
    if not pending:
        if not args.quiet:
            print(
                f"mail-classify [{account}]: nothing new ({len(messages)} local, "
                f"{len(processed)} classified)",
                file=sys.stderr,
            )
        return summary
    if auth is None:
        raise FatalError("missing API authentication")

    client = DecisionsClient(
        config,
        backend,
        auth,
        limiter,
        capacity_gate,
        args.capacity_timeout,
    )
    notmuch_config = resolve_notmuch_config()
    stop_event = threading.Event()
    start_time = time.monotonic()
    last_progress = start_time
    total_selected = len(pending)

    def close_jsonl_for_append() -> None:
        if jsonl_path.exists() and jsonl_path.stat().st_size > 0:
            with jsonl_path.open("rb") as handle:
                handle.seek(-1, os.SEEK_END)
                last_byte = handle.read(1)
            if last_byte != b"\n":
                with jsonl_path.open("a", encoding="utf-8") as handle:
                    handle.write("\n")

    close_jsonl_for_append()
    if jsonl_path.exists():
        os.chmod(jsonl_path, 0o600)

    def process_one(gid: str, path: Path) -> tuple[str, dict, str]:
        if stop_event.is_set():
            raise FatalError("aborted")
        try:
            email_text, message_id = extract_email(path)
        except Exception as exc:
            record = {
                "status": "parse_error",
                "error": str(exc)[:500],
                "tags": [],
                "model": config["model"],
                "taxonomy_version": version,
                "timestamp": int(time.time()),
            }
            record["gid"] = gid
            record["account"] = account
            return gid, record, ""
        if not email_text.strip():
            record = {
                "status": "empty",
                "error": "message has no extractable headers or body",
                "tags": [],
                "model": config["model"],
                "taxonomy_version": version,
                "timestamp": int(time.time()),
            }
            record["gid"] = gid
            record["account"] = account
            return gid, record, ""
        try:
            record = client.classify(
                account, email_text, questions, thresholds, version
            )
        except BlockedInput as blocked:
            record = {
                "status": "blocked",
                "error_code": blocked.code,
                "error": blocked.message[:500],
                "tags": [],
                "model": config["model"],
                "taxonomy_version": version,
                "timestamp": int(time.time()),
            }
        record["gid"] = gid
        record["account"] = account
        return gid, record, message_id

    with jsonl_path.open("a", encoding="utf-8") as jsonl_handle:
        executor = concurrent.futures.ThreadPoolExecutor(max_workers=args.workers)
        futures = {
            executor.submit(process_one, gid, messages[gid]): gid for gid in pending
        }
        try:
            for future in concurrent.futures.as_completed(futures):
                if stop_event.is_set():
                    break
                try:
                    _gid, record, message_id = future.result()
                except BlockedInput as exc:  # defensive; handled in process_one
                    record = {
                        "status": "blocked",
                        "error_code": exc.code,
                        "error": exc.message[:500],
                        "tags": [],
                        "model": config["model"],
                        "taxonomy_version": version,
                        "timestamp": int(time.time()),
                    }
                    _gid = futures[future]
                    message_id = ""
                except FatalError as exc:
                    stop_event.set()
                    print(f"mail-classify [{account}]: {exc}", file=sys.stderr)
                    for pending_future in futures:
                        pending_future.cancel()
                    raise
                if args.apply_tags and record.get("status") == "ok":
                    if message_id:
                        apply_notmuch_tags(
                            notmuch_config,
                            account,
                            message_id,
                            taxonomy_version_tags,
                            record.get("tags") or [],
                        )
                        summary["tagged"] += 1
                    else:
                        print(
                            f"mail-classify [{account}]: {record['gid']} has no Message-ID; "
                            "leaving local tags unchanged",
                            file=sys.stderr,
                        )
                jsonl_handle.write(
                    json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n"
                )
                jsonl_handle.flush()
                if record.get("status") == "blocked":
                    summary["blocked"] += 1
                elif record.get("status") == "ok":
                    summary["classified"] += 1
                else:
                    summary["errors"] += 1
                summary["tokens"] += int(record.get("total_input_tokens") or 0)
                now = time.monotonic()
                if not args.quiet and now - last_progress >= PROGRESS_INTERVAL_SECONDS:
                    done = (
                        summary["classified"] + summary["blocked"] + summary["errors"]
                    )
                    elapsed = max(now - start_time, 0.001)
                    rate = done / elapsed * 60
                    print(
                        f"mail-classify [{account}]: {done}/{total_selected} "
                        f"({rate:.0f}/min), tokens={summary['tokens']}",
                        file=sys.stderr,
                    )
                    last_progress = now
        except KeyboardInterrupt:
            stop_event.set()
            for pending_future in futures:
                pending_future.cancel()
            print(
                f"\nmail-classify [{account}]: interrupted; partial results saved",
                file=sys.stderr,
            )
            raise
        finally:
            executor.shutdown(
                wait=not stop_event.is_set(), cancel_futures=stop_event.is_set()
            )

    if not args.quiet:
        elapsed = time.monotonic() - start_time
        print(
            f"mail-classify [{account}]: done classified={summary['classified']} "
            f"blocked={summary['blocked']} errors={summary['errors']} "
            f"tokens={summary['tokens']} "
            f"cost≈${summary['tokens'] / 1_000_000 * 0.1:.4f} elapsed={elapsed:.1f}s",
            file=sys.stderr,
        )
    return summary


def recompute_account_tags(args, config: dict, account: str) -> int:
    state_dir = resolve_state_dir(args.state_dir)
    path = state_dir / f"{account}.jsonl"
    if not path.is_file():
        raise FatalError(f"classification file is missing: {path}")
    version = int(config["version"])
    thresholds = config["thresholds"]
    lines: list[str] = []
    changed = 0
    ok_count = 0
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        try:
            record = json.loads(line)
        except json.JSONDecodeError:
            lines.append(line)
            continue
        if (
            record.get("taxonomy_version") == version
            and record.get("status") == "ok"
            and isinstance(record.get("category_probabilities"), dict)
        ):
            probabilities = {
                tag: float(value)
                for tag, value in record["category_probabilities"].items()
                if isinstance(value, (int, float))
            }
            categories = [
                tag for tag, _probability in match_categories(config, probabilities)
            ]
            flag_probabilities = record.get("flag_probabilities") or {}
            flags = [
                name
                for name in config["flags"]
                if float(flag_probabilities.get(name, 0.0))
                >= thresholds["flag_probability"]
            ]
            tags = categories + flags
            if record.get("categories") != categories or record.get("tags") != tags:
                changed += 1
            record["categories"] = categories
            record["tags"] = tags
            ok_count += 1
        lines.append(json.dumps(record, ensure_ascii=False, separators=(",", ":")))
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text("\n".join(lines) + "\n", encoding="utf-8")
    os.chmod(temporary, 0o600)
    temporary.replace(path)
    if not args.quiet:
        print(
            f"mail-classify recompute [{account}]: records={ok_count} changed={changed}",
            file=sys.stderr,
        )
    return changed


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--account", choices=["iiser", "personal", "all"], default="all"
    )
    parser.add_argument("--config", required=True, help="path to mail-taxonomy.json")
    parser.add_argument(
        "--backend",
        choices=["ai-studio", "google-cloud"],
        help="override the taxonomy config backend",
    )
    parser.add_argument("--project", help="Google Cloud project ID for google-cloud")
    parser.add_argument(
        "--location",
        choices=["global", "us", "eu"],
        help="Google Cloud multi-region endpoint for google-cloud",
    )
    parser.add_argument(
        "--adc-file",
        help="Application Default Credentials file (or set GOOGLE_APPLICATION_CREDENTIALS)",
    )
    parser.add_argument("--api-key-file", help="file containing the Gemini API key")
    parser.add_argument("--mail-root", default="~/mails", help="Lieer mail root")
    parser.add_argument("--state-dir", help="directory for classification JSONL files")
    parser.add_argument(
        "--limit", type=int, help="classify at most this many new messages"
    )
    parser.add_argument(
        "--gids",
        nargs="+",
        help="classify only these Gmail message IDs (for verification/tests)",
    )
    parser.add_argument("--workers", type=int, default=DEFAULT_WORKERS)
    parser.add_argument("--rpm", type=int, default=DEFAULT_RPM)
    parser.add_argument("--tpm", type=int, default=DEFAULT_TPM)
    parser.add_argument(
        "--capacity-timeout",
        type=float,
        default=DEFAULT_CAPACITY_TIMEOUT,
        help="seconds to keep retrying 429/capacity contention before exiting",
    )
    parser.add_argument(
        "--apply-tags",
        action="store_true",
        help="apply classification tags to notmuch for incremental sync",
    )
    parser.add_argument(
        "--recompute-tags",
        action="store_true",
        help="recompute ledger tags from stored probabilities without API calls",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="show pending counts and request sizes without calling the API",
    )
    parser.add_argument(
        "--validate-config",
        action="store_true",
        help="validate the taxonomy JSON and exit",
    )
    parser.add_argument("--quiet", action="store_true")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv if argv is not None else sys.argv[1:])
    try:
        config = json.loads(Path(args.config).read_text(encoding="utf-8"))
        validate_taxonomy(config)
        if args.validate_config:
            backend = resolve_backend(config, args)
            print(f"backend: {backend['backend']} ({backend['endpoint']})")
            for account in config["accounts"]:
                categories = config["accounts"][account]["categories"]
                print(
                    f"{account}: categories={len(categories)} "
                    f"(tags={len(categories) - 1}) flags={len(config['flags'])} "
                    f"question_tokens~{question_token_estimate(config, account)}"
                )
            return 0
        accounts = list(config["accounts"]) if args.account == "all" else [args.account]
        if args.account != "all" and args.account not in config["accounts"]:
            raise FatalError(f"unknown account {args.account!r} in taxonomy config")
        if args.recompute_tags:
            for account in accounts:
                recompute_account_tags(args, config, account)
            return 0
        backend = resolve_backend(config, args)
        auth = None
        if not args.dry_run:
            if backend["backend"] == "google-cloud":
                auth = GoogleCloudAuth(backend["project"], args.adc_file)
            else:
                auth = AiStudioAuth(resolve_api_key(args.api_key_file))
        accounts = list(config["accounts"]) if args.account == "all" else [args.account]
        if args.account != "all" and args.account not in config["accounts"]:
            raise FatalError(f"unknown account {args.account!r} in taxonomy config")
        limiter = SlidingWindowLimiter(rpm=args.rpm, tpm=args.tpm)
        capacity_gate = CapacityGate()
        totals = {"classified": 0, "blocked": 0, "tokens": 0, "selected": 0}
        for account in accounts:
            summary = classify_account(
                args, config, account, backend, auth, limiter, capacity_gate
            )
            for key in totals:
                totals[key] += int(summary.get(key) or 0)
        if not args.quiet and not args.dry_run:
            print(
                "mail-classify total: classified={classified} blocked={blocked} "
                "tokens={tokens} cost≈${cost:.4f}".format(
                    cost=totals["tokens"] / 1_000_000 * 0.1, **totals
                ),
                file=sys.stderr,
            )
        return 0
    except FatalError as exc:
        print(f"mail-classify: {exc}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
