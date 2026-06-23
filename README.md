# WorkBuddy Backup Restore and Chat Migration Solution

[中文说明](README.zh-CN.md)

This repository is no longer just a single Windows backup script. It is a local-first migration toolkit for WorkBuddy chat history, WorkBuddy desktop data, cross-account visibility repair, and experimental native history import into Codex or Claude Code.

It is designed for people who need their AI agent history to survive machine changes, OS changes, account changes, and tool changes.

## What It Solves

- Back up and restore WorkBuddy data on Windows.
- Back up and restore WorkBuddy data on macOS.
- Migrate WorkBuddy from Windows to Windows, Windows to macOS, or macOS to macOS.
- Merge `workbuddy.db` records instead of blindly replacing the current database.
- Rewrite old Windows/macOS paths so migrated sessions still point to usable workspaces.
- Repair cross-account chat visibility by changing old `sessions.user_id` values to the current WorkBuddy account UUID.
- Export WorkBuddy conversations to `agent-conversation-v1.jsonl`.
- Experimentally import WorkBuddy history into the native Codex or Claude Code sidebars.
- Provide an adapter contract for future AI agent history migration targets such as Cursor, OpenCode, Gemini CLI, or other local agent tools.

## Core Migration Model

WorkBuddy chat history is not just one transcript file. A reliable migration usually combines:

1. File tree migration: `~/.workbuddy`, WorkBuddy app data, projects, sessions, skills, logs, and referenced workspace folders.
2. SQLite merge: selected rows from the old `workbuddy.db` are merged into the current database.
3. Path mapping: old usernames, drive letters, hostnames, and mount points are rewritten to the new machine.
4. User UUID repair: cross-account migration requires rewriting old `sessions.user_id` values to the current WorkBuddy account UUID.
5. WAL checkpoint: SQLite writes are flushed with `PRAGMA wal_checkpoint(TRUNCATE)`.
6. Workspace compatibility: missing old workspaces can be restored, recreated as placeholders, or bridged with symlinks/junctions.

The important cross-account point: copying files is not enough. If the imported sessions still belong to the old WorkBuddy account UUID, the current account sidebar can filter them out.

Verified case: 111 imported sessions were present in the database but invisible because their `sessions.user_id` still used the old Windows WorkBuddy account prefix `e925ea39-...`, while the current macOS WorkBuddy account prefix was `df4b91cc-...`. Running `fix_sessions.py` against the full UUID values made the sessions visible.

## Safety First

- Close WorkBuddy, Codex, and Claude Code before writing to their local data.
- Run `--dry-run` before every restore, database merge, or native sidebar import.
- Real write commands create backups of target databases or target directories first.
- Do not print or commit real passwords, API keys, tokens, cookies, private databases, or raw chat exports.
- Native Codex and Claude Code importers are experimental because local app formats can change.
- Validate on temporary copies before writing to your real `~/.codex` or `~/.claude` directories.

## Repository Layout

| Path | Purpose |
| --- | --- |
| `SKILL.md` | Codex skill entrypoint and full workflow guide |
| `scripts/backup_restore.ps1` | Windows WorkBuddy backup, restore, and repair |
| `scripts/macos_backup_restore.sh` | macOS WorkBuddy backup and restore |
| `scripts/merge_db.py` | Merge old WorkBuddy SQLite records into the current database |
| `scripts/fix_sessions.py` | Repair cross-account `sessions.user_id` ownership |
| `scripts/migrate_projects.py` | Rewrite WorkBuddy project slugs and stored paths |
| `scripts/fix_skill_paths.py` | Fix hard-coded paths inside migrated WorkBuddy skills |
| `scripts/agent_chat_bridge.py` | Export WorkBuddy to a neutral format and import into Codex or Claude Code |
| `references/gotchas.md` | Known migration pitfalls and validation checklist |
| `WorkBuddy_BackupRestore.ps1` | Backward-compatible launcher for the Windows script |
| `双击运行.cmd` | Double-click Windows menu launcher |

## Quick Start: Windows WorkBuddy Backup

Run from PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\backup_restore.ps1 -Mode Backup
```

Or use the backward-compatible root launcher:

```powershell
powershell -ExecutionPolicy Bypass -File .\WorkBuddy_BackupRestore.ps1 -Mode Backup
```

Preview a restore:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\backup_restore.ps1 `
  -Mode Restore `
  -BackupPath "C:\path\to\WorkBuddy_Backup_yyyyMMdd-HHmmss" `
  -DryRun
```

Run the restore after the dry run looks correct:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\backup_restore.ps1 `
  -Mode Restore `
  -BackupPath "C:\path\to\WorkBuddy_Backup_yyyyMMdd-HHmmss"
```

## Quick Start: macOS WorkBuddy Backup

Preview:

```bash
bash scripts/macos_backup_restore.sh backup --dry-run
```

Create a backup:

```bash
bash scripts/macos_backup_restore.sh backup --output "$HOME/Desktop"
```

Preview a restore:

```bash
bash scripts/macos_backup_restore.sh restore \
  --backup /path/to/WorkBuddy_Backup_yyyyMMdd-HHmmss \
  --dry-run
```

Restore:

```bash
bash scripts/macos_backup_restore.sh restore \
  --backup /path/to/WorkBuddy_Backup_yyyyMMdd-HHmmss
```

The macOS script checks these locations when they exist:

- `~/.workbuddy`
- `~/WorkBuddy`
- `~/Library/Application Support/@genie/workbuddy-desktop`
- `~/Library/Logs/WorkBuddy`
- `~/Library/Caches/com.workbuddy.workbuddy*`
- `~/Library/Preferences/com.workbuddy.workbuddy*.plist`

## Cross-Account Chat Migration

First inspect the session ownership distribution:

```bash
sqlite3 "$HOME/.workbuddy/workbuddy.db" \
  "SELECT user_id, COUNT(*) FROM sessions GROUP BY user_id;"
```

Then preview the repair:

```bash
python3 scripts/fix_sessions.py \
  --old-user-id OLD_UUID_FULL \
  --new-user-id NEW_UUID_FULL \
  --db "$HOME/.workbuddy/workbuddy.db" \
  --dry-run
```

When the preview count is correct, run the same command without `--dry-run`:

```bash
python3 scripts/fix_sessions.py \
  --old-user-id OLD_UUID_FULL \
  --new-user-id NEW_UUID_FULL \
  --db "$HOME/.workbuddy/workbuddy.db"
```

Use the full UUID values from SQLite. Do not pass shortened prefixes such as `e925ea39-...` or `df4b91cc-...`.

## Windows WorkBuddy to macOS WorkBuddy

1. Create a Windows backup with `scripts/backup_restore.ps1`.
2. Copy the backup directory to macOS.
3. Preview path and project conversion with `scripts/migrate_projects.py --dry-run`.
4. Preview database merge with `scripts/merge_db.py --dry-run`.
5. Run the real project migration and database merge.
6. Run `scripts/fix_sessions.py` if the source and target WorkBuddy accounts are different.
7. Recreate missing workspace paths with real folders, placeholders, or symlinks.

Example database merge preview:

```bash
python3 scripts/merge_db.py \
  --old-db "/path/to/WorkBuddy_Backup/DotWorkBuddy/workbuddy.db" \
  --current-db "$HOME/.workbuddy/workbuddy.db" \
  --map 'C:\Users\old=/Users/new' \
  --map 'c:\Users\old=/Users/new' \
  --dry-run
```

## WorkBuddy to Codex Native Sidebar

Start with OpenAI's official Codex import flow when it supports your source agent. This repository's local Codex importer is for WorkBuddy-style local exports or cases where the official import flow does not cover your data. See the official Codex import page: <https://developers.openai.com/codex/import>.

Export WorkBuddy:

```bash
python3 scripts/agent_chat_bridge.py export-workbuddy \
  --workbuddy-home "$HOME/.workbuddy" \
  --out /tmp/workbuddy-agent-export
```

Preview a Codex import:

```bash
python3 scripts/agent_chat_bridge.py import-codex \
  --export /tmp/workbuddy-agent-export \
  --codex-home "$HOME/.codex" \
  --limit 3 \
  --dry-run
```

Run the real import only after the preview:

```bash
python3 scripts/agent_chat_bridge.py import-codex \
  --export /tmp/workbuddy-agent-export \
  --codex-home "$HOME/.codex" \
  --limit 3 \
  --yes
```

The importer creates Codex rollout JSONL files, inserts rows into `state_5.sqlite/threads`, and writes `external_agent_session_imports.json` to avoid duplicate imports.

## WorkBuddy to Claude Code Native Sidebar

Claude Code local transcripts are sensitive local chat history. Anthropic documents local Claude Code storage under `~/.claude/projects/`; treat imported transcripts as private data. See the official data usage page: <https://docs.anthropic.com/en/docs/claude-code/data-usage>.

Export WorkBuddy:

```bash
python3 scripts/agent_chat_bridge.py export-workbuddy \
  --workbuddy-home "$HOME/.workbuddy" \
  --out /tmp/workbuddy-agent-export
```

Preview a Claude Code import:

```bash
python3 scripts/agent_chat_bridge.py import-claude \
  --export /tmp/workbuddy-agent-export \
  --claude-home "$HOME/.claude" \
  --limit 3 \
  --dry-run
```

Run the real import only after the preview:

```bash
python3 scripts/agent_chat_bridge.py import-claude \
  --export /tmp/workbuddy-agent-export \
  --claude-home "$HOME/.claude" \
  --limit 3 \
  --yes
```

The importer creates `~/.claude/projects/<project-slug>/<session-id>.jsonl` transcript files and can append recent-history entries.

## Neutral Conversation Format

`agent_chat_bridge.py export-workbuddy` writes:

- `agent-conversation-v1.jsonl`: one JSON object per conversation, including source ID, title, cwd, timestamps, model hints, messages, event counts, and content hash.
- `manifest.json`: export timestamp, conversation count, and export file hash.

Use this neutral format as the boundary for future importers. New AI agent targets should add adapters instead of directly coupling every target to WorkBuddy internals.

## Validation Commands

Python syntax:

```bash
python3 -m py_compile scripts/*.py
```

Shell syntax:

```bash
bash -n scripts/macos_backup_restore.sh
```

WorkBuddy database:

```bash
sqlite3 "$HOME/.workbuddy/workbuddy.db" "PRAGMA integrity_check;"
sqlite3 "$HOME/.workbuddy/workbuddy.db" "SELECT user_id, COUNT(*) FROM sessions GROUP BY user_id;"
```

Codex database after a test import:

```bash
sqlite3 "$HOME/.codex/state_5.sqlite" "PRAGMA integrity_check;"
sqlite3 "$HOME/.codex/state_5.sqlite" "SELECT COUNT(*) FROM threads;"
```

Claude Code import records:

```bash
python3 -m json.tool "$HOME/.claude/.workbuddy_imports.json" >/dev/null
find "$HOME/.claude/projects" -name '*.jsonl' | wc -l
```

## Known Limitations

- WorkBuddy, Codex, and Claude Code local storage formats can change.
- Native Codex and Claude Code import is an experimental local compatibility layer, not an official migration guarantee.
- This repository does not bypass authentication, subscription, or account-level access controls.
- It does not sync cloud state. It operates on local files and databases only.
- No license is currently specified. Confirm licensing before redistribution or commercial reuse.

Read [references/gotchas.md](references/gotchas.md) before touching real data.
