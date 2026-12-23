"""OpenAI-compatible client for the local llama-server (blocking + SSE streaming)."""

from __future__ import annotations

import json
from typing import Callable

import requests


class LLMError(RuntimeError):
    pass


class LlamaClient:
    def __init__(self, base_url: str, timeout_s: float = 240.0):
        self.base_url = base_url.rstrip("/")
        self.timeout_s = timeout_s

    def health(self) -> bool:
        try:
            r = requests.get(f"{self.base_url}/health", timeout=3)
            return r.status_code == 200
        except Exception:
            return False

    def chat(
        self,
        messages: list[dict],
        *,
        tools: list[dict] | None = None,
        temperature: float = 0.3,
        max_tokens: int = 1536,
        enable_thinking: bool = False,
        reasoning_effort: str | None = None,
        timeout_s: float | None = None,
        stream: bool = False,
        on_delta: Callable[[str, str], None] | None = None,
    ) -> dict:
        payload: dict = {
            "model": "local-assistant",
            "messages": messages,
            "temperature": temperature,
            "max_tokens": max_tokens,
            "stream": bool(stream),
        }
        if tools:
            payload["tools"] = tools
            payload["tool_choice"] = "auto"
        kwargs: dict = {"enable_thinking": bool(enable_thinking)}
        if enable_thinking and reasoning_effort in ("low", "high"):
            kwargs["reasoning_effort"] = reasoning_effort
        payload["chat_template_kwargs"] = kwargs

        if not stream:
            try:
                r = requests.post(
                    f"{self.base_url}/v1/chat/completions",
                    json=payload,
                    timeout=timeout_s or self.timeout_s,
                )
            except requests.RequestException as exc:
                raise LLMError(f"llama-server unreachable: {exc}") from exc
            if r.status_code != 200:
                raise LLMError(f"llama-server HTTP {r.status_code}: {r.text[:400]}")
            try:
                data = r.json()
            except ValueError as exc:
                raise LLMError(f"invalid JSON from llama-server: {exc}") from exc
            if "choices" not in data:
                raise LLMError(f"unexpected llama-server response: {str(data)[:400]}")
            choice = data["choices"][0]
            msg = choice.get("message") or {}
            return {
                "content": msg.get("content") or "",
                "reasoning": msg.get("reasoning_content") or "",
                "tool_calls": msg.get("tool_calls") or [],
                "finish_reason": choice.get("finish_reason"),
                "usage": data.get("usage") or {},
                "timings": data.get("timings") or {},
            }

        # ---- SSE streaming ----
        try:
            r = requests.post(
                f"{self.base_url}/v1/chat/completions",
                json=payload,
                timeout=timeout_s or self.timeout_s,
                stream=True,
            )
        except requests.RequestException as exc:
            raise LLMError(f"llama-server unreachable: {exc}") from exc
        if r.status_code != 200:
            raise LLMError(f"llama-server HTTP {r.status_code}: {r.text[:400]}")

        content_parts: list[str] = []
        reasoning_parts: list[str] = []
        tool_calls_acc: dict[int, dict] = {}
        finish_reason = None
        usage: dict = {}
        timings: dict = {}
        try:
            for raw_bytes in r.iter_lines(decode_unicode=False):
                if not raw_bytes:
                    continue
                # llama-server may omit charset from Content-Type; force UTF-8
                # so non-ASCII tokens (em dashes, accents) do not turn into mojibake.
                line = raw_bytes.decode("utf-8", errors="replace").strip()
                if not line.startswith("data:"):
                    continue
                data_str = line[5:].strip()
                if data_str == "[DONE]":
                    break
                try:
                    chunk = json.loads(data_str)
                except ValueError:
                    continue
                if chunk.get("usage"):
                    usage = chunk["usage"]
                if chunk.get("timings"):
                    timings = chunk["timings"]
                choices = chunk.get("choices") or []
                if not choices:
                    continue
                choice = choices[0]
                if choice.get("finish_reason"):
                    finish_reason = choice["finish_reason"]
                delta = choice.get("delta") or {}
                rc = delta.get("reasoning_content") or delta.get("reasoning") or ""
                if rc:
                    reasoning_parts.append(rc)
                    if on_delta:
                        try:
                            on_delta("reasoning", rc)
                        except Exception:
                            pass
                piece = delta.get("content") or ""
                if piece:
                    content_parts.append(piece)
                    if on_delta:
                        try:
                            on_delta("content", piece)
                        except Exception:
                            pass
                for tc in delta.get("tool_calls") or []:
                    idx = int(tc.get("index", 0))
                    acc = tool_calls_acc.setdefault(
                        idx,
                        {"id": "", "type": "function", "function": {"name": "", "arguments": ""}},
                    )
                    if tc.get("id"):
                        acc["id"] = tc["id"]
                    fn = tc.get("function") or {}
                    name = fn.get("name")
                    if name:
                        current = acc["function"]["name"]
                        if not current:
                            acc["function"]["name"] = name
                        elif name != current and not current.endswith(name):
                            acc["function"]["name"] = current + name
                    if fn.get("arguments"):
                        acc["function"]["arguments"] += fn["arguments"]
        finally:
            r.close()

        tool_calls = [tool_calls_acc[i] for i in sorted(tool_calls_acc)]
        for i, tc in enumerate(tool_calls):
            if not tc.get("id"):
                tc["id"] = f"call_stream_{i}"
            tc["function"]["arguments"] = tc["function"]["arguments"] or "{}"
        return {
            "content": "".join(content_parts),
            "reasoning": "".join(reasoning_parts),
            "tool_calls": tool_calls,
            "finish_reason": finish_reason,
            "usage": usage,
            "timings": timings,
        }
