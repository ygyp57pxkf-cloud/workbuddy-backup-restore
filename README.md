# WorkBuddy Backup Restore Script

一个用于备份、还原和修复 WorkBuddy 用户数据的 Windows PowerShell 工具。

## 功能

- 备份当前 Windows 用户下常见的 WorkBuddy 数据目录。
- 还原指定备份目录到当前用户环境。
- 还原前可自动保存当前目标目录，方便回退。
- 支持 Dry Run 预览，不改动文件。
- 支持修复历史对话中缺失的工作目录路径。
- 使用 `robocopy` 复制目录，能更可靠地处理隐藏文件、空目录和深层目录。

## 文件说明

| 文件 | 说明 |
| --- | --- |
| `WorkBuddy_BackupRestore.ps1` | 主 PowerShell 脚本 |
| `双击运行.cmd` | 双击启动菜单 |
| `WorkBuddy_使用说明.md` | 简短中文使用说明 |

## 快速开始

1. 关闭 WorkBuddy。
2. 双击 `双击运行.cmd`。
3. 按菜单输入数字：
   - `1`：立即备份到当前用户桌面
   - `2`：手动选择备份目录并还原
   - `3`：自动还原当前目录或脚本目录里的最新备份
   - `4`：预览本次会备份哪些内容
   - `5`：手动选择备份目录并预览还原内容
   - `6`：修复历史对话缺失的工作目录路径
   - `7`：预览历史对话路径修复

也可以在 PowerShell 中直接运行：

```powershell
powershell -ExecutionPolicy Bypass -File .\WorkBuddy_BackupRestore.ps1
```

## 常用命令

备份：

```powershell
powershell -ExecutionPolicy Bypass -File .\WorkBuddy_BackupRestore.ps1 -Mode Backup
```

还原：

```powershell
powershell -ExecutionPolicy Bypass -File .\WorkBuddy_BackupRestore.ps1 -Mode Restore -BackupPath "C:\Path\WorkBuddy_Backup_20260528-094554"
```

预览还原，不改动文件：

```powershell
powershell -ExecutionPolicy Bypass -File .\WorkBuddy_BackupRestore.ps1 -Mode Restore -BackupPath "C:\Path\WorkBuddy_Backup_20260528-094554" -DryRun
```

修复历史对话路径：

```powershell
powershell -ExecutionPolicy Bypass -File .\WorkBuddy_BackupRestore.ps1 -Mode Repair
```

## 默认备份范围

脚本会尝试备份当前用户下这些常见位置：

- `%APPDATA%\WorkBuddy`
- `%LOCALAPPDATA%\WorkBuddy`
- `%USERPROFILE%\AppData\LocalLow\WorkBuddy`
- `%USERPROFILE%\.workbuddy`
- `%USERPROFILE%\WorkBuddy`

默认也会尝试包含旧版或关联的 CodeBuddy 目录。如果不需要，可以加：

```powershell
-NoLegacyCodeBuddy
```

## 安全提示

- 还原前请先关闭 WorkBuddy。
- 第一次还原建议先使用 `-DryRun` 预览。
- 还原时默认会先备份当前目标目录，除非使用 `-NoSafetyBackup`。
- 本工具只面向当前 Windows 用户的数据目录，不建议用于系统目录或整盘备份。

## License

未指定许可证。公开使用或二次分发前请自行确认授权要求。
