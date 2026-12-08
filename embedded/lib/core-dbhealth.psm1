#Requires -Version 5.1
<#
    core-dbhealth.psm1
    WorkBuddy 数据库健康状态检查与修复。

    背景：WorkBuddy 异常退出/被同步程序干扰后，可能残留 workbuddy.db-shm、
    workbuddy.db-wal 或 workbuddy.db.recovered 等文件，导致下次启动时被
    "数据库文件被占用"误判卡死。本模块：
      - Get-WBDbHealth  : 只读检查，给出 healthy / warning / critical / skipped 四级判定
      - Invoke-WBDbFix  : 在 WorkBuddy 完全关闭的前提下，先备份，再把残留文件改名（不删除）

    设计原则：
      1. 默认只读，绝不擅自改动数据库；修复必须显式调用。
      2. 修复只做"改名"，可随时改回；且先整目录备份。
      3. WAL 比主库新 = 可能含未落盘数据，绝不自动处理，只提示。
      4. WorkBuddy 正在运行时不检查写入锁、不修复，避免与运行中的进程打架。
#>

# 依赖 core-common（Get-WBConfig / Get-WBProcessCount / Write-WBLog）与 core-db（完整性检查）
function Get-WBDbPaths {
    param([string]$LocalRoot = "")
    $root = if ($LocalRoot) { $LocalRoot } else { (Get-WBConfig).LocalRoot }
    return [pscustomobject]@{
        Root       = $root
        Db         = Join-Path $root "workbuddy.db"
        Wal        = Join-Path $root "workbuddy.db-wal"
        Shm        = Join-Path $root "workbuddy.db-shm"
        Recovered  = Join-Path $root "workbuddy.db.recovered"
    }
}

function Get-WBFileStamp {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return $null }
    try {
        $i = Get-Item $Path -Force
        return [pscustomobject]@{ Exists=$true; Length=[int64]$i.Length; LastWrite=$i.LastWriteTime }
    } catch { return $null }
}

function Test-WBDbExclusive {
    <#
      只读探测主库是否被独占。
      旧版用 FileAccess::ReadWrite + FileShare::None 打开，虽然不写内容，
      但会让 OneDrive 认为文件被改动而反复上传。这里改为只读打开：
      被独占时依然会失败，检测能力不变，且完全不碰文件内容与时间戳。
    #>
    param([string]$Path)
    if (-not (Test-Path $Path)) { return [pscustomobject]@{ Ok=$false; Locked=$false; Error="not found" } }
    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        $fs.Close(); $fs.Dispose()
        return [pscustomobject]@{ Ok=$true; Locked=$false; Error="" }
    } catch {
        return [pscustomobject]@{ Ok=$false; Locked=$true; Error=$_.Exception.Message }
    }
}

function Get-WBDbIntegrity {
    <# PRAGMA integrity_check；只读。返回 ok / 错误信息 / skipped #>
    param([string]$Path)
    if (-not (Test-Path $Path)) { return [pscustomobject]@{ Ok=$false; Result="not found"; Skipped=$true } }
    try {
        $rows = Invoke-WBDbQuery -DbPath $Path -Sql "PRAGMA integrity_check;"
        if ($rows -and $rows.Count -gt 0) {
            $v = [string]$rows[0].integrity_check
            return [pscustomobject]@{ Ok=($v -eq "ok"); Result=$v; Skipped=$false }
        }
        return [pscustomobject]@{ Ok=$false; Result="empty result"; Skipped=$false }
    } catch {
        return [pscustomobject]@{ Ok=$false; Result=$_.Exception.Message; Skipped=$false }
    }
}

function Get-WBDbHealth {
    <#
        只读健康检查。返回：
          Status      : healthy | warning | critical | skipped
          Headline    : 一句话结论（中文）
          Details     : 字符串数组，逐条发现
          Suggestions : 字符串数组，处置建议
          CanFix      : 是否可安全自动修复（WorkBuddy 已关闭 且 仅存在可安全改名的残留）
          Files       : 各文件状态明细
    #>
    param(
        [string]$LocalRoot = "",
        [switch]$Deep      = $false
    )
    $p = Get-WBDbPaths -LocalRoot $LocalRoot
    $details = New-Object System.Collections.ArrayList
    $suggest = New-Object System.Collections.ArrayList
    $files = @()
    $wbRunning = (Get-WBProcessCount) -gt 0

    $db = Get-WBFileStamp $p.Db
    $wal = Get-WBFileStamp $p.Wal
    $shm = Get-WBFileStamp $p.Shm
    $rec = Get-WBFileStamp $p.Recovered

    $files += [pscustomobject]@{ Name="workbuddy.db"; Exists=[bool]$db; Size=$(if($db){$db.Length}else{0}); Time=$(if($db){$db.LastWrite.ToString("yyyy-MM-dd HH:mm:ss")}else{""}) }
    $files += [pscustomobject]@{ Name="workbuddy.db-wal"; Exists=[bool]$wal; Size=$(if($wal){$wal.Length}else{0}); Time=$(if($wal){$wal.LastWrite.ToString("yyyy-MM-dd HH:mm:ss")}else{""}) }
    $files += [pscustomobject]@{ Name="workbuddy.db-shm"; Exists=[bool]$shm; Size=$(if($shm){$shm.Length}else{0}); Time=$(if($shm){$shm.LastWrite.ToString("yyyy-MM-dd HH:mm:ss")}else{""}) }
    $files += [pscustomobject]@{ Name="workbuddy.db.recovered"; Exists=[bool]$rec; Size=$(if($rec){$rec.Length}else{0}); Time=$(if($rec){$rec.LastWrite.ToString("yyyy-MM-dd HH:mm:ss")}else{""}) }

    # 主库不存在 → critical（无数据库可检查）
    if (-not $db) {
        [void]$details.Add("未找到主数据库 workbuddy.db：$($p.Db)")
        [void]$suggest.Add("确认 WorkBuddy 数据目录，或先用备份恢复。")
        return [pscustomobject]@{ Status="critical"; Headline="未找到数据库文件"; Details=@($details); Suggestions=@($suggest); CanFix=$false; Files=$files; WorkBuddyRunning=$wbRunning; CheckedAt=(Get-Date).ToString("yyyy-MM-dd HH:mm:ss") }
    }

    # 主库过小（<32KB）→ 可疑
    if ($db.Length -lt 32768) {
        [void]$details.Add("主数据库偏小（$($db.Length) 字节），可能为损坏的空壳。")
        [void]$suggest.Add("不要删除主库；优先从 restore-backups 恢复。")
    }

    # WAL 比主库新 = 可能含未落盘数据，绝不动它，只警示
    $walNewer = $false
    if ($wal) {
        if ($wal.LastWrite -gt $db.LastWrite) {
            $walNewer = $true
            [void]$details.Add("workbuddy.db-wal 比主库新（$($wal.LastWrite.ToString('MM-dd HH:mm'))），可能含未写入的数据。")
            [void]$suggest.Add("此 WAL 不可自动清理；先让 WorkBuddy 正常关闭以合并 WAL。")
        } else {
            [void]$details.Add("存在 workbuddy.db-wal（$($wal.Length) 字节），时间早于主库，属可安全清理的残留。")
        }
    }
    if ($shm) {
        [void]$details.Add("存在 workbuddy.db-shm（$($shm.Length) 字节），共享内存残留文件。")
    }
    if ($rec) {
        [void]$details.Add("存在 workbuddy.db.recovered（$($rec.Length) 字节），疑似恢复失败产物。")
        [void]$suggest.Add("该文件通常是上次修复失败的残留，建议改名归档。")
    }

    # WorkBuddy 运行中：WAL/SHM 属正常活动文件，跳过锁检测与修复
    if ($wbRunning) {
        [void]$details.Add("WorkBuddy 正在运行，WAL/SHM 可能正在使用；已跳过写入锁检测与修复。")
        [void]$suggest.Add("完全退出 WorkBuddy（含托盘）后再做健康检查。")
        return [pscustomobject]@{ Status="skipped"; Headline="WorkBuddy 运行中，已跳过"; Details=@($details); Suggestions=@($suggest); CanFix=$false; Files=$files; WorkBuddyRunning=$true; CheckedAt=(Get-Date).ToString("yyyy-MM-dd HH:mm:ss") }
    }

    # 独占检测
    $excl = Test-WBDbExclusive -Path $p.Db
    if ($excl.Locked) {
        [void]$details.Add("主库仍被某进程独占：$($excl.Error)")
        [void]$suggest.Add("用 handle64.exe -a workbuddy.db 找到占用进程并结束它。")
    }

    # 完整性（--Deep 时才做，避免每次启动都全表校验耗时）
    $integrity = $null
    if ($Deep) {
        $integrity = Get-WBDbIntegrity -Path $p.Db
        if (-not $integrity.Skipped) {
            if ($integrity.Ok) { [void]$details.Add("数据库完整性检查：ok。") }
            else {
                [void]$details.Add("数据库完整性异常：$($integrity.Result)")
                [void]$suggest.Add("从 restore-backups 中最新的备份恢复主库。")
            }
        }
    }

    # 判定
    $hasResidue = [bool]($wal -or $shm -or $rec)
    $critical = (-not $excl.Ok -and $excl.Locked) -or ($integrity -and -not $integrity.Skipped -and -not $integrity.Ok) -or ($db.Length -lt 32768)
    $canFix = $hasResidue -and (-not $walNewer) -and (-not $critical)

    if ($critical) {
        $status = "critical"; $headline = "数据库异常，需人工介入"
    } elseif ($hasResidue -and -not $walNewer) {
        $status = "warning"; $headline = "检测到数据库锁残留，建议修复"
        [void]$suggest.Add("可在同步中心点「修复数据库」自动改名残留文件（会先备份）。")
    } elseif ($walNewer) {
        $status = "warning"; $headline = "WAL 含新数据，暂不处理"
    } else {
        $status = "healthy"; $headline = "数据库状态正常"
        [void]$details.Add("主库文件完好，无残留锁文件。")
    }

    return [pscustomobject]@{
        Status=$status; Headline=$headline; Details=@($details); Suggestions=@($suggest)
        CanFix=[bool]$canFix; Files=$files; WorkBuddyRunning=$false
        ExclusiveOk=[bool]$excl.Ok; Integrity=$(if($integrity){$integrity.Result}else{"skipped"})
        DbPath=$p.Db; CheckedAt=(Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    }
}

function Invoke-WBDbFix {
    <#
        修复残留锁文件。安全护栏：
          - WorkBuddy 必须完全关闭
          - 先备份整个 .workbuddy 目录到 restore-backups
          - 只改名不删除，加时间戳后缀
          - WAL 比主库新则跳过（保护未落盘数据）
          - critical 状态（主库损坏/被独占）拒绝自动修复
    #>
    param(
        [string]$LocalRoot = "",
        [scriptblock]$Log = $null
    )
    function Say($m) { if ($Log) { & $Log $m } }

    $health = Get-WBDbHealth -LocalRoot $LocalRoot
    if ($health.WorkBuddyRunning) {
        return [pscustomobject]@{ Ok=$false; Code="WBRUNNING"; Message="WorkBuddy 正在运行，请先完全退出（含托盘）再修复。"; Health=$health }
    }
    if (-not (Get-WBFileStamp $health.DbPath)) {
        return [pscustomobject]@{ Ok=$false; Code="NODB"; Message="未找到主数据库，无法修复。"; Health=$health }
    }
    # critical：被独占或完整性失败 → 拒绝自动改名
    if ($health.Status -eq "critical" -and -not $health.CanFix) {
        return [pscustomobject]@{ Ok=$false; Code="CRITICAL"; Message="数据库处于异常状态（被占用或完整性失败），自动修复已拒绝，请人工处理。"; Health=$health }
    }

    $p = Get-WBDbPaths -LocalRoot $LocalRoot
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $backupRoot = Join-Path $p.Root "restore-backups"
    $backupDir = Join-Path $backupRoot "$stamp-dbhealth"

    # 1) 备份根目录层的数据库相关文件（关键：出问题可还原）。
    #    注意：绝不能 Copy-Item 整个 root 到一个位于 root 内部的目标目录，
    #    否则会把 restore-backups 自己复制进自己，形成无限递归。只复制根层的
    #    workbuddy.db* 文件即可覆盖本次修复涉及的全部对象。
    try {
        if (-not (Test-Path $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }
        Say "备份数据库文件到：$backupDir"
        Get-ChildItem -Path $p.Root -File -Force | Where-Object { $_.Name -like "workbuddy.db*" } | ForEach-Object {
            Copy-Item $_.FullName (Join-Path $backupDir $_.Name) -Force
        }
    } catch {
        return [pscustomobject]@{ Ok=$false; Code="BACKUPFAIL"; Message="备份失败，已中止修复：$($_.Exception.Message)"; Health=$health }
    }

    $dbInfo = Get-WBFileStamp $p.Db
    $renamed = @()
    $skipped = @()

    # 2) 依次处理残留：wal / shm / recovered
    foreach ($item in @(
        @{ Path=$p.Wal; Name="workbuddy.db-wal"; Kind="wal" },
        @{ Path=$p.Shm; Name="workbuddy.db-shm"; Kind="shm" },
        @{ Path=$p.Recovered; Name="workbuddy.db.recovered"; Kind="rec" }
    )) {
        if (-not (Test-Path $item.Path)) { continue }
        $st = Get-WBFileStamp $item.Path
        # WAL 比主库新：保护未落盘数据
        if ($item.Kind -eq "wal" -and $st.LastWrite -gt $dbInfo.LastWrite) {
            $skipped += "$($item.Name)（比主库新，含未写入数据）"
            Say "跳过 $($item.Name)：时间比主库新，可能含未写入数据"
            continue
        }
        $newName = "$($item.Name).bak-$stamp"
        try {
            Rename-Item -Path $item.Path -NewName $newName -Force
            $renamed += "$($item.Name) -> $newName"
            Say "已改名 $($item.Name) -> $newName"
        } catch {
            $skipped += "$($item.Name)（改名失败：$($_.Exception.Message)）"
        }
    }

    $after = Get-WBDbHealth -LocalRoot $LocalRoot
    $ok = ($renamed.Count -gt 0)
    return [pscustomobject]@{
        Ok=$ok
        Code=$(if($ok){"OK"}else{"NOTHING"})
        Message=$(if($ok){"已清理 $($renamed.Count) 个残留文件，可重新启动 WorkBuddy。"}else{"没有需要清理的残留文件。"})
        Renamed=$renamed; Skipped=$skipped
        BackupDir=$backupDir
        Health=$after
    }
}

Export-ModuleMember -Function Get-WBDbHealth, Invoke-WBDbFix, Get-WBDbPaths
