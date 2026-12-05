#Requires -Version 5.1
<#
    core-audit.psm1
    多设备操作记录。
    每台机器写自己的 audit-<机器名>.jsonl，程序汇总读取全部文件。
    这样所有机器的记录都能汇总看到，且不会因为同时写同一个文件产生 OneDrive 冲突副本。
#>

Import-Module (Join-Path $PSScriptRoot "core-common.psm1") -Force -DisableNameChecking

function Get-WBAuditDir {
    $cfg = Get-WBConfig
    $d = Join-Path $cfg.SyncDir "audit"
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    return $d
}

function Get-WBAuditReadDirs {
    <# 读取范围：内置新版目录（写）+ 旧版 SyncCenter\audit（只读），避免历史记录看起来丢失 #>
    $cfg = Get-WBConfig
    $dirs = @(Join-Path $cfg.SyncDir "audit")
    $legacy = Join-Path $cfg.CloudConfigDir "SyncCenter\audit"
    if ($legacy -ne $dirs[0] -and (Test-Path $legacy)) { $dirs += $legacy }
    return $dirs
}

function Add-WBAudit {
    <# 追加一条操作记录到本机专属文件 #>
    param(
        [Parameter(Mandatory=$true)][string]$Action,
        [string]$Result = "ok",
        [double]$ElapsedSec = 0,
        [string]$Snapshot = "",
        [int]$ChangedFiles = 0,
        [string]$Summary = "",
        [string]$Detail = ""
    )
    $dir = Get-WBAuditDir
    $machine = $env:COMPUTERNAME
    $file = Join-Path $dir ("audit-{0}.jsonl" -f ($machine -replace '[^\w\-]', '_'))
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
    try {
        $json = ($entry | ConvertTo-Json -Compress)
        Add-Content -Path $file -Value $json -Encoding UTF8
    } catch { }
    return $entry
}

function Get-WBAudit {
    <# 汇总所有设备的记录，按时间倒序。可筛选机器、限制条数 #>
    param([int]$Limit = 300, [string]$Machine = "")
    $dirs = Get-WBAuditReadDirs
    $all = New-Object System.Collections.ArrayList
    foreach ($dir in $dirs) {
        foreach ($f in (Get-ChildItem $dir -File -Filter "audit-*.jsonl" -ErrorAction SilentlyContinue)) {
            try {
                foreach ($line in [System.IO.File]::ReadLines($f.FullName)) {
                    if ([string]::IsNullOrWhiteSpace($line)) { continue }
                    try {
                        $o = $line | ConvertFrom-Json
                        if ($Machine -and $o.machine -ne $Machine) { continue }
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
    foreach ($dir in $dirs) {
        foreach ($f in (Get-ChildItem $dir -File -Filter "audit-*.jsonl" -ErrorAction SilentlyContinue)) {
            try {
                foreach ($line in [System.IO.File]::ReadLines($f.FullName)) {
                    if ([string]::IsNullOrWhiteSpace($line)) { continue }
                    try {
                        $o = $line | ConvertFrom-Json
                        $m = [string]$o.machine
                        if (-not $m) { continue }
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
    return [pscustomobject]@{
        SnapshotMachine = $snap.CloudMachine
        SnapshotTime    = $snap.CloudTimeUtc
        SnapshotId      = $snap.CloudSnapshot
        LastPushMachine = if ($last) { $last.machine } else { $null }
        LastPushTime    = if ($last) { $last.localTime } else { $null }
        LastPushAction  = if ($last) { $last.action } else { $null }
    }
}

Export-ModuleMember -Function *
