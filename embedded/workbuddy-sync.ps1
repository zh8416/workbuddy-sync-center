<#
.SYNOPSIS
    WorkBuddy multi-PC sync, TRANSCRIPT-SAFE edition.
      -Mode pull       BEFORE opening WorkBuddy   (cloud -> this PC)
      -Mode push       AFTER fully closing it     (this PC -> cloud)
      -Mode forcepush  push, bypassing every conflict guard
      -Mode verify     read-only transcript coverage check (app may stay open)
      -Mode status     read-only state / link check

.WHY THE TRANSCRIPT GUARDS EXIST
    A conversation is stored in TWO separate places:
      workbuddy.db          -> session list, titles, updated_at   (metadata)
      projects\\**\\*.jsonl  -> the actual messages               (transcript)
    A plain robocopy snapshot can roll the transcript back to an older copy
    while the DB still claims "updated at 01:07". That is exactly what
    happened on 2026-11-12: PULL replaced a 1666-line transcript with the
    920-line cloud copy, and the restore script only repaired the DB, so the
    session showed a 01:07 timestamp but content only up to the day before.

    jsonl files are append-only line logs, so LINE COUNT is a reliable
    completeness measure (file size and timestamp are NOT: robocopy keeps
    source timestamps and all DBs happen to be 188416 bytes). This script:
      1. Compares both sides line-by-line BEFORE any copy.
      2. Refuses to let an older copy overwrite a newer one.
      3. Even after the check, copies each jsonl only if the source has at
         least as many lines as the destination.
      4. Backs up the cloud transcripts on every push.

.VERSION GUARD
    sync-state.json records who pushed last. A normal push is refused when
    the cloud snapshot differs from the one this PC pulled. Use forcepush
    only when this PC definitely holds the newest data.

.HOW TO USE (run OUTSIDE WorkBuddy, with the app FULLY closed)
    Every switch:  pull -> use -> quit -> push. Same on every PC.
    New PC: install OneDrive + WorkBuddy, log in with the SAME account,
    launch once, quit, then run -Mode pull as Administrator.

    Status / health check (read-only, no need to close the app):
         ... -Mode verify      <- compare transcript coverage, spot drift early
         ... -Mode status      <- state, links, snapshot ids

    Add -IncludeSettings to also sync settings.json (may contain API keys).

.NOTES
    - pull backs up this PC's current data to
      ~\.workbuddy\sync-backups\<timestamp>\ before replacing anything.
    - EVERY push copies the previous cloud DB, plus ONLY the cloud *.jsonl
      transcripts that this push will overwrite, to
      WorkBuddy-Config\shared-backups\<timestamp>\ .
      (Untouched transcripts are skipped so a switch uploads a few MB instead
      of the whole transcript tree.)
    - BACKUP RETENTION: after each backup only the newest -KeepLocal / -KeepCloud
      snapshots are kept (defaults: 3 and 3). Older ones are pruned automatically.
      Run -Mode cleanup (without -Yes) to preview, with -Yes to prune on demand.
    - CACHE EXCLUSION: workspace\sessions\*\modify_backup* holds iconcache /
      thumbcache scratch data (hundreds of MB) and is NOT needed to recover a
      conversation. It is excluded from backups and sync by default. Use
      -IncludeCache only if you really need file-rollback scratch data on the
      other PC.
    - Wait for OneDrive to finish uploading sync-state.json and shared\
      before switching PCs (usually 1-5 minutes).
    - NEVER run WorkBuddy on two PCs at the same time.
    - Retired: quick-switch.ps1 / Switch-To-Here.bat / Switch-From-Here.bat
      read a stale 2026-11-09 snapshot. They now abort with a warning.
    - Requires setup-workbuddy-sync.ps1 in the same folder (creates links).
#>

param(
    [Parameter(Mandatory=$true)]
    [ValidateSet("status","pull","push","forcepush","verify","cleanup")]
    [string]$Mode,

    [switch]$Force,
    [switch]$IncludeSettings,
    [ValidateRange(1,50)][int]$KeepLocal = 3,
    [ValidateRange(1,50)][int]$KeepCloud = 3,
    [switch]$IncludeCache,
    [switch]$Yes
)

$ErrorActionPreference = "Stop"

# forcepush == push -Force, named explicitly so the .bat shortcut / menu can call it.
if ($Mode -eq "forcepush") { $Mode = "push"; $Force = $true }

function Write-Step($m) { Write-Host "[STEP] $m" -ForegroundColor Cyan }
function Write-OK($m)   { Write-Host "[ OK ] $m" -ForegroundColor Green }
function Write-Warn($m) { Write-Host "[WARN] $m" -ForegroundColor Yellow }
function Write-Err($m)  { Write-Host "[FAIL] $m" -ForegroundColor Red }
function Get-Stamp      { Get-Date -Format "yyyyMMdd-HHmmss" }

$ConfigDir   = $PSScriptRoot
# 同步根目录：优先使用向导/设置里显式指定的 WB_SYNC_ROOT，否则退回旧推导（父目录）。
$SyncRoot    = if ($env:WB_SYNC_ROOT) { $env:WB_SYNC_ROOT } else { Split-Path $ConfigDir -Parent }
$SharedDir   = Join-Path $ConfigDir "shared"
$CloudState  = Join-Path $ConfigDir "sync-state.json"
$Root        = Join-Path $env:USERPROFILE ".workbuddy"
$LocalState  = Join-Path $Root "workbuddy-sync-state.json"
$SetupScript = Join-Path $ConfigDir "setup-workbuddy-sync.ps1"
$SessLocal   = Join-Path $env:USERPROFILE "WorkBuddy"
$SessTarget  = Join-Path $SyncRoot "WorkBuddy-Projects\Sessions"

$DbFiles        = @("workbuddy.db","workbuddy.db-wal","workbuddy.db-shm")
$TranscriptDir  = "projects"
$LocalBackupDir = Join-Path $Root "sync-backups"
$CloudBackupDir = Join-Path $ConfigDir "shared-backups"
# Scratch data created by WorkBuddy's file-edit history. Useless for recovering
# conversations, but several hundred MB per snapshot. Excluded by default.
$CacheDirs      = @("modify_backup",".modify_backup_meta","modify_backup_v2",".modify_backup_v2")
# Snapshots in this list are NEVER pruned. Edit pinned-backups.txt to add more.
$PinnedFile     = Join-Path $ConfigDir "pinned-backups.txt"
$PinnedBackups  = @()   # filled from pinned-backups.txt below
if (Test-Path $PinnedFile) {
    foreach ($line in (Get-Content $PinnedFile -ErrorAction SilentlyContinue)) {
        $n = $line.Trim()
        if ($n -and -not $n.StartsWith("#")) { $PinnedBackups += $n }
    }
}
$Dirs = @(
    "skills","storage","workspace","tasks","sessions","plans",
    "local_storage","file-history","blobs","clipboard-images",
    "artifact-index","changes-index","changes-detail","file-tree-manifests",
    "shell-snapshots","unified-asset","wbipc","cli-env","skill-cloud-sync",
    "appearance-resources"
)

function Test-Link($p) {
    if (-not (Test-Path $p)) { return $false }
    return [bool]((Get-Item $p -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint)
}
function Resolve-IdentityDir {
    if (-not (Test-Path $Root)) { return $null }
    $c = @(Get-ChildItem $Root -Directory -Filter "user-*-personal" -ErrorAction SilentlyContinue)
    if ($c.Count -eq 0) { return $null }
    return ($c | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
}
function Read-State($p) {
    if (-not (Test-Path $p)) { return $null }
    try { return (Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}
function Write-State($p, $obj) {
    $obj | ConvertTo-Json | Set-Content $p -Encoding UTF8 -Force
}
function Get-WBMainProcessCount {
    <# 只统计真正占用 workbuddy.db 的主程序进程。
       WorkBuddy 新版会常驻以下辅助进程，它们不锁数据库，且主程序退出后可能残留：
         WorkBuddyUpdateService / WorkBuddy-updater  -> 后台更新服务/更新器
         workbuddy-cu*                              -> computer-use 辅助进程
       若把它们计入， pull/push 会被永久误锁。判定口径必须与 core-common.psm1
       的 Get-WBProcessCount 保持一致。 #>
    $all = @(Get-Process -Name "WorkBuddy*" -ErrorAction SilentlyContinue)
    $main = @($all | Where-Object {
        $_.ProcessName -match '^WorkBuddy(?:-app)?$'
    })
    return $main.Count
}
function Assert-Closed {
    $n = Get-WBMainProcessCount
    if ($n -gt 0) {
        Write-Err "WorkBuddy is running ($n main process(es)). Fully quit it (including the tray icon) first."
        Write-Err "Update services/updaters are ignored; only the app process that locks the database counts."
        Write-Err "The conversation database can only be copied while the app is closed."
        exit 1
    }
}
function Copy-Tree($src, $dst) {
    if (-not (Test-Path $dst)) { New-Item -ItemType Directory -Path $dst -Force | Out-Null }
    if ($IncludeCache) {
        & robocopy $src $dst /E /XJ /R:2 /W:1 /NP /NDL /NFL | Out-Null
    } else {
        & robocopy $src $dst /E /XJ /XD $CacheDirs /R:2 /W:1 /NP /NDL /NFL | Out-Null
    }
    return ($LASTEXITCODE -lt 8)
}

# Keep only the newest N timestamped snapshots in a backup folder.
function Prune-Backups($dir, $keep, $label) {
    if (-not (Test-Path $dir)) { return }
    $all = @(Get-ChildItem $dir -Directory -Force -ErrorAction SilentlyContinue |
              Where-Object { $_.Name -match '^\d{8}-\d{6}' -and $PinnedBackups -notcontains $_.Name } |
              Sort-Object Name -Descending)
    if ($all.Count -le $keep) { return }
    $old = @($all | Select-Object -Skip $keep)
    $freed = [double]0
    foreach ($d in $old) {
        $sz = [double]0
        try { $sz = (@(Get-ChildItem $d.FullName -Recurse -File -Force -ErrorAction SilentlyContinue) | Measure-Object Length -Sum).Sum } catch {}
        try {
            Remove-Item $d.FullName -Recurse -Force -ErrorAction Stop
            $freed += $sz
            Write-OK ("pruned {0} backup {1} ({2:N1} MB)" -f $label, $d.Name, ($sz/1MB))
        } catch {
            Write-Warn ("could not prune {0}: {1}" -f $d.FullName, $_.Exception.Message)
        }
    }
    Write-OK ("{0} backups: kept {1} newest, freed {2:N1} MB" -f $label, $keep, ($freed/1MB))
}
function Ensure-Links {
    if (-not (Test-Path $SetupScript)) {
        Write-Warn "setup-workbuddy-sync.ps1 missing - links not checked"
        return
    }
    Write-Step "Checking identity links + session junction"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $SetupScript -Mode all -Action setup -JoinOnly
}

# ------------------------------------------------------- transcript helpers ---
function Get-JsonlLineCount($p) {
    $n = 0
    try {
        foreach ($line in [System.IO.File]::ReadLines($p)) { if ($line.Length -gt 0) { $n++ } }
    } catch { return -1 }
    return $n
}
function Get-TranscriptMap($dir) {
    $map = @{}
    if (-not (Test-Path $dir)) { return $map }
    foreach ($f in (Get-ChildItem $dir -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        if ($f.Extension -ne ".jsonl") { continue }
        $rel = $f.FullName.Substring($dir.Length).TrimStart("\")
        $n = Get-JsonlLineCount $f.FullName
        if ($n -ge 0) { $map[$rel] = $n }
    }
    return $map
}
# Returns entries where $base has MORE lines than $other.
function Compare-Transcripts($base, $other) {
    $diff = @()
    foreach ($k in $base.Keys) {
        $bv = [int]$base[$k]
        $ov = 0
        if ($other.ContainsKey($k)) { $ov = [int]$other[$k] }
        if ($bv -gt $ov) {
            $diff += [pscustomobject]@{ Path = $k; Base = $bv; Other = $ov }
        }
    }
    return $diff
}
function Show-TranscriptDrift($lm, $cm) {
    $localNewer = @(Compare-Transcripts $lm $cm)
    $cloudNewer = @(Compare-Transcripts $cm $lm)
    Write-Host ("  local jsonl: {0} file(s)   cloud jsonl: {1} file(s)" -f $lm.Count, $cm.Count)
    if ($localNewer.Count -eq 0 -and $cloudNewer.Count -eq 0) {
        Write-OK "  Transcript coverage matches on both sides."
    } else {
        if ($localNewer.Count -gt 0) {
            Write-Warn "  LOCAL is more complete (push to publish; a plain pull would roll these back):"
            foreach ($r in ($localNewer | Select-Object -First 15)) {
                Write-Host ("    {0}  local {1} > cloud {2} lines" -f $r.Path, $r.Base, $r.Other)
            }
        }
        if ($cloudNewer.Count -gt 0) {
            Write-Warn "  CLOUD is more complete (pull to fetch; a plain push must not overwrite these):"
            foreach ($r in ($cloudNewer | Select-Object -First 15)) {
                Write-Host ("    {0}  cloud {1} > local {2} lines" -f $r.Path, $r.Base, $r.Other)
            }
        }
    }
    return @($localNewer.Count, $cloudNewer.Count)
}
function Invoke-Preflight($direction) {
    $lm = Get-TranscriptMap (Join-Path $Root $TranscriptDir)
    $cm = Get-TranscriptMap (Join-Path $SharedDir $TranscriptDir)
    Write-Step "Comparing transcript coverage ($($lm.Count) local / $($cm.Count) cloud jsonl)"
    if ($direction -eq "pull") {
        $risk = @(Compare-Transcripts $lm $cm)
        if ($risk.Count -gt 0 -and -not $Force) {
            Write-Err "PULL REFUSED: $($risk.Count) transcript(s) are MORE complete on this PC than in the cloud."
            foreach ($r in ($risk | Select-Object -First 12)) {
                Write-Err ("  {0}: local {1} > cloud {2} lines" -f $r.Path, $r.Base, $r.Other)
            }
            Write-Err "Run -Mode push FIRST (this PC has newer data), then pull."
            Write-Err "Or add -Force to deliberately accept the older cloud copy."
            exit 1
        }
        if ($risk.Count -gt 0) { Write-Warn "-Force set: $($risk.Count) more-complete local transcript(s) may be rolled back." }
    } else {
        $risk = @(Compare-Transcripts $cm $lm)
        if ($risk.Count -gt 0 -and -not $Force) {
            Write-Err "PUSH REFUSED: $($risk.Count) transcript(s) are MORE complete in the cloud than on this PC."
            foreach ($r in ($risk | Select-Object -First 12)) {
                Write-Err ("  {0}: cloud {1} > local {2} lines" -f $r.Path, $r.Base, $r.Other)
            }
            Write-Err "Run -Mode pull FIRST, or use -Mode forcepush if this PC is authoritative."
            exit 1
        }
        if ($risk.Count -gt 0) { Write-Warn "-Force set: $($risk.Count) more-complete cloud transcript(s) will be left in place or overwritten as configured." }
    }
}
# Copy the projects tree WITHOUT ever replacing a more complete jsonl.
function Sync-Projects($src, $dst, $label) {
    if (-not (Test-Path $src)) { Write-Warn "$label : source projects folder missing, skipped"; return }
    if (-not (Test-Path $dst)) { New-Item -ItemType Directory -Path $dst -Force | Out-Null }
    # Everything except jsonl: normal robocopy (/E, no purge, keeps extra files).
    & robocopy $src $dst /E /XJ /XF "*.jsonl" /R:2 /W:1 /NP /NDL /NFL | Out-Null
    $copied = 0; $kept = 0; $same = 0
    foreach ($f in (Get-ChildItem $src -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        if ($f.Extension -ne ".jsonl") { continue }
        $rel = $f.FullName.Substring($src.Length).TrimStart("\")
        $d   = Join-Path $dst $rel
        $sLines = Get-JsonlLineCount $f.FullName
        $dLines = 0
        if (Test-Path $d) { $dLines = Get-JsonlLineCount $d }
        if ($sLines -lt 0) { Write-Warn "  source unreadable, skipped: $rel"; $kept++; continue }
        # Identical line count AND byte size => identical transcript, no need to
        # re-copy it (saves IO and stops OneDrive from rescanning every switch).
        if ($sLines -eq $dLines -and (Test-Path $d) -and ((Get-Item $d).Length -eq $f.Length)) {
            $same++
            continue
        }
        if ($sLines -ge $dLines) {
            $par = Split-Path $d -Parent
            if (-not (Test-Path $par)) { New-Item -ItemType Directory -Path $par -Force | Out-Null }
            Copy-Item $f.FullName $d -Force
            $copied++
        } else {
            Write-Warn "  kept more complete copy: $rel (dest $dLines > src $sLines lines)"
            $kept++
        }
    }
    Write-OK "$label transcripts: $copied copied, $same identical, $kept kept as more complete"
}
function Backup-CloudTranscripts($dest, $localProj) {
    # Selective backup: only the cloud copies that THIS push will overwrite are
    # worth a rollback point. Backing up the untouched ones just burns upload
    # bandwidth on every switch (was ~108 MB per push, now usually a few MB).
    $src = Join-Path $SharedDir $TranscriptDir
    if (-not (Test-Path $src)) { return }
    if ($localProj -and -not (Test-Path $localProj)) { $localProj = "" }
    $n = 0; $bytes = 0; $skipped = 0
    foreach ($f in (Get-ChildItem $src -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        if ($f.Extension -ne ".jsonl" -and $f.Extension -ne ".ndjson") { continue }
        $rel = $f.FullName.Substring($src.Length).TrimStart("\")
        $overwrite = $false
        if ($localProj) {
            $lf = Join-Path $localProj $rel
            if (Test-Path $lf) {
                $cLines = Get-JsonlLineCount $f.FullName
                $lLines = Get-JsonlLineCount $lf
                # Must match the exact rule Sync-Projects uses to replace a file:
                # more lines, or same lines but different bytes.
                if ($lLines -gt $cLines) { $overwrite = $true }
                elseif ($lLines -eq $cLines -and ((Get-Item $lf).Length -ne $f.Length)) { $overwrite = $true }
            }
        }
        if (-not $overwrite) { $skipped++; continue }
        $t   = Join-Path (Join-Path $dest $TranscriptDir) $rel
        $par = Split-Path $t -Parent
        if (-not (Test-Path $par)) { New-Item -ItemType Directory -Path $par -Force | Out-Null }
        Copy-Item $f.FullName $t -Force
        $n++; $bytes += $f.Length
    }
    Write-OK ("Previous cloud transcripts backed up: {0} file(s), {1:N1} MB (skipped {2} untouched)" -f $n, ($bytes / 1MB), $skipped)
}

# ----------------------------------------------------------------- cleanup ---
if ($Mode -eq "cleanup") {
    Write-Host ""
    Write-Host "=== Backup retention check ===" -ForegroundColor White
    $plan = @()
    foreach ($pair in @(@($LocalBackupDir,"local",$KeepLocal), @($CloudBackupDir,"cloud",$KeepCloud))) {
        $dir = $pair[0]; $label = $pair[1]; $keep = [int]$pair[2]
        if (-not (Test-Path $dir)) { Write-Warn "$label backup folder missing: $dir"; continue }
        $all = @(Get-ChildItem $dir -Directory -Force -ErrorAction SilentlyContinue |
                  Where-Object { $_.Name -match '^\d{8}-\d{6}' -and $PinnedBackups -notcontains $_.Name } |
                  Sort-Object Name -Descending)
        $old = @($all | Select-Object -Skip $keep)
        $tot = [double]0
        foreach ($d in $old) {
            try { $tot += (@(Get-ChildItem $d.FullName -Recurse -File -Force -ErrorAction SilentlyContinue) | Measure-Object Length -Sum).Sum } catch {}
        }
        $plan += [pscustomobject]@{ Dir=$dir; Label=$label; Keep=$keep; MB=($tot/1MB) }
        Write-Host ("  {0,-5}: {1} snapshot(s), keep {2}, delete {3} ({4:N1} MB)" -f $label,$all.Count,$keep,$old.Count,($tot/1MB))
        foreach ($d in ($old | Select-Object -First 10)) { Write-Host ("    - {0}" -f $d.Name) }
        if ($old.Count -gt 10) { Write-Host ("    ... and {0} more" -f ($old.Count-10)) }
    }
    if (-not $Yes) {
        Write-Host ""
        Write-Warn "DRY RUN - nothing deleted. Re-run with -Yes to prune the listed snapshots."
        Write-Host ""
        exit 0
    }
    Write-Host ""
    foreach ($p in $plan) { Prune-Backups $p.Dir $p.Keep $p.Label }
    Write-Host ""
    exit 0
}

# ------------------------------------------------------------------ status ---
if ($Mode -eq "status") {
    Write-Host ""
    Write-Host "=== WorkBuddy multi-PC sync status ===" -ForegroundColor White
    Write-Host "  PC            : $env:COMPUTERNAME"
    Write-Host "  Cloud folder  : $ConfigDir"
    $cs = Read-State $CloudState
    $ls = Read-State $LocalState
    if ($cs) {
        Write-Host "  Cloud snapshot: $($cs.snapshotId)"
        Write-Host "  Last push from: $($cs.machine)  at $($cs.timeUtc) UTC"
    } else { Write-Warn "  No cloud snapshot yet - run -Mode push on the PC with the newest data" }
    if ($ls) { Write-Host "  Local snapshot: $($ls.snapshotId)" }
    else    { Write-Warn "  This PC has never pulled" }
    if ($cs -and $ls) {
        if ($cs.snapshotId -eq $ls.snapshotId) { Write-OK "  In sync - safe to push after this session" }
        else { Write-Warn "  DIFFERENT snapshots - run -Mode pull before using this PC" }
    }
    $dir = Resolve-IdentityDir
    if ($dir) {
        $n = 0
        foreach ($f in @("SOUL.md","IDENTITY.md","USER.md","MEMORY.md")) { if (Test-Link (Join-Path $dir $f)) { $n++ } }
        Write-Host "  Identity links: $n / 4"
    } else { Write-Warn "  Identity folder missing (launch + log in once, then pull)" }
    if (Test-Link $SessLocal) { Write-OK "  Session junction: OK -> $((Get-Item $SessLocal -Force).Target)" }
    else { Write-Warn "  Session junction: NOT set (run pull as Administrator)" }
    Write-Host "  WorkBuddy main procs: $(Get-WBMainProcessCount)"
    if (Test-Path $SharedDir) {
        $mb = [math]::Round(((Get-ChildItem $SharedDir -Recurse -File | Measure-Object Length -Sum).Sum)/1MB,1)
        Write-Host "  Shared snapshot: $mb MB"
    }
    Write-Host ""
    Write-Host "  Run -Mode verify for transcript coverage (this is what silently drifts)." -ForegroundColor White
    Write-Host ""
    exit 0
}

# ------------------------------------------------------------------ verify ---
if ($Mode -eq "verify") {
    Write-Host ""
    Write-Host "=== WorkBuddy transcript integrity (read-only) ===" -ForegroundColor White
    Write-Host "  PC           : $env:COMPUTERNAME"
    Write-Host "  Local        : $(Join-Path $Root $TranscriptDir)"
    Write-Host "  Cloud        : $(Join-Path $SharedDir $TranscriptDir)"
    $lm = Get-TranscriptMap (Join-Path $Root $TranscriptDir)
    $cm = Get-TranscriptMap (Join-Path $SharedDir $TranscriptDir)
    Show-TranscriptDrift $lm $cm | Out-Null
    Write-Host ""
    $ld = Join-Path $Root "workbuddy.db"
    $cd = Join-Path $SharedDir "workbuddy.db"
    if ((Test-Path $ld) -and (Test-Path $cd)) {
        try {
            $lh = (Get-FileHash $ld -Algorithm SHA256 -ErrorAction Stop).Hash.Substring(0,12)
            $ch = (Get-FileHash $cd -Algorithm SHA256 -ErrorAction Stop).Hash.Substring(0,12)
            Write-Host ("  DB local {0}  cloud {1}  {2}" -f $lh, $ch, $(if ($lh -eq $ch) { "identical" } else { "DIFFERENT (normal if one side worked since last push)" }))
        } catch {
            Write-Warn "  DB hash skipped (file locked while WorkBuddy is running)"
        }
    }
    $cs = Read-State $CloudState; $ls = Read-State $LocalState
    Write-Host ("  Snapshot  cloud={0}  local={1}" -f $(if ($cs) { $cs.snapshotId } else { "none" }), $(if ($ls) { $ls.snapshotId } else { "none" }))
    Write-Host ""
    Write-Host "  No files were changed. Run this after every PC switch to catch drift early." -ForegroundColor White
    Write-Host ""
    exit 0
}

# -------------------------------------------------------------------- pull ---
if ($Mode -eq "pull") {
    Assert-Closed
    if (-not (Test-Path $Root)) { New-Item -ItemType Directory -Path $Root -Force | Out-Null }

    $cs = Read-State $CloudState
    if (-not $cs -or -not (Test-Path $SharedDir)) {
        Write-Err "No cloud snapshot found. On the PC that currently has the newest data, run -Mode push first."
        exit 1
    }

    $ls = Read-State $LocalState
    if ($ls -and ($ls.snapshotId -eq $cs.snapshotId)) {
        Write-OK "Already on cloud snapshot $($cs.snapshotId) - nothing to copy"
        Write-Warn "Local edits made since that push are kept. Run -Mode verify to compare transcripts."
    } else {
        Invoke-Preflight "pull"

        $bak = Join-Path $Root ("sync-backups\" + (Get-Stamp))
        New-Item -ItemType Directory -Path $bak -Force | Out-Null
        Write-Step "Backing up this PC's current data to $bak"
        foreach ($f in $DbFiles) {
            $p = Join-Path $Root $f
            if (Test-Path $p) { Copy-Item $p (Join-Path $bak $f) -Force }
        }
        foreach ($d in ($Dirs + $TranscriptDir)) {
            $p = Join-Path $Root $d
            if (Test-Path $p) { Copy-Tree $p (Join-Path $bak $d) | Out-Null }
        }
        Write-OK "Backup kept - changes you forgot to push are NOT lost"
        Prune-Backups $LocalBackupDir $KeepLocal "local"

        Write-Step "Pulling cloud snapshot $($cs.snapshotId)"
        foreach ($f in $DbFiles) {
            $src = Join-Path $SharedDir $f
            $dst = Join-Path $Root $f
            if (Test-Path $src) { Copy-Item $src $dst -Force; Write-OK $f }
            elseif (Test-Path $dst) { Remove-Item $dst -Force; Write-OK "removed stale $f" }
        }
        if ($IncludeSettings) {
            $sp = Join-Path $SharedDir "settings.json"
            if (Test-Path $sp) { Copy-Item $sp (Join-Path $Root "settings.json") -Force; Write-OK "settings.json" }
        }
        foreach ($d in $Dirs) {
            $src = Join-Path $SharedDir $d
            if (Test-Path $src) { if (Copy-Tree $src (Join-Path $Root $d)) { Write-OK $d } }
        }
        Sync-Projects (Join-Path $SharedDir $TranscriptDir) (Join-Path $Root $TranscriptDir) "pull"
    }

    Ensure-Links
    Write-State $LocalState @{ snapshotId = $cs.snapshotId; pulledUtc = (Get-Date).ToUniversalTime().ToString("o"); machine = $env:COMPUTERNAME }
    Write-OK "This PC is now on snapshot $($cs.snapshotId)"
    Write-Host ""
    Write-Host "You can open WorkBuddy now. Remember to run -Mode push after quitting it." -ForegroundColor White
    Write-Host ""
    exit 0
}

# -------------------------------------------------------------------- push ---
Assert-Closed
if ($Force) {
    Write-Host ""
    Write-Warn "FORCE PUSH: conflict checks bypassed - the cloud snapshot WILL be overwritten."
}
$cs = Read-State $CloudState
$ls = Read-State $LocalState
if ($cs -and $Force) {
    Write-Warn "Cloud snapshot being replaced: pushed by '$($cs.machine)' at $($cs.timeUtc) UTC"
}

if ($cs -and $ls -and ($cs.snapshotId -ne $ls.snapshotId) -and -not $Force) {
    Write-Err "CONFLICT: cloud was last pushed by '$($cs.machine)' at $($cs.timeUtc) UTC,"
    Write-Err "but this PC pulled '$($ls.snapshotId)'. Pushing would overwrite the other PC's session."
    Write-Err "Run -Mode pull first (it backs up local data), or use -Mode forcepush"
    Write-Err "if this PC definitely holds the newest conversations."
    exit 1
}
if (-not $ls -and $cs -and -not $Force) {
    Write-Err "This PC has never pulled. Run -Mode pull first, or use -Mode forcepush."
    exit 1
}

Invoke-Preflight "push"

if (-not (Test-Path $SharedDir)) { New-Item -ItemType Directory -Path $SharedDir -Force | Out-Null }

# Rollback point: keep the previous cloud DB AND cloud transcripts.
$cbak = Join-Path $ConfigDir ("shared-backups\" + (Get-Stamp))
New-Item -ItemType Directory -Path $cbak -Force | Out-Null
foreach ($f in $DbFiles) {
    $p = Join-Path $SharedDir $f
    if (Test-Path $p) { Copy-Item $p (Join-Path $cbak $f) -Force }
}
Backup-CloudTranscripts $cbak (Join-Path $Root $TranscriptDir)
Write-OK "Previous cloud snapshot backed up to $cbak"
Prune-Backups $CloudBackupDir $KeepCloud "cloud"

Write-Step "Pushing this PC's data to the cloud snapshot"
foreach ($f in $DbFiles) {
    $dst = Join-Path $SharedDir $f
    if (Test-Path $dst) { Remove-Item $dst -Force }
    $src = Join-Path $Root $f
    if (Test-Path $src) { Copy-Item $src $dst -Force; Write-OK $f }
}
if ($IncludeSettings) {
    $sp = Join-Path $Root "settings.json"
    if (Test-Path $sp) { Copy-Item $sp (Join-Path $SharedDir "settings.json") -Force; Write-OK "settings.json" }
}
foreach ($d in $Dirs) {
    $src = Join-Path $Root $d
    if (Test-Path $src) { if (Copy-Tree $src (Join-Path $SharedDir $d)) { Write-OK $d } }
}
Sync-Projects (Join-Path $Root $TranscriptDir) (Join-Path $SharedDir $TranscriptDir) "push"

$id = "$(Get-Stamp)-$env:COMPUTERNAME"
$state = @{ snapshotId = $id; machine = $env:COMPUTERNAME; timeUtc = (Get-Date).ToUniversalTime().ToString("o") }
Write-State $CloudState $state
Write-State $LocalState $state
Write-OK "New cloud snapshot: $id"
Write-Host ""
Write-Warn "Wait for OneDrive to finish uploading sync-state.json and shared\ before switching PCs."
Write-Warn "Never run WorkBuddy on two PCs at the same time."
Write-Host ""
