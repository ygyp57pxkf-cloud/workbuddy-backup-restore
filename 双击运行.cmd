@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

echo WorkBuddy 备份 / 还原 / 修复工具
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0WorkBuddy_BackupRestore.ps1"

echo.
echo 已结束。按任意键关闭窗口。
pause >nul
