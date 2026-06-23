#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-}"
shift || true

DRY_RUN=0
OUTPUT_PARENT="$HOME/Desktop"
BACKUP_PATH=""
NO_SAFETY_BACKUP=0

usage() {
  cat <<'EOF'
Usage:
  bash scripts/macos_backup_restore.sh backup [--dry-run] [--output ~/Desktop]
  bash scripts/macos_backup_restore.sh restore --backup /path/to/WorkBuddy_Backup_* [--dry-run] [--no-safety-backup]

Backs up and restores macOS WorkBuddy data:
  ~/.workbuddy
  ~/WorkBuddy
  ~/Library/Application Support/@genie/workbuddy-desktop
  ~/Library/Logs/WorkBuddy
  ~/Library/Caches/com.workbuddy.workbuddy*
  ~/Library/Preferences/com.workbuddy.workbuddy*.plist
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --output)
      OUTPUT_PARENT="${2:?--output requires a path}"
      shift 2
      ;;
    --backup)
      BACKUP_PATH="${2:?--backup requires a path}"
      shift 2
      ;;
    --no-safety-backup)
      NO_SAFETY_BACKUP=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$MODE" != "backup" && "$MODE" != "restore" ]]; then
  usage >&2
  exit 2
fi

timestamp() {
  date +"%Y%m%d-%H%M%S"
}

json_escape() {
  python3 -c 'import json,sys; print(json.dumps(sys.stdin.read().rstrip("\n")))' <<<"$1"
}

workbuddy_running() {
  pgrep -x "WorkBuddy" >/dev/null 2>&1 || pgrep -f "workbuddy" >/dev/null 2>&1
}

copy_path() {
  local src="$1"
  local dest="$2"
  local mirror="${3:-0}"

  mkdir -p "$(dirname "$dest")"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[DRY-RUN] $src -> $dest"
    return 0
  fi

  if [[ -d "$src" ]]; then
    mkdir -p "$dest"
    if command -v rsync >/dev/null 2>&1; then
      if [[ "$mirror" -eq 1 ]]; then
        rsync -a --delete "$src/" "$dest/"
      else
        rsync -a "$src/" "$dest/"
      fi
    else
      rm -rf "$dest"
      ditto "$src" "$dest"
    fi
  elif [[ -f "$src" ]]; then
    mkdir -p "$dest"
    cp -p "$src" "$dest/"
  fi
}

write_manifest() {
  local backup_root="$1"
  local entries_file="$2"
  python3 - "$backup_root" "$entries_file" <<'PY'
import json
import platform
import sys
from datetime import datetime, timezone
from pathlib import Path

backup_root = Path(sys.argv[1])
entries_file = Path(sys.argv[2])
entries = []
if entries_file.exists():
    for line in entries_file.read_text(encoding="utf-8").splitlines():
        if line.strip():
            entries.append(json.loads(line))
manifest = {
    "App": "WorkBuddy",
    "Platform": "macOS",
    "ManifestVersion": 2,
    "CreatedAt": datetime.now(timezone.utc).isoformat(),
    "Host": platform.node(),
    "Home": str(Path.home()),
    "BackupRoot": str(backup_root),
    "EntryCount": len(entries),
    "Entries": entries,
}
(backup_root / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
PY
}

add_backup_entry() {
  local entries_file="$1"
  local label="$2"
  local src="$3"
  local target_kind="$4"
  if [[ ! -e "$src" ]]; then
    echo "[SKIP] missing: $src"
    return 0
  fi
  python3 - "$entries_file" "$label" "$src" "$target_kind" <<'PY'
import json
import sys
from pathlib import Path

entries_file, label, src, kind = sys.argv[1:]
entry = {
    "Label": label,
    "SourcePath": src,
    "TargetKind": kind,
    "RelativePath": label,
}
with open(entries_file, "a", encoding="utf-8") as fh:
    fh.write(json.dumps(entry, ensure_ascii=False) + "\n")
PY
}

backup_mode() {
  if workbuddy_running && [[ "$DRY_RUN" -eq 0 ]]; then
    echo "WorkBuddy appears to be running. Close it before backup." >&2
    exit 1
  fi

  local stamp
  stamp="$(timestamp)"
  local backup_root="$OUTPUT_PARENT/WorkBuddy_Backup_${stamp}"
  local entries_file
  entries_file="$(mktemp)"

  if [[ "$DRY_RUN" -eq 0 ]]; then
    mkdir -p "$backup_root"
  else
    echo "[DRY-RUN] backup target: $backup_root"
  fi

  add_backup_entry "$entries_file" "DotWorkBuddy" "$HOME/.workbuddy" "dot-workbuddy"
  add_backup_entry "$entries_file" "WorkBuddy_Workspace" "$HOME/WorkBuddy" "workspace"
  add_backup_entry "$entries_file" "AppSupport_WorkBuddy" "$HOME/Library/Application Support/@genie/workbuddy-desktop" "app-support"
  add_backup_entry "$entries_file" "Logs_WorkBuddy" "$HOME/Library/Logs/WorkBuddy" "logs"
  add_backup_entry "$entries_file" "Caches_WorkBuddy" "$HOME/Library/Caches/com.workbuddy.workbuddy" "cache"
  add_backup_entry "$entries_file" "Caches_WorkBuddy_ShipIt" "$HOME/Library/Caches/com.workbuddy.workbuddy.ShipIt" "cache"
  add_backup_entry "$entries_file" "Preferences_WorkBuddy" "$HOME/Library/Preferences/com.workbuddy.workbuddy.plist" "preference-file"

  shopt -s nullglob
  for pref in "$HOME"/Library/Preferences/ByHost/com.workbuddy.workbuddy*.plist; do
    local label
    label="Preferences_ByHost_$(basename "$pref" | tr -c 'A-Za-z0-9._-' '_')"
    add_backup_entry "$entries_file" "$label" "$pref" "preference-file"
  done
  shopt -u nullglob

  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    local label src
    label="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["Label"])' <<<"$line")"
    src="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["SourcePath"])' <<<"$line")"
    copy_path "$src" "$backup_root/$label" 0
  done <"$entries_file"

  if [[ "$DRY_RUN" -eq 0 ]]; then
    write_manifest "$backup_root" "$entries_file"
    echo "Backup finished: $backup_root"
  fi
  rm -f "$entries_file"
}

restore_target_for_label() {
  local label="$1"
  case "$label" in
    DotWorkBuddy) echo "$HOME/.workbuddy" ;;
    WorkBuddy_Workspace) echo "$HOME/WorkBuddy" ;;
    AppSupport_WorkBuddy) echo "$HOME/Library/Application Support/@genie/workbuddy-desktop" ;;
    Logs_WorkBuddy) echo "$HOME/Library/Logs/WorkBuddy" ;;
    Caches_WorkBuddy) echo "$HOME/Library/Caches/com.workbuddy.workbuddy" ;;
    Caches_WorkBuddy_ShipIt) echo "$HOME/Library/Caches/com.workbuddy.workbuddy.ShipIt" ;;
    Preferences_WorkBuddy) echo "$HOME/Library/Preferences/com.workbuddy.workbuddy.plist" ;;
    Preferences_ByHost_*) echo "$HOME/Library/Preferences/ByHost/$(find "$BACKUP_PATH/$label" -maxdepth 1 -type f -name '*.plist' -print -quit | xargs basename)" ;;
    *) echo "" ;;
  esac
}

restore_mode() {
  if [[ -z "$BACKUP_PATH" ]]; then
    echo "restore requires --backup /path/to/WorkBuddy_Backup_*" >&2
    exit 2
  fi
  BACKUP_PATH="${BACKUP_PATH/#\~/$HOME}"
  if [[ ! -d "$BACKUP_PATH" ]]; then
    echo "Backup folder not found: $BACKUP_PATH" >&2
    exit 1
  fi
  if workbuddy_running && [[ "$DRY_RUN" -eq 0 ]]; then
    echo "WorkBuddy appears to be running. Close it before restore." >&2
    exit 1
  fi

  local safety_root="$BACKUP_PATH/_pre_restore_current_$(timestamp)"
  if [[ "$DRY_RUN" -eq 0 && "$NO_SAFETY_BACKUP" -eq 0 ]]; then
    mkdir -p "$safety_root"
  fi

  local labels=(
    DotWorkBuddy
    WorkBuddy_Workspace
    AppSupport_WorkBuddy
    Logs_WorkBuddy
    Caches_WorkBuddy
    Caches_WorkBuddy_ShipIt
    Preferences_WorkBuddy
  )

  shopt -s nullglob
  for byhost in "$BACKUP_PATH"/Preferences_ByHost_*; do
    labels+=("$(basename "$byhost")")
  done
  shopt -u nullglob

  for label in "${labels[@]}"; do
    local src="$BACKUP_PATH/$label"
    [[ -e "$src" ]] || continue
    local target
    target="$(restore_target_for_label "$label")"
    if [[ -z "$target" ]]; then
      echo "[SKIP] no target mapping for $label"
      continue
    fi
    if [[ "$NO_SAFETY_BACKUP" -eq 0 && -e "$target" ]]; then
      copy_path "$target" "$safety_root/$label" 0
    fi
    if [[ -d "$src" && "$label" == Preferences_* ]]; then
      mkdir -p "$(dirname "$target")"
      local first_file
      first_file="$(find "$src" -maxdepth 1 -type f -print -quit)"
      [[ -n "$first_file" ]] && copy_path "$first_file" "$(dirname "$target")" 0
    else
      copy_path "$src" "$target" 1
    fi
  done

  if [[ "$DRY_RUN" -eq 0 ]]; then
    echo "Restore finished from: $BACKUP_PATH"
    if [[ "$NO_SAFETY_BACKUP" -eq 0 ]]; then
      echo "Pre-restore safety backup: $safety_root"
    fi
  fi
}

case "$MODE" in
  backup) backup_mode ;;
  restore) restore_mode ;;
esac
