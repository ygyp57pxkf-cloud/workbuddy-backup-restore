<#
Backward-compatible launcher.

The maintained Windows implementation now lives at:
  scripts\backup_restore.ps1

Existing commands that call .\WorkBuddy_BackupRestore.ps1 still work and are
forwarded to the maintained script.
#>

$ErrorActionPreference = 'Stop'

$ScriptPath = Join-Path $PSScriptRoot 'scripts\backup_restore.ps1'

if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
    Write-Error "Cannot find maintained script: $ScriptPath"
    exit 1
}

& $ScriptPath @args
exit $LASTEXITCODE
