"""File-system tools confined to one sandbox root directory."""

from __future__ import annotations

import os
import shutil
from pathlib import Path

MAX_READ_BYTES = 200_000
MAX_WRITE_BYTES = 400_000


class SandboxError(ValueError):
    pass


class Sandbox:
    def __init__(self, root: str):
        self.root = Path(root).expanduser().resolve()

    def ensure_root(self) -> Path:
        self.root.mkdir(parents=True, exist_ok=True)
        return self.root

    def resolve(self, path: str) -> Path:
        """Resolve a path strictly inside the sandbox root (no escapes via .. or symlinks)."""
        self.ensure_root()
        raw = Path(os.path.expanduser(str(path or ".")))
        candidate = raw if raw.is_absolute() else self.root / raw
        resolved = candidate.resolve(strict=False)
        try:
            resolved.relative_to(self.root)
        except ValueError as exc:
            raise SandboxError(f"path escapes sandbox: {path!r}") from exc
        return resolved

    def rel(self, p: Path) -> str:
        try:
            return str(p.relative_to(self.root)) or "."
        except ValueError:
            return str(p)

    def list_dir(self, path: str = ".", recursive: bool = False) -> dict:
        target = self.resolve(path)
        if not target.exists():
            raise SandboxError(f"not found: {path}")
        if not target.is_dir():
            raise SandboxError(f"not a directory: {path}")
        entries: list[str] = []
        iterator = target.rglob("*") if recursive else target.iterdir()
        limit = 300
        for p in sorted(iterator, key=lambda x: str(x).lower()):
            if len(entries) >= limit:
                entries.append("… (truncated)")
                break
            rel = self.rel(p)
            if p.is_dir():
                entries.append(rel + "/")
            else:
                try:
                    size = p.stat().st_size
                    entries.append(f"{rel} ({size} B)")
                except OSError:
                    entries.append(rel)
        return {"sandbox_root": str(self.root), "path": self.rel(target), "entries": entries}

    def read_file(self, path: str, max_chars: int = 12000) -> dict:
        target = self.resolve(path)
        if not target.exists() or not target.is_file():
            raise SandboxError(f"file not found: {path}")
        data = target.read_bytes()[:MAX_READ_BYTES]
        text = data.decode("utf-8", errors="replace")
        truncated = len(text) > max_chars or target.stat().st_size > MAX_READ_BYTES
        return {"path": self.rel(target), "text": text[:max_chars], "truncated": truncated}

    def write_file(self, path: str, content: str, append: bool = False) -> dict:
        target = self.resolve(path)
        if target.is_dir():
            raise SandboxError(f"path is a directory: {path}")
        encoded = content.encode("utf-8")
        if len(encoded) > MAX_WRITE_BYTES:
            raise SandboxError(f"content too large ({len(encoded)} bytes, max {MAX_WRITE_BYTES})")
        target.parent.mkdir(parents=True, exist_ok=True)
        mode = "ab" if append else "wb"
        with open(target, mode) as fh:
            fh.write(encoded)
        return {"path": self.rel(target), "bytes": len(encoded), "mode": "append" if append else "write"}

    def mkdir(self, path: str) -> dict:
        target = self.resolve(path)
        target.mkdir(parents=True, exist_ok=True)
        return {"path": self.rel(target), "created": True}

    def delete(self, path: str) -> dict:
        target = self.resolve(path)
        if target == self.root:
            raise SandboxError("refusing to delete the sandbox root")
        if not target.exists():
            raise SandboxError(f"not found: {path}")
        if target.is_dir():
            shutil.rmtree(target)
        else:
            target.unlink()
        return {"path": self.rel(target), "deleted": True}

    def move(self, src: str, dst: str) -> dict:
        source = self.resolve(src)
        dest = self.resolve(dst)
        if not source.exists():
            raise SandboxError(f"not found: {src}")
        if dest.exists():
            raise SandboxError(f"destination exists: {dst}")
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(source), str(dest))
        return {"from": self.rel(source), "to": self.rel(dest), "moved": True}

    def search(self, query: str, path: str = ".", max_hits: int = 40) -> dict:
        base = self.resolve(path)
        if not base.is_dir():
            raise SandboxError(f"not a directory: {path}")
        needle = query.lower()
        hits: list[str] = []
        for p in base.rglob("*"):
            if len(hits) >= max_hits:
                break
            if not p.is_file():
                continue
            try:
                if p.stat().st_size > 2_000_000:
                    continue
                content = p.read_text(encoding="utf-8", errors="replace")
            except OSError:
                continue
            for lineno, line in enumerate(content.splitlines(), 1):
                if needle in line.lower():
                    hits.append(f"{self.rel(p)}:{lineno}: {line.strip()[:200]}")
                    if len(hits) >= max_hits:
                        break
        return {"query": query, "hits": hits, "truncated": len(hits) >= max_hits}
