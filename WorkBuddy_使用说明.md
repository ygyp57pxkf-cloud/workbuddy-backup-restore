# WorkBuddy 备份还原快速说明

完整方案请看 `README.zh-CN.md`，英文说明请看 `README.md`。

## Windows 快速使用

1. 关闭 WorkBuddy。
2. 双击 `双击运行.cmd`。
3. 按菜单输入数字：
   - `1`：备份到当前用户桌面。
   - `2`：手动选择备份目录并还原。
   - `3`：自动还原当前目录或脚本目录里的最新备份。
   - `4`：预览本次会备份哪些内容。
   - `5`：手动选择备份目录并预览还原内容。
   - `6`：修复历史对话缺失的工作目录路径。
   - `7`：预览路径修复。

PowerShell 直接运行：

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\backup_restore.ps1 -Mode Backup
powershell -ExecutionPolicy Bypass -File .\scripts\backup_restore.ps1 -Mode Restore -BackupPath "C:\path\to\WorkBuddy_Backup_yyyyMMdd-HHmmss" -DryRun
```

## 跨账号聊天不可见

如果历史已经导入但侧栏看不到，先检查 `sessions.user_id` 是否仍是旧账号 UUID：

```bash
sqlite3 "$HOME/.workbuddy/workbuddy.db" "SELECT user_id, COUNT(*) FROM sessions GROUP BY user_id;"
```

确认后用完整 UUID 预览修复：

```bash
python3 scripts/fix_sessions.py --old-user-id OLD_UUID_FULL --new-user-id NEW_UUID_FULL --db "$HOME/.workbuddy/workbuddy.db" --dry-run
```

确认数量正确后去掉 `--dry-run`。

## macOS 和跨 Agent

- macOS 备份还原：`scripts/macos_backup_restore.sh`
- WorkBuddy 导入 Codex/Claude Code：`scripts/agent_chat_bridge.py`
- 已知坑点：`references/gotchas.md`
