<#
WorkBuddy backup/restore script for the current Windows user.

What it does:
- Backs up WorkBuddy user data, conversation history, config, local DBs, logs,
  extensions, projects, and workspace folders from common current-user paths.
- Restores from the backup folder in the current/script directory first.
- If no backup is found nearby, asks for a full backup folder path.
- Uses robocopy instead of Copy-Item so hidden files, empty folders, database
  files, and deep trees are copied more reliably.

Usage:
  powershell -ExecutionPolicy Bypass -File .\WorkBuddy_BackupRestore.ps1
  powershell -ExecutionPolicy Bypass -File .\WorkBuddy_BackupRestore.ps1 -Mode Backup
  powershell -ExecutionPolicy Bypass -File .\WorkBuddy_BackupRestore.ps1 -Mode Restore
  powershell -ExecutionPolicy Bypass -File .\WorkBuddy_BackupRestore.ps1 -Mode Restore -DryRun
  powershell -ExecutionPolicy Bypass -File .\WorkBuddy_BackupRestore.ps1 -Mode Restore -BackupPath "C:\Path\WorkBuddy_Backup_20260528-094554"
#>

[CmdletBinding()]
param(
    [ValidateSet('Menu', 'Backup', 'Restore', 'Repair')]
    [string]$Mode = 'Menu',

    [string]$BackupPath,

    [string]$BackupParent,

    [switch]$NoSafetyBackup,

    [switch]$NoLegacyCodeBuddy,

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

function Write-Info {
    param([string]$Message)
    Write-Host $Message -ForegroundColor Cyan
}

function Write-Ok {
    param([string]$Message)
    Write-Host $Message -ForegroundColor Green
}

function Write-Warn {
    param([string]$Message)
    Write-Host $Message -ForegroundColor Yellow
}

function Write-Bad {
    param([string]$Message)
    Write-Host $Message -ForegroundColor Red
}

function Show-FolderPicker {
    param(
        [string]$Description,
        [string]$InitialDirectory
    )

    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
        $dialog.Description = $Description
        $dialog.ShowNewFolderButton = $false

        if ((-not [string]::IsNullOrWhiteSpace($InitialDirectory)) -and
            (Test-Path -LiteralPath $InitialDirectory -PathType Container)) {
            $dialog.SelectedPath = $InitialDirectory
        }

        $result = $dialog.ShowDialog()
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
            return $dialog.SelectedPath
        }
    }
    catch {
        Write-Warn 'Folder picker is not available in this PowerShell session.'
    }

    return $null
}

function Expand-EnvPath {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $null
    }

    return [Environment]::ExpandEnvironmentVariables($Path)
}

function Normalize-PathText {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $null
    }

    try {
        return ([IO.Path]::GetFullPath($Path)).TrimEnd('\')
    }
    catch {
        return $Path.TrimEnd('\')
    }
}

function ConvertTo-SafeName {
    param([string]$Text)

    $safe = $Text -replace '[<>:"/\\|?*\s]+', '_'
    $safe = $safe.Trim('_')

    if ([string]::IsNullOrWhiteSpace($safe)) {
        $safe = 'Item'
    }

    if ($safe.Length -gt 80) {
        $safe = $safe.Substring(0, 80).TrimEnd('_')
    }

    return $safe
}

function Get-ShortHash {
    param([string]$Text)

    $sha1 = [System.Security.Cryptography.SHA1]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $hash = $sha1.ComputeHash($bytes)
        return (($hash | Select-Object -First 6 | ForEach-Object { $_.ToString('x2') }) -join '')
    }
    finally {
        $sha1.Dispose()
    }
}

function Add-BackupMapping {
    param(
        [System.Collections.ArrayList]$List,
        [hashtable]$Seen,
        [string]$Label,
        [string]$TargetTemplate,
        [string]$Note
    )

    $path = Expand-EnvPath $TargetTemplate
    if ([string]::IsNullOrWhiteSpace($path)) {
        return
    }

    $normalized = Normalize-PathText $path
    $key = $normalized.ToLowerInvariant()
    if ($Seen.ContainsKey($key)) {
        return
    }

    $Seen[$key] = $true
    [void]$List.Add([pscustomobject]@{
        Label          = $Label
        TargetTemplate = $TargetTemplate
        SourcePath      = $path
        Note            = $Note
    })
}

function Get-WorkBuddyMappings {
    $list = New-Object System.Collections.ArrayList
    $seen = @{}

    Add-BackupMapping $list $seen 'AppData_WorkBuddy' '%APPDATA%\WorkBuddy' 'Main roaming user data'
    Add-BackupMapping $list $seen 'LocalAppData_WorkBuddy' '%LOCALAPPDATA%\WorkBuddy' 'Local user data'
    Add-BackupMapping $list $seen 'LocalLow_WorkBuddy' '%USERPROFILE%\AppData\LocalLow\WorkBuddy' 'LocalLow user data'
    Add-BackupMapping $list $seen 'DotWorkBuddy' '%USERPROFILE%\.workbuddy' 'CLI/app home, sessions, memory, plugins, projects'
    Add-BackupMapping $list $seen 'WorkBuddy_Workspace' '%USERPROFILE%\WorkBuddy' 'Default WorkBuddy workspace'

    if (-not $NoLegacyCodeBuddy) {
        Add-BackupMapping $list $seen 'AppData_CodeBuddy' '%APPDATA%\CodeBuddy' 'Legacy/related CodeBuddy data, if present'
        Add-BackupMapping $list $seen 'AppData_CodeBuddyExtension' '%APPDATA%\CodeBuddyExtension' 'Legacy/related CodeBuddy extension data, if present'
        Add-BackupMapping $list $seen 'LocalAppData_CodeBuddy' '%LOCALAPPDATA%\CodeBuddy' 'Legacy/related CodeBuddy local data, if present'
        Add-BackupMapping $list $seen 'DotCodeBuddy' '%USERPROFILE%\.codebuddy' 'Legacy/related CodeBuddy home, if present'
        Add-BackupMapping $list $seen 'CodeBuddy_Workspace' '%USERPROFILE%\CodeBuddy' 'Legacy/related CodeBuddy workspace, if present'
    }

    $dynamicRoots = @(
        @{ Name = 'AppData'; Template = '%APPDATA%' },
        @{ Name = 'LocalAppData'; Template = '%LOCALAPPDATA%' },
        @{ Name = 'UserProfile'; Template = '%USERPROFILE%' }
    )

    foreach ($root in $dynamicRoots) {
        $rootPath = Expand-EnvPath $root.Template
        if (-not (Test-Path -LiteralPath $rootPath -PathType Container)) {
            continue
        }

        $matches = Get-ChildItem -LiteralPath $rootPath -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '(?i)workbuddy' }

        foreach ($match in $matches) {
            $label = 'Auto_{0}_{1}' -f $root.Name, (ConvertTo-SafeName $match.Name)
            $template = Join-Path $root.Template $match.Name
            Add-BackupMapping $list $seen $label $template 'Auto-detected WorkBuddy-named folder'
        }
    }

    return @($list)
}

function Test-PathUnderRoot {
    param(
        [string]$Path,
        [string]$Root
    )

    if ([string]::IsNullOrWhiteSpace($Path) -or [string]::IsNullOrWhiteSpace($Root)) {
        return $false
    }

    $pathFull = Normalize-PathText $Path
    $rootFull = Normalize-PathText $Root

    return (($pathFull -ieq $rootFull) -or
        $pathFull.StartsWith(($rootFull + '\'), [System.StringComparison]::OrdinalIgnoreCase))
}

function Test-SafeReferencedWorkspacePath {
    param([string]$Path)

    $full = Normalize-PathText $Path
    if ([string]::IsNullOrWhiteSpace($full)) {
        return $false
    }

    $root = [IO.Path]::GetPathRoot($full)
    if (($full -ieq (Normalize-PathText $root)) -or ($full -match '^[A-Za-z]:\\?$')) {
        return $false
    }

    $blockedExact = @(
        $env:USERPROFILE,
        $env:APPDATA,
        $env:LOCALAPPDATA,
        "$env:USERPROFILE\Documents",
        "$env:USERPROFILE\Desktop"
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

    foreach ($item in $blockedExact) {
        if ($full -ieq (Normalize-PathText $item)) {
            return $false
        }
    }

    $blockedRoots = @(
        $env:WINDIR,
        $env:ProgramFiles,
        ${env:ProgramFiles(x86)}
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

    foreach ($item in $blockedRoots) {
        if (Test-PathUnderRoot $full $item) {
            return $false
        }
    }

    return $true
}

function ConvertTo-ExistingFolderPath {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $null
    }

    $text = $Value.Trim()

    if ($text -match '^(?i)file:///') {
        try {
            $uri = [Uri]$text
            if ($uri.IsFile) {
                $text = $uri.LocalPath
            }
        }
        catch {
            $text = [Uri]::UnescapeDataString(($text -replace '^(?i)file:///', '') -replace '/', '\')
        }
    }
    else {
        $text = $text -replace '/', '\'
    }

    if ($text -notmatch '^[A-Za-z]:\\') {
        return $null
    }

    try {
        $full = [IO.Path]::GetFullPath($text)
    }
    catch {
        return $null
    }

    if (Test-Path -LiteralPath $full -PathType Container) {
        return (Normalize-PathText $full)
    }

    if (Test-Path -LiteralPath $full -PathType Leaf) {
        return (Normalize-PathText ([IO.Path]::GetDirectoryName($full)))
    }

    return $null
}

function Get-JsonValuesByName {
    param(
        $Node,
        [string[]]$Names
    )

    if ($null -eq $Node) {
        return
    }

    if ($Node -is [string]) {
        return
    }

    if ($Node -is [System.Collections.IEnumerable] -and
        -not ($Node -is [System.Collections.IDictionary])) {
        foreach ($item in $Node) {
            Get-JsonValuesByName -Node $item -Names $Names
        }
        return
    }

    foreach ($prop in $Node.PSObject.Properties) {
        if ($Names -contains $prop.Name) {
            if ($prop.Value -is [string]) {
                $prop.Value
            }
        }

        Get-JsonValuesByName -Node $prop.Value -Names $Names
    }
}

function Get-ReferencedWorkspaceMappings {
    param([object[]]$ExistingMappings)

    $workBuddyHome = Join-Path $env:USERPROFILE '.workbuddy'
    $list = New-Object System.Collections.ArrayList
    $seen = @{}
    $candidateFolders = @{}

    if (-not (Test-Path -LiteralPath $workBuddyHome -PathType Container)) {
        return @()
    }

    $existingRoots = @($ExistingMappings |
        Where-Object { Test-Path -LiteralPath $_.SourcePath -PathType Container } |
        ForEach-Object { Normalize-PathText $_.SourcePath })

    $jsonFiles = New-Object System.Collections.ArrayList
    $scanFolders = @(
        @{ Path = (Join-Path $workBuddyHome 'sessions'); Filter = '*.json'; Recurse = $false },
        @{ Path = (Join-Path $workBuddyHome 'projects'); Filter = '*.meta.json'; Recurse = $true },
        @{ Path = (Join-Path $workBuddyHome '.migration-history'); Filter = '*.json'; Recurse = $false },
        @{ Path = (Join-Path $workBuddyHome 'artifact-index'); Filter = '*.json'; Recurse = $false },
        @{ Path = (Join-Path $workBuddyHome 'tasks'); Filter = '*.json'; Recurse = $true }
    )

    foreach ($scan in $scanFolders) {
        if (-not (Test-Path -LiteralPath $scan.Path -PathType Container)) {
            continue
        }

        $files = Get-ChildItem -LiteralPath $scan.Path -File -Force -Filter $scan.Filter -Recurse:([bool]$scan.Recurse) -ErrorAction SilentlyContinue
        foreach ($file in $files) {
            [void]$jsonFiles.Add($file.FullName)
        }
    }

    $propertyNames = @('cwd', 'targetProject', 'sourceWorkspace', 'workspace', 'workspacePath', 'projectPath', 'path', 'uri')

    foreach ($file in $jsonFiles) {
        try {
            $json = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        catch {
            continue
        }

        foreach ($value in Get-JsonValuesByName -Node $json -Names $propertyNames) {
            $folder = ConvertTo-ExistingFolderPath $value
            if ([string]::IsNullOrWhiteSpace($folder)) {
                continue
            }

            if (-not (Test-SafeReferencedWorkspacePath $folder)) {
                continue
            }

            $alreadyCovered = $false
            foreach ($root in $existingRoots) {
                if (Test-PathUnderRoot $folder $root) {
                    $alreadyCovered = $true
                    break
                }
            }

            if ($alreadyCovered) {
                continue
            }

            $candidateFolders[(Normalize-PathText $folder).ToLowerInvariant()] = $folder
        }
    }

    $selectedRoots = New-Object System.Collections.ArrayList
    foreach ($folder in ($candidateFolders.Values | Sort-Object { $_.Length }, { $_ })) {
        $coveredBySelected = $false
        foreach ($selected in $selectedRoots) {
            if (Test-PathUnderRoot $folder $selected) {
                $coveredBySelected = $true
                break
            }
        }

        if ($coveredBySelected) {
            continue
        }

        [void]$selectedRoots.Add($folder)

        $hash = Get-ShortHash $folder
        $safeName = ConvertTo-SafeName $folder
        $label = Join-Path 'Referenced_Workspaces' ("{0}_{1}" -f $hash, $safeName)

        Add-BackupMapping $list $seen $label $folder 'Workspace folder referenced by WorkBuddy conversations'
    }

    return @($list)
}

function Get-DirectoryStats {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        return [pscustomobject]@{ Files = 0; Dirs = 0; Bytes = [int64]0 }
    }

    $items = @(Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue)
    $files = @($items | Where-Object { -not $_.PSIsContainer })
    $dirs = @($items | Where-Object { $_.PSIsContainer })
    $bytes = ($files | Measure-Object -Property Length -Sum).Sum

    if ($null -eq $bytes) {
        $bytes = 0
    }

    return [pscustomobject]@{
        Files = [int]$files.Count
        Dirs  = [int]$dirs.Count
        Bytes = [int64]$bytes
    }
}

function Invoke-RobocopyDirectory {
    param(
        [string]$Source,
        [string]$Destination,
        [string]$LogPath,
        [switch]$Mirror
    )

    if (-not (Test-Path -LiteralPath $Source -PathType Container)) {
        throw "Source folder does not exist: $Source"
    }

    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $LogPath) | Out-Null

    $args = @($Source, $Destination)

    if ($Mirror) {
        $args += '/MIR'
    }
    else {
        $args += '/E'
    }

    $args += @(
        '/COPY:DAT',
        '/DCOPY:DAT',
        '/XJ',
        '/FFT',
        '/R:2',
        '/W:1',
        '/MT:8',
        '/NP',
        '/TEE',
        "/LOG+:$LogPath"
    )

    & robocopy @args
    $code = $LASTEXITCODE

    return [pscustomobject]@{
        ExitCode = $code
        Success  = ($code -lt 8)
    }
}

function Wait-WorkBuddyClosed {
    $processNames = @('WorkBuddy')

    if (-not $NoLegacyCodeBuddy) {
        $processNames += 'CodeBuddy'
    }

    while ($true) {
        $running = @(Get-Process -ErrorAction SilentlyContinue |
            Where-Object { $processNames -contains $_.ProcessName } |
            Select-Object -ExpandProperty ProcessName -Unique)

        if ($running.Count -eq 0) {
            return
        }

        Write-Warn ("Close these processes before continuing: {0}" -f ($running -join ', '))
        $answer = Read-Host 'Press Enter after closing them, or type Q to quit'

        if ($answer -match '^[Qq]$') {
            throw 'Stopped by user because WorkBuddy/CodeBuddy is still running.'
        }
    }
}

function Get-DefaultBackupParent {
    if (-not [string]::IsNullOrWhiteSpace($BackupParent)) {
        return (Normalize-PathText (Expand-EnvPath $BackupParent))
    }

    $desktop = [Environment]::GetFolderPath('Desktop')
    if (-not [string]::IsNullOrWhiteSpace($desktop)) {
        return $desktop
    }

    if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
        return $PSScriptRoot
    }

    return (Get-Location).Path
}

function Start-WorkBuddyBackup {
    $mappings = @(Get-WorkBuddyMappings)
    $referencedMappings = @(Get-ReferencedWorkspaceMappings -ExistingMappings $mappings)
    $mappings = @($mappings + $referencedMappings)

    if ($DryRun) {
        Write-Info 'Dry run: backup source preview only. No files will be copied.'
        if ($referencedMappings.Count -gt 0) {
            Write-Info ("Referenced workspace folders found: {0}" -f $referencedMappings.Count)
        }
        foreach ($mapping in $mappings) {
            if (Test-Path -LiteralPath $mapping.SourcePath -PathType Container) {
                $stats = Get-DirectoryStats $mapping.SourcePath
                Write-Ok ("Would backup [{0}]: {1} ({2} files, {3} dirs, {4} bytes)" -f $mapping.Label, $mapping.SourcePath, $stats.Files, $stats.Dirs, $stats.Bytes)
            }
            else {
                Write-Warn ("Would skip missing [{0}]: {1}" -f $mapping.Label, $mapping.SourcePath)
            }
        }
        return
    }

    Wait-WorkBuddyClosed

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

    if (-not [string]::IsNullOrWhiteSpace($BackupPath)) {
        $backupRoot = Normalize-PathText (Expand-EnvPath $BackupPath)
    }
    else {
        $backupRoot = Join-Path (Get-DefaultBackupParent) ("WorkBuddy_Backup_{0}" -f $stamp)
    }

    New-Item -ItemType Directory -Force -Path $backupRoot | Out-Null
    $logPath = Join-Path $backupRoot 'backup-restore.log'
    $entries = New-Object System.Collections.ArrayList

    Write-Info "Backup target: $backupRoot"
    Write-Info 'Scanning current-user WorkBuddy data paths...'
    if ($referencedMappings.Count -gt 0) {
        Write-Info ("Referenced workspace folders will also be backed up: {0}" -f $referencedMappings.Count)
    }

    foreach ($mapping in $mappings) {
        $source = $mapping.SourcePath
        $relativePath = $mapping.Label
        $destination = Join-Path $backupRoot $relativePath

        if (-not (Test-Path -LiteralPath $source -PathType Container)) {
            Write-Warn "Skip missing: $source"
            [void]$entries.Add([pscustomobject]@{
                Label          = $mapping.Label
                TargetTemplate = $mapping.TargetTemplate
                SourcePath      = $source
                RelativePath    = $relativePath
                Status          = 'Missing'
                RobocopyExitCode = $null
                Stats           = [pscustomobject]@{ Files = 0; Dirs = 0; Bytes = [int64]0 }
                Note            = $mapping.Note
            })
            continue
        }

        Write-Info "Backup: $source"
        $result = Invoke-RobocopyDirectory -Source $source -Destination $destination -LogPath $logPath
        $stats = Get-DirectoryStats $destination
        $status = if ($result.Success) { 'Copied' } else { 'Failed' }

        if ($result.Success) {
            Write-Ok ("  OK: {0} files, {1} dirs, {2} bytes" -f $stats.Files, $stats.Dirs, $stats.Bytes)
        }
        else {
            Write-Bad ("  FAILED: robocopy exit code {0}" -f $result.ExitCode)
        }

        [void]$entries.Add([pscustomobject]@{
            Label           = $mapping.Label
            TargetTemplate  = $mapping.TargetTemplate
            SourcePath       = $source
            RelativePath     = $relativePath
            Status           = $status
            RobocopyExitCode = $result.ExitCode
            Stats            = $stats
            Note             = $mapping.Note
        })
    }

    $copiedCount = @($entries | Where-Object { $_.Status -eq 'Copied' }).Count
    $failedCount = @($entries | Where-Object { $_.Status -eq 'Failed' }).Count

    $manifest = [pscustomobject]@{
        App              = 'WorkBuddy'
        ManifestVersion  = 1
        CreatedAt        = (Get-Date).ToString('o')
        UserName         = $env:USERNAME
        UserProfile      = $env:USERPROFILE
        ComputerName     = $env:COMPUTERNAME
        BackupRoot       = $backupRoot
        EntryCount       = $entries.Count
        CopiedEntryCount = $copiedCount
        FailedEntryCount = $failedCount
        Entries          = @($entries)
    }

    $manifestPath = Join-Path $backupRoot 'manifest.json'
    $manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manifestPath -Encoding UTF8

    Write-Info '========================================'
    Write-Ok "Backup finished: $backupRoot"
    Write-Info "Manifest: $manifestPath"
    Write-Info "Log: $logPath"

    if ($failedCount -gt 0) {
        Write-Warn "Some folders failed. Check the log before relying on this backup."
    }
}

function Get-LegacyTargetTemplate {
    param([string]$Label)

    switch ($Label) {
        'AppData_WorkBuddy' { return '%APPDATA%\WorkBuddy' }
        'LocalAppData_WorkBuddy' { return '%LOCALAPPDATA%\WorkBuddy' }
        'LocalLow_WorkBuddy' { return '%USERPROFILE%\AppData\LocalLow\WorkBuddy' }
        'DotWorkBuddy' { return '%USERPROFILE%\.workbuddy' }
        'WorkBuddy_Workspace' { return '%USERPROFILE%\WorkBuddy' }
        'AppData_CodeBuddy' { return '%APPDATA%\CodeBuddy' }
        'AppData_CodeBuddyExtension' { return '%APPDATA%\CodeBuddyExtension' }
        'LocalAppData_CodeBuddy' { return '%LOCALAPPDATA%\CodeBuddy' }
        'DotCodeBuddy' { return '%USERPROFILE%\.codebuddy' }
        'CodeBuddy_Workspace' { return '%USERPROFILE%\CodeBuddy' }
        default { return $null }
    }
}

function Test-BackupRoot {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }

    $candidate = Normalize-PathText (Expand-EnvPath ($Path.Trim('"')))
    if (-not (Test-Path -LiteralPath $candidate -PathType Container)) {
        return $false
    }

    if (Test-Path -LiteralPath (Join-Path $candidate 'manifest.json') -PathType Leaf) {
        return $true
    }

    $knownLabels = @(
        'AppData_WorkBuddy',
        'LocalAppData_WorkBuddy',
        'LocalLow_WorkBuddy',
        'DotWorkBuddy',
        'WorkBuddy_Workspace',
        'AppData_CodeBuddy',
        'AppData_CodeBuddyExtension',
        'LocalAppData_CodeBuddy',
        'DotCodeBuddy',
        'CodeBuddy_Workspace'
    )

    foreach ($label in $knownLabels) {
        if (Test-Path -LiteralPath (Join-Path $candidate $label) -PathType Container) {
            return $true
        }
    }

    return $false
}

function Add-BackupRootCandidate {
    param(
        [System.Collections.ArrayList]$List,
        [hashtable]$Seen,
        [string]$Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return
    }

    $normalized = Normalize-PathText (Expand-EnvPath ($Path.Trim('"')))
    if (-not (Test-BackupRoot $normalized)) {
        return
    }

    $key = $normalized.ToLowerInvariant()
    if ($Seen.ContainsKey($key)) {
        return
    }

    $Seen[$key] = $true
    [void]$List.Add($normalized)
}

function Find-BackupSource {
    if (-not [string]::IsNullOrWhiteSpace($BackupPath)) {
        $explicit = Normalize-PathText (Expand-EnvPath ($BackupPath.Trim('"')))
        if (Test-BackupRoot $explicit) {
            return $explicit
        }

        throw "Backup path is not a valid WorkBuddy backup folder: $explicit"
    }

    $candidates = New-Object System.Collections.ArrayList
    $seen = @{}
    $current = (Get-Location).Path

    Add-BackupRootCandidate $candidates $seen $current
    Add-BackupRootCandidate $candidates $seen $PSScriptRoot

    $baseDirs = @($current, $PSScriptRoot) |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -Unique

    foreach ($baseDir in $baseDirs) {
        if (-not (Test-Path -LiteralPath $baseDir -PathType Container)) {
            continue
        }

        $children = @(Get-ChildItem -LiteralPath $baseDir -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like 'WorkBuddy_Backup_*' } |
            Sort-Object LastWriteTime -Descending)

        foreach ($child in $children) {
            Add-BackupRootCandidate $candidates $seen $child.FullName
        }
    }

    if ($candidates.Count -gt 0) {
        Write-Info "Auto-selected backup folder: $($candidates[0])"
        return $candidates[0]
    }

    while ($true) {
        $inputPath = Read-Host 'No backup found in current/script folder. Enter full backup folder path'
        $inputPath = $inputPath.Trim('"')

        if (Test-BackupRoot $inputPath) {
            return (Normalize-PathText (Expand-EnvPath $inputPath))
        }

        Write-Bad 'That folder is not a valid WorkBuddy backup. Try again.'
    }
}

function Select-BackupFolderForRestore {
    $desktop = [Environment]::GetFolderPath('Desktop')
    $selected = Show-FolderPicker -Description 'Select WorkBuddy backup folder' -InitialDirectory $desktop

    if (-not [string]::IsNullOrWhiteSpace($selected)) {
        if (Test-BackupRoot $selected) {
            return (Normalize-PathText (Expand-EnvPath $selected))
        }

        Write-Warn 'Selected folder is not a valid WorkBuddy backup.'
    }

    while ($true) {
        $inputPath = Read-Host 'Enter full WorkBuddy backup folder path'
        $inputPath = $inputPath.Trim('"')

        if (Test-BackupRoot $inputPath) {
            return (Normalize-PathText (Expand-EnvPath $inputPath))
        }

        Write-Bad 'That folder is not a valid WorkBuddy backup. Try again.'
    }
}

function Get-RestoreEntries {
    param([string]$RestoreRoot)

    $manifestPath = Join-Path $RestoreRoot 'manifest.json'
    $entries = New-Object System.Collections.ArrayList

    if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
        $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json

        foreach ($entry in @($manifest.Entries)) {
            if ([string]::IsNullOrWhiteSpace($entry.RelativePath)) {
                continue
            }

            $backupFolder = Join-Path $RestoreRoot ([string]$entry.RelativePath)
            if (-not (Test-Path -LiteralPath $backupFolder -PathType Container)) {
                continue
            }

            $targetTemplate = [string]$entry.TargetTemplate
            if ([string]::IsNullOrWhiteSpace($targetTemplate)) {
                $targetTemplate = Get-LegacyTargetTemplate ([string]$entry.Label)
            }

            if ([string]::IsNullOrWhiteSpace($targetTemplate)) {
                Write-Warn "Skip unknown restore target for label: $($entry.Label)"
                continue
            }

            [void]$entries.Add([pscustomobject]@{
                Label          = [string]$entry.Label
                BackupPath     = $backupFolder
                TargetTemplate = $targetTemplate
                TargetPath     = Expand-EnvPath $targetTemplate
            })
        }

        return @($entries)
    }

    $knownLabels = @(
        'AppData_WorkBuddy',
        'LocalAppData_WorkBuddy',
        'LocalLow_WorkBuddy',
        'DotWorkBuddy',
        'WorkBuddy_Workspace',
        'AppData_CodeBuddy',
        'AppData_CodeBuddyExtension',
        'LocalAppData_CodeBuddy',
        'DotCodeBuddy',
        'CodeBuddy_Workspace'
    )

    foreach ($label in $knownLabels) {
        $backupFolder = Join-Path $RestoreRoot $label
        if (-not (Test-Path -LiteralPath $backupFolder -PathType Container)) {
            continue
        }

        $targetTemplate = Get-LegacyTargetTemplate $label
        if ([string]::IsNullOrWhiteSpace($targetTemplate)) {
            continue
        }

        [void]$entries.Add([pscustomobject]@{
            Label          = $label
            BackupPath     = $backupFolder
            TargetTemplate = $targetTemplate
            TargetPath     = Expand-EnvPath $targetTemplate
        })
    }

    return @($entries)
}

function Test-SafeRestoreTarget {
    param([string]$TargetPath)

    $full = Normalize-PathText $TargetPath
    if ([string]::IsNullOrWhiteSpace($full)) {
        return $false
    }

    if ($full -match '^[A-Za-z]:\\?$') {
        return $false
    }

    $forbidden = @(
        $env:USERPROFILE,
        $env:APPDATA,
        $env:LOCALAPPDATA,
        $env:ProgramData,
        $env:ProgramFiles,
        ${env:ProgramFiles(x86)},
        $env:WINDIR
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

    foreach ($item in $forbidden) {
        if ($full -ieq (Normalize-PathText $item)) {
            return $false
        }
    }

    return $true
}

function Add-UniqueMissingReference {
    param(
        [System.Collections.ArrayList]$List,
        [hashtable]$Seen,
        [string]$Kind,
        [string]$SourceFile,
        [string]$MissingPath
    )

    $folder = ConvertTo-ExistingFolderPath $MissingPath
    if (-not [string]::IsNullOrWhiteSpace($folder)) {
        return
    }

    $text = $MissingPath
    if ($text -match '^(?i)file:///') {
        try {
            $uri = [Uri]$text
            if ($uri.IsFile) {
                $text = $uri.LocalPath
            }
        }
        catch {
            $text = [Uri]::UnescapeDataString(($text -replace '^(?i)file:///', '') -replace '/', '\')
        }
    }
    else {
        $text = $text -replace '/', '\'
    }

    if ($text -notmatch '^[A-Za-z]:\\') {
        return
    }

    $missingFolder = $text
    if ([IO.Path]::HasExtension($text)) {
        $missingFolder = Split-Path -Parent $text
    }

    if ([string]::IsNullOrWhiteSpace($missingFolder)) {
        return
    }

    $missingFolder = Normalize-PathText $missingFolder
    if (Test-Path -LiteralPath $missingFolder -PathType Container) {
        return
    }

    if (-not (Test-SafeReferencedWorkspacePath $missingFolder)) {
        return
    }

    $key = $missingFolder.ToLowerInvariant()
    if ($Seen.ContainsKey($key)) {
        return
    }

    $Seen[$key] = $true
    [void]$List.Add([pscustomobject]@{
        Kind          = $Kind
        SourceFile    = $SourceFile
        MissingPath   = $text
        MissingFolder = $missingFolder
    })
}

function Get-MissingWorkBuddyReferences {
    $workBuddyHome = Join-Path $env:USERPROFILE '.workbuddy'
    $list = New-Object System.Collections.ArrayList
    $seen = @{}

    if (-not (Test-Path -LiteralPath $workBuddyHome -PathType Container)) {
        return @()
    }

    $sessionDir = Join-Path $workBuddyHome 'sessions'
    if (Test-Path -LiteralPath $sessionDir -PathType Container) {
        Get-ChildItem -LiteralPath $sessionDir -File -Force -Filter '*.json' -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                $json = Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                if (-not [string]::IsNullOrWhiteSpace($json.cwd) -and
                    -not (Test-Path -LiteralPath $json.cwd -PathType Container)) {
                    Add-UniqueMissingReference $list $seen 'SessionCwd' $_.FullName ([string]$json.cwd)
                }
            }
            catch {}
        }
    }

    $metaFiles = Get-ChildItem -LiteralPath (Join-Path $workBuddyHome 'projects') -File -Force -Filter '*.meta.json' -Recurse -ErrorAction SilentlyContinue
    foreach ($file in $metaFiles) {
        try {
            $json = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            if (-not [string]::IsNullOrWhiteSpace($json.cwd) -and
                -not (Test-Path -LiteralPath $json.cwd -PathType Container)) {
                Add-UniqueMissingReference $list $seen 'ProjectCwd' $file.FullName ([string]$json.cwd)
            }
        }
        catch {}
    }

    $artifactDir = Join-Path $workBuddyHome 'artifact-index'
    if (Test-Path -LiteralPath $artifactDir -PathType Container) {
        Get-ChildItem -LiteralPath $artifactDir -File -Force -Filter '*.json' -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                $json = Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($artifact in @($json.artifacts)) {
                    if ([string]::IsNullOrWhiteSpace($artifact.uri)) {
                        continue
                    }

                    $path = $artifact.uri
                    if ($path -match '^(?i)file:///') {
                        try {
                            $path = ([Uri]$path).LocalPath
                        }
                        catch {
                            $path = [Uri]::UnescapeDataString(($path -replace '^(?i)file:///', '') -replace '/', '\')
                        }
                    }

                    if ($path -match '^[A-Za-z]:\\' -and -not (Test-Path -LiteralPath $path)) {
                        Add-UniqueMissingReference $list $seen 'ArtifactPath' $_.FullName $path
                    }
                }
            }
            catch {}
        }
    }

    return @($list)
}

function Add-RepairCandidate {
    param(
        [System.Collections.ArrayList]$List,
        [hashtable]$Seen,
        [string]$Path,
        [string]$Reason,
        [int]$Score
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return
    }

    $folder = Normalize-PathText $Path
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
        return
    }

    if (-not (Test-SafeReferencedWorkspacePath $folder)) {
        return
    }

    $key = $folder.ToLowerInvariant()
    if ($Seen.ContainsKey($key)) {
        return
    }

    $Seen[$key] = $true
    [void]$List.Add([pscustomobject]@{
        Path   = $folder
        Reason = $Reason
        Score  = $Score
    })
}

function Find-RepairCandidateFolders {
    param([string]$MissingFolder)

    $candidates = New-Object System.Collections.ArrayList
    $seen = @{}
    $missing = Normalize-PathText $MissingFolder
    $leaf = Split-Path -Leaf $missing
    $parent = Split-Path -Parent $missing
    $grand = if ($parent) { Split-Path -Parent $parent } else { $null }

    if ($missing -match '(?i)\\New folder\\') {
        $withoutNewFolder = $missing -replace '(?i)\\New folder\\', '\'
        Add-RepairCandidate $candidates $seen $withoutNewFolder '去掉中间的 New folder 后存在' 100
    }

    if ($grand) {
        Add-RepairCandidate $candidates $seen (Join-Path $grand $leaf) '同级父目录下存在同名目录' 90
    }

    if ($parent) {
        $parentLeaf = Split-Path -Leaf $parent
        $parentParent = Split-Path -Parent $parent
        if ($parentParent) {
            Add-RepairCandidate $candidates $seen (Join-Path $parentParent $leaf) '上一级目录下存在同名目录' 80
        }

        $rootToSearch = if (Test-Path -LiteralPath $parentParent -PathType Container) { $parentParent } else { $grand }
        if ($rootToSearch -and (Test-Path -LiteralPath $rootToSearch -PathType Container)) {
            Get-ChildItem -LiteralPath $rootToSearch -Directory -Force -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -ieq $leaf } |
                Select-Object -First 10 |
                ForEach-Object {
                    $score = if ($_.FullName -like "*$parentLeaf*") { 70 } else { 50 }
                    Add-RepairCandidate $candidates $seen $_.FullName '在附近目录搜索到同名目录' $score
                }
        }
    }

    return @($candidates | Sort-Object @{ Expression = 'Score'; Descending = $true }, Path)
}

function New-DirectoryJunction {
    param(
        [string]$LinkPath,
        [string]$TargetPath
    )

    $link = Normalize-PathText $LinkPath
    $target = Normalize-PathText $TargetPath

    if (Test-Path -LiteralPath $link) {
        throw "目标旧路径已经存在，跳过：$link"
    }

    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $link) | Out-Null
    & cmd.exe /c mklink /J "$link" "$target" | Out-Null

    if (-not (Test-Path -LiteralPath $link -PathType Container)) {
        throw "创建目录联接失败：$link -> $target"
    }
}

function Start-WorkBuddyRepair {
    $missingRefs = @(Get-MissingWorkBuddyReferences)

    if ($missingRefs.Count -eq 0) {
        Write-Ok '未发现缺失的历史对话工作目录或附件路径。'
        return
    }

    Write-Warn ("发现 {0} 个缺失路径引用。" -f $missingRefs.Count)

    $report = New-Object System.Collections.ArrayList
    $fixed = 0
    $skipped = 0

    foreach ($ref in $missingRefs) {
        $candidates = @(Find-RepairCandidateFolders -MissingFolder $ref.MissingFolder)
        $best = $candidates | Select-Object -First 1

        if ($null -eq $best) {
            Write-Warn "未找到可自动修复的候选目录：$($ref.MissingFolder)"
            [void]$report.Add([pscustomobject]@{
                Status        = '未修复'
                MissingFolder = $ref.MissingFolder
                Candidate     = ''
                Reason        = '未找到候选目录'
                SourceFile    = $ref.SourceFile
            })
            $skipped++
            continue
        }

        if ($best.Score -lt 80) {
            Write-Warn "候选目录不够确定，跳过：$($ref.MissingFolder) -> $($best.Path)"
            [void]$report.Add([pscustomobject]@{
                Status        = '待确认'
                MissingFolder = $ref.MissingFolder
                Candidate     = $best.Path
                Reason        = $best.Reason
                SourceFile    = $ref.SourceFile
            })
            $skipped++
            continue
        }

        if ($DryRun) {
            Write-Ok "预览修复：$($ref.MissingFolder) -> $($best.Path)"
            [void]$report.Add([pscustomobject]@{
                Status        = '预览'
                MissingFolder = $ref.MissingFolder
                Candidate     = $best.Path
                Reason        = $best.Reason
                SourceFile    = $ref.SourceFile
            })
            continue
        }

        try {
            New-DirectoryJunction -LinkPath $ref.MissingFolder -TargetPath $best.Path
            Write-Ok "已修复：$($ref.MissingFolder) -> $($best.Path)"
            [void]$report.Add([pscustomobject]@{
                Status        = '已修复'
                MissingFolder = $ref.MissingFolder
                Candidate     = $best.Path
                Reason        = $best.Reason
                SourceFile    = $ref.SourceFile
            })
            $fixed++
        }
        catch {
            Write-Bad $_.Exception.Message
            [void]$report.Add([pscustomobject]@{
                Status        = '修复失败'
                MissingFolder = $ref.MissingFolder
                Candidate     = $best.Path
                Reason        = $_.Exception.Message
                SourceFile    = $ref.SourceFile
            })
            $skipped++
        }
    }

    $reportPath = Join-Path (Get-DefaultBackupParent) ("WorkBuddy_路径修复报告_{0}.csv" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $report | Export-Csv -LiteralPath $reportPath -NoTypeInformation -Encoding UTF8

    Write-Info '========================================'
    if ($DryRun) {
        Write-Ok '修复预览完成，没有改动文件。'
    }
    else {
        Write-Ok ("修复完成：已修复 {0} 个，跳过/待确认 {1} 个。" -f $fixed, $skipped)
    }
    Write-Info "报告：$reportPath"
}

function Start-WorkBuddyRestore {
    $restoreRoot = Find-BackupSource
    $entries = @(Get-RestoreEntries $restoreRoot)

    if ($entries.Count -eq 0) {
        throw "No restorable WorkBuddy folders found in: $restoreRoot"
    }

    Write-Info "Restore source: $restoreRoot"
    Write-Info "Restorable folders: $($entries.Count)"

    if ($DryRun) {
        Write-Info 'Dry run: restore preview only. No files will be copied.'
        foreach ($entry in $entries) {
            $sourceStats = Get-DirectoryStats $entry.BackupPath
            Write-Ok ("Would restore [{0}]: {1} -> {2} ({3} files, {4} dirs, {5} bytes)" -f $entry.Label, $entry.BackupPath, (Normalize-PathText $entry.TargetPath), $sourceStats.Files, $sourceStats.Dirs, $sourceStats.Bytes)
        }
        return
    }

    Write-Warn 'WorkBuddy must be closed before restore.'
    Wait-WorkBuddyClosed

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $logPath = Join-Path $restoreRoot 'backup-restore.log'
    $safetyRoot = Join-Path $restoreRoot ("_pre_restore_current_{0}" -f $stamp)

    if (-not $NoSafetyBackup) {
        New-Item -ItemType Directory -Force -Path $safetyRoot | Out-Null
        Write-Info "Safety copy of current target folders: $safetyRoot"
    }

    foreach ($entry in $entries) {
        $target = Normalize-PathText $entry.TargetPath

        if (-not (Test-SafeRestoreTarget $target)) {
            Write-Bad "Unsafe restore target skipped: $target"
            continue
        }

        Write-Info "Restore: $($entry.BackupPath) -> $target"

        if ((-not $NoSafetyBackup) -and (Test-Path -LiteralPath $target -PathType Container)) {
            $safetyDest = Join-Path $safetyRoot $entry.Label
            Write-Info "  Safety copy: $target -> $safetyDest"
            $safeResult = Invoke-RobocopyDirectory -Source $target -Destination $safetyDest -LogPath $logPath
            if (-not $safeResult.Success) {
                throw "Safety copy failed for $target. Restore stopped. Robocopy exit code: $($safeResult.ExitCode)"
            }
        }

        New-Item -ItemType Directory -Force -Path $target | Out-Null
        $result = Invoke-RobocopyDirectory -Source $entry.BackupPath -Destination $target -LogPath $logPath -Mirror

        if (-not $result.Success) {
            Write-Bad ("  FAILED: robocopy exit code {0}" -f $result.ExitCode)
            continue
        }

        $sourceStats = Get-DirectoryStats $entry.BackupPath
        $targetStats = Get-DirectoryStats $target

        if (($sourceStats.Files -eq $targetStats.Files) -and ($sourceStats.Bytes -eq $targetStats.Bytes)) {
            Write-Ok ("  OK: {0} files, {1} dirs, {2} bytes" -f $targetStats.Files, $targetStats.Dirs, $targetStats.Bytes)
        }
        else {
            Write-Warn ("  Restored, but counts differ. Source files/bytes: {0}/{1}; target files/bytes: {2}/{3}" -f $sourceStats.Files, $sourceStats.Bytes, $targetStats.Files, $targetStats.Bytes)
        }
    }

    Write-Info '========================================'
    Write-Ok 'Restore finished. Open WorkBuddy and check conversations/files.'
    Write-Info "Log: $logPath"

    if (-not $NoSafetyBackup) {
        Write-Info "Pre-restore safety copy: $safetyRoot"
    }
}

try {
    if ($Mode -eq 'Menu') {
        Write-Info 'WorkBuddy 备份 / 还原 / 修复工具'
        Write-Host '1) 立即备份到当前用户桌面'
        Write-Host '2) 手动选择备份目录并还原'
        Write-Host '3) 自动还原当前目录或脚本目录里的最新备份'
        Write-Host '4) 预览本次会备份哪些内容'
        Write-Host '5) 手动选择备份目录并预览还原内容'
        Write-Host '6) 修复历史对话缺失的工作目录路径'
        Write-Host '7) 预览历史对话路径修复'
        Write-Host '0) 退出'
        $choice = (Read-Host '请输入数字后按回车').Trim()

        switch ($choice) {
            '1' { $Mode = 'Backup' }
            '2' {
                $BackupPath = Select-BackupFolderForRestore
                $Mode = 'Restore'
            }
            '3' { $Mode = 'Restore' }
            '4' {
                $DryRun = $true
                $Mode = 'Backup'
            }
            '5' {
                $BackupPath = Select-BackupFolderForRestore
                $DryRun = $true
                $Mode = 'Restore'
            }
            '6' { $Mode = 'Repair' }
            '7' {
                $DryRun = $true
                $Mode = 'Repair'
            }
            '0' { return }
            default { throw '输入无效，请重新运行脚本并输入菜单数字。' }
        }
    }

    switch ($Mode) {
        'Backup' { Start-WorkBuddyBackup }
        'Restore' { Start-WorkBuddyRestore }
        'Repair' { Start-WorkBuddyRepair }
        default { throw "Unknown mode: $Mode" }
    }
}
catch {
    Write-Bad $_.Exception.Message
    exit 1
}



