#Requires -Version 5.1
<#
    bridge.ps1 — Tauri 同步中心的 PowerShell 桥接层（内置版）
    所有 PowerShell 内核模块随程序一起安装，不再依赖任何硬编码的云端目录。
    云端同步目录由用户在首次启动向导指定，经环境变量 WB_CLOUD_DIR 传入。

    Tauri 通过 -Action 调用，结果以 @@RESULT@@ 前缀的单行 JSON 输出到 stdout。
#>
param(
    [Parameter(Mandatory=$true)][string]$Action,
    [switch]$Deep,
    [string]$ExtraJson = '{}',
    [string]$CloudDir = '',
    [string]$EmbeddedDir = '',
    [string]$UserDataDir = '',
    [string]$RootDir = ''
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# 规范化路径：去掉 \\?\ 长路径前缀（否则 PS5.1 的 Join-Path 报 drive 为空）
function Normalize-WBPath([string]$p) {
    if (-not $p) { return $p }
    return $p -replace '^\\\\\?\\', ''
}
$EmbeddedDir = Normalize-WBPath $EmbeddedDir
$CloudDir    = Normalize-WBPath $CloudDir
$UserDataDir = Normalize-WBPath $UserDataDir
$RootDir     = Normalize-WBPath $RootDir
if ($UserDataDir) { $env:WB_USER_DATA_DIR = $UserDataDir }
if ($RootDir)     { $env:WB_SYNC_ROOT     = $RootDir }

# 内核目录：参数 > 环境变量 > 脚本同目录的 embedded（用 Path::Combine 避免 Join-Path 的 drive 坑）
$LibDir = if ($EmbeddedDir) { [System.IO.Path]::Combine($EmbeddedDir, "lib") }
          elseif ($env:WB_EMBEDDED_DIR) { [System.IO.Path]::Combine((Normalize-WBPath $env:WB_EMBEDDED_DIR), "lib") }
          else { [System.IO.Path]::Combine($PSScriptRoot, "embedded", "lib") }

if (-not (Test-Path $LibDir)) {
    [Console]::Out.WriteLine("@@RESULT@@" + (@{ ok=$false; error="内核模块目录不存在: $LibDir" } | ConvertTo-Json -Compress -Depth 5))
    exit 1
}

# 把用户指定的目录注入内核
if ($CloudDir)          { $env:WB_CLOUD_DIR    = $CloudDir }
if ($EmbeddedDir)       { $env:WB_EMBEDDED_DIR = $EmbeddedDir }
elseif (-not $env:WB_EMBEDDED_DIR) { $env:WB_EMBEDDED_DIR = Split-Path $LibDir -Parent }

Import-Module (Join-Path $LibDir "core-common.psm1")   -Force -DisableNameChecking
Import-Module (Join-Path $LibDir "core-db.psm1")       -Force -DisableNameChecking
Import-Module (Join-Path $LibDir "core-verify.psm1")   -Force -DisableNameChecking
Import-Module (Join-Path $LibDir "core-backup.psm1")   -Force -DisableNameChecking
Import-Module (Join-Path $LibDir "core-audit.psm1")    -Force -DisableNameChecking
Import-Module (Join-Path $LibDir "core-sync.psm1")     -Force -DisableNameChecking
Import-Module (Join-Path $LibDir "core-probe.psm1")    -Force -DisableNameChecking
Import-Module (Join-Path $LibDir "core-dbhealth.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $LibDir "core-update.psm1")   -Force -DisableNameChecking
Import-Module (Join-Path $LibDir "core-doc.psm1")      -Force -DisableNameChecking

# 把非 ASCII 字符转义成 \uXXXX，确保 stdout 是纯 ASCII，
# 彻底规避 PowerShell 5.1 子进程 OEM 代码页（GBK）导致的中文乱码/JSON 截断。
function Read-WBEmbeddedJson([string]$name) {
    $p = Join-Path $EmbeddedDir $name
    if (-not (Test-Path $p)) { return $null }
    try { return (Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function ConvertTo-AsciiJson([string]$s) {
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $s.ToCharArray()) {
        $code = [int]$ch
        if ($code -lt 128) {
            [void]$sb.Append($ch)
        } else {
            [void]$sb.Append(("\u{0:X4}" -f $code))
        }
    }
    return $sb.ToString()
}

# 结构化进度事件：供前端显示「第几步 / 共几步」的精确进度，而不是只有一行日志。
# 内核（Invoke-WBMerge）会输出「第 N 步 / 共 M 步：说明」，Log 里自动识别并转成此事件。
function Emit-WBProgress([int]$step, [int]$total, [string]$label, [string]$phase) {
    $p = [ordered]@{ action=$Action; step=$step; total=$total; label=$label; phase=$phase }
    [Console]::Out.WriteLine("@@PROGRESS@@" + (ConvertTo-AsciiJson ($p | ConvertTo-Json -Compress)))
}

$script:Log = {
    param($m)
    $text = [string]$m
    [Console]::Out.WriteLine("@@LOG@@" + (ConvertTo-AsciiJson $text))
    if ($text -match '第\s*(\d+)\s*步\s*/\s*共\s*(\d+)\s*步[：:]\s*(.*)$') {
        Emit-WBProgress -step ([int]$Matches[1]) -total ([int]$Matches[2]) -label $Matches[3] -phase "step"
    }
}
$Extra = try { $ExtraJson | ConvertFrom-Json } catch { @{} }

function Out-Result($obj) {
    $ok = $true
    if ($null -ne $obj.PSObject.Properties['ok'])        { $ok = [bool]$obj.ok }
    elseif ($null -ne $obj.PSObject.Properties['Ok'])    { $ok = [bool]$obj.Ok }
    $total = if ($Action -eq "merge") { 6 } else { 1 }
    Emit-WBProgress -step $total -total $total -label $(if ($ok) { "完成" } else { "失败" }) -phase $(if ($ok) { "done" } else { "error" })
    $json = $obj | ConvertTo-Json -Compress -Depth 8
    [Console]::Out.WriteLine("@@RESULT@@" + (ConvertTo-AsciiJson $json))
}

try {
    $totalSteps = if ($Action -eq "merge") { 6 } else { 1 }
    Emit-WBProgress -step 0 -total $totalSteps -label "准备中…" -phase "start"
    switch ($Action) {
        "probe" {
            $r = Get-WBMachineProbe -CloudDir $CloudDir -UserDataDir $UserDataDir
            Out-Result ([pscustomobject]@{
                State=$r.State; Configured=$r.Configured; HasHistory=$r.HasHistory
                HistorySignals=@($r.HistorySignals); RecommendedCloudDir=$r.RecommendedCloudDir
                CloudCandidates=@($r.CloudCandidates); LocalRoot=$r.LocalRoot
                LocalFormat=$r.LocalFormat; MachineName=$r.MachineName; UserName=$r.UserName
                CheckedAt=$r.CheckedAt
            })
        }
        "status" {
            # 状态刷新必须完全只读：不再在每次刷新时回灌审计到云端。
            # 历史审计回灌改到 push 之后执行（见 "push" 分支），避免 OneDrive
            # 每 5 秒收到一次 audit-*.jsonl 写入。
            $v   = Get-WBStatusVerdict -Deep:$Deep
            $lp  = Get-WBLastPushInfo
            $mc  = Get-WBAuditMachines
            $cfg = Get-WBConfig
            Out-Result ([pscustomobject]@{
                Level=$v.Level; Headline=$v.Headline; Detail=$v.Detail
                LocalAhead=$v.LocalAhead; CloudAhead=$v.CloudAhead; Diverged=$v.Diverged
                ConflictCopy=$v.ConflictCopy
                OnlyLocalDb=$v.OnlyLocalDb; OnlyCloudDb=$v.OnlyCloudDb; InSync=$v.InSync
                Snapshot=$v.Snapshot; ProcessCount=$v.ProcessCount; IsAdmin=$v.IsAdmin
                Blockers=@($v.Blockers); Actions=@($v.Actions)
                LastPush=$lp; Machines=@($mc)
                LocalShow=$cfg.LocalProjects; CloudShow=$cfg.CloudProjects
                Skills=(Get-WBSkillCount -Config $cfg)
                CloudDir=$cfg.CloudConfigDir
                LocalMachineName=$env:COMPUTERNAME
            })
        }
        "workbuddy-running" {
            # 轻量进程探测：只数真正占用数据库的主程序，供退出提醒轮询使用。
            # 不跑 status 全套流程（审计回灌/深度校验），避免高频轮询开销。
            $n = Get-WBProcessCount
            Out-Result ([pscustomobject]@{
                Ok=$true; Running=([bool]($n -gt 0)); ProcessCount=$n
                CheckedAt=(Get-Date).ToString("o")
            })
        }
        "db-health" {
            # 只读数据库健康检查；Deep=true 时额外做完整性校验
            $lr = if ($Extra.LocalRoot) { [string]$Extra.LocalRoot } else { "" }
            $h = Get-WBDbHealth -LocalRoot $lr -Deep:$Deep
            Out-Result ([pscustomobject]@{
                Ok=$true; Status=$h.Status; Headline=$h.Headline
                Details=@($h.Details); Suggestions=@($h.Suggestions)
                CanFix=[bool]$h.CanFix; Files=@($h.Files)
                WorkBuddyRunning=[bool]$h.WorkBuddyRunning
                DbPath=$h.DbPath; Integrity=$h.Integrity; CheckedAt=$h.CheckedAt
            })
        }
        "db-fix" {
            # 修复残留锁文件：仅 WorkBuddy 完全关闭时执行，先备份再改名（不删除）
            $lr = if ($Extra.LocalRoot) { [string]$Extra.LocalRoot } else { "" }
            & $script:Log "检查数据库健康状态…"
            $h = Get-WBDbHealth -LocalRoot $lr
            if ($h.WorkBuddyRunning) {
                Out-Result ([pscustomobject]@{ Ok=$false; Code="WBRUNNING"; Message="WorkBuddy 正在运行，请先完全退出（含托盘）再修复。"; Status=$h.Status })
                return
            }
            & $script:Log "备份并清理数据库残留文件…"
            $r = Invoke-WBDbFix -LocalRoot $lr -Log $script:Log
            if ($r.Health) { & $script:Log "修复后状态：" + $r.Health.Headline }
            Out-Result ([pscustomobject]@{
                Ok=[bool]$r.Ok; Code=$r.Code; Message=$r.Message
                Renamed=@($r.Renamed); Skipped=@($r.Skipped); BackupDir=$r.BackupDir
                Status=$(if($r.Health){$r.Health.Status}else{"unknown"})
                Headline=$(if($r.Health){$r.Health.Headline}else{$r.Message})
            })
        }
        "verify" {
            $cfg = Get-WBConfig
            $li = Get-WBTranscriptIndex -Dir $cfg.LocalProjects
            $ci = Get-WBTranscriptIndex -Dir $cfg.CloudProjects
            $d  = Compare-WBTranscripts -LocalIndex $li -CloudIndex $ci -Deep:$Deep
            $items = @($d | ForEach-Object {
                [pscustomobject]@{ RelPath=$_.RelPath; Local=$_.LocalLines; Cloud=$_.CloudLines; Category=$_.Category; Detail=$_.Detail }
            })
            Out-Result ([pscustomobject]@{ Items=$items; Deep=[bool]$Deep })
        }
        "pull" {
            & $script:Log "开始拉取…"
            $r = Invoke-WBPull -Force:$([bool]$Extra.Force) -Log $script:Log
            Out-Result ([pscustomobject]@{ Ok=$r.Ok; Code=$r.Code; Elapsed=$r.ElapsedSec; Rule=$r.Rule })
        }
        "push" {
            & $script:Log "开始推送…"
            $r = Invoke-WBPush -Force:$([bool]$Extra.Force) -Log $script:Log
            # 推送成功后补一次历史审计回灌（幂等、只补缺），不再放在只读状态刷新里。
            if ($r.Ok) { try { Sync-WBAuditToCloud | Out-Null } catch { } }
            Out-Result ([pscustomobject]@{ Ok=$r.Ok; Code=$r.Code; Elapsed=$r.ElapsedSec; Rule=$r.Rule })
        }
        "merge" {
            & $script:Log "开始双向合并…"
            $r = Invoke-WBMerge -Log $script:Log
            Out-Result ([pscustomobject]@{ Ok=$true; LocalNewer=$r.LocalNewer; CloudNewer=$r.CloudNewer; DbInserted=$r.DbInserted; Elapsed=$r.ElapsedSec })
        }
        "fixgroups" {
            & $script:Log "修复分组归属…"
            $r = Invoke-WBFixGroups -Log $script:Log
            Out-Result ([pscustomobject]@{ Ok=$r.Ok; Code=$r.Code })
        }
        "fixdir" {
            & $script:Log "修复项目目录…"
            $r = Invoke-WBFixProjectDir -Log $script:Log
            Out-Result ([pscustomobject]@{ Ok=$r.Ok; Code=$r.Code })
        }
        "cleanup-preview" {
            $r = Invoke-WBCleanup -Preview
            Out-Result ([pscustomobject]@{ Preview=$true; Plan=@($r.Plan) })
        }
        "cleanup-run" {
            $r = Invoke-WBCleanup -Log $script:Log
            Out-Result ([pscustomobject]@{ Preview=$false; Removed=$r.Removed; FreedText=$r.FreedText; Failed=$r.Failed })
        }
        "restoresessions" {
            & $script:Log "恢复缺失的会话记录…"
            $r = Invoke-WBRestoreSessions -Log $script:Log
            Out-Result ([pscustomobject]@{ Ok=$r.Ok; Code=$r.Code })
        }
        "closewb" {
            & $script:Log "正在关闭 WorkBuddy…"
            $r = Invoke-WBCloseWorkBuddy -Log $script:Log
            Out-Result ([pscustomobject]@{ Ok=$r.Ok; Before=$r.Before; Graceful=$r.Graceful; Forced=$r.Forced; Remaining=$r.Remaining })
        }
        "init-machine" {
            # 新机一键初始化：调用内置 setup-workbuddy-sync.ps1（verify 或 setup）
            $setup = Join-Path $EmbeddedDir "setup-workbuddy-sync.ps1"
            if (-not (Test-Path $setup)) {
                Out-Result (@{ ok=$false; error="内置初始化脚本不存在: $setup" })
                return
            }
            $verifyOnly = [bool]$Extra.VerifyOnly
            $joinOnly   = [bool]$Extra.JoinOnly
            $actionName = if ($verifyOnly) { "verify" } else { "setup" }
            $root = if ($RootDir) { $RootDir } else { $CloudDir }
            & $script:Log "检查 WorkBuddy 身份目录与会话链接…"
            $args = @("-NoProfile","-NonInteractive","-ExecutionPolicy","Bypass","-File",$setup,"-Mode","all","-Action",$actionName)
            if ($root) { $args += @("-SyncFolder", $root) }
            if ($joinOnly) { $args += @("-JoinOnly") }
            $raw = & powershell.exe @args 2>&1
            $text = ($raw | Out-String)
            foreach ($ln in ($text -split "`r?`n")) { & $script:Log $ln }
            $fail = ($text -match '\[FAIL\]')
            Out-Result (@{ Ok=(-not $fail); VerifyOnly=$verifyOnly; JoinOnly=$joinOnly; Output=$text })
        }
        # ---- 以下为只读查询 / 配置，供各页面直接渲染 ----
        "audit" {
            $items = @(Get-WBAudit -Limit 500 | ForEach-Object {
                [pscustomobject]@{
                    Time=$_.localTime; Machine=$_.machine; Action=$_.action; Result=$_.result
                    ElapsedSec=$_.elapsedSec; Snapshot=$_.snapshot; Summary=$_.summary
                }
            })
            Out-Result ([pscustomobject]@{ Items=$items })
        }
        "audit-sync" {
            # 历史审计回灌：把本机旧记录补到云端共享目录，供其它机器汇总显示
            $r = Sync-WBAuditToCloud
            Out-Result @{ Ok=$true; Moved=$r.Moved; Files=$r.Files; CloudDir=$r.CloudDir }
        }
        "backups" {
            $cfg  = Get-WBConfig
            $all  = @(Get-WBAllBackups -Config $cfg)
            $plan = @(Get-WBCleanupPlan -Config $cfg)
            Out-Result ([pscustomobject]@{
                Backups = @($all | ForEach-Object {
                    [pscustomobject]@{ Name=$_.Name; Label=$_.Label; Time=$_.Time.ToString("yyyy-MM-dd HH:mm"); SizeText=$_.SizeText; Size=$_.Size; Files=$_.Files; Pinned=$_.Pinned }
                })
                Plan = @($plan | ForEach-Object {
                    [pscustomobject]@{ Label=$_.Label; Keep=$_.Keep; Total=$_.Total; Delete=$_.Delete; FreeText=$_.FreeText }
                })
                KeepLocal=$cfg.KeepLocal; KeepCloud=$cfg.KeepCloud
            })
        }
        "rules" {
            $lib = Read-WBEmbeddedJson "rules.json"
            $rules = if ($lib -and $lib.rules) { @($lib.rules) } else { @() }
            Out-Result ([pscustomobject]@{ Rules=$rules })
        }
        "help" {
            $lib = Read-WBEmbeddedJson "help.json"
            $sections = if ($lib -and $lib.sections) { @($lib.sections) } else { @() }
            Out-Result ([pscustomobject]@{ Sections=$sections })
        }
        "doc-get" {
            $name = "help"
            if ($null -ne $Extra.PSObject.Properties['name']) { $name = [string]$Extra.name }
            $d = Get-WBDoc -Name $name
            if (-not $d.Ok) { Out-Result (@{ ok=$false; error=$d.Error }) }
            else {
                Out-Result ([pscustomobject]@{
                    Ok=$true; Sections=$d.Sections; Title=[string]$d.Title
                    Subtitle=[string]$d.Subtitle; Updated=[bool]$d.Updated
                    Source=[string]$d.Source; FromCache=[bool]$d.FromCache
                    FetchedAt=[string]$d.FetchedAt
                })
            }
        }
        "update-sources" {
            $cfg = Get-WBConfig
            $list = @(Get-WBUpdateSourceList -CustomMirror ([string]$cfg.UpdateCustomMirror) | ForEach-Object {
                [pscustomobject]@{
                    Id=$_.Id; Name=$_.Name; Prefix=$_.Prefix; RawUrl=$_.RawUrl
                    ApiCapable=[bool]$_.ApiCapable; Builtin=[bool]$_.Builtin
                }
            })
            Out-Result ([pscustomobject]@{ Sources=$list; Selected=[string]$cfg.UpdateSource })
        }
        "update-check" {
            $lv = if ($null -ne $Extra.PSObject.Properties['localVersion']) { [string]$Extra.localVersion } else { "" }
            $nc = $false
            if ($null -ne $Extra.PSObject.Properties['noCache']) { $nc = [bool]$Extra.noCache }
            $src = if ($null -ne $Extra.PSObject.Properties['source']) { [string]$Extra.source } else { "" }
            $probe = $false
            if ($null -ne $Extra.PSObject.Properties['probeAll']) { $probe = [bool]$Extra.probeAll }
            $r = Get-WBUpdateCheck -LocalVersion $lv -Source $src -NoCache:$nc -ProbeAll:$probe
            Out-Result ([pscustomobject]@{
                Ok=$r.Ok; LocalVersion=$r.LocalVersion; LocalStampText=$r.LocalStampText
                HasUpdate=$r.HasUpdate; RemoteVersion=$r.RemoteVersion
                RemoteStampText=$r.RemoteStampText; RemoteTime=$r.RemoteTime
                Source=$r.Source; SourceName=$r.SourceName; AutoSelected=[bool]$r.AutoSelected
                DownloadUrl=$r.DownloadUrl; DownloadUrls=@($r.DownloadUrls); Size=$r.Size
                Notes=$r.Notes; Error=$r.Error; GitHubError=$r.GitHubError; CheckedAt=$r.CheckedAt
                Sources=@($r.Sources); ProbeCheckedAt=$r.ProbeCheckedAt
            })
        }
        "update-apply" {
            $lv = if ($null -ne $Extra.PSObject.Properties['localVersion']) { [string]$Extra.localVersion } else { "" }
            $exe = if ($null -ne $Extra.PSObject.Properties['exePath']) { [string]$Extra.exePath } else { "" }
            $src = if ($null -ne $Extra.PSObject.Properties['source']) { [string]$Extra.source } else { "" }
            $force = $false
            if ($null -ne $Extra.PSObject.Properties['force']) { $force = [bool]$Extra.force }

            $chk = Get-WBUpdateCheck -LocalVersion $lv -Source $src
            if (-not $chk.Ok) { Out-Result (@{ ok=$false; error=$chk.Error }); break }
            if (-not $chk.HasUpdate -and -not $force) {
                Out-Result (@{ ok=$false; error="已是最新版本，无需更新"; HasUpdate=$false })
                break
            }
            # 下载：按所选镜像 → 官方 → 其它镜像依次尝试；字节级进度转成前端进度条事件。
            $progressCb = {
                param($step, $total, $label)
                Emit-WBProgress -step $step -total $total -label $label -phase "step"
            }
            $pkg = Save-WBUpdatePackage -DownloadUrl $chk.DownloadUrl -DownloadUrls @($chk.DownloadUrls) -ExpectedSize $chk.Size -EmitProgress $progressCb
            # 启动独立更新器（等客户端退出→静默装→重启）
            $apply = Start-WBUpdateApply -PackagePath $pkg -ExePath $exe
            Out-Result ([pscustomobject]@{
                Ok=$true; PackagePath=$pkg; ApplyScript=$apply.ApplyScript
                LogPath=$apply.LogPath; ProcessName=$apply.ProcessName
                WillRestart=$apply.WillRestart; RemoteStampText=$chk.RemoteStampText
                Source=$chk.Source; SourceName=$chk.SourceName; Size=$chk.Size
            })
        }
        "config-get" {
            $cfg = Get-WBConfig
            Out-Result ([pscustomobject]@{
                KeepLocal=$cfg.KeepLocal; KeepCloud=$cfg.KeepCloud
                DeepVerifyDefault=$cfg.DeepVerifyDefault; ConfirmBeforeWrite=$cfg.ConfirmBeforeWrite
                IncludeSettings=$cfg.IncludeSettings; IncludeCache=$cfg.IncludeCache
                AutoRefresh=$cfg.AutoRefresh; AutoFixDb=$cfg.AutoFixDb
                UpdateSource=[string]$cfg.UpdateSource; UpdateCustomMirror=[string]$cfg.UpdateCustomMirror
                WbExitReminder=[bool]$cfg.WbExitReminder; WbExitReminderStyle=[string]$cfg.WbExitReminderStyle
                CloudDir=$cfg.CloudConfigDir; LocalRoot=$cfg.LocalRoot
                SyncRoot=$(if ($env:WB_SYNC_ROOT) { $env:WB_SYNC_ROOT } else { "" })
            })
        }
        "config-set" {
            foreach ($k in @('keepLocalBackups','keepCloudBackups','deepVerifyByDefault','confirmBeforeWrite','includeSettings','includeCache','autoRefreshSeconds','autoFixDb','updateSource','updateCustomMirror','wbExitReminder','wbExitReminderStyle')) {
                if ($null -ne $Extra.PSObject.Properties[$k]) { Save-WBConfigValue -Key $k -Value $Extra.$k }
            }
            $cfg = Get-WBConfig
            Out-Result ([pscustomobject]@{ Ok=$true; KeepLocal=$cfg.KeepLocal; KeepCloud=$cfg.KeepCloud; DeepVerifyDefault=$cfg.DeepVerifyDefault })
        }
        default {
            Out-Result (@{ ok=$false; error="未知操作: $Action" })
        }
    }
} catch {
    Out-Result (@{ ok=$false; error=$_.Exception.Message; rule=(Find-WBRule -Text $_.Exception.Message) })
}
