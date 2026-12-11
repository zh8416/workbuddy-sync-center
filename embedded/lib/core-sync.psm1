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
          1 分析差异；真分叉不中止，改为两端各留一份到隔离目录后继续（不丢数据）
          2 若 WAL 比主库新，备份主库后自动 checkpoint，把未落盘对话并入主库
          3 保存合并前的本地数据库（含本地独有 session 行）
          4 pull -Force：云端较长的对话覆盖本地较短的；本地较长的由脚本自动保留
          5 数据库并集：把合并前本地库的行补回来
          6 push：把合并结果发布到云端
          7 修复分组
    #>
    param([scriptblock]$Log = $null, [switch]$SkipPush)

    $cfg = Get-WBConfig
    Assert-WBClosed
    $sw = [Diagnostics.Stopwatch]::StartNew()
    function Say($m) { if ($Log) { & $Log $m }; Write-WBLog $m | Out-Null }

    Say "第 1 步 / 共 7 步：分析两端差异"
    $li = Get-WBTranscriptIndex -Dir $cfg.LocalProjects
    $ci = Get-WBTranscriptIndex -Dir $cfg.CloudProjects
    $diff = Compare-WBTranscripts -LocalIndex $li -CloudIndex $ci -Deep
    $diverged = @($diff | Where-Object { $_.Category -eq "diverged" })
    $divergedReport = @()
    if ($diverged.Count -gt 0) {
        # 不丢数据策略：分叉对话的两端版本各自完整复制到隔离目录（不在 projects 下，
        # 不会被下一轮差异统计当成新对话）。本地原文件保持不动，继续走合并流程；
        # 云端分叉内容以隔离副本留存，用户可在「问题处置」里按需取回。
        $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
        $quarantine = Join-Path $cfg.SyncDir ("diverged\" + $stamp)
        New-Item -ItemType Directory -Path $quarantine -Force | Out-Null
        Say ("  发现 {0} 段内容分叉，两端版本已各自备份，不中止合并" -f $diverged.Count)
        foreach ($d in $diverged) {
            $rel = [string]$d.RelPath
            $safe = ($rel -replace '[^\w\-\.]', '_')
            $lp = Join-Path $cfg.LocalProjects $rel
            $cp = Join-Path $cfg.CloudProjects $rel
            $localBak = Join-Path $quarantine ("local__" + $safe)
            $cloudBak = Join-Path $quarantine ("cloud__" + $safe)
            if (Test-Path $lp) { Copy-Item $lp $localBak -Force }
            if (Test-Path $cp) { Copy-Item $cp $cloudBak -Force }
            $entry = [pscustomobject]@{
                RelPath = $rel
                Friendly = Get-WBFriendlyName $rel
                Detail = [string]$d.Detail
                LocalLines = [int]$d.LocalLines
                CloudLines = [int]$d.CloudLines
                LocalBackup = $localBak
                CloudBackup = $cloudBak
            }
            $divergedReport += $entry
            Say ("  [分叉保留] {0}：本地 {1} 行 → {2}；云端 {3} 行 → {4}" -f $entry.Friendly, $entry.LocalLines, $localBak, $entry.CloudLines, $cloudBak)
        }
        try {
            $reportPath = Join-Path $quarantine "report.json"
            $divergedReport | ConvertTo-Json -Depth 4 | Set-Content $reportPath -Encoding UTF8 -Force
            Say ("  分叉报告：$reportPath")
        } catch { Say ("  [警告] 分叉报告写入失败：" + $_.Exception.Message) }
        Say "  分叉对话保留双份后继续合并；如要只留一侧，请到隔离目录人工取回并删除另一侧副本。"
    }
    $localNewer = @($diff | Where-Object { $_.Category -in @("localNewer","localOnly") })
    $cloudNewer = @($diff | Where-Object { $_.Category -in @("cloudNewer","cloudOnly") })
    Say ("  本地较新/独有 {0} 段，云端较新/独有 {1} 段" -f $localNewer.Count, $cloudNewer.Count)

    Say "第 2 步 / 共 7 步：检查并合并 WAL（避免丢失未落盘对话）"
    $walPath = Join-Path $cfg.LocalRoot "workbuddy.db-wal"
    $dbPath = Join-Path $cfg.LocalRoot "workbuddy.db"
    $walCheckpoint = $null
    if ((Test-Path $walPath) -and (Test-Path $dbPath)) {
        $walStamp = (Get-Item $walPath).LastWriteTime
        $dbStamp = (Get-Item $dbPath).LastWriteTime
        if ($walStamp -gt $dbStamp -and (Get-Item $walPath).Length -gt 0) {
            $walBakDir = Join-Path $cfg.SyncDir ("cache\wal-premerge-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
            New-Item -ItemType Directory -Path $walBakDir -Force | Out-Null
            foreach ($f in @("workbuddy.db","workbuddy.db-wal","workbuddy.db-shm")) {
                $s = Join-Path $cfg.LocalRoot $f
                if (Test-Path $s) { Copy-Item $s (Join-Path $walBakDir $f) -Force }
            }
            Say ("  WAL 比主库新，已备份到 $walBakDir，正在 checkpoint…")
            $ck = Invoke-WBDbCheckpoint -DbPath $dbPath
            $walCheckpoint = [pscustomobject]@{ Ok=$ck.Ok; Result=$ck.Result; Error=$ck.Error; BackupDir=$walBakDir }
            if ($ck.Ok) {
                Say ("  WAL checkpoint 成功：" + $ck.Result)
            } else {
                throw ("WAL 含未落盘数据，但自动合并失败：" + $ck.Error + "。请让 WorkBuddy 正常关闭后重试；备份在 $walBakDir")
            }
        } else {
            Say "  WAL 未发现比主库更新的数据，跳过。"
        }
    } else {
        Say "  未发现 WAL，跳过。"
    }

    Say "第 3 步 / 共 7 步：保存合并前的本地数据库"
    $tmp = Join-Path $cfg.SyncDir ("cache\premerge-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    foreach ($f in @("workbuddy.db","workbuddy.db-wal","workbuddy.db-shm")) {
        $s = Join-Path $cfg.LocalRoot $f
        if (Test-Path $s) { Copy-Item $s (Join-Path $tmp $f) -Force }
    }
    $dbBefore = Get-WBDbSessionCount (Join-Path $cfg.LocalRoot "workbuddy.db")
    Say ("  已保存到 $tmp，合并前本地会话行数：$dbBefore")

    # 上下文压缩双分支：pull -Force 是"长者优先覆盖"，会丢掉短侧独有对话。
    # 先把两端压缩分支合并成一个超集写到本地，再走 pull/push，内容不丢。
    $compressed = @($diff | Where-Object { $_.Category -eq "compressed" })
    if ($compressed.Count -gt 0) {
        Say ("  检测到 {0} 段上下文压缩分支，先做语义合并" -f $compressed.Count)
        $compBackup = Join-Path $tmp "compressed"
        New-Item -ItemType Directory -Path $compBackup -Force | Out-Null
        foreach ($d in $compressed) {
            $rel = $d.RelPath
            $lp = Join-Path $cfg.LocalProjects $rel
            $cp = Join-Path $cfg.CloudProjects $rel
            if (-not (Test-Path $lp) -or -not (Test-Path $cp)) { Say "  [跳过] $rel 一侧文件缺失"; continue }
            $safe = ($rel -replace '[^\w\-\.]', '_')
            $bak = Join-Path $compBackup $safe
            Copy-Item $lp $bak -Force
            $mg = Merge-WBCompressedTranscript -LocalPath $lp -CloudPath $cp -OutPath $lp
            if ($mg.Ok) {
                Say ("  [合并] {0}：{1} 行，补入云端 {2} 条，备份 {3}" -f $rel, $mg.Lines, $mg.Merged, $bak)
            } else {
                Copy-Item $bak $lp -Force
                Say ("  [中止] {0} 合并失败：{1}，已回滚" -f $rel, $mg.Error)
                throw ("压缩分支合并失败：" + $mg.Error)
            }
        }
    }

    Say "第 4 步 / 共 7 步：拉取云端内容"
    $r1 = Invoke-WBExternalScript -Script $cfg.SyncScript -Mode pull -Force -Log $Log
    Say ("  拉取退出码：$($r1.Code)")
    if ($r1.Code -ne 0) {
        $rule = Find-WBRule -Text ($r1.Output -join "`n")
        throw ("拉取失败。" + $(if ($rule) { " " + $rule.title + "：" + $rule.hint } else { "" }))
    }

    Say "第 5 步 / 共 7 步：数据库取并集（补回本机独有的会话记录）"
    $merge = Merge-WBDbUnion -TargetDb (Join-Path $cfg.LocalRoot "workbuddy.db") -SourceDb (Join-Path $tmp "workbuddy.db") -Log $Log
    if ($merge.Error) { throw ("数据库合并失败：" + $merge.Error) }
    $dbAfter = Get-WBDbSessionCount (Join-Path $cfg.LocalRoot "workbuddy.db")
    Say ("  补入 $($merge.Inserted) 行，合并后本地会话行数：$dbAfter")

    if ($SkipPush) {
        Say "已跳过推送（按选项设置）。"
    } else {
        Say "第 6 步 / 共 7 步：推送合并结果到云端"
        $r2 = Invoke-WBExternalScript -Script $cfg.SyncScript -Mode push -Log $Log
        Say ("  推送退出码：$($r2.Code)")
        if ($r2.Code -ne 0) {
            $rule = Find-WBRule -Text ($r2.Output -join "`n")
            throw ("推送失败。" + $(if ($rule) { " " + $rule.title + "：" + $rule.hint } else { "" }))
        }
    }

    Say "第 7 步 / 共 7 步：修复分组归属"
    if (Test-Path $cfg.FixGroupsScript) {
        $r3 = Invoke-WBExternalScript -Script $cfg.FixGroupsScript -Arguments @("-Apply","-Yes","-PruneDuplicates","-Quiet") -Log $Log
        Say ("  分组修复退出码：$($r3.Code)")
    }

    $sw.Stop()
    $snap = Get-WBSnapshot
    Add-WBAudit -Action "merge" -Result "ok" -ElapsedSec $sw.Elapsed.TotalSeconds -Snapshot $snap.CloudSnapshot `
        -Summary ("双向合并完成：本地较新 {0} 段，云端较新 {1} 段，补入 {2} 行，分叉保留 {3} 段" -f $localNewer.Count, $cloudNewer.Count, $merge.Inserted, $divergedReport.Count) | Out-Null

    return [pscustomobject]@{
        Ok = $true
        LocalNewer = $localNewer.Count
        CloudNewer = $cloudNewer.Count
        DbInserted = $merge.Inserted
        DbBefore = $dbBefore
        DbAfter = $dbAfter
        DivergedCount = $divergedReport.Count
        Diverged = @($divergedReport)
        WalCheckpoint = $walCheckpoint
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
        直接 Stop-Process -Force 结束，不做 CloseMainWindow / 等待轮询：
        用户开启了「关闭窗口时最小化到托盘」，CloseMainWindow 只会把窗口藏进托盘，
        进程不会退出，白等只会拖慢关闭。因此这里直接强杀，干净利落。
        只匹配 WorkBuddy*，不会碰到 Syncenter 自己的 powershell 进程。
    #>
    param([scriptblock]$Log = $null)
    function Say([string]$m) { if ($Log) { & $Log $m } }

    $before = @(Get-Process -Name "WorkBuddy*" -ErrorAction SilentlyContinue)
    if ($before.Count -eq 0) {
        Say "没有检测到 WorkBuddy 进程，无需关闭。"
        return [pscustomobject]@{ Before=0; Graceful=0; Forced=0; Remaining=0; Ok=$true }
    }
    Say ("检测到 " + $before.Count + " 个 WorkBuddy 进程：" + (($before | ForEach-Object { $_.ProcessName }) -join ", "))
    Say "直接结束全部 WorkBuddy 进程（已开启托盘模式，跳过无效的优雅关闭请求）…"

    $forced = 0
    foreach ($p in $before) {
        try { Stop-Process -Id $p.Id -Force -ErrorAction Stop; $forced++ }
        catch { Say ("  强制结束进程 " + $p.Id + " 失败：" + $_.Exception.Message) }
    }
    if ($forced -gt 0) { Say ("已结束 " + $forced + " 个进程。") }

    Start-Sleep -Milliseconds 800
    $after = @(Get-Process -Name "WorkBuddy*" -ErrorAction SilentlyContinue)
    Say ("关闭完成：剩余 " + $after.Count + " 个进程。")

    return [pscustomobject]@{
        Before = $before.Count; Graceful = 0; Forced = $forced
        Remaining = $after.Count; Ok = ($after.Count -eq 0)
    }
}

Export-ModuleMember -Function *
