#Requires -Version 5.1
<#
    core-sync.psm1
    PULL / PUSH / 强制推送 / 分组修复 / 智能双向合并 / 备份清理。
    设计原则：尽量复用已验证的 workbuddy-sync.ps1，只补它缺失的"数据库并集"能力。
#>

Import-Module (Join-Path $PSScriptRoot "core-common.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot "core-db.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot "core-verify.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot "core-backup.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot "core-audit.psm1") -Force -DisableNameChecking

function Find-WBRule {
    <# 用 rules.json 匹配一段报错文本，返回处置规则；无匹配返回 $null #>
    param([string]$Text)
    $cfg = Get-WBConfig
    $path = Join-Path $cfg.SyncDir "rules.json"
    if (-not (Test-Path $path) -or [string]::IsNullOrWhiteSpace($Text)) { return $null }
    try { $lib = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return $null }
    $lower = $Text.ToLower()
    foreach ($r in $lib.rules) {
        $kws = @($r.match)
        if ($kws.Count -eq 0) { continue }
        $mode = if ($r.matchMode) { ([string]$r.matchMode).ToLower() } else { "any" }
        if ($mode -eq "all") {
            $hit = $true
            foreach ($kw in $kws) { if (-not $lower.Contains(([string]$kw).ToLower())) { $hit = $false; break } }
        } else {
            $hit = $false
            foreach ($kw in $kws) { if ($lower.Contains(([string]$kw).ToLower())) { $hit = $true; break } }
        }
        if ($hit) { return $r }
    }
    return $null
}

function Assert-WBClosed {
    $n = Get-WBProcessCount
    if ($n -gt 0) { throw "WorkBuddy 仍在运行（$n 个进程）。请完全退出（含托盘图标）后重试。" }
}

function Invoke-WBExternalScript {
    <# 调用外部脚本，捕获输出并逐行回调，返回退出码与输出 #>
    param(
        [Parameter(Mandatory=$true)][string]$Script,
        [string]$Mode = "",
        [switch]$Force,
        [string[]]$Arguments = @(),
        [scriptblock]$Log = $null
    )
    if (-not (Test-Path $Script)) { throw "脚本不存在：$Script" }
    $psArgs = @("-NoProfile","-ExecutionPolicy","Bypass","-File",$Script)
    if ($Mode) { $psArgs += @("-Mode",$Mode) }
    if ($Force) { $psArgs += "-Force" }
    if ($Arguments -and $Arguments.Count -gt 0) { $psArgs += $Arguments }

    $buf = New-Object System.Collections.ArrayList
    & powershell @psArgs 2>&1 | ForEach-Object {
        $s = [string]$_
        [void]$buf.Add($s)
        if ($Log) { & $Log $s }
    }
    $code = $LASTEXITCODE
    if ($null -eq $code) { $code = 0 }
    return [pscustomobject]@{ Code=[int]$code; Output=@($buf) }
}

function Invoke-WBPull {
    param([switch]$Force, [scriptblock]$Log = $null)
    $cfg = Get-WBConfig
    Assert-WBClosed
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-WBExternalScript -Script $cfg.SyncScript -Mode pull -Force:$Force -Log $Log
    $sw.Stop()
    $summary = if ($r.Code -eq 0) { "拉取完成" } else { "拉取失败" }
    $rule = if ($r.Code -ne 0) { Find-WBRule -Text ($r.Output -join "`n") } else { $null }
    Add-WBAudit -Action "pull" -Result $(if($r.Code -eq 0){"ok"}else{"fail"}) -ElapsedSec $sw.Elapsed.TotalSeconds -Summary $summary -Detail ($r.Output -join "`n") | Out-Null
    return [pscustomobject]@{ Ok=($r.Code -eq 0); Code=$r.Code; Output=@($r.Output); Rule=$rule; ElapsedSec=$sw.Elapsed.TotalSeconds }
}

function Invoke-WBPush {
    param([switch]$Force, [scriptblock]$Log = $null)
    $cfg = Get-WBConfig
    Assert-WBClosed
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-WBExternalScript -Script $cfg.SyncScript -Mode push -Force:$Force -Log $Log
    $sw.Stop()
    $snap = Get-WBSnapshot
    $summary = if ($r.Code -eq 0) { "推送完成，新快照 " + $snap.CloudSnapshot } else { "推送失败" }
    $rule = if ($r.Code -ne 0) { Find-WBRule -Text ($r.Output -join "`n") } else { $null }
    Add-WBAudit -Action $(if($Force){"forcepush"}else{"push"}) -Result $(if($r.Code -eq 0){"ok"}else{"fail"}) -ElapsedSec $sw.Elapsed.TotalSeconds -Snapshot $snap.CloudSnapshot -Summary $summary -Detail ($r.Output -join "`n") | Out-Null
    return [pscustomobject]@{ Ok=($r.Code -eq 0); Code=$r.Code; Output=@($r.Output); Rule=$rule; ElapsedSec=$sw.Elapsed.TotalSeconds }
}

function Invoke-WBFixGroups {
    param([scriptblock]$Log = $null)
    $cfg = Get-WBConfig
    if (-not (Test-Path $cfg.FixGroupsScript)) { throw "缺少分组修复脚本：$($cfg.FixGroupsScript)" }
    $r = Invoke-WBExternalScript -Script $cfg.FixGroupsScript -Arguments @("-Apply","-Yes","-PruneDuplicates","-Quiet") -Log $Log
    Add-WBAudit -Action "fixgroups" -Result $(if($r.Code -eq 0){"ok"}else{"fail"}) -Summary "修复分组归属" -Detail ($r.Output -join "`n") | Out-Null
    return [pscustomobject]@{ Ok=($r.Code -eq 0); Code=$r.Code; Output=@($r.Output) }
}

function Invoke-WBFixProjectDir {
    param([scriptblock]$Log = $null)
    $cfg = Get-WBConfig
    if (-not (Test-Path $cfg.FixDirScript)) { throw "缺少目录修复脚本：$($cfg.FixDirScript)" }
    $r = Invoke-WBExternalScript -Script $cfg.FixDirScript -Log $Log
    Add-WBAudit -Action "fixdir" -Result $(if($r.Code -eq 0){"ok"}else{"fail"}) -Summary "修复项目目录名" -Detail ($r.Output -join "`n") | Out-Null
    return [pscustomobject]@{ Ok=($r.Code -eq 0); Code=$r.Code; Output=@($r.Output) }
}

function Invoke-WBMerge {
    <#
        智能双向合并：
          1 分析，若存在真分叉立即中止
          2 保存合并前的本地数据库（含本地独有 session 行）
          3 pull -Force：云端较长的对话覆盖本地较短的；本地较长的由脚本自动保留
          4 数据库并集：把合并前本地库的行补回来
          5 push：把合并结果发布到云端
          6 修复分组
    #>
    param([scriptblock]$Log = $null, [switch]$SkipPush)

    $cfg = Get-WBConfig
    Assert-WBClosed
    $sw = [Diagnostics.Stopwatch]::StartNew()
    function Say($m) { if ($Log) { & $Log $m }; Write-WBLog $m | Out-Null }

    Say "第 1 步 / 共 6 步：分析两端差异"
    $li = Get-WBTranscriptIndex -Dir $cfg.LocalProjects
    $ci = Get-WBTranscriptIndex -Dir $cfg.CloudProjects
    $diff = Compare-WBTranscripts -LocalIndex $li -CloudIndex $ci -Deep
    $diverged = @($diff | Where-Object { $_.Category -eq "diverged" })
    if ($diverged.Count -gt 0) {
        foreach ($d in $diverged) { Say ("  [分叉] " + $d.RelPath + "  " + $d.Detail) }
        Say "发现内容分叉，已中止。请先人工确认这些对话保留哪一侧。"
        throw "存在 $($diverged.Count) 段内容分叉，不能自动合并"
    }
    $localNewer = @($diff | Where-Object { $_.Category -in @("localNewer","localOnly") })
    $cloudNewer = @($diff | Where-Object { $_.Category -in @("cloudNewer","cloudOnly") })
    Say ("  本地较新/独有 {0} 段，云端较新/独有 {1} 段" -f $localNewer.Count, $cloudNewer.Count)

    Say "第 2 步 / 共 6 步：保存合并前的本地数据库"
    $tmp = Join-Path $cfg.SyncDir ("cache\premerge-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    foreach ($f in @("workbuddy.db","workbuddy.db-wal","workbuddy.db-shm")) {
        $s = Join-Path $cfg.LocalRoot $f
        if (Test-Path $s) { Copy-Item $s (Join-Path $tmp $f) -Force }
    }
    $dbBefore = Get-WBDbSessionCount (Join-Path $cfg.LocalRoot "workbuddy.db")
    Say ("  已保存到 $tmp，合并前本地会话行数：$dbBefore")

    Say "第 3 步 / 共 6 步：拉取云端内容"
    $r1 = Invoke-WBExternalScript -Script $cfg.SyncScript -Mode pull -Force -Log $Log
    Say ("  拉取退出码：$($r1.Code)")
    if ($r1.Code -ne 0) {
        $rule = Find-WBRule -Text ($r1.Output -join "`n")
        throw ("拉取失败。" + $(if ($rule) { " " + $rule.title + "：" + $rule.hint } else { "" }))
    }

    Say "第 4 步 / 共 6 步：数据库取并集（补回本机独有的会话记录）"
    $merge = Merge-WBDbUnion -TargetDb (Join-Path $cfg.LocalRoot "workbuddy.db") -SourceDb (Join-Path $tmp "workbuddy.db") -Log $Log
    if ($merge.Error) { throw ("数据库合并失败：" + $merge.Error) }
    $dbAfter = Get-WBDbSessionCount (Join-Path $cfg.LocalRoot "workbuddy.db")
    Say ("  补入 $($merge.Inserted) 行，合并后本地会话行数：$dbAfter")

    if ($SkipPush) {
        Say "已跳过推送（按选项设置）。"
    } else {
        Say "第 5 步 / 共 6 步：推送合并结果到云端"
        $r2 = Invoke-WBExternalScript -Script $cfg.SyncScript -Mode push -Log $Log
        Say ("  推送退出码：$($r2.Code)")
        if ($r2.Code -ne 0) {
            $rule = Find-WBRule -Text ($r2.Output -join "`n")
            throw ("推送失败。" + $(if ($rule) { " " + $rule.title + "：" + $rule.hint } else { "" }))
        }
    }

    Say "第 6 步 / 共 6 步：修复分组归属"
    if (Test-Path $cfg.FixGroupsScript) {
        $r3 = Invoke-WBExternalScript -Script $cfg.FixGroupsScript -Arguments @("-Apply","-Yes","-PruneDuplicates","-Quiet") -Log $Log
        Say ("  分组修复退出码：$($r3.Code)")
    }

    $sw.Stop()
    $snap = Get-WBSnapshot
    Add-WBAudit -Action "merge" -Result "ok" -ElapsedSec $sw.Elapsed.TotalSeconds -Snapshot $snap.CloudSnapshot `
        -Summary ("双向合并完成：本地较新 {0} 段，云端较新 {1} 段，补入 {2} 行" -f $localNewer.Count, $cloudNewer.Count, $merge.Inserted) | Out-Null

    return [pscustomobject]@{
        Ok = $true
        LocalNewer = $localNewer.Count
        CloudNewer = $cloudNewer.Count
        DbInserted = $merge.Inserted
        DbBefore = $dbBefore
        DbAfter = $dbAfter
        ElapsedSec = $sw.Elapsed.TotalSeconds
    }
}

function Invoke-WBRestoreSessions {
    <# 从本地自动备份补回数据库缺失的会话行（调用已有的 restore-missing-sessions.ps1） #>
    param([scriptblock]$Log = $null)
    $cfg = Get-WBConfig
    Assert-WBClosed
    $s = Join-Path $cfg.CloudConfigDir "restore-missing-sessions.ps1"
    if (-not (Test-Path $s)) { throw "缺少恢复脚本：$s" }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-WBExternalScript -Script $s -Log $Log
    $sw.Stop()
    Add-WBAudit -Action "restoresessions" -Result $(if($r.Code -eq 0){"ok"}else{"fail"}) -ElapsedSec $sw.Elapsed.TotalSeconds -Summary "恢复缺失的会话记录" -Detail ($r.Output -join "`n") | Out-Null
    return [pscustomobject]@{ Ok=($r.Code -eq 0); Code=$r.Code; Output=@($r.Output) }
}

function Invoke-WBCleanup {
    param([switch]$Preview, [scriptblock]$Log = $null)
    $cfg = Get-WBConfig
    $plan = Get-WBCleanupPlan -Config $cfg
    if ($Preview) { return [pscustomobject]@{ Preview=$true; Plan=$plan } }
    if (-not $plan -or $plan.Count -eq 0) {
        return [pscustomobject]@{ Preview=$false; Removed=0; FreedText="0 B"; Failed=0 }
    }
    $r = Remove-WBBackups -Plan $plan -Config $cfg -Log $Log
    Add-WBAudit -Action "cleanup" -Result "ok" -Summary ("清理 {0} 个备份，释放 {1}" -f $r.Removed, $r.FreedText) | Out-Null
    return [pscustomobject]@{ Preview=$false; Removed=$r.Removed; FreedText=$r.FreedText; Failed=$r.Failed }
}

function Invoke-WBCloseWorkBuddy {
    <#
        关闭所有 WorkBuddy 相关进程（名称匹配 WorkBuddy*，含 app / cu / cua 等残留）。
        第一步：对每个有主窗口的进程发 CloseMainWindow（优雅关闭，给程序保存机会）；
        第二步：每秒轮询一次，检测进程是否全部退出且 WAL 是否已合并；
                一旦干净立即返回，不白等；超过 MaxWaitSeconds 仍不干净才 Stop-Process -Force。
        只匹配 WorkBuddy*，不会碰到 Syncenter 自己的 powershell 进程。
    #>
    param([scriptblock]$Log = $null, [int]$MaxWaitSeconds = 8)
    function Say([string]$m) { if ($Log) { & $Log $m } }
    if ($MaxWaitSeconds -lt 3) { $MaxWaitSeconds = 3 }
    if ($MaxWaitSeconds -gt 30) { $MaxWaitSeconds = 30 }

    $before = @(Get-Process -Name "WorkBuddy*" -ErrorAction SilentlyContinue)
    if ($before.Count -eq 0) {
        Say "没有检测到 WorkBuddy 进程，无需关闭。"
        return [pscustomobject]@{ Before=0; Graceful=0; Forced=0; Remaining=0; Ok=$true; WaitedSec=0; CleanExit=$true }
    }
    Say ("检测到 " + $before.Count + " 个 WorkBuddy 进程：" + (($before | ForEach-Object { $_.ProcessName }) -join ", "))

    $graceful = 0
    foreach ($p in $before) {
        try {
            if ($p.CloseMainWindow()) { $graceful++ }
        } catch { }
    }
    Say ("已向 " + $graceful + " 个进程发送优雅关闭请求，最长等待 $MaxWaitSeconds 秒（每秒检测一次）…")

    # 每秒轮询：进程全退 + WAL 已合并（wal 消失或与主库同时不再增长）即视为干净退出。
    # WAL 是否合并靠两个条件之一：文件不存在，或文件大小不再变化且进程已全退。
    $waited = 0
    $clean = $false
    $dbRoot = Join-Path $env:USERPROFILE ".workbuddy"
    $walPath = Join-Path $dbRoot "workbuddy.db-wal"
    $lastWalSize = -1
    $stableCount = 0
    while ($waited -lt $MaxWaitSeconds) {
        Start-Sleep -Seconds 1
        $waited++
        $alive = @(Get-Process -Name "WorkBuddy*" -ErrorAction SilentlyContinue)
        $walSize = -1
        if (Test-Path $walPath) {
            try { $walSize = (Get-Item $walPath -ErrorAction Stop).Length } catch { $walSize = -1 }
        }
        # 进程全退是主判据；WAL 若仍存在，需连续两次大小不变（说明不再写入）
        if ($alive.Count -eq 0) {
            if ($walSize -lt 0) { $clean = $true; break }
            if ($walSize -eq $lastWalSize) { $stableCount++ } else { $stableCount = 0 }
            $lastWalSize = $walSize
            if ($stableCount -ge 2) { $clean = $true; break }
        } else {
            $lastWalSize = -1; $stableCount = 0
        }
        if ($waited -lt $MaxWaitSeconds) {
            Say ("  第 $waited 秒：仍有 " + $alive.Count + " 个进程" + $(if ($walSize -ge 0) { "，WAL $walSize 字节" } else { "，WAL 已合并" }) + "，继续等待…")
        }
    }

    $forced = 0
    if (-not $clean) {
        Say ("等待 $waited 秒仍未干净退出，强制清理残留进程…")
        $mid = @(Get-Process -Name "WorkBuddy*" -ErrorAction SilentlyContinue)
        foreach ($p in $mid) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction Stop; $forced++ }
            catch { Say ("  强制结束进程 " + $p.Id + " 失败：" + $_.Exception.Message) }
        }
        Start-Sleep -Milliseconds 800
    } else {
        Say ("优雅退出成功（等待 $waited 秒，无需强杀）。")
    }

    $after = @(Get-Process -Name "WorkBuddy*" -ErrorAction SilentlyContinue)
    Say ("关闭完成：剩余 " + $after.Count + " 个进程。")

    return [pscustomobject]@{
        Before = $before.Count; Graceful = $graceful; Forced = $forced
        Remaining = $after.Count; Ok = ($after.Count -eq 0)
        WaitedSec = $waited; CleanExit = $clean
    }
}

Export-ModuleMember -Function *
