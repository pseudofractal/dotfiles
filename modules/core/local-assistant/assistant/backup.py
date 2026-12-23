"""Create a consistent local snapshot of assistant memories and persona for backup."""

from __future__ import annotations

import os
import shutil
import sqlite3
from pathlib import Path

from . import config as C

PERSONA_FILES = ("persona.md", "persona.txt", "persona.toml")


def snapshot(state_dir: Path | None = None, config_path: Path | None = None, dest_dir: Path | None = None) -> list[str]:
    """Snapshot the SQLite database and persona files into ``dest_dir``.

    The SQLite online backup API produces a consistent copy even while the
    assistant is writing in WAL mode. Snapshot files are written atomically so
    an interrupted run never leaves a half-written file for rclone to upload.
    """
    state_dir = state_dir or C.STATE_DIR
    config_path = config_path or C.CONFIG_PATH
    dest_dir = dest_dir or (state_dir / "backup")
    dest_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(dest_dir, 0o700)
    written: list[str] = []

    db_src = state_dir / "assistant.db"
    if db_src.exists():
        db_dst = dest_dir / "assistant.db"
        tmp = dest_dir / ".assistant.db.tmp"
        tmp.unlink(missing_ok=True)
        for suffix in ("-wal", "-shm"):
            Path(str(tmp) + suffix).unlink(missing_ok=True)
        src = sqlite3.connect(f"file:{db_src}?mode=ro", uri=True, timeout=30)
        dst = sqlite3.connect(tmp)
        try:
            src.backup(dst)
        finally:
            dst.close()
            src.close()
        os.chmod(tmp, 0o600)
        os.replace(tmp, db_dst)
        written.append(str(db_dst))

    if config_path.exists():
        cfg_dst = dest_dir / "assistant.toml"
        tmp = dest_dir / ".assistant.toml.tmp"
        tmp.write_text(config_path.read_text(encoding="utf-8"), encoding="utf-8")
        os.chmod(tmp, 0o600)
        os.replace(tmp, cfg_dst)
        written.append(str(cfg_dst))

    # Future editable persona layers live next to the DB; include them if present.
    for name in PERSONA_FILES:
        src = state_dir / name
        if not src.exists():
            continue
        dst = dest_dir / name
        tmp = dest_dir / f".{name}.tmp"
        shutil.copy2(src, tmp)
        os.chmod(tmp, 0o600)
        os.replace(tmp, dst)
        written.append(str(dst))

    return written


def main() -> int:
    for path in snapshot():
        print(f"snapshotted {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
