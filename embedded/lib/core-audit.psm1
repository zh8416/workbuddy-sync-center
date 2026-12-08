#Requires -Version 5.1
<#
    core-audit.psm1
    多设备操作记录。
    每台机器写自己的 audit-<机器名>.jsonl（本机 APPDATA + 云端共享目录各一份），
    程序汇总读取全部文件。独立文件避免同时写同一文件产生 OneDrive 冲突副本。
    读取时按唯一键去重，避免本机与云端两份被重复计数。
#>

Import-Module (Join-Path $PSScriptRoot "core-common.psm1") -Force -DisableNameChecking

function Get-WBAuditDir {
    $cfg = Get-WBConfig
    $d = Join-Path $cfg.SyncDir "audit"
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    return $d
}

function Get-WBAuditReadDirs {
    <# 读取范围：本机 APPDATA + 云端共享 audit + 旧版 SyncCenter\audit（只读兼容） #>
    $cfg = Get-WBConfig
    $dirs = @(Join-Path $cfg.SyncDir "audit")
    $shared = Join-Path $cfg.CloudConfigDir "audit"
    if ($shared -notin $dirs -and (Test-Path $shared)) { $dirs += $shared }
    $legacy = Join-Path $cfg.CloudConfigDir "SyncCenter\audit"
    if ($legacy -notin $dirs -and (Test-Path $legacy)) { $dirs += $legacy }
    return $dirs
}

function Get-WBAuditCloudDir {
    <# 云端共享审计目录：每台机器一个独立文件，靠 OneDrive 汇总 #>
    $cfg = Get-WBConfig
    $d = Join-Path $cfg.CloudConfigDir "audit"
    try { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null } } catch { }
    return $d
}

function Get-WBAuditEntryKey {
    <# 审计条目唯一键，用于跨目录去重 #>
    param($Entry)
    $ts = [string]$Entry.ts
    if (-not $ts) { $ts = [string]$Entry.Time }
    return ("{0}|{1}|{2}|{3}|{4}" -f $Entry.machine, $ts, $Entry.action, $Entry.result, $Entry.snapshot)
}

function Add-WBAudit {
    <# 追加一条操作记录：本机 APPDATA 与云端共享 audit 各写一份（独立文件，避免冲突副本） #>
    param(
        [Parameter(Mandatory=$true)][string]$Action,
        [string]$Result = "ok",
        [double]$ElapsedSec = 0,
        [string]$Snapshot = "",
        [int]$ChangedFiles = 0,
        [string]$Summary = "",
        [string]$Detail = ""
    )
    $localDir = Get-WBAuditDir
    $cloudDir = Get-WBAuditCloudDir
    $machine = $env:COMPUTERNAME
    $fileName = "audit-{0}.jsonl" -f ($machine -replace '[^\w\-]', '_')
    $entry = [ordered]@{
        ts         = (Get-Date).ToUniversalTime().ToString("o")
        localTime  = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        machine    = $machine
        action     = $Action
        result     = $Result
        elapsedSec = [math]::Round($ElapsedSec, 1)
        snapshot   = $Snapshot
        changedFiles = $ChangedFiles
        summary    = $Summary
        detail     = $Detail
    }
    $json = ($entry | ConvertTo-Json -Compress)
    # 本机失败不影响云端尝试，反之亦然
    foreach ($target in @((Join-Path $localDir $fileName), (Join-Path $cloudDir $fileName))) {
        try { Add-Content -Path $target -Value $json -Encoding UTF8 } catch { }
    }
    return $entry
}

function Get-WBAudit {
    <# 汇总所有设备的记录，按时间倒序。可筛选机器、限制条数 #>
    param([int]$Limit = 300, [string]$Machine = "")
    $dirs = Get-WBAuditReadDirs
    $all = New-Object System.Collections.ArrayList
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($dir in $dirs) {
        foreach ($f in (Get-ChildItem $dir -File -Filter "audit-*.jsonl" -ErrorAction SilentlyContinue)) {
            try {
                foreach ($line in [System.IO.File]::ReadLines($f.FullName)) {
                    if ([string]::IsNullOrWhiteSpace($line)) { continue }
                    try {
                        $o = $line | ConvertFrom-Json
                        if ($Machine -and $o.machine -ne $Machine) { continue }
                        $key = Get-WBAuditEntryKey $o
                        if (-not $key -or -not $seen.Add($key)) { continue }
                        [void]$all.Add($o)
                    } catch { }
                }
            } catch { }
        }
    }
    $sorted = $all | Sort-Object { try { [datetime]$_.ts } catch { [datetime]::MinValue } } -Descending
    if ($Limit -gt 0) { $sorted = $sorted | Select-Object -First $Limit }
    return @($sorted)
}

function Get-WBAuditMachines {
    <# 列出出现过的设备、记录数、最后操作时间、最后动作 #>
    param()
    $dirs = Get-WBAuditReadDirs
    $map = @{}
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($dir in $dirs) {
        foreach ($f in (Get-ChildItem $dir -File -Filter "audit-*.jsonl" -ErrorAction SilentlyContinue)) {
            try {
                foreach ($line in [System.IO.File]::ReadLines($f.FullName)) {
                    if ([string]::IsNullOrWhiteSpace($line)) { continue }
                    try {
                        $o = $line | ConvertFrom-Json
                        $m = [string]$o.machine
                        if (-not $m) { continue }
                        $key = Get-WBAuditEntryKey $o
                        if (-not $key -or -not $seen.Add($key)) { continue }
                        if (-not $map.ContainsKey($m)) {
                            $map[$m] = [pscustomobject]@{ Machine=$m; Count=0; LastTime=$null; LastAction=""; LastResult="" }
                        }
                        $e = $map[$m]; $e.Count++
                        $t = try { [datetime]$o.ts } catch { [datetime]::MinValue }
                        if (-not $e.LastTime -or $t -gt $e.LastTime) {
                            $e.LastTime = $t; $e.LastAction = $o.action; $e.LastResult = $o.result
                        }
                    } catch { }
                }
            } catch { }
        }
    }
    return @($map.Values | Sort-Object LastTime -Descending)
}

function Get-WBLastPushInfo {
    <# 综合快照状态与操作记录，找出最近一次 PUSH 的设备与时间 #>
    param()
    $snap = Get-WBSnapshot
    $audit = @(Get-WBAudit -Limit 2000 | Where-Object { $_.action -in @("push","forcepush","merge") })
    $last = $audit | Select-Object -First 1
    # 审计记录只存本机（APPDATA），跨机器看不到别人的推送；云端快照才是“最近一次推送到云端”的权威来源。
    $snapTimeLocal = $null
    if ($snap.CloudTimeUtc) {
        try { $snapTimeLocal = ([datetimeoffset]::Parse([string]$snap.CloudTimeUtc)).ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss") } catch { }
    }
    return [pscustomobject]@{
        SnapshotMachine   = $snap.CloudMachine
        SnapshotTime      = $snap.CloudTimeUtc
        SnapshotTimeLocal = $snapTimeLocal
        SnapshotId        = $snap.CloudSnapshot
        LastPushMachine   = if ($last) { $last.machine } else { $null }
        LastPushTime      = if ($last) { $last.localTime } else { $null }
        LastPushAction    = if ($last) { $last.action } else { $null }
    }
}

function Sync-WBAuditToCloud {
    <#
      历史回灌：把本机 APPDATA 与旧版 SyncCenter\audit 里尚未进入云端共享目录的条目补过去。
      - 按条目自身的 machine 写入对应 audit-<机器名>.jsonl，不混淆归属；
      - 按唯一键去重，只补缺不覆盖，不改动源文件；
      - 各机器只由本机回灌自己的历史，避免两台机器同时写同一个文件产生 OneDrive 冲突副本。
      返回 @{ Moved=补入条数; Files=涉及文件数; CloudDir=目标目录 }
    #>
    $cfg = Get-WBConfig
    $cloudDir = Get-WBAuditCloudDir
    $machine = $env:COMPUTERNAME
    $cloudPath = (Resolve-Path $cloudDir -ErrorAction SilentlyContinue).Path

    # 目标目录现有条目的唯一键（全部文件）
    $existing = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($f in (Get-ChildItem $cloudDir -File -Filter "audit-*.jsonl" -ErrorAction SilentlyContinue)) {
        foreach ($line in [System.IO.File]::ReadLines($f.FullName)) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            try { [void]$existing.Add((Get-WBAuditEntryKey ($line | ConvertFrom-Json))) } catch { }
        }
    }

    # 来源目录：本机 APPDATA + 旧版 SyncCenter\audit（跳过目标自身）
    $sourceDirs = @()
    $localDir = Join-Path $cfg.SyncDir "audit"
    $legacyDir = Join-Path $cfg.CloudConfigDir "SyncCenter\audit"
    foreach ($d in @($localDir, $legacyDir)) {
        if (-not (Test-Path $d)) { continue }
        $rp = (Resolve-Path $d -ErrorAction SilentlyContinue).Path
        if ($rp -and $rp -ne $cloudPath) { $sourceDirs += $d }
    }

    $moved = 0
    $files = 0
    foreach ($dir in $sourceDirs) {
        foreach ($f in (Get-ChildItem $dir -File -Filter "audit-*.jsonl" -ErrorAction SilentlyContinue)) {
            $fileMoved = 0
            foreach ($line in [System.IO.File]::ReadLines($f.FullName)) {
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                try {
                    $o = $line | ConvertFrom-Json
                    $m = [string]$o.machine
                    if (-not $m) { continue }
                    # 只回灌本机自己的记录：避免两台机器同时写同一个目标文件
                    if ($m -ne $machine) { continue }
                    $key = Get-WBAuditEntryKey $o
                    if (-not $key -or -not $existing.Add($key)) { continue }
                    $ownFile = "audit-{0}.jsonl" -f ($m -replace '[^\w\-]', '_')
                    Add-Content -Path (Join-Path $cloudDir $ownFile) -Value $line.TrimEnd([char]13, [char]10) -Encoding UTF8
                    $moved++; $fileMoved++
                } catch { }
            }
            if ($fileMoved -gt 0) { $files++ }
        }
    }
    return [pscustomobject]@{ Moved=$moved; Files=$files; CloudDir=$cloudDir }
}

Export-ModuleMember -Function *
