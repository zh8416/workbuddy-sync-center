<#
.SYNOPSIS
    WorkBuddy cross-device sync - path-corrected setup for current WorkBuddy builds.

.WHY THIS SCRIPT EXISTS
    The original skill assumes identity files live directly in ~\.workbuddy\.
    Current WorkBuddy builds store them in ~\.workbuddy\user-<account-uuid>-personal\.
    This script resolves that folder dynamically, so ONE copy works on both PCs even
    when the account folder name or the cloud drive path differs.

.HOW TO USE  (run in an EXTERNAL PowerShell window, NOT inside WorkBuddy)

    PC A (this computer - the identity files already live here):
      1. Fully quit WorkBuddy, including the tray icon (needed for the junction step).
      2. Open PowerShell as Administrator.
      3. Dry check : powershell -ExecutionPolicy Bypass -File "<this file>" -Action verify
      4. Setup    : powershell -ExecutionPolicy Bypass -File "<this file>" -Mode all -Action setup

    PC B (the second computer):
      1. Install WorkBuddy + the same cloud drive, log in with the SAME account.
      2. Wait until WorkBuddy-Config and WorkBuddy-Projects appear locally.
      3. Fully quit WorkBuddy. Open PowerShell as Administrator.
      4. Setup    : powershell -ExecutionPolicy Bypass -File "<synced copy of this file>" -Mode all -Action setup -JoinOnly
         -JoinOnly keeps PC B's existing local sessions in a local backup instead of
         merging them into the cloud (avoids overwriting PC A's sessions).

    Rollback on either PC:
         powershell -ExecutionPolicy Bypass -File "<this file>" -Mode all -Action undo

.NOTES
    - SyncFolder is auto-detected as the PARENT folder of this script; override with -SyncFolder.
    - Real files live in the cloud folder; symlinks/junctions live outside it. OneDrive
      syncs the real files only, which is exactly what we want.
    - workbuddy.db (conversation history) is intentionally NOT synced: file-lock risk.
    - Never run WorkBuddy on both PCs at the same time. Wait 1-5 min for sync before switching.
    - On OneDrive, right-click both cloud folders -> "Always keep on this device".
    - Output is ASCII-only on purpose: no console code-page issues on Windows PowerShell 5.1.
    - BOOTSTRAP.md and workspace-state.json are intentionally NOT synced: they are
      local onboarding / per-device state files, not shared identity.
#>

param(
    [ValidateSet("identity","junction","all")]
    [string]$Mode = "all",

    [ValidateSet("setup","verify","undo")]
    [string]$Action = "setup",

    [string]$SyncFolder = "",

    [switch]$JoinOnly
)

$ErrorActionPreference = "Stop"

function Write-Step($m) { Write-Host "[STEP] $m" -ForegroundColor Cyan }
function Write-OK($m)   { Write-Host "[ OK ] $m" -ForegroundColor Green }
function Write-Warn($m) { Write-Host "[WARN] $m" -ForegroundColor Yellow }
function Write-Err($m)  { Write-Host "[FAIL] $m" -ForegroundColor Red }

function Test-Admin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-DevMode {
    try {
        $k = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock"
        if (Test-Path $k) {
            $v = (Get-ItemProperty -Path $k -Name "AllowDevelopmentWithoutDevLicense" -ErrorAction SilentlyContinue).AllowDevelopmentWithoutDevLicense
            return ($v -eq 1)
        }
    } catch {}
    return $false
}

function Resolve-IdentityDir {
    $root = Join-Path $env:USERPROFILE ".workbuddy"
    if (-not (Test-Path $root)) { return $null }
    $c = @(Get-ChildItem -Path $root -Directory -Filter "user-*-personal" -ErrorAction SilentlyContinue |
           Where-Object { Test-Path (Join-Path $_.FullName "SOUL.md") })
    if ($c.Count -eq 0) {
        $c = @(Get-ChildItem -Path $root -Directory -Filter "user-*-personal" -ErrorAction SilentlyContinue)
    }
    if ($c.Count -eq 0) {
        if (Test-Path (Join-Path $root "SOUL.md")) { return $root }
        return $null
    }
    return ($c | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
}

function Test-Link($path) {
    if (-not (Test-Path $path)) { return $false }
    return [bool]((Get-Item $path -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint)
}

# ------------------------------------------------------------------ paths ----
if ([string]::IsNullOrWhiteSpace($SyncFolder)) {
    $SyncFolder = $env:WB_SYNC_ROOT
}
if ([string]::IsNullOrWhiteSpace($SyncFolder)) {
    $parent = Split-Path -Path $PSScriptRoot -Parent
    if (-not [string]::IsNullOrWhiteSpace($parent) -and (Test-Path $parent)) {
        $SyncFolder = $parent
    }
}
if ([string]::IsNullOrWhiteSpace($SyncFolder)) {
    Write-Err "Sync folder not set. Pass -SyncFolder or set WB_SYNC_ROOT."
    exit 1
}
if (-not (Test-Path $SyncFolder)) {
    Write-Err "Sync folder not found: $SyncFolder (pass -SyncFolder to override)"
    exit 1
}

$ConfigDir     = Join-Path $SyncFolder "WorkBuddy-Config"
$SessionsDir   = Join-Path $SyncFolder "WorkBuddy-Projects\Sessions"
$SessionRoot   = Join-Path $env:USERPROFILE "WorkBuddy"
$IdentityFiles = @("SOUL.md","IDENTITY.md","USER.md","MEMORY.md")

Write-Host ""
Write-Host "=== WorkBuddy Cross-Device Sync ===" -ForegroundColor White
Write-Host "  Mode        : $Mode"
Write-Host "  Action      : $Action"
Write-Host "  SyncFolder  : $SyncFolder"
Write-Host "  IdentityDir : $(Resolve-IdentityDir)"
Write-Host "  JoinOnly    : $JoinOnly"
Write-Host ""

# --------------------------------------------------------------- layer 1 ----
function Show-IdentityStatus {
    $dir = Resolve-IdentityDir
    Write-Host "--- Layer 1: identity files ---" -ForegroundColor White
    if (-not $dir) { Write-Err "Identity directory not found"; return }
    Write-Host "     dir: $dir"
    foreach ($f in $IdentityFiles) {
        $p = Join-Path $dir $f
        if (Test-Link $p) {
            $t = (Get-Item $p -Force).Target
            Write-OK "$f -> $t (cloud file present: $(Test-Path (Join-Path $ConfigDir $f)))"
        } elseif (Test-Path $p) {
            Write-Warn "$f : plain local file, NOT synced"
        } else {
            Write-Warn "$f : missing"
        }
    }
    $m = Join-Path $env:USERPROFILE ".workbuddy\models.json"
    if ((Test-Path $m) -and ((Get-Item $m).Length -gt 2)) {
        if (Test-Link $m) { Write-OK "models.json -> $((Get-Item $m -Force).Target)" }
        else { Write-Warn "models.json : custom config present, not linked" }
    }
}

function Invoke-IdentitySetup {
    $dir = Resolve-IdentityDir
    if (-not $dir) {
        Write-Err "Identity directory not found. Launch WorkBuddy at least once, then retry."
        return
    }
    Write-Step "Layer 1 setup"
    Write-Host "       local : $dir"
    Write-Host "       cloud : $ConfigDir"

    if (-not (Test-Admin) -and -not (Test-DevMode)) {
        Write-Err "Symbolic links need Administrator rights OR Windows Developer Mode."
        Write-Err "Re-run this script from an ELEVATED PowerShell window. Layer 1 skipped."
        return
    }
    if (-not (Test-Path $ConfigDir)) {
        New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null
        Write-OK "Created $ConfigDir"
    }

    $ok = 0; $fail = 0
    foreach ($f in $IdentityFiles) {
        $local = Join-Path $dir $f
        $cloud = Join-Path $ConfigDir $f

        if (-not (Test-Path $cloud)) {
            if (Test-Path $local) {
                if (Test-Link $local) {
                    Write-Warn "$f is a link but its cloud target is missing - check cloud sync"
                    continue
                }
                Copy-Item $local "$local.local-backup" -Force
                Move-Item $local $cloud -Force
                Write-OK "Moved $f to cloud (local backup kept as $f.local-backup)"
            } elseif ($f -eq "MEMORY.md") {
                Set-Content -Path $cloud -Value "# Long-term user memory" -Encoding ASCII
                Write-OK "Created empty MEMORY.md in cloud"
            } else {
                Write-Warn "$f not found locally or in cloud - skipped"
                continue
            }
        } else {
            if (Test-Path $local) {
                if (Test-Link $local) {
                    Write-OK "$f is already linked"
                    $ok++
                    continue
                }
                Copy-Item $local "$local.local-backup" -Force
                Remove-Item $local -Force
                Write-Step "Backed up local $f, then removed it (cloud copy wins)"
            }
        }

        try {
            New-Item -ItemType SymbolicLink -Path $local -Target $cloud | Out-Null
            Write-OK "LINK  $f -> $cloud"
            $ok++
        } catch {
            Write-Err "Failed to link $f : $($_.Exception.Message)"
            if (Test-Path "$local.local-backup") { Copy-Item "$local.local-backup" $local -Force }
            $fail++
        }
    }

    # Optional: custom model config (only when non-empty, i.e. actually configured)
    $modelsLocal = Join-Path $env:USERPROFILE ".workbuddy\models.json"
    $modelsCloud = Join-Path $ConfigDir "models.json"
    if ((Test-Path $modelsLocal) -and -not (Test-Link $modelsLocal) -and
        ((Get-Item $modelsLocal).Length -gt 2) -and -not (Test-Path $modelsCloud)) {
        Copy-Item $modelsLocal "$modelsLocal.local-backup" -Force
        Move-Item $modelsLocal $modelsCloud -Force
        try {
            New-Item -ItemType SymbolicLink -Path $modelsLocal -Target $modelsCloud | Out-Null
            Write-OK "LINK  models.json -> $modelsCloud"
        } catch {
            Copy-Item "$modelsLocal.local-backup" $modelsLocal -Force
            Write-Err "models.json link failed, restored local copy"
        }
    }

    Write-Host "       Layer 1 result: $ok linked, $fail failed" -ForegroundColor White
}

function Invoke-IdentityUndo {
    $dir = Resolve-IdentityDir
    if (-not $dir) { Write-Err "Identity directory not found"; return }
    foreach ($f in $IdentityFiles) {
        $local = Join-Path $dir $f
        $cloud = Join-Path $ConfigDir $f
        if (Test-Link $local) {
            Remove-Item $local -Force
            if (Test-Path $cloud) { Copy-Item $cloud $local -Force }
            Write-OK "Restored $f as a plain local file"
        }
    }
    $m = Join-Path $env:USERPROFILE ".workbuddy\models.json"
    if (Test-Link $m) {
        Remove-Item $m -Force
        if (Test-Path (Join-Path $ConfigDir "models.json")) {
            Copy-Item (Join-Path $ConfigDir "models.json") $m -Force
        }
        Write-OK "Restored models.json"
    }
}

# --------------------------------------------------------------- layer 2 ----
function Show-JunctionStatus {
    Write-Host "--- Layer 2: session workspace ---" -ForegroundColor White
    if (Test-Path $SessionRoot) {
        $i = Get-Item $SessionRoot -Force
        if ($i.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            Write-OK "$SessionRoot -> $($i.Target)"
            Write-Host "       local session folders: $(@(Get-ChildItem $SessionRoot -Directory -ErrorAction SilentlyContinue).Count)"
        } else {
            Write-Warn "$SessionRoot : plain directory, NOT synced"
        }
    } else {
        Write-Warn "$SessionRoot : missing"
    }
    if (Test-Path $SessionsDir) {
        Write-Host "       cloud Sessions folders: $(@(Get-ChildItem $SessionsDir -Directory -ErrorAction SilentlyContinue).Count)"
    } else {
        Write-Warn "cloud Sessions folder missing: $SessionsDir"
    }
}

function Invoke-JunctionSetup {
    Write-Step "Layer 2 setup"

    # Check "already done" FIRST. Otherwise re-running setup while WorkBuddy is
    # open reports a misleading FAIL even though the junction is healthy.
    if (Test-Path $SessionRoot) {
        $item = Get-Item $SessionRoot -Force
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            Write-OK "Already a junction -> $($item.Target)"
            return
        }
    }

    # 只统计占用数据库的主程序；后台更新服务/更新器/计算机使用辅助进程不锁库，
    # 且常驻不退出，计入会导致初始化永久被误锁。口径与 core-common.psm1 一致。
    $running = @(Get-Process -Name "WorkBuddy*" -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -match '^WorkBuddy(?:-app)?$'
    })
    if ($running.Count -gt 0) {
        Write-Err "WorkBuddy is running ($($running.Count) main process(es)). Fully quit it (including the tray icon) first."
        Write-Err "Update services/updaters are ignored; only the app process that locks the database counts."
        Write-Err "Layer 2 skipped. Layer 1 changes, if any, are kept."
        return
    }

    if (-not (Test-Path $SessionsDir)) {
        New-Item -ItemType Directory -Path $SessionsDir -Force | Out-Null
        Write-OK "Created $SessionsDir"
    }

    if (Test-Path $SessionRoot) {
        # Safety: never bulk-delete a tree that contains reparse points (PS 5.1 can follow them).
        $inner = @(Get-ChildItem -Path $SessionRoot -Recurse -Force -ErrorAction SilentlyContinue |
                   Where-Object { $_.Attributes -band [System.IO.FileAttributes]::ReparsePoint } |
                   Select-Object -First 5)
        if ($inner.Count -gt 0) {
            Write-Err "Found reparse points inside $SessionRoot - refusing to delete. Handle them manually."
            $inner | ForEach-Object { Write-Host "       $($_.FullName)" }
            return
        }

        $backup = "$SessionRoot.backup-$(Get-Date -Format yyyyMMdd-HHmmss)"
        Write-Step "Backing up existing sessions to $backup"
        & robocopy $SessionRoot $backup /E /XJ /R:2 /W:1 /NP /NDL /NFL | Out-Null
        if ($LASTEXITCODE -ge 8) {
            Write-Err "Backup robocopy failed (code $LASTEXITCODE). Nothing was deleted."
            return
        }
        Write-OK "Backup complete: $backup"

        if ($JoinOnly) {
            Write-Step "JoinOnly: local sessions kept in backup only, NOT merged into cloud"
        } else {
            Write-Step "Merging local sessions into cloud (robocopy /E /XJ)"
            & robocopy $SessionRoot $SessionsDir /E /XJ /R:2 /W:1 /NP /NDL /NFL | Out-Null
            if ($LASTEXITCODE -ge 8) {
                Write-Err "Merge robocopy failed (code $LASTEXITCODE). Nothing was deleted."
                return
            }
            Write-OK "Sessions merged into $SessionsDir"
        }

        Remove-Item -Path $SessionRoot -Recurse -Force
        Write-OK "Original directory removed (backup still on disk)"
    }

    try {
        New-Item -ItemType Junction -Path $SessionRoot -Target $SessionsDir | Out-Null
        Write-OK "JUNCTION  $SessionRoot -> $SessionsDir"
    } catch {
        Write-Err "Junction creation failed: $($_.Exception.Message)"
        if (-not (Test-Path $SessionRoot)) {
            New-Item -ItemType Directory -Path $SessionRoot -Force | Out-Null
            & robocopy $SessionsDir $SessionRoot /E /XJ /R:2 /W:1 /NP /NDL /NFL | Out-Null
            Write-Warn "Restored a plain directory from cloud"
        }
    }
}

function Invoke-JunctionUndo {
    if (-not (Test-Path $SessionRoot)) { Write-Warn "$SessionRoot missing, nothing to undo"; return }
    $item = Get-Item $SessionRoot -Force
    if (-not ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        Write-Warn "$SessionRoot is a plain directory, nothing to undo"
        return
    }
    $target = $item.Target
    # IMPORTANT: no -Recurse here, otherwise PowerShell may delete the cloud target contents.
    Remove-Item -Path $SessionRoot -Force
    New-Item -ItemType Directory -Path $SessionRoot -Force | Out-Null
    & robocopy $target $SessionRoot /E /XJ /R:2 /W:1 /NP /NDL /NFL | Out-Null
    Write-OK "Restored $SessionRoot as a plain directory with cloud contents"
}

# ------------------------------------------------------------------ main ----
if ($Action -eq "verify") {
    Show-IdentityStatus
    Write-Host ""
    Show-JunctionStatus
    Write-Host ""
    exit 0
}

if ($Mode -eq "identity" -or $Mode -eq "all") {
    if ($Action -eq "undo") { Invoke-IdentityUndo } else { Invoke-IdentitySetup }
    Write-Host ""
}
if ($Mode -eq "junction" -or $Mode -eq "all") {
    if ($Action -eq "undo") { Invoke-JunctionUndo } else { Invoke-JunctionSetup }
    Write-Host ""
}

Write-Host "Done. Re-run with -Action verify to confirm the final state." -ForegroundColor White
Write-Host ""
