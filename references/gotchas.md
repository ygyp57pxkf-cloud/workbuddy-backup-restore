# WorkBuddy 迁移关键坑点

本文件记录已验证迁移中遇到的高风险点。处理真实数据前先备份，内部原生导入先在临时副本验证。

## G1: 侧边栏不显示历史对话

现象：迁移后 WorkBuddy 侧边栏没有旧对话。

根因：`sessions.user_id` 仍是旧账号 UUID，当前账号侧边栏会过滤掉这些记录。

已验证案例：旧 Windows WorkBuddy 登录账号 UUID 前缀为 `e925ea39-...`，当前 macOS WorkBuddy 登录账号 UUID 前缀为 `df4b91cc-...`。导入后的 111 个会话仍是旧 `e925ea39` 归属，因此侧边栏只显示当前账号会话，看不到这 111 条历史。

处理：用 `fix_sessions.py --old-user-id OLD --new-user-id NEW --dry-run` 预览，再真实执行。

判断命令：

```bash
sqlite3 "$HOME/.workbuddy/workbuddy.db" \
  "SELECT user_id, COUNT(*) FROM sessions GROUP BY user_id;"
```

修复命令：

```bash
python3 scripts/fix_sessions.py \
  --old-user-id OLD_UUID_FULL \
  --new-user-id NEW_UUID_FULL \
  --db "$HOME/.workbuddy/workbuddy.db" \
  --dry-run
```

确认预览中的 `user_id_updated` 是预期数量后，再去掉 `--dry-run`。执行时必须使用完整 UUID，不能只传 `e925ea39-...` 这种前缀。

## G2: SQLite WAL 修改不可见

现象：SQL 已更新，但应用或查询仍看到旧值。

根因：SQLite WAL 文件未 checkpoint，或者 WorkBuddy 仍在运行。

处理：退出 WorkBuddy 后操作；脚本写入后执行 `PRAGMA wal_checkpoint(TRUNCATE)`；必要时重启应用。

## G3: 路径格式多样化

Windows 路径常见变体：

- `C:\Users\old\`
- `c:\Users\old\`
- `C:/Users/old/`
- `c:/Users/old/`
- `C:\\Users\\old\\`
- `c:\\Users\\old\\`

处理：不要只替换一种写法；用 `merge_db.py --map old=new` 重复传入多组映射。不要全局替换纯用户名，避免误伤聊天正文中的人名。

## G4: 项目目录名含路径编码

现象：项目 JSONL 复制了，但 WorkBuddy 不识别。

根因：`~/.workbuddy/projects/` 下目录名是工作区路径 slug，例如 `c-Users-Kinter-Desktop-project`。

处理：用 `migrate_projects.py` 重命名 slug，并替换 JSON/JSONL/Markdown 内的路径。

## G5: robocopy 退出码不是普通语义

`robocopy` 返回 0-7 通常都表示可接受成功，8 及以上才是失败。Windows 脚本按 `< 8` 判断。

## G6: 镜像还原会覆盖当前数据

`backup_restore.ps1 -Mode Restore` 使用镜像语义；macOS restore 也会把备份内容写回目标。真实还原前必须保留 `_pre_restore_current_*` 安全备份。

## G7: 旧版记录缺少 mode/source_mode

旧版 WorkBuddy 可能留下 `mode`、`source_mode` 为 NULL 的会话。新版 UI 可能依赖这些字段。

处理：`fix_sessions.py` 会把普通会话填成 `mode='craft'`、`source_mode='working'`，把自动化会话填成 `mode='auto'`。

## G8: 外部工作区未被标准目录覆盖

WorkBuddy 会话可能引用 `D:\projects`、`Z:\动漫`、`/Volumes/...` 等外部目录。

处理：Windows 备份脚本会扫描 sessions/projects/artifact-index 中的引用目录；macOS 迁移时仍需核对这些目录在新机器上是否存在。

## G9: 外部盘符或挂载点变化

现象：历史会话报“工作目录或文件已重命名或者删除”。

处理：

- Windows：保持相同盘符，或用 `backup_restore.ps1 -Mode Repair` 创建 junction。
- macOS：保持相同挂载点，或创建软链接/占位目录；未确认源文件时标注“待确认”，不要假装已恢复。

## G10: skill 文件里硬编码旧路径

迁移 skills 后可能仍引用旧 Python、旧虚拟环境或旧项目路径。

处理：先跑 `grep -rl "旧用户名" ~/.workbuddy/skills/`，再用 `fix_skill_paths.py` 或手动增量修改。

## G11: macOS WorkBuddy 数据不只在 ~/.workbuddy

macOS 上还可能有：

- `~/WorkBuddy`
- `~/Library/Application Support/@genie/workbuddy-desktop`
- `~/Library/Logs/WorkBuddy`
- `~/Library/Caches/com.workbuddy.workbuddy*`
- `~/Library/Preferences/com.workbuddy.workbuddy*.plist`

处理：用 `macos_backup_restore.sh backup --dry-run` 预览实际存在的路径，再备份。

## G12: macOS 权限、隔离属性和网络卷

从 U 盘、SMB、外接盘复制来的文件可能带有权限、扩展属性或网络卷路径差异。

处理：优先用 `rsync -a` 或 `ditto`；还原后检查文件拥有者、可读写权限和挂载路径。不要把 Keychain 密码写入脚本。

## G13: Codex 原生导入格式会漂移

Codex 本地历史至少涉及 `state_5.sqlite`、`~/.codex/sessions/**/*.jsonl` 和导入记录。版本升级可能新增字段或改变侧栏索引策略。

处理：`agent_chat_bridge.py import-codex --dry-run` 先检查目标库；真实写入前备份 `state_5.sqlite` 和 `external_agent_session_imports.json`。大批量导入前先用 `--limit 3`。

## G14: Claude Code 原生导入格式会漂移

Claude Code 官方说明本地 transcript 明文缓存通常在 `~/.claude/projects/`，并可能用 `history.jsonl` 提供最近入口。该目录包含聊天正文，按高敏感本地历史处理。

处理：`agent_chat_bridge.py import-claude --dry-run` 先生成计划；真实导入前备份 `history.jsonl` 和导入记录。导入后打开 Claude Code 验证 UI 可见性。

## G15: 原生导入不是事实源整合

把 WorkBuddy 聊天塞进 Codex/Claude 原生侧栏，只解决“可见和可检索”。长期项目事实仍应回写 Obsidian 项目页、任务页或记忆页。

处理：原生导入后，对重要项目继续做摘要沉淀，不把各 Agent 历史当唯一事实源。

## 检查清单

WorkBuddy：

- [ ] `sqlite3 ~/.workbuddy/workbuddy.db "PRAGMA integrity_check;"` 返回 `ok`
- [ ] `SELECT user_id, COUNT(*) FROM sessions GROUP BY user_id;` 符合当前账号预期
- [ ] `SELECT COUNT(*) FROM sessions WHERE cwd LIKE '%旧用户名%';` 返回 0 或残留均已解释
- [ ] `~/.workbuddy/projects/` 目录数与备份/导出统计匹配
- [ ] 重启 WorkBuddy 后旧历史对话可见

Codex：

- [ ] `sqlite3 ~/.codex/state_5.sqlite "PRAGMA integrity_check;"` 返回 `ok`
- [ ] 导入前后 `threads` 数量增加符合预期
- [ ] 生成的 rollout JSONL 能逐行 `json.loads`
- [ ] `external_agent_session_imports.json` 有去重记录

Claude Code：

- [ ] `~/.claude/projects/` 下新增 JSONL 条数符合预期
- [ ] `~/.claude/.workbuddy_imports.json` 可被 `python3 -m json.tool` 解析
- [ ] `history.jsonl` 追加了入口且可逐行解析
