# WorkBuddy 备份还原与聊天记录迁移方案

[English README](README.md)

这个仓库已经从单一 Windows 备份脚本升级为一整套 WorkBuddy 本地迁移方案：覆盖 Windows/macOS 备份还原、跨电脑迁移、跨账号聊天记录可见性修复、路径映射、SQLite 合并，以及把 WorkBuddy 历史导出到中间格式后实验性导入 Codex 或 Claude Code 原生侧栏。

适合这些场景：

- 换电脑后恢复 WorkBuddy 历史对话。
- Windows WorkBuddy 迁移到 Windows。
- Windows WorkBuddy 迁移到 macOS。
- macOS WorkBuddy 迁移到 macOS。
- 同一批聊天记录要跨 WorkBuddy 登录账号、跨用户名继续可见。
- 希望把 WorkBuddy 历史记录导入 Codex 或 Claude Code 的本地原生历史里。
- 后续想打通 Cursor、OpenCode、Gemini CLI 等类似 AI Agent 工具的聊天记录迁移。

## 原理

WorkBuddy 历史对话能不能在侧栏出现，不只取决于文件有没有复制过去。可靠迁移通常需要同时处理：

1. 文件树迁移：复制 `~/.workbuddy`、应用数据、projects、sessions、skills、logs、工作区和被引用的外部目录。
2. SQLite 合并：把旧 `workbuddy.db` 中需要的记录合并到当前库，而不是粗暴覆盖。
3. 路径映射：把旧用户名、旧盘符、旧主机名、旧挂载点改成新机器路径。
4. 用户 UUID 归属修复：跨账号迁移时，把旧 `sessions.user_id` 改成当前 WorkBuddy 登录账号 UUID。
5. WAL checkpoint：写库后执行 `PRAGMA wal_checkpoint(TRUNCATE)`，避免应用继续看到旧 WAL 状态。
6. 工作区路径兼容：旧工作区不存在时，用真实目录、占位目录、junction 或软链接兜底。

最关键的一点：跨账号迁移聊天记录不是单纯复制文件。旧会话仍属于旧账号 UUID 时，当前账号侧栏可能直接过滤掉它们。

已验证问题案例：旧 Windows WorkBuddy 登录账号 UUID 前缀是 `e925ea39-...`，当前 macOS WorkBuddy 登录账号 UUID 前缀是 `df4b91cc-...`。导入的 111 个会话虽然已经在数据库里，但 `sessions.user_id` 仍是旧的 `e925ea39` 归属，侧栏只显示当前 `df4b91cc` 账号的会话，所以看不到这 111 条历史。使用 `fix_sessions.py` 将完整旧 UUID 改成完整新 UUID 后，侧栏可见性恢复。

## 安全原则

- 写入前关闭 WorkBuddy、Codex、Claude Code。
- 所有还原、合并、原生导入先跑 `--dry-run`。
- 真实写入前脚本会备份目标数据库或目标目录。
- 不提交真实密码、API Key、Token、Cookie、私有数据库、原始聊天导出。
- Codex/Claude Code 原生导入属于实验能力，因为本地格式可能随版本变化。
- 大批量导入前，先复制 `~/.codex` 或 `~/.claude` 到临时目录验证 1 到 3 条记录。

## 目录结构

| 路径 | 说明 |
| --- | --- |
| `SKILL.md` | Codex skill 主入口和完整工作流 |
| `scripts/backup_restore.ps1` | Windows WorkBuddy 备份、还原、路径修复 |
| `scripts/macos_backup_restore.sh` | macOS WorkBuddy 备份、还原 |
| `scripts/merge_db.py` | 合并旧 WorkBuddy SQLite 记录 |
| `scripts/fix_sessions.py` | 修复跨账号 `sessions.user_id` 归属 |
| `scripts/migrate_projects.py` | 重写 project slug 和内部路径 |
| `scripts/fix_skill_paths.py` | 修复迁移后 skill 内硬编码路径 |
| `scripts/agent_chat_bridge.py` | WorkBuddy 导出中间格式，导入 Codex/Claude Code |
| `references/gotchas.md` | 已验证坑点和检查清单 |
| `WorkBuddy_BackupRestore.ps1` | 旧版兼容入口，转发到 `scripts/backup_restore.ps1` |
| `双击运行.cmd` | Windows 双击菜单入口 |

## Windows WorkBuddy 备份还原

备份：

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\backup_restore.ps1 -Mode Backup
```

也可以继续使用旧入口：

```powershell
powershell -ExecutionPolicy Bypass -File .\WorkBuddy_BackupRestore.ps1 -Mode Backup
```

预览还原：

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\backup_restore.ps1 `
  -Mode Restore `
  -BackupPath "C:\path\to\WorkBuddy_Backup_yyyyMMdd-HHmmss" `
  -DryRun
```

真实还原：

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\backup_restore.ps1 `
  -Mode Restore `
  -BackupPath "C:\path\to\WorkBuddy_Backup_yyyyMMdd-HHmmss"
```

修复历史对话缺失工作目录：

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\backup_restore.ps1 -Mode Repair
```

Windows 脚本会收集当前用户下常见 WorkBuddy 目录，包括 `%APPDATA%\WorkBuddy`、`%LOCALAPPDATA%\WorkBuddy`、`%USERPROFILE%\.workbuddy`、`%USERPROFILE%\WorkBuddy`，并扫描会话中引用的外部工作区。

## macOS WorkBuddy 备份还原

预览备份：

```bash
bash scripts/macos_backup_restore.sh backup --dry-run
```

备份到桌面：

```bash
bash scripts/macos_backup_restore.sh backup --output "$HOME/Desktop"
```

预览还原：

```bash
bash scripts/macos_backup_restore.sh restore \
  --backup /path/to/WorkBuddy_Backup_yyyyMMdd-HHmmss \
  --dry-run
```

真实还原：

```bash
bash scripts/macos_backup_restore.sh restore \
  --backup /path/to/WorkBuddy_Backup_yyyyMMdd-HHmmss
```

macOS 脚本会检查这些存在的路径：

- `~/.workbuddy`
- `~/WorkBuddy`
- `~/Library/Application Support/@genie/workbuddy-desktop`
- `~/Library/Logs/WorkBuddy`
- `~/Library/Caches/com.workbuddy.workbuddy*`
- `~/Library/Preferences/com.workbuddy.workbuddy*.plist`

真实还原前会生成 `_pre_restore_current_*` 安全备份。

## Windows WorkBuddy 迁移到 macOS WorkBuddy

1. 在 Windows 旧电脑用 `scripts/backup_restore.ps1 -Mode Backup` 生成备份。
2. 把备份目录复制到 macOS。
3. 用 `scripts/migrate_projects.py --dry-run` 预览 project slug 和路径替换。
4. 用 `scripts/merge_db.py --dry-run` 预览数据库合并。
5. 真实执行 project 迁移和数据库合并。
6. 如果源账号和目标账号不同，运行 `scripts/fix_sessions.py` 修复 `user_id`。
7. 把旧工作区路径映射到 macOS 真实目录，或创建占位目录/软链接。

数据库合并预览示例：

```bash
python3 scripts/merge_db.py \
  --old-db "/path/to/WorkBuddy_Backup/DotWorkBuddy/workbuddy.db" \
  --current-db "$HOME/.workbuddy/workbuddy.db" \
  --map 'C:\Users\old=/Users/new' \
  --map 'c:\Users\old=/Users/new' \
  --dry-run
```

确认预览无误后去掉 `--dry-run`。

## 跨账号/跨用户名迁移聊天记录

先查当前数据库里有哪些账号归属：

```bash
sqlite3 "$HOME/.workbuddy/workbuddy.db" \
  "SELECT user_id, COUNT(*) FROM sessions GROUP BY user_id;"
```

预览修复：

```bash
python3 scripts/fix_sessions.py \
  --old-user-id OLD_UUID_FULL \
  --new-user-id NEW_UUID_FULL \
  --db "$HOME/.workbuddy/workbuddy.db" \
  --dry-run
```

确认 `user_id_updated` 数量符合预期后，去掉 `--dry-run`：

```bash
python3 scripts/fix_sessions.py \
  --old-user-id OLD_UUID_FULL \
  --new-user-id NEW_UUID_FULL \
  --db "$HOME/.workbuddy/workbuddy.db"
```

必须使用 SQL 查出来的完整 UUID。不要把 `e925ea39-...` 或 `df4b91cc-...` 这种前缀当成参数。

## WorkBuddy 导入 Codex 原生侧栏

优先尝试 OpenAI 官方 Codex import 流程；如果官方当前未覆盖 WorkBuddy，或没有检测到你的 WorkBuddy 本地数据，再使用本仓库的桥接脚本。官方入口：<https://developers.openai.com/codex/import>。

导出 WorkBuddy：

```bash
python3 scripts/agent_chat_bridge.py export-workbuddy \
  --workbuddy-home "$HOME/.workbuddy" \
  --out /tmp/workbuddy-agent-export
```

预览导入 Codex：

```bash
python3 scripts/agent_chat_bridge.py import-codex \
  --export /tmp/workbuddy-agent-export \
  --codex-home "$HOME/.codex" \
  --limit 3 \
  --dry-run
```

真实导入必须在预览之后执行，并显式加 `--yes`：

```bash
python3 scripts/agent_chat_bridge.py import-codex \
  --export /tmp/workbuddy-agent-export \
  --codex-home "$HOME/.codex" \
  --limit 3 \
  --yes
```

导入器会生成 Codex rollout JSONL，插入 `state_5.sqlite/threads`，并写入 `external_agent_session_imports.json` 去重记录。写入前会备份目标数据库和导入记录。

## WorkBuddy 导入 Claude Code 原生侧栏

Claude Code 本地 transcript 属于高敏感聊天历史。Anthropic 官方文档说明 Claude Code 本地 transcript 通常位于 `~/.claude/projects/`，请按私有数据处理。官方说明：<https://docs.anthropic.com/en/docs/claude-code/data-usage>。

导出 WorkBuddy：

```bash
python3 scripts/agent_chat_bridge.py export-workbuddy \
  --workbuddy-home "$HOME/.workbuddy" \
  --out /tmp/workbuddy-agent-export
```

预览导入 Claude Code：

```bash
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

导入器会生成 `~/.claude/projects/<project-slug>/<session-id>.jsonl`，并可追加 `history.jsonl` 最近入口。写入前会备份目标历史文件。

## 打通更多 AI Agent 聊天记录迁移

本仓库用 `agent-conversation-v1.jsonl` 作为中间格式：

- `agent-conversation-v1.jsonl`：一行一个会话，包含 source id、title、cwd、时间、模型、消息、事件计数和内容 hash。
- `manifest.json`：记录导出时间、会话数量和导出文件 hash。

后续接入 Cursor、OpenCode、Gemini CLI 或其他 AI Agent 时，建议新增 importer/exporter adapter，不要把每个目标格式都直接耦合到 WorkBuddy 内部结构。

## 验证命令

Python 脚本语法：

```bash
python3 -m py_compile scripts/*.py
```

Shell 脚本语法：

```bash
bash -n scripts/macos_backup_restore.sh
```

WorkBuddy 数据库：

```bash
sqlite3 "$HOME/.workbuddy/workbuddy.db" "PRAGMA integrity_check;"
sqlite3 "$HOME/.workbuddy/workbuddy.db" "SELECT user_id, COUNT(*) FROM sessions GROUP BY user_id;"
```

Codex 数据库：

```bash
sqlite3 "$HOME/.codex/state_5.sqlite" "PRAGMA integrity_check;"
sqlite3 "$HOME/.codex/state_5.sqlite" "SELECT COUNT(*) FROM threads;"
```

Claude Code 导入记录：

```bash
python3 -m json.tool "$HOME/.claude/.workbuddy_imports.json" >/dev/null
find "$HOME/.claude/projects" -name '*.jsonl' | wc -l
```

## 已知限制

- WorkBuddy、Codex、Claude Code 的本地格式都可能变动。
- Codex/Claude Code 原生侧栏导入是实验性本地兼容层，不是官方迁移保证。
- 本仓库不会绕过登录、订阅、账号权限或云端访问控制。
- 本仓库只处理本机文件和数据库，不同步云端状态。
- 当前仓库未指定许可证，公开二次分发或商业使用前请自行确认授权要求。

处理真实数据前，建议先读 [references/gotchas.md](references/gotchas.md)。
