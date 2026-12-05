#Requires -Version 5.1
<#
    core-probe.psm1
    首次启动只读探测：判断本机是「全新机 / 历史用户 / 已配置」，
    并检查 WorkBuddy 数据格式版本是否与本工具兼容。
    探测过程绝不修改任何文件。
#>

Import-Module (Join-Path $PSScriptRoot "core-common.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot "core-db.psm1") -Force -DisableNameChecking

# WorkBuddy 已知的关键子目录（用于格式版本判定）
$script:WBKnownDirs = @(
    "skills", "blobs", "projects", "artifacts", "cache", "logs",
    "unified-asset", "user-data", "memory", "blobs-v2", "workspace",
    "plugins", "themes", "snapshots", "artifacts-v2", "cache-v2",
    "sessions", "unified-asset-v2", "user-cache", "user-memory"
)

function Find-WBCloudCandidates {
    <# 扫描常见同步盘位置，找出像 WorkBuddy-Config 的目录。只读。 #>
    param()
    $roots = New-Object System.Collections.ArrayList
    foreach ($v in @("OneDrive", "OneDriveConsumer", "OneDriveCommercial")) {
        $p = [Environment]::GetEnvironmentVariable($v)
        if ($p -and (Test-Path $p)) { [void]$roots.Add($p) }
    }
    $homeOne = Join-Path $env:USERPROFILE "OneDrive"
    if (Test-Path $homeOne) { [void]$roots.Add($homeOne) }
    # 各盘符根下的 OneDrive（覆盖 D:\OneDrive 这类自定义位置）
    foreach ($d in @("C","D","E","F","G","H")) {
        $p = "${d}:\OneDrive"
        if (Test-Path $p) { [void]$roots.Add($p) }
    }
    $out = New-Object System.Collections.ArrayList
    $seen = @{}
    $seenCandidate = @{}
    foreach ($r in $roots) {
        if ($seen.ContainsKey($r.ToLowerInvariant())) { continue }
        $seen[$r.ToLowerInvariant()] = $true
        foreach ($name in @("WorkBuddy-Config", "workbuddy-config")) {
            $c = Join-Path $r $name
            if (-not (Test-Path $c)) { continue }
            # Windows 文件系统大小写不敏感：同一个目录只保留一次（保留首个写法）
            $ck = (Resolve-Path $c -ErrorAction SilentlyContinue).Path
            if (-not $ck) { $ck = $c }
            $ck = $ck.ToLowerInvariant()
            if ($seenCandidate.ContainsKey($ck)) { continue }
            $seenCandidate[$ck] = $true
            $hasScript = Test-Path (Join-Path $c "workbuddy-sync.ps1")
            $hasState  = Test-Path (Join-Path $c "sync-state.json")
            $hasAudit  = Test-Path (Join-Path $c "audit")
            $hasLegacy = Test-Path (Join-Path $c "SyncCenter\audit")
            $hasBats   = @(Get-ChildItem $c -File -Filter "*.bat" -ErrorAction SilentlyContinue).Count -gt 0
            $ev = @(
                $(if ($hasScript) { "sync script" }),
                $(if ($hasState)  { "sync state" }),
                $(if ($hasAudit)  { "audit records" }),
                $(if ($hasLegacy) { "legacy audit" }),
                $(if ($hasBats)   { "cmd scripts" })
            ) | Where-Object { $_ }
            [void]$out.Add([pscustomobject]@{
                Path = $c
                HasSyncScript = [bool]$hasScript
                HasState = [bool]$hasState
                HasAudit = [bool]$hasAudit
                HasLegacyAudit = [bool]$hasLegacy
                HasBatchScripts = [bool]$hasBats
                Evidence = ($ev -join ", ")
            })
        }
    }
    return @($out | Sort-Object { ([int]$_.HasState + [int]$_.HasSyncScript + [int]$_.HasAudit + [int]$_.HasLegacy) } -Descending)
}

function Get-WBLocalFormatProbe {
    <# 检查本机 WorkBuddy 数据格式，返回版本与兼容结论。只读（DB 以只读方式打开）。 #>
    param([string]$LocalRoot)
    $result = [pscustomobject]@{
        Exists = $false
        HasDb = $false
        DbTables = @()
        HasSpaces = $false
        HasDeviceId = $false
        JsonlCount = 0
        KnownDirs = 0
        Version = "none"
        Compatible = "unknown"
        Detail = ""
    }
    if (-not $LocalRoot -or -not (Test-Path $LocalRoot)) { return $result }
    $result.Exists = $true

    $db = Join-Path $LocalRoot "workbuddy.db"
    if (Test-Path $db) {
        $result.HasDb = $true
        try {
            $tables = @(Get-WBDbTableNames -DbPath $db)
            $result.DbTables = $tables
            $result.HasSpaces = ($tables -contains "spaces")
            if ($result.HasSpaces) {
                $cols = @(Get-WBDbTableColumns -DbPath $db -Table "spaces" | ForEach-Object { $_.Name })
                $result.HasDeviceId = ($cols -contains "device_id")
            }
        } catch {
            $result.Detail = "DB 读取失败: " + $_.Exception.Message
        }
    }

    $projects = Join-Path $LocalRoot "projects"
    if (Test-Path $projects) {
        $result.JsonlCount = @(Get-ChildItem $projects -Recurse -File -Filter "*.jsonl" -ErrorAction SilentlyContinue | Select-Object -First 200).Count
    }
    $result.KnownDirs = @($script:WBKnownDirs | Where-Object { Test-Path (Join-Path $LocalRoot $_) }).Count

    # 兼容判定：有 db 且 spaces.device_id 存在 => v1，已知格式
    if ($result.HasSpaces -and $result.HasDeviceId) {
        $result.Version = "v1"
        $result.Compatible = "known"
        if (-not $result.Detail) { $result.Detail = "识别到已知数据格式（spaces.device_id + jsonl）。" }
    } elseif ($result.HasDb -or $result.JsonlCount -gt 0) {
        $result.Version = "unknown"
        $result.Compatible = "unknown"
        if (-not $result.Detail) { $result.Detail = "有 WorkBuddy 数据但表结构未识别，可能是新版本格式，请谨慎操作。" }
    } else {
        $result.Version = "none"
        $result.Compatible = "missing"
        if (-not $result.Detail) { $result.Detail = "本机未发现 WorkBuddy 数据目录或对话正文。" }
    }
    return $result
}

function Get-WBMachineProbe {
    <#
        综合探测。
        $CloudDir    : 已配置的云端目录（可为空）
        $UserDataDir : 本机设置目录（用于判断是否已配置过）
    #>
    param([string]$CloudDir = "", [string]$UserDataDir = "")

    $settingsFile = if ($UserDataDir) { Join-Path $UserDataDir "settings.json" } else { "" }
    $configured = $false
    if ($settingsFile -and (Test-Path $settingsFile)) {
        try {
            $s = Get-Content $settingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
            $configured = [bool]$s.cloud_dir
        } catch { }
    }

    $localRoot = Join-Path $env:USERPROFILE ".workbuddy"
    $local = Get-WBLocalFormatProbe -LocalRoot $localRoot

    $candidates = @(Find-WBCloudCandidates)
    # 如果传入了云端目录，合并进候选（去重）
    if ($CloudDir -and (Test-Path $CloudDir)) {
        if (-not (@($candidates | Where-Object { $_.Path -eq $CloudDir }).Count)) {
            $candidates += [pscustomobject]@{
                Path=$CloudDir; HasSyncScript=(Test-Path (Join-Path $CloudDir "workbuddy-sync.ps1"))
                HasState=(Test-Path (Join-Path $CloudDir "sync-state.json"))
                HasAudit=(Test-Path (Join-Path $CloudDir "audit"))
                HasLegacyAudit=(Test-Path (Join-Path $CloudDir "SyncCenter\audit"))
                HasBatchScripts=$false; Evidence="configured directory"
            }
        }
    }
    $cloudEvidence = @($candidates | Where-Object { $_.HasState -or $_.HasSyncScript -or $_.HasAudit -or $_.HasLegacyAudit })
    $recommended = if ($cloudEvidence.Count) { $cloudEvidence[0].Path } elseif ($candidates.Count) { $candidates[0].Path } else { "" }

    # 三态判定
    $historySignals = @()
    if ($local.Exists) { $historySignals += "本机存在 .workbuddy 数据目录" }
    if ($local.HasDb)  { $historySignals += "本机存在 workbuddy.db" }
    if (@($cloudEvidence).Count) { $historySignals += "发现云端同步目录痕迹（快照/脚本/操作记录）" }
    $hasHistory = ($historySignals.Count -gt 0)

    $state = if ($configured) { "configured" } elseif ($hasHistory) { "historical" } else { "fresh" }

    return [pscustomobject]@{
        State = $state
        Configured = [bool]$configured
        HasHistory = [bool]$hasHistory
        HistorySignals = $historySignals
        RecommendedCloudDir = $recommended
        CloudCandidates = $candidates
        LocalRoot = $localRoot
        LocalFormat = $local
        MachineName = $env:COMPUTERNAME
        UserName = $env:USERNAME
        CheckedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    }
}

Export-ModuleMember -Function Get-WBMachineProbe, Find-WBCloudCandidates, Get-WBLocalFormatProbe
