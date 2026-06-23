---
name: workbuddy-backup-migrate
description: WorkBuddy 备份、还原、跨电脑、跨账号、跨用户名和跨系统聊天记录迁移工作流；用于迁移 WorkBuddy 历史对话、项目记录、workbuddy.db、skills、工作区、macOS WorkBuddy 数据，修复侧边栏历史不显示，或将 WorkBuddy 聊天记录原生导入 Codex / Claude Code / 其他 AI Agent 聊天历史。触发词包括：迁移 WorkBuddy、跨账号迁移聊天记录、macOS WorkBuddy 备份还原、WorkBuddy 导入 Codex、WorkBuddy 导入 Claude Code、AI Agent 聊天记录迁移。
---

# WorkBuddy 备份迁移与跨 Agent 聊天导入

用这个 skill 处理 WorkBuddy 数据迁移、历史对话恢复、跨账号可见性修复，以及把 WorkBuddy 历史记录转换到 Codex 或 Claude Code 的本地原生历史格式。

## 核心原理

WorkBuddy 历史不是只靠一份聊天文件决定是否可见。完整迁移通常同时涉及：

- 文件树迁移：复制 `~/.workbuddy`、应用数据、日志、skills、projects、sessions、工作区和被引用的外部目录。
- SQLite 合并：把旧 `workbuddy.db` 中的 `sessions`、`workspaces`、自动化记录合并到当前库。
- 路径映射：替换旧用户名、旧主机名、Windows 盘符或 macOS 路径，避免历史对话指向不存在的工作区。
- 用户归属修复：跨账号迁移聊天记录时，必须把旧 `sessions.user_id` 改成当前账号 UUID，否则侧边栏会过滤掉旧记录。
- WAL 刷新：修改 SQLite 后执行 `PRAGMA wal_checkpoint(TRUNCATE)`，或完全退出 WorkBuddy 后再启动。
- 兼容路径：旧工作区不存在时，用真实目录、空占位目录、junction 或软链接让历史会话能打开。

不要把真实密码、API Key、Token、Cookie 写入文档或终端输出。聊天原文默认只在本机文件中转换和保留。

## 先做安全检查

1. 关闭 WorkBuddy、Codex 和 Claude Code 中会读取目标历史的应用。
2. 先跑 `--dry-run`，确认要写入的目录、数据库和条数。
3. 真正还原或原生导入前，确认脚本已经生成目标目录或数据库备份。
4. 涉及内部原生格式时，优先在临时副本上验证；Codex / Claude Code 格式可能随版本变化。

## Windows WorkBuddy -> Windows WorkBuddy

备份旧电脑：

```powershell
powershell -ExecutionPolicy Bypass -File scripts/backup_restore.ps1 -Mode Backup
```

预览还原到新电脑：

```powershell
powershell -ExecutionPolicy Bypass -File scripts/backup_restore.ps1 -Mode Restore -BackupPath "C:\path\to\WorkBuddy_Backup_yyyyMMdd-HHmmss" -DryRun
```

真实还原：

```powershell
powershell -ExecutionPolicy Bypass -File scripts/backup_restore.ps1 -Mode Restore -BackupPath "C:\path\to\WorkBuddy_Backup_yyyyMMdd-HHmmss"
```

修复缺失工作区引用：

```powershell
powershell -ExecutionPolicy Bypass -File scripts/backup_restore.ps1 -Mode Repair
```

`scripts/backup_restore.ps1` 会收集 `%APPDATA%\WorkBuddy`、`%LOCALAPPDATA%\WorkBuddy`、`%USERPROFILE%\.workbuddy`、`%USERPROFILE%\WorkBuddy`，并扫描 WorkBuddy 会话里引用的外部工作区。

## Windows WorkBuddy -> macOS WorkBuddy

1. 在 Windows 旧电脑用 `scripts/backup_restore.ps1 -Mode Backup` 生成备份。
2. 把备份目录复制到 macOS。
3. 用 `scripts/migrate_projects.py --dry-run` 预览 project slug 和路径替换。
4. 用 `scripts/merge_db.py --old-db ... --current-db ~/.workbuddy/workbuddy.db --map old=new --dry-run` 预览数据库合并。
5. 真实执行 `migrate_projects.py`、`merge_db.py` 后，再运行 `fix_sessions.py` 修复 `user_id`。
6. 将旧 Windows 路径映射到 macOS 真实路径，或创建占位目录/软链接。

常用命令：

```bash
python3 scripts/merge_db.py \
  --old-db "/path/to/WorkBuddy_Backup/DotWorkBuddy/workbuddy.db" \
  --current-db "$HOME/.workbuddy/workbuddy.db" \
  --map 'C:\Users\old=/Users/new' \
  --map 'c:\Users\old=/Users/new' \
  --map '旧主机名=新主机名' \
  --dry-run

python3 scripts/fix_sessions.py \
  --old-user-id OLD_UUID \
  --new-user-id NEW_UUID \
  --db "$HOME/.workbuddy/workbuddy.db" \
  --dry-run
```

确认预览无误后，去掉 `--dry-run` 真实执行。

## macOS WorkBuddy -> macOS WorkBuddy

备份：

```bash
bash scripts/macos_backup_restore.sh backup --dry-run
bash scripts/macos_backup_restore.sh backup --output "$HOME/Desktop"
```

还原：

```bash
bash scripts/macos_backup_restore.sh restore --backup /path/to/WorkBuddy_Backup_yyyyMMdd-HHmmss --dry-run
bash scripts/macos_backup_restore.sh restore --backup /path/to/WorkBuddy_Backup_yyyyMMdd-HHmmss
```

macOS 脚本覆盖：

- `~/.workbuddy`
- `~/WorkBuddy`
- `~/Library/Application Support/@genie/workbuddy-desktop`
- `~/Library/Logs/WorkBuddy`
- `~/Library/Caches/com.workbuddy.workbuddy*`
- `~/Library/Preferences/com.workbuddy.workbuddy*.plist`

还原前会把当前目标目录复制到 `_pre_restore_current_*`，便于回滚。

## 跨账号迁移聊天记录

跨账号/跨用户名时，历史对话可能已经复制成功，但侧边栏仍不显示。根因通常是旧会话仍属于旧账号 UUID。

已验证案例：旧 Windows WorkBuddy 登录账号 UUID 前缀为 `e925ea39-...`，当前 macOS WorkBuddy 登录账号 UUID 前缀为 `df4b91cc-...`。导入的 111 个会话仍保留旧 `e925ea39` 用户归属，WorkBuddy 侧边栏只显示当前 `df4b91cc` 账号的会话，因此旧历史不会出现在侧边栏。

查询旧/新 UUID：

```bash
sqlite3 "$HOME/.workbuddy/workbuddy.db" \
  "SELECT user_id, COUNT(*) FROM sessions GROUP BY user_id;"

sqlite3 "$HOME/.workbuddy/workbuddy.db" \
  "SELECT COUNT(*) FROM sessions WHERE user_id LIKE 'e925ea39%';"
```

修复归属：

```bash
python3 scripts/fix_sessions.py \
  --old-user-id OLD_UUID_FULL \
  --new-user-id NEW_UUID_FULL \
  --db "$HOME/.workbuddy/workbuddy.db" \
  --dry-run
```

确认 `user_id_updated` 符合预期后去掉 `--dry-run`。不要把 `e925ea39-...` 或 `df4b91cc-...` 这种前缀当成完整参数，执行时必须使用 SQL 查到的完整 UUID。脚本会同时填充旧版记录缺失的 `mode/source_mode`，并执行 WAL checkpoint。

## WorkBuddy -> Codex 原生侧栏导入

这是实验能力。Codex 官方导入流可导入受支持 Agent 的 setup、projects 和最近 chat sessions；如果 WorkBuddy 不在当前官方支持范围内，或官方导入没有检测到 WorkBuddy，再使用本 skill 的本地桥接脚本。先导出 WorkBuddy 到中间格式，再导入 Codex 本地历史。

```bash
python3 scripts/agent_chat_bridge.py export-workbuddy \
  --workbuddy-home "$HOME/.workbuddy" \
  --out /tmp/workbuddy-agent-export

python3 scripts/agent_chat_bridge.py import-codex \
  --export /tmp/workbuddy-agent-export \
  --codex-home "$HOME/.codex" \
  --limit 3 \
  --dry-run
```

真实导入必须在匹配的 `--dry-run` 后执行，并显式加 `--yes`：

```bash
python3 scripts/agent_chat_bridge.py import-codex \
  --export /tmp/workbuddy-agent-export \
  --codex-home "$HOME/.codex" \
  --limit 3 \
  --yes
```

导入器会生成 Codex rollout JSONL，插入 `state_5.sqlite/threads`，并更新 `external_agent_session_imports.json` 去重记录。写入前会备份目标数据库和导入记录文件。

## WorkBuddy -> Claude Code 原生侧栏导入

```bash
python3 scripts/agent_chat_bridge.py export-workbuddy \
  --workbuddy-home "$HOME/.workbuddy" \
  --out /tmp/workbuddy-agent-export

python3 scripts/agent_chat_bridge.py import-claude \
  --export /tmp/workbuddy-agent-export \
  --claude-home "$HOME/.claude" \
  --limit 3 \
  --dry-run
```

真实导入：

```bash
python3 scripts/agent_chat_bridge.py import-claude \
  --export /tmp/workbuddy-agent-export \
  --claude-home "$HOME/.claude" \
  --limit 3 \
  --yes
```

导入器会生成 `~/.claude/projects/<project-slug>/<session-id>.jsonl`，并追加 `history.jsonl` 入口。写入前会备份目标历史文件。

## 中间格式与后续 Agent 扩展

`agent_chat_bridge.py export-workbuddy` 输出：

- `agent-conversation-v1.jsonl`：一行一个会话，包含 source id、title、cwd、时间、模型、消息、事件计数和内容 hash。
- `manifest.json`：记录导出时间、会话数量和导出文件 hash。

后续接入 Cursor、OpenCode、Gemini CLI、其他 AI Agent 时，不要直接从 WorkBuddy 写每个目标格式。先导出 `agent-conversation-v1`，再新增 importer adapter。

## 验证清单

WorkBuddy：

```bash
sqlite3 "$HOME/.workbuddy/workbuddy.db" "PRAGMA integrity_check;"
sqlite3 "$HOME/.workbuddy/workbuddy.db" "SELECT COUNT(*) FROM sessions;"
sqlite3 "$HOME/.workbuddy/workbuddy.db" "SELECT user_id, COUNT(*) FROM sessions GROUP BY user_id;"
```

Codex：

```bash
sqlite3 "$HOME/.codex/state_5.sqlite" "PRAGMA integrity_check;"
sqlite3 "$HOME/.codex/state_5.sqlite" "SELECT COUNT(*) FROM threads;"
```

Claude Code：

```bash
find "$HOME/.claude/projects" -name '*.jsonl' | wc -l
python3 -m json.tool "$HOME/.claude/.workbuddy_imports.json" >/dev/null
```

更多坑点见 `references/gotchas.md`。如需要修改或扩展脚本，先读对应脚本顶部用法和安全限制。
