#Requires -Version 5.1
<#
    core-common.psm1
    公共基础：配置读取、路径解析、进程检测、状态读取、日志落盘。
    任何其它模块都可以依赖本模块。
#>

# 内置版：路径来源优先级
#   1) 环境变量 WB_CLOUD_DIR       —— 用户在首次启动向导里指定的云端同步目录
#   2) 环境变量 WB_EMBEDDED_DIR    —— 安装包内的 embedded 目录（放 config/rules/help）
#   3) 老式布局推导（兼容直接在 WorkBuddy-Config\SyncCenter 下运行）
$script:EmbeddedDir = if ($env:WB_EMBEDDED_DIR) { $env:WB_EMBEDDED_DIR } else { Split-Path $PSScriptRoot -Parent }
# 用户数据（操作记录 / 运行日志）放到 APPDATA，不随安装包卸载丢失。
# WB_USER_DATA_DIR 由 Rust 后端注入；独立脚本运行时回退到 %APPDATA%\WB-Sync-Center。
$script:SyncDir     = if ($env:WB_USER_DATA_DIR) { $env:WB_USER_DATA_DIR }
                      else { Join-Path $env:APPDATA "WB-Sync-Center" }
if (-not (Test-Path $script:SyncDir)) { New-Item -ItemType Directory -Path $script:SyncDir -Force | Out-Null }
$script:ConfigDir   = if ($env:WB_CLOUD_DIR) { $env:WB_CLOUD_DIR } else { Split-Path $script:EmbeddedDir -Parent }

function Get-WBConfig {
    <# 读取 config.json，空路径自动推导，返回统一对象 #>
    # 配置优先从用户数据目录读（设置页 Save-WBConfigValue 写在这里），
    # 兼容旧版放在安装目录 EmbeddedDir 的 config.json。
    $path = Join-Path $script:SyncDir "config.json"
    $legacyPath = Join-Path $script:EmbeddedDir "config.json"
    $raw = $null
    if (Test-Path $path) {
        try { $raw = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $raw = $null }
    }
    if (-not $raw -and (Test-Path $legacyPath)) {
        try { $raw = Get-Content $legacyPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $raw = $null }
    }
    if (-not $raw) {
        $raw = [pscustomobject]@{
            keepLocalBackups = 3; keepCloudBackups = 3
            includeSettings = $false; includeCache = $false
            confirmBeforeWrite = $true; deepVerifyByDefault = $false
            autoRefreshSeconds = 0; cloudConfigDir = ""; localRoot = ""
            autoFixDb = $false
            updateSource = "auto"; updateCustomMirror = ""
            wbExitReminder = $false; wbExitReminderStyle = "inapp"
        }
    }
    # 云端目录：环境变量（用户指定） > config.json > 默认推导
    $cloud = if ($env:WB_CLOUD_DIR) { $env:WB_CLOUD_DIR }
             elseif ($raw.cloudConfigDir) { $raw.cloudConfigDir }
             else { $script:ConfigDir }
    $local = if ($raw.localRoot) { $raw.localRoot } else { Join-Path $env:USERPROFILE ".workbuddy" }

    [pscustomobject]@{
        SyncDir           = $script:SyncDir
        CloudConfigDir    = $cloud
        SharedDir         = Join-Path $cloud "shared"
        LocalRoot         = $local
        LocalProjects     = Join-Path $local "projects"
        CloudProjects     = Join-Path $cloud "shared\projects"
        LocalStateFile    = Join-Path $local "workbuddy-sync-state.json"
        CloudStateFile    = Join-Path $cloud "sync-state.json"
        LocalBackupDir    = Join-Path $local "sync-backups"
        CloudBackupDir    = Join-Path $cloud "shared-backups"
        PinnedFile        = Join-Path $cloud "pinned-backups.txt"
        SyncScript        = Join-Path $cloud "workbuddy-sync.ps1"
        FixGroupsScript   = Join-Path $cloud "fix-space-ownership.ps1"
        FixDirScript      = Join-Path $cloud "fix-openwrt-project-dir.ps1"
        AuditFile         = Join-Path $script:SyncDir "audit-log.jsonl"
        LogDir            = Join-Path $script:SyncDir "logs"
        KeepLocal         = [int]$raw.keepLocalBackups
        KeepCloud         = [int]$raw.keepCloudBackups
        IncludeSettings   = [bool]$raw.includeSettings
        IncludeCache      = [bool]$raw.includeCache
        ConfirmBeforeWrite= [bool]$raw.confirmBeforeWrite
        DeepVerifyDefault = [bool]$raw.deepVerifyByDefault
        AutoRefresh       = [int]$raw.autoRefreshSeconds
        AutoFixDb         = [bool]$raw.autoFixDb
        UpdateSource      = if ($raw.updateSource) { [string]$raw.updateSource } else { "auto" }
        UpdateCustomMirror= if ($raw.updateCustomMirror) { [string]$raw.updateCustomMirror } else { "" }
        WbExitReminder    = [bool]$raw.wbExitReminder
        WbExitReminderStyle = if ($raw.wbExitReminderStyle) { [string]$raw.wbExitReminderStyle } else { "inapp" }
    }
}

function Write-WBLog {
    <# 追加一行到 logs\yyyyMMdd.log，返回该行文本 #>
    param([string]$Message, [string]$Level = "INFO")
    $line = "{0} [{1}] {2}" -f (Get-Date -Format "HH:mm:ss"), $Level, $Message
    try {
        $cfg = Get-WBConfig
        if (-not (Test-Path $cfg.LogDir)) { New-Item -ItemType Directory -Path $cfg.LogDir -Force | Out-Null }
        $file = Join-Path $cfg.LogDir ((Get-Date -Format "yyyyMMdd") + ".log")
        Add-Content -Path $file -Value $line -Encoding UTF8
    } catch { }
    return $line
}

function Get-WBProcessCount {
    <# 只统计真正占用 workbuddy.db 的主程序进程（WorkBuddy / WorkBuddy-app）。
       WorkBuddy 新版常驻的辅助进程不锁数据库，且主程序退出后仍可能残留，全部排除：
         WorkBuddyUpdateService / WorkBuddy-updater -> 后台更新服务/更新器
         workbuddy-cu*                              -> computer-use 辅助进程
       若把它们计入，会误判"WorkBuddy 仍在运行"并把 pull/push 永久锁死。
       此判定口径必须与 workbuddy-sync.ps1 的 Get-WBMainProcessCount 保持一致。 #>
    $all = @(Get-Process -Name "WorkBuddy*" -ErrorAction SilentlyContinue)
    $main = @($all | Where-Object {
        $_.ProcessName -match '^WorkBuddy(?:-app)?$'
    })
    return $main.Count
}

function Test-WBAdmin {
    try {
        $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Read-WBJsonFile {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return $null }
    try { return (Get-Content $Path -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Get-WBSnapshot {
    <# 返回 cloud/local 两个快照信息与是否一致 #>
    $cfg = Get-WBConfig
    $c = Read-WBJsonFile $cfg.CloudStateFile
    $l = Read-WBJsonFile $cfg.LocalStateFile
    [pscustomobject]@{
        CloudSnapshot = if ($c) { $c.snapshotId } else { $null }
        CloudMachine  = if ($c) { $c.machine }    else { $null }
        CloudTimeUtc  = if ($c) { $c.timeUtc }    else { $null }
        LocalSnapshot = if ($l) { $l.snapshotId } else { $null }
        LocalMachine  = if ($l) { $l.machine }    else { $null }
        LocalPulledUtc= if ($l) { $l.pulledUtc }  else { $null }
        InSync        = [bool]($c -and $l -and ($c.snapshotId -eq $l.snapshotId))
    }
}

function Format-WBSize {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return "{0:N2} GB" -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return "{0:N1} MB" -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return "{0:N1} KB" -f ($Bytes / 1KB) }
    return "{0:N0} B" -f $Bytes
}

function Get-WBDirSize {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return 0 }
    try {
        return (Get-ChildItem $Path -Recurse -File -Force -ErrorAction SilentlyContinue |
                Measure-Object Length -Sum).Sum
    } catch { return 0 }
}

function ConvertTo-WBLocalTime {
    <# ISO8601 UTC -> 本地时间字符串；解析失败原样返回 #>
    param([string]$UtcText)
    if (-not $UtcText) { return "-" }
    try {
        return ([datetime]$UtcText).ToLocalTime().ToString("yyyy-MM-dd HH:mm")
    } catch { return $UtcText }
}

function Test-WBPlaceholder {
    <# 检测 OneDrive 按需占位文件：若目录内存在 RECALL_ON_DATA_ACCESS 属性则返回数量 #>
    param([string]$Path)
    if (-not (Test-Path $Path)) { return 0 }
    $n = 0
    try {
        $files = Get-ChildItem $Path -Recurse -File -Force -ErrorAction SilentlyContinue |
                 Select-Object -First 2000
        foreach ($f in $files) {
            if ($f.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
            $attrs = [int]$f.Attributes
            if (($attrs -band 0x00400000) -ne 0) { $n++ }   # FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS
        }
    } catch { }
    return $n
}

function Get-WBIdentityStatus {
    <# 身份文件链接状态，返回 4 个文件的明细 #>
    param($Config = $null)
    if (-not $Config) { $Config = Get-WBConfig }
    $dir = $null
    $root = $Config.LocalRoot
    if (Test-Path $root) {
        $c = @(Get-ChildItem $root -Directory -Filter "user-*-personal" -ErrorAction SilentlyContinue)
        if ($c.Count -gt 0) {
            $dir = ($c | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
        } else { $dir = $root }
    }
    $result = @()
    foreach ($f in @("SOUL.md","IDENTITY.md","USER.md","MEMORY.md")) {
        $p = if ($dir) { Join-Path $dir $f } else { $null }
        $state = "missing"; $target = ""
        if ($p -and (Test-Path $p)) {
            $item = Get-Item $p -Force
            if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                $state = "linked"; $target = "$($item.Target)"
            } else { $state = "local" }
        }
        $result += [pscustomobject]@{ File = $f; State = $state; Target = $target }
    }
    return $result
}

function Get-WBSessionJunction {
    param($Config = $null)
    if (-not $Config) { $Config = Get-WBConfig }
    $sess = Join-Path $env:USERPROFILE "WorkBuddy"
    if (-not (Test-Path $sess)) { return [pscustomobject]@{ Exists=$false; IsLink=$false; Target="" } }
    $item = Get-Item $sess -Force
    $isLink = [bool]($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
    return [pscustomobject]@{ Exists=$true; IsLink=$isLink; Target=if($isLink){"$($item.Target)"}else{""} }
}

function Get-WBSkillCount {
    param($Config = $null)
    if (-not $Config) { $Config = Get-WBConfig }
    $d = Join-Path $Config.LocalRoot "skills"
    if (-not (Test-Path $d)) { return 0 }
    return @(Get-ChildItem $d -Directory -Force -ErrorAction SilentlyContinue).Count
}

function Get-WBGroupInfo {
    <# 读取 spaces 表的分组数量与 device_id 归属分布（只读，不锁库） #>
    param($Config = $null)
    if (-not $Config) { $Config = Get-WBConfig }
    $db = Join-Path $Config.LocalRoot "workbuddy.db"
    if (-not (Test-Path $db)) { return $null }
    try {
        Import-Module (Join-Path $PSScriptRoot "core-db.psm1") -Force -DisableNameChecking
        $rows = Invoke-WBDbQuery -DbPath $db -Sql "select device_id from spaces"
        $dist = @{}
        foreach ($r in $rows) {
            $v = $r.Values[0]
            if (-not $dist.ContainsKey($v)) { $dist[$v] = 0 }
            $dist[$v]++
        }
        return [pscustomobject]@{ Count = $rows.Count; DeviceIds = $dist }
    } catch { return $null }
}

Export-ModuleMember -Function *
