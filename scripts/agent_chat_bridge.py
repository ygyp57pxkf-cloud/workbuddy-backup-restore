#!/usr/bin/env python3
"""Bridge WorkBuddy conversations to other local agent history formats.

The safe workflow is:
  1. export-workbuddy writes a neutral agent-conversation-v1.jsonl bundle.
  2. import-codex/import-claude must be run with --dry-run first.
  3. A real import requires the matching dry-run marker and --yes.

The native Codex and Claude Code importers are best-effort adapters for local
history. They back up target state before writing and avoid printing chat text.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import sqlite3
import sys
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable


EXPORT_FILE = "agent-conversation-v1.jsonl"
MANIFEST_FILE = "manifest.json"
CODEX_DRY_RUN_FILE = ".agent_chat_bridge_codex_dry_run.json"
CLAUDE_DRY_RUN_FILE = ".agent_chat_bridge_claude_dry_run.json"
CODEX_IMPORT_RECORD = "external_agent_session_imports.json"
CLAUDE_IMPORT_RECORD = ".workbuddy_imports.json"


class ImportPlan:
    def __init__(
        self,
        would_import: int,
        skipped: int,
        export_sha256: str,
        marker_path: Path | None = None,
        written: int = 0,
    ) -> None:
        self.would_import = would_import
        self.skipped = skipped
        self.export_sha256 = export_sha256
        self.marker_path = marker_path
        self.written = written

    def as_dict(self) -> dict[str, Any]:
        data = {
            "would_import": self.would_import,
            "skipped": self.skipped,
            "export_sha256": self.export_sha256,
            "written": self.written,
        }
        if self.marker_path:
            data["marker_path"] = str(self.marker_path)
        return data


def now_stamp() -> str:
    return datetime.now().strftime("%Y%m%d-%H%M%S")


def utc_iso_from_ms(ms: int | None) -> str:
    if not ms:
        return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
    return datetime.fromtimestamp(ms / 1000, tz=timezone.utc).isoformat().replace("+00:00", "Z")


def epoch_seconds_from_ms(ms: int | None) -> int:
    if not ms:
        return int(datetime.now(tz=timezone.utc).timestamp())
    return int(ms / 1000)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def export_sha256(export_dir: Path) -> str:
    path = export_dir / EXPORT_FILE
    if not path.exists():
        raise SystemExit(f"Export file not found: {path}")
    return file_sha256(path)


def read_jsonl(path: Path) -> Iterable[dict[str, Any]]:
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for line_no, line in enumerate(fh, 1):
            line = line.strip()
            if not line:
                continue
            try:
                yield json.loads(line)
            except json.JSONDecodeError as exc:
                yield {
                    "type": "parse-error",
                    "line_no": line_no,
                    "error": str(exc),
                }


def write_json(path: Path, payload: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def extract_text(content: Any) -> str:
    if content is None:
        return ""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts: list[str] = []
        for item in content:
            if isinstance(item, str):
                parts.append(item)
            elif isinstance(item, dict):
                text = item.get("text")
                if isinstance(text, str):
                    parts.append(text)
        return "\n".join(parts)
    if isinstance(content, dict):
        text = content.get("text")
        if isinstance(text, str):
            return text
        if "content" in content:
            return extract_text(content["content"])
    return ""


def clean_display_text(text: str) -> str:
    if not text:
        return ""
    match = re.search(r"<user_query>(.*?)</user_query>", text, flags=re.DOTALL)
    if match:
        text = match.group(1)
    text = re.sub(r"<system-reminder\b.*?</system-reminder>", "", text, flags=re.DOTALL)
    return re.sub(r"\s+", " ", text).strip()


def project_slug(path: str) -> str:
    slug = re.sub(r"[^A-Za-z0-9._-]+", "-", path.strip())
    slug = slug.strip("-")
    return slug or "unknown-workspace"


def claude_project_slug(path: str) -> str:
    if not path:
        return "-unknown-workspace"
    return path.replace("/", "-").replace("\\", "-").replace(":", "-") or "-unknown-workspace"


def find_session_files(workbuddy_home: Path) -> dict[str, Path]:
    result: dict[str, Path] = {}
    projects = workbuddy_home / "projects"
    if not projects.exists():
        return result
    for path in sorted(projects.rglob("*.jsonl")):
        result.setdefault(path.stem, path)
    return result


def load_session_rows(db_path: Path) -> list[dict[str, Any]]:
    if not db_path.exists():
        return []
    conn = sqlite3.connect(str(db_path))
    conn.row_factory = sqlite3.Row
    try:
        rows = [dict(r) for r in conn.execute("SELECT * FROM sessions WHERE deleted_at IS NULL OR deleted_at = 0")]
    finally:
        conn.close()
    return rows


def normalize_workbuddy_events(path: Path) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    messages: list[dict[str, Any]] = []
    events: list[dict[str, Any]] = []
    for event in read_jsonl(path):
        kind = event.get("type")
        role = event.get("role")
        timestamp = event.get("timestamp")
        normalized = {
            "type": kind,
            "role": role,
            "timestamp": timestamp,
        }
        if kind == "message" and role in {"user", "assistant"}:
            text = extract_text(event.get("content"))
            msg = {
                "role": role,
                "text": text,
                "display_text": clean_display_text(text),
                "timestamp": timestamp,
            }
            messages.append(msg)
            normalized["text_sha256"] = sha256_bytes(text.encode("utf-8", errors="replace"))
        elif kind in {"ai-title", "file-history-snapshot", "function_call", "function_call_result", "reasoning"}:
            normalized["summary"] = kind
        elif kind == "parse-error":
            normalized["summary"] = event.get("error")
        events.append(normalized)
    return messages, events


def load_meta_for_session(session_file: Path) -> dict[str, Any]:
    meta = session_file.with_suffix(".meta.json")
    if not meta.exists():
        return {}
    try:
        return json.loads(meta.read_text(encoding="utf-8", errors="replace"))
    except Exception:
        return {}


def load_workbuddy_conversations(workbuddy_home: Path) -> list[dict[str, Any]]:
    workbuddy_home = workbuddy_home.expanduser().resolve()
    rows = load_session_rows(workbuddy_home / "workbuddy.db")
    files = find_session_files(workbuddy_home)
    conversations: list[dict[str, Any]] = []
    seen: set[str] = set()

    for row in rows:
        sid = str(row.get("id") or "")
        if not sid or sid in seen:
            continue
        session_file = files.get(sid)
        if not session_file:
            continue
        messages, events = normalize_workbuddy_events(session_file)
        meta = load_meta_for_session(session_file)
        cwd = row.get("cwd") or meta.get("cwd") or ""
        title = row.get("custom_title") or row.get("title") or meta.get("aiTitle") or first_user_display(messages) or sid
        conversations.append(
            {
                "schema_version": "agent-conversation-v1",
                "source": "workbuddy",
                "source_session_id": sid,
                "source_transcript": str(session_file),
                "content_sha256": file_sha256(session_file),
                "title": str(title),
                "cwd": str(cwd),
                "project_slug": project_slug(str(cwd)),
                "user_id": row.get("user_id"),
                "model": row.get("model") or meta.get("model"),
                "created_at_ms": row.get("created_at") or meta.get("createdAt"),
                "updated_at_ms": row.get("updated_at") or meta.get("updatedAt"),
                "messages": messages,
                "events": events,
                "events_count": len(events),
                "meta": {
                    "status": row.get("status"),
                    "mode": row.get("mode"),
                    "source_mode": row.get("source_mode"),
                    "message_count": meta.get("messageCount"),
                },
            }
        )
        seen.add(sid)

    # Include orphan project jsonl files when db rows are missing.
    for sid, session_file in files.items():
        if sid in seen:
            continue
        messages, events = normalize_workbuddy_events(session_file)
        meta = load_meta_for_session(session_file)
        cwd = str(meta.get("cwd") or "")
        conversations.append(
            {
                "schema_version": "agent-conversation-v1",
                "source": "workbuddy",
                "source_session_id": sid,
                "source_transcript": str(session_file),
                "content_sha256": file_sha256(session_file),
                "title": str(meta.get("aiTitle") or first_user_display(messages) or sid),
                "cwd": cwd,
                "project_slug": project_slug(cwd or session_file.parent.name),
                "user_id": None,
                "model": meta.get("model"),
                "created_at_ms": meta.get("createdAt"),
                "updated_at_ms": meta.get("updatedAt"),
                "messages": messages,
                "events": events,
                "events_count": len(events),
                "meta": {
                    "status": None,
                    "mode": None,
                    "source_mode": None,
                    "message_count": meta.get("messageCount"),
                },
            }
        )

    conversations.sort(key=lambda item: item.get("updated_at_ms") or item.get("created_at_ms") or 0)
    return conversations


def first_user_display(messages: list[dict[str, Any]]) -> str:
    for msg in messages:
        if msg.get("role") == "user":
            return msg.get("display_text") or msg.get("text") or ""
    return ""


def write_export(conversations: list[dict[str, Any]], out_dir: Path) -> dict[str, Any]:
    out_dir = out_dir.expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    export_path = out_dir / EXPORT_FILE
    with export_path.open("w", encoding="utf-8") as fh:
        for conv in conversations:
            fh.write(json.dumps(conv, ensure_ascii=False, separators=(",", ":")) + "\n")
    manifest = {
        "schema_version": "agent-conversation-v1",
        "created_at": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
        "conversation_count": len(conversations),
        "export_file": str(export_path),
        "export_sha256": file_sha256(export_path),
    }
    write_json(out_dir / MANIFEST_FILE, manifest)
    return manifest


def read_export(export_dir: Path, limit: int | None = None) -> list[dict[str, Any]]:
    path = export_dir.expanduser().resolve() / EXPORT_FILE
    conversations = list(read_jsonl(path))
    if limit is not None:
        conversations = conversations[:limit]
    return conversations


def select_conversations_for_import(export_dir: Path, limit: int | None) -> tuple[list[dict[str, Any]], str]:
    export_dir = export_dir.expanduser().resolve()
    conversations = read_export(export_dir, limit)
    return conversations, export_sha256(export_dir)


def write_dry_run_marker(export_dir: Path, name: str, payload: dict[str, Any]) -> Path:
    marker = export_dir.expanduser().resolve() / name
    write_json(marker, payload)
    return marker


def require_matching_dry_run(export_dir: Path, name: str, expected_sha: str) -> None:
    marker = export_dir.expanduser().resolve() / name
    if not marker.exists():
        raise SystemExit(f"Run the matching --dry-run first. Missing marker: {marker}")
    try:
        payload = json.loads(marker.read_text(encoding="utf-8"))
    except Exception as exc:
        raise SystemExit(f"Cannot read dry-run marker {marker}: {exc}") from exc
    if payload.get("export_sha256") != expected_sha:
        raise SystemExit("Dry-run marker does not match the current export file. Re-run --dry-run.")


def backup_path(path: Path) -> Path | None:
    if not path.exists():
        return None
    backup = path.with_name(path.name + f".bak_{now_stamp()}")
    if path.is_dir():
        shutil.copytree(path, backup, symlinks=True)
    else:
        shutil.copy2(path, backup)
    return backup


def codex_session_path(codex_home: Path, conv: dict[str, Any], thread_id: str) -> Path:
    created_ms = conv.get("created_at_ms") or conv.get("updated_at_ms")
    dt = datetime.fromtimestamp(epoch_seconds_from_ms(created_ms), tz=timezone.utc)
    safe_source = re.sub(r"[^A-Za-z0-9_-]+", "-", str(conv.get("source_session_id") or "workbuddy")).strip("-")
    return (
        codex_home
        / "sessions"
        / f"{dt.year:04d}"
        / f"{dt.month:02d}"
        / f"{dt.day:02d}"
        / f"rollout-workbuddy-{safe_source}-{thread_id}.jsonl"
    )


def codex_rollout_lines(conv: dict[str, Any], thread_id: str) -> list[dict[str, Any]]:
    created_iso = utc_iso_from_ms(conv.get("created_at_ms"))
    lines: list[dict[str, Any]] = [
        {
            "timestamp": created_iso,
            "type": "session_meta",
            "payload": {
                "id": thread_id,
                "timestamp": created_iso,
                "cwd": conv.get("cwd") or str(Path.home()),
                "originator": "WorkBuddy import",
                "source": "external_agent_import",
                "thread_source": "import",
                "model_provider": "external",
            },
        }
    ]
    for msg in conv.get("messages") or []:
        role = msg.get("role")
        if role not in {"user", "assistant"}:
            continue
        text = msg.get("display_text") or msg.get("text") or ""
        lines.append(
            {
                "timestamp": utc_iso_from_ms(msg.get("timestamp") or conv.get("created_at_ms")),
                "type": "response_item",
                "payload": {
                    "type": "message",
                    "role": role,
                    "content": [{"type": "input_text" if role == "user" else "output_text", "text": text}],
                },
            }
        )
    return lines


def ensure_codex_schema(state_db: Path) -> list[str]:
    if not state_db.exists():
        raise SystemExit(f"Codex state DB not found: {state_db}")
    conn = sqlite3.connect(str(state_db))
    try:
        cols = [row[1] for row in conn.execute("PRAGMA table_info(threads)").fetchall()]
    finally:
        conn.close()
    if not cols:
        raise SystemExit(f"Codex threads table not found in: {state_db}")
    return cols


def insert_codex_thread(state_db: Path, columns: list[str], row: dict[str, Any]) -> None:
    insert_cols = [c for c in columns if c in row]
    placeholders = ",".join(["?" for _ in insert_cols])
    quoted = ",".join(insert_cols)
    conn = sqlite3.connect(str(state_db))
    try:
        cur = conn.execute(f"INSERT INTO threads ({quoted}) VALUES ({placeholders})", [row[c] for c in insert_cols])
        if cur.rowcount != 1:
            raise RuntimeError(f"Codex thread insert affected {cur.rowcount} rows")
        conn.commit()
        conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    finally:
        conn.close()


def read_import_records(path: Path) -> dict[str, Any]:
    if not path.exists():
        return {"records": []}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(data, dict) and isinstance(data.get("records"), list):
            return data
    except Exception:
        pass
    return {"records": []}


def import_codex(export_dir: Path, codex_home: Path, dry_run: bool, limit: int | None = None, yes: bool = False) -> dict[str, Any]:
    codex_home = codex_home.expanduser().resolve()
    conversations, exp_sha = select_conversations_for_import(export_dir, limit)
    state_db = codex_home / "state_5.sqlite"
    record_path = codex_home / CODEX_IMPORT_RECORD
    existing_records = read_import_records(record_path)
    imported_hashes = {r.get("content_sha256") for r in existing_records.get("records", [])}
    pending = [c for c in conversations if c.get("content_sha256") not in imported_hashes]
    plan = ImportPlan(would_import=len(pending), skipped=len(conversations) - len(pending), export_sha256=exp_sha)

    if dry_run:
        if state_db.exists():
            ensure_codex_schema(state_db)
        marker_payload = plan.as_dict()
        marker_payload["target"] = str(codex_home)
        plan.marker_path = write_dry_run_marker(export_dir, CODEX_DRY_RUN_FILE, marker_payload)
        return plan.as_dict()

    if not yes:
        raise SystemExit("Real Codex import requires --yes after a matching --dry-run.")
    require_matching_dry_run(export_dir, CODEX_DRY_RUN_FILE, exp_sha)
    columns = ensure_codex_schema(state_db)
    backup_path(state_db)
    backup_path(record_path)
    codex_home.mkdir(parents=True, exist_ok=True)

    written = 0
    for conv in pending:
        thread_id = str(uuid.uuid4())
        rollout = codex_session_path(codex_home, conv, thread_id)
        rollout.parent.mkdir(parents=True, exist_ok=True)
        lines = codex_rollout_lines(conv, thread_id)
        with rollout.open("w", encoding="utf-8") as fh:
            for line in lines:
                fh.write(json.dumps(line, ensure_ascii=False, separators=(",", ":")) + "\n")
        now_ms = int(datetime.now(tz=timezone.utc).timestamp() * 1000)
        created_ms = conv.get("created_at_ms") or conv.get("updated_at_ms") or now_ms
        updated_ms = conv.get("updated_at_ms") or conv.get("created_at_ms") or created_ms
        created = epoch_seconds_from_ms(created_ms)
        updated = epoch_seconds_from_ms(updated_ms)
        first_user = first_user_display(conv.get("messages") or [])
        row = {
            "id": thread_id,
            "rollout_path": str(rollout),
            "created_at": created,
            "updated_at": updated,
            "source": "external_agent_import",
            "model_provider": "external",
            "cwd": conv.get("cwd") or str(Path.home()),
            "title": clean_display_text(str(conv.get("title") or first_user or conv.get("source_session_id")))[:200],
            "sandbox_policy": '{"type":"read-only"}',
            "approval_mode": "on-request",
            "tokens_used": 0,
            "has_user_event": 1 if first_user else 0,
            "archived": 0,
            "archived_at": None,
            "git_sha": None,
            "git_branch": None,
            "git_origin_url": None,
            "cli_version": "",
            "first_user_message": first_user[:1000],
            "agent_nickname": "WorkBuddy",
            "agent_role": "imported chat history",
            "memory_mode": "disabled",
            "model": conv.get("model"),
            "reasoning_effort": None,
            "agent_path": None,
            "created_at_ms": created_ms,
            "updated_at_ms": updated_ms,
            "thread_source": "import",
            "preview": first_user[:1000],
            "recency_at": updated,
            "recency_at_ms": updated_ms,
        }
        insert_codex_thread(state_db, columns, row)
        existing_records.setdefault("records", []).append(
            {
                "source": "workbuddy",
                "source_path": conv.get("source_transcript"),
                "content_sha256": conv.get("content_sha256"),
                "imported_thread_id": thread_id,
                "imported_at": int(datetime.now(tz=timezone.utc).timestamp()),
            }
        )
        written += 1
    write_json(record_path, existing_records)
    plan.written = written
    return plan.as_dict()


def claude_lines(conv: dict[str, Any], session_id: str) -> list[dict[str, Any]]:
    lines: list[dict[str, Any]] = []
    parent: str | None = None
    for msg in conv.get("messages") or []:
        role = msg.get("role")
        if role not in {"user", "assistant"}:
            continue
        item_uuid = str(uuid.uuid4())
        text = msg.get("display_text") or msg.get("text") or ""
        base = {
            "parentUuid": parent,
            "isSidechain": False,
            "type": role,
            "uuid": item_uuid,
            "timestamp": utc_iso_from_ms(msg.get("timestamp") or conv.get("created_at_ms")),
            "userType": "external",
            "entrypoint": "workbuddy-import",
            "cwd": conv.get("cwd") or str(Path.home()),
            "sessionId": session_id,
            "version": "workbuddy-import",
        }
        if role == "user":
            base["message"] = {"role": "user", "content": text}
        else:
            base["message"] = {
                "id": str(uuid.uuid4()),
                "model": conv.get("model") or "workbuddy-import",
                "role": "assistant",
                "type": "message",
                "content": [{"type": "text", "text": text}],
            }
        lines.append(base)
        parent = item_uuid
    return lines


def import_claude(export_dir: Path, claude_home: Path, dry_run: bool, limit: int | None = None, yes: bool = False) -> dict[str, Any]:
    claude_home = claude_home.expanduser().resolve()
    conversations, exp_sha = select_conversations_for_import(export_dir, limit)
    record_path = claude_home / CLAUDE_IMPORT_RECORD
    existing_records = read_import_records(record_path)
    imported_hashes = {r.get("content_sha256") for r in existing_records.get("records", [])}
    pending = [c for c in conversations if c.get("content_sha256") not in imported_hashes]
    plan = ImportPlan(would_import=len(pending), skipped=len(conversations) - len(pending), export_sha256=exp_sha)

    if dry_run:
        marker_payload = plan.as_dict()
        marker_payload["target"] = str(claude_home)
        plan.marker_path = write_dry_run_marker(export_dir, CLAUDE_DRY_RUN_FILE, marker_payload)
        return plan.as_dict()

    if not yes:
        raise SystemExit("Real Claude import requires --yes after a matching --dry-run.")
    require_matching_dry_run(export_dir, CLAUDE_DRY_RUN_FILE, exp_sha)
    backup_path(record_path)
    backup_path(claude_home / "history.jsonl")
    written = 0
    history_lines: list[str] = []

    for conv in pending:
        session_id = str(uuid.uuid4())
        proj_slug = claude_project_slug(str(conv.get("cwd") or conv.get("project_slug") or "workbuddy"))
        project_dir = claude_home / "projects" / proj_slug
        target = project_dir / f"{session_id}.jsonl"
        project_dir.mkdir(parents=True, exist_ok=True)
        lines = claude_lines(conv, session_id)
        with target.open("w", encoding="utf-8") as fh:
            for line in lines:
                fh.write(json.dumps(line, ensure_ascii=False, separators=(",", ":")) + "\n")
        first_user = first_user_display(conv.get("messages") or [])
        if first_user:
            history_lines.append(
                json.dumps(
                    {
                        "display": first_user[:1000],
                        "pastedContents": {},
                        "timestamp": conv.get("created_at_ms") or int(datetime.now().timestamp() * 1000),
                        "project": conv.get("cwd") or str(Path.home()),
                        "sessionId": session_id,
                    },
                    ensure_ascii=False,
                    separators=(",", ":"),
                )
            )
        existing_records.setdefault("records", []).append(
            {
                "source": "workbuddy",
                "source_path": conv.get("source_transcript"),
                "content_sha256": conv.get("content_sha256"),
                "imported_session_id": session_id,
                "imported_path": str(target),
                "imported_at": int(datetime.now(tz=timezone.utc).timestamp()),
            }
        )
        written += 1

    if history_lines:
        claude_home.mkdir(parents=True, exist_ok=True)
        with (claude_home / "history.jsonl").open("a", encoding="utf-8") as fh:
            for line in history_lines:
                fh.write(line + "\n")
    write_json(record_path, existing_records)
    plan.written = written
    return plan.as_dict()


def cmd_export_workbuddy(args: argparse.Namespace) -> int:
    conversations = load_workbuddy_conversations(Path(args.workbuddy_home))
    if args.limit is not None:
        conversations = conversations[: args.limit]
    manifest = write_export(conversations, Path(args.out))
    print(json.dumps({"status": "exported", **manifest}, ensure_ascii=False, indent=2))
    return 0


def cmd_import_codex(args: argparse.Namespace) -> int:
    result = import_codex(Path(args.export), Path(args.codex_home), args.dry_run, args.limit, args.yes)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


def cmd_import_claude(args: argparse.Namespace) -> int:
    result = import_claude(Path(args.export), Path(args.claude_home), args.dry_run, args.limit, args.yes)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Bridge WorkBuddy conversations to Codex or Claude Code local history")
    sub = parser.add_subparsers(dest="command", required=True)

    p_export = sub.add_parser("export-workbuddy", help="Export WorkBuddy conversations to agent-conversation-v1.jsonl")
    p_export.add_argument("--workbuddy-home", default=str(Path.home() / ".workbuddy"))
    p_export.add_argument("--out", required=True)
    p_export.add_argument("--limit", type=int)
    p_export.set_defaults(func=cmd_export_workbuddy)

    p_codex = sub.add_parser("import-codex", help="Import a WorkBuddy export into Codex native sidebar history")
    p_codex.add_argument("--export", required=True)
    p_codex.add_argument("--codex-home", default=str(Path.home() / ".codex"))
    p_codex.add_argument("--dry-run", action="store_true")
    p_codex.add_argument("--yes", action="store_true", help="Allow real writes after a matching dry-run")
    p_codex.add_argument("--limit", type=int)
    p_codex.set_defaults(func=cmd_import_codex)

    p_claude = sub.add_parser("import-claude", help="Import a WorkBuddy export into Claude Code native project history")
    p_claude.add_argument("--export", required=True)
    p_claude.add_argument("--claude-home", default=str(Path.home() / ".claude"))
    p_claude.add_argument("--dry-run", action="store_true")
    p_claude.add_argument("--yes", action="store_true", help="Allow real writes after a matching dry-run")
    p_claude.add_argument("--limit", type=int)
    p_claude.set_defaults(func=cmd_import_claude)
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
