#!/usr/bin/env python3
"""Fix WorkBuddy session ownership and display fields after account migration.

Examples:
  python3 scripts/fix_sessions.py --old-user-id OLD --new-user-id NEW --db ~/.workbuddy/workbuddy.db --dry-run
  python3 scripts/fix_sessions.py --old-user-id OLD --new-user-id NEW --db ~/.workbuddy/workbuddy.db

The legacy constants below still work when no CLI arguments are passed.
"""

from __future__ import annotations

import argparse
import shutil
import sqlite3
from datetime import datetime
from pathlib import Path


# Legacy fallback configuration. Prefer CLI flags for repeatable migrations.
OLD_UID = "旧用户UUID请替换"
NEW_UID = "新用户UUID请替换"
DB = Path.home() / ".workbuddy" / "workbuddy.db"


def backup_db(db: Path) -> Path:
    backup = db.parent / f"workbuddy.db.bak_fix_{datetime.now().strftime('%Y%m%d_%H%M%S')}"
    shutil.copy2(db, backup)
    return backup


def session_distribution(cur: sqlite3.Cursor) -> list[tuple[str, int]]:
    return cur.execute("SELECT user_id, COUNT(*) FROM sessions GROUP BY user_id").fetchall()


def fix_sessions(db: Path, old_uid: str, new_uid: str, dry_run: bool = False) -> dict[str, int | str | list]:
    db = db.expanduser().resolve()
    if not db.exists():
        raise SystemExit(f"workbuddy.db not found: {db}")
    if not old_uid or old_uid.startswith("旧用户"):
        raise SystemExit("Set --old-user-id to the source WorkBuddy user_id.")
    if not new_uid or new_uid.startswith("新用户"):
        raise SystemExit("Set --new-user-id to the target WorkBuddy user_id.")

    backup = None if dry_run else backup_db(db)
    conn = sqlite3.connect(str(db))
    cur = conn.cursor()
    before = session_distribution(cur)

    cur.execute("UPDATE sessions SET user_id = ? WHERE user_id = ?", (new_uid, old_uid))
    uid_updated = cur.rowcount
    cur.execute(
        "UPDATE sessions SET mode = 'craft' WHERE mode IS NULL AND (is_background_automation IS NULL OR is_background_automation = 0)"
    )
    mode_updated = cur.rowcount
    cur.execute(
        "UPDATE sessions SET source_mode = 'working' WHERE source_mode IS NULL AND (is_background_automation IS NULL OR is_background_automation = 0)"
    )
    source_updated = cur.rowcount
    cur.execute("UPDATE sessions SET status = 'Completed' WHERE status = 'completed'")
    status_updated = cur.rowcount
    cur.execute("UPDATE sessions SET mode = 'auto' WHERE is_background_automation = 1 AND mode IS NULL")
    auto_updated = cur.rowcount

    if dry_run:
        conn.rollback()
    else:
        conn.commit()
        cur.execute("PRAGMA wal_checkpoint(TRUNCATE)")

    after = session_distribution(cur)
    old_left = cur.execute("SELECT COUNT(*) FROM sessions WHERE user_id = ?", (old_uid,)).fetchone()[0]
    null_mode = cur.execute("SELECT COUNT(*) FROM sessions WHERE mode IS NULL").fetchone()[0]
    total = cur.execute("SELECT COUNT(*) FROM sessions").fetchone()[0]
    conn.close()

    return {
        "dry_run": int(dry_run),
        "db": str(db),
        "backup": str(backup) if backup else "",
        "before": before,
        "after": after,
        "user_id_updated": uid_updated,
        "mode_updated": mode_updated,
        "source_mode_updated": source_updated,
        "status_updated": status_updated,
        "auto_mode_updated": auto_updated,
        "old_user_id_left": old_left,
        "null_mode_left": null_mode,
        "total_sessions": total,
    }


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Fix WorkBuddy sessions after cross-account migration")
    parser.add_argument("--db", default=str(DB), help="Path to target workbuddy.db")
    parser.add_argument("--old-user-id", default=OLD_UID, help="Source WorkBuddy user_id")
    parser.add_argument("--new-user-id", default=NEW_UID, help="Target WorkBuddy user_id")
    parser.add_argument("--dry-run", action="store_true", help="Preview updates then rollback")
    return parser


def main() -> int:
    args = build_parser().parse_args()
    result = fix_sessions(Path(args.db), args.old_user_id, args.new_user_id, args.dry_run)
    for key, value in result.items():
        print(f"{key}: {value}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
