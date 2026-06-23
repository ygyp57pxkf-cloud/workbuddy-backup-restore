#!/usr/bin/env python3
r"""Merge an old WorkBuddy database into the current WorkBuddy database.

Examples:
  python3 scripts/merge_db.py --old-db /backup/DotWorkBuddy/workbuddy.db --current-db ~/.workbuddy/workbuddy.db --map 'C:\Users\old=C:\Users\new' --dry-run
  python3 scripts/merge_db.py --old-db /backup/DotWorkBuddy/workbuddy.db --current-db ~/.workbuddy/workbuddy.db --map '旧主机名=新主机名'

The legacy constants below still work when no CLI arguments are passed.
"""

from __future__ import annotations

import argparse
import shutil
import sqlite3
from datetime import datetime
from pathlib import Path
from typing import Any


# Legacy fallback configuration. Prefer CLI flags for repeatable migrations.
OLD_DB = Path(r"备份路径\DotWorkBuddy\workbuddy.db")
CUR_DB = Path.home() / ".workbuddy" / "workbuddy.db"
REPLACEMENTS = [
    (r"C:\Users\旧用户名", r"C:\Users\新用户名"),
    (r"c:\Users\旧用户名", r"C:\Users\新用户名"),
    (r"C:/Users/旧用户名", r"C:/Users/新用户名"),
    (r"c:/Users/旧用户名", r"C:/Users/新用户名"),
    ("旧主机名", "新主机名"),
]


def parse_mapping(values: list[str] | None) -> list[tuple[str, str]]:
    if not values:
        return REPLACEMENTS
    mappings: list[tuple[str, str]] = []
    for item in values:
        if "=" not in item:
            raise SystemExit(f"--map must be old=new, got: {item}")
        old, new = item.split("=", 1)
        if old:
            mappings.append((old, new))
    return mappings


def replace_value(value: Any, replacements: list[tuple[str, str]]) -> Any:
    if not isinstance(value, str):
        return value
    for old, new in replacements:
        value = value.replace(old, new)
    return value


def table_exists(conn: sqlite3.Connection, table: str) -> bool:
    row = conn.execute("SELECT name FROM sqlite_master WHERE type='table' AND name=?", (table,)).fetchone()
    return row is not None


def backup_db(db: Path) -> Path:
    backup_path = db.parent / f"workbuddy.db.bak_merge_{datetime.now().strftime('%Y%m%d_%H%M%S')}"
    shutil.copy2(db, backup_path)
    return backup_path


def merge_table_by_pk(
    src: sqlite3.Connection,
    dst: sqlite3.Connection,
    table: str,
    replacements: list[tuple[str, str]],
) -> tuple[int, int]:
    if not table_exists(src, table) or not table_exists(dst, table):
        return 0, 0
    src.row_factory = sqlite3.Row
    info = src.execute(f"PRAGMA table_info({table})").fetchall()
    cols = [row[1] for row in info]
    if not cols:
        return 0, 0
    pk_cols = [row[1] for row in info if row[5]]
    pk = pk_cols[0] if pk_cols else cols[0]
    existing = {row[0] for row in dst.execute(f"SELECT {pk} FROM {table}")}
    merged = 0
    skipped = 0
    placeholders = ", ".join(["?" for _ in cols])
    col_sql = ", ".join(cols)
    for row in src.execute(f"SELECT * FROM {table}"):
        data = dict(row)
        row_id = data.get(pk)
        if row_id in existing:
            skipped += 1
            continue
        new_row = {key: replace_value(value, replacements) for key, value in data.items()}
        try:
            dst.execute(f"INSERT INTO {table} ({col_sql}) VALUES ({placeholders})", [new_row[c] for c in cols])
            merged += 1
        except Exception as exc:
            print(f"WARN {table} {row_id}: {exc}")
            skipped += 1
    return merged, skipped


def merge_db(old_db: Path, current_db: Path, replacements: list[tuple[str, str]], dry_run: bool = False) -> dict[str, Any]:
    old_db = old_db.expanduser().resolve()
    current_db = current_db.expanduser().resolve()
    if not old_db.exists():
        raise SystemExit(f"Old workbuddy.db not found: {old_db}")
    if not current_db.exists():
        raise SystemExit(f"Current workbuddy.db not found: {current_db}")
    backup = None if dry_run else backup_db(current_db)

    src = sqlite3.connect(str(old_db))
    src.row_factory = sqlite3.Row
    dst = sqlite3.connect(str(current_db))
    results: dict[str, Any] = {
        "dry_run": dry_run,
        "old_db": str(old_db),
        "current_db": str(current_db),
        "backup": str(backup) if backup else "",
        "tables": {},
    }
    try:
        for table in ["sessions", "workspaces", "automations", "automation_runs", "session_usage"]:
            merged, skipped = merge_table_by_pk(src, dst, table, replacements)
            results["tables"][table] = {"merged": merged, "skipped": skipped}
        if dry_run:
            dst.rollback()
        else:
            dst.commit()
            dst.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    finally:
        src.close()
        dst.close()

    verify = sqlite3.connect(str(current_db))
    try:
        if table_exists(verify, "sessions"):
            results["sessions_total"] = verify.execute("SELECT COUNT(*) FROM sessions").fetchone()[0]
        if table_exists(verify, "workspaces"):
            results["workspaces_total"] = verify.execute("SELECT COUNT(*) FROM workspaces").fetchone()[0]
    finally:
        verify.close()
    return results


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Merge old WorkBuddy SQLite rows into current WorkBuddy")
    parser.add_argument("--old-db", default=str(OLD_DB), help="Path to source/backup workbuddy.db")
    parser.add_argument("--current-db", default=str(CUR_DB), help="Path to target/current workbuddy.db")
    parser.add_argument("--map", action="append", dest="mappings", help="String replacement in old=new form. Repeatable.")
    parser.add_argument("--dry-run", action="store_true", help="Preview merge then rollback")
    return parser


def main() -> int:
    args = build_parser().parse_args()
    replacements = parse_mapping(args.mappings)
    result = merge_db(Path(args.old_db), Path(args.current_db), replacements, args.dry_run)
    for key, value in result.items():
        print(f"{key}: {value}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
