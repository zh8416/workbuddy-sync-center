#Requires -Version 5.1
<#
    core-verify.psm1
    对话状态校验（jsonl 逐行超集判定）与"当前能做什么"的状态裁决。
    首页直接消费 Get-WBStatusVerdict 的结果。
#>

Import-Module (Join-Path $PSScriptRoot "core-common.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot "core-db.psm1") -Force -DisableNameChecking

function Get-WBLineCount {
    param([string]$Path)
    $n = 0
    try {
        foreach ($line in [System.IO.File]::ReadLines($Path)) { if ($line.Length -gt 0) { $n++ } }
    } catch { return -1 }
    return $n
}

function Test-WBConflictName {
    <#
        识别同步冲突副本。覆盖两类常见命名：
          Synology Drive : 名称_DiskStation_Nov-16-1655-2026_DownloadConflict.pdf
          OneDrive       : 名称-计算机名.docx / 名称 (1).docx / conflicted copy
        只认明确的冲突标记，避免误伤正常文件。
    #>
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    $base = [System.IO.Path]::GetFileNameWithoutExtension($Name)
    if ($base -match '(?i)_(Download|Upload|RemoveLocal|Local)?Conflict$') { return $true }
    if ($base -match '(?i)_[^_]+_[A-Za-z]{3}-\d{2}-\d{4}-\d{4}_\d{4}_.+$') { return $true }
    if ($Name -match '(?i)conflicted\s*copy') { return $true }
    return $false
}

function Get-WBConflictReport {
    <# 扫描对话与技能目录中的冲突副本，供界面提示 #>
    param($Config = $null)
    if (-not $Config) { $Config = Get-WBConfig }
    $dirs = @(
        @{ Path = $Config.LocalProjects; Source = "本机对话" },
        @{ Path = $Config.CloudProjects; Source = "云端对话" },
        @{ Path = (Join-Path $Config.LocalRoot "skills"); Source = "本机技能" },
        @{ Path = (Join-Path $Config.SharedDir "skills"); Source = "云端技能" }
    )
    $out = New-Object System.Collections.ArrayList
    foreach ($d in $dirs) {
        if (-not (Test-Path $d.Path)) { continue }
        foreach ($item in (Get-ChildItem $d.Path -Recurse -Force -ErrorAction SilentlyContinue)) {
            if (Test-WBConflictName $item.Name) {
                $sz = if ($item.PSIsContainer) { 0 } else { $item.Length }
                [void]$out.Add([pscustomobject]@{
                    Source = $d.Source; Name = $item.Name; Path = $item.FullName
                    Size = $sz; SizeText = (Format-WBSize $sz); IsDir = $item.PSIsContainer
                })
            }
        }
    }
    return @($out)
}

function Get-WBTranscriptIndex {
    <#
        枚举目录下全部 jsonl，返回 hashtable: 相对路径 -> @{ Lines; Bytes; Mtime }
        行数结果按 (路径, 大小, mtime) 缓存，避免每次首页刷新都重读大文件。
    #>
    param([string]$Dir, [switch]$NoCache)
    $result = @{}
    if (-not (Test-Path $Dir)) { return $result }

    $cfg = Get-WBConfig
    $cacheDir = Join-Path $cfg.SyncDir "cache"
    $cacheFile = Join-Path $cacheDir "transcripts.json"
    if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null }

    $cache = @{}
    if (-not $NoCache -and (Test-Path $cacheFile)) {
        try {
            $obj = Get-Content $cacheFile -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $obj.PSObject.Properties) { $cache[$p.Name] = $p.Value }
        } catch { }
    }

    $newCache = @{}
    $rootLen = $Dir.TrimEnd("\").Length
    foreach ($f in (Get-ChildItem $Dir -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        if ($f.Extension -ne ".jsonl") { continue }
        $rel = $f.FullName.Substring($rootLen).TrimStart("\")
        $key = $f.FullName.ToLower()
        $mtime = $f.LastWriteTimeUtc.Ticks
        $size = $f.Length
        $lines = $null
        if ($cache.ContainsKey($key)) {
            $c = $cache[$key]
            if ([long]$c.mtime -eq $mtime -and [long]$c.size -eq $size) { $lines = [int]$c.lines }
        }
        if ($null -eq $lines) { $lines = Get-WBLineCount $f.FullName }
        $newCache[$key] = [pscustomobject]@{ mtime = $mtime; size = $size; lines = $lines }
        $result[$rel] = [pscustomobject]@{ Lines = $lines; Bytes = $size; Mtime = $f.LastWriteTime; Path = $f.FullName; Conflict = (Test-WBConflictName $f.Name) }
    }

    try { $newCache | ConvertTo-Json -Depth 4 -Compress | Set-Content $cacheFile -Encoding UTF8 -Force } catch { }
    return $result
}

function Test-WBPrefixMatch {
    <# 逐行比较两个文件共同长度的前缀是否完全一致；返回首个差异行号（0 表示一致） #>
    param([string]$PathA, [string]$PathB, [int]$MaxCompare = 0)
    try {
        $a = [System.IO.File]::ReadLines($PathA).GetEnumerator()
        $b = [System.IO.File]::ReadLines($PathB).GetEnumerator()
        $i = 0
        while ($true) {
            $ha = $a.MoveNext(); $hb = $b.MoveNext()
            if (-not $ha -or -not $hb) { break }
            $i++
            if ($a.Current -ne $b.Current) { return $i }
            if ($MaxCompare -gt 0 -and $i -ge $MaxCompare) { break }
        }
        return 0
    } catch { return -1 }
}

function Get-WBSummaryText {
    <# 从一条 jsonl 消息里提取 cb_summary 正文；非摘要返回 $null #>
    param($Obj)
    if ($null -eq $Obj) { return $null }
    $content = $null
    if ($Obj.message -and $Obj.message.content) { $content = $Obj.message.content }
    elseif ($Obj.content) { $content = $Obj.content }
    if ($content -is [string]) {
        if ($content.Contains("<cb_summary>")) { return $content }
        return $null
    }
    if ($content -is [array]) {
        foreach ($part in $content) {
            if ($part -and $part.text -and ([string]$part.text).Contains("<cb_summary>")) { return [string]$part.text }
        }
    }
    return $null
}

function Test-WBCompressedDivergence {
    <#
        判定两处字节差异是否只是"上下文压缩分叉"：
        两端在分叉点附近各有一条 cb_summary，正文逐字相同，仅 id/时间戳不同。
        返回 @{ IsCompressed; SummaryLen; LocalId; CloudId; Detail }。
    #>
    param([string]$PathA, [string]$PathB, [int]$DiffAt, [int]$ScanLines = 40)
    $result = [pscustomobject]@{ IsCompressed=$false; SummaryLen=0; LocalId=""; CloudId=""; Detail="" }
    try {
        $aLines = @([System.IO.File]::ReadLines($PathA))
        $bLines = @([System.IO.File]::ReadLines($PathB))
        $start = [Math]::Max(0, $DiffAt - 2)
        $aEnd = [Math]::Min($aLines.Count - 1, $start + $ScanLines)
        $bEnd = [Math]::Min($bLines.Count - 1, $start + $ScanLines)
        $aSum = $null; $bSum = $null
        $aId = ""; $bId = ""
        for ($i = $start; $i -le $aEnd; $i++) {
            $o = $aLines[$i] | ConvertFrom-Json -ErrorAction SilentlyContinue
            $t = Get-WBSummaryText $o
            if ($t) { $aSum = $t; $aId = [string]$o.id; break }
        }
        for ($i = $start; $i -le $bEnd; $i++) {
            $o = $bLines[$i] | ConvertFrom-Json -ErrorAction SilentlyContinue
            $t = Get-WBSummaryText $o
            if ($t) { $bSum = $t; $bId = [string]$o.id; break }
        }
        if ($null -eq $aSum -or $null -eq $bSum) {
            $result.Detail = "差异附近未找到压缩摘要"
            return $result
        }
        if ($aSum -ceq $bSum) {
            $result.IsCompressed = $true
            $result.SummaryLen = $aSum.Length
            $result.LocalId = $aId
            $result.CloudId = $bId
            $result.Detail = "压缩分叉：两端摘要正文相同（$($aSum.Length) 字符），仅消息 id/时间戳不同"
        } else {
            $result.Detail = "摘要正文不同，是真实内容分叉"
        }
    } catch {
        $result.Detail = "检测异常：$($_.Exception.Message)"
    }
    return $result
}

function Compare-WBTranscripts {
    <#
        对比两端对话。Deep 开关决定是否逐行验证前缀。
        返回每项：RelPath / LocalLines / CloudLines / Category / PrefixOk / Detail
        Category: same | localNewer | cloudNewer | localOnly | cloudOnly | compressed | diverged | uncertain
    #>
    param(
        [Parameter(Mandatory=$true)]$LocalIndex,
        [Parameter(Mandatory=$true)]$CloudIndex,
        [switch]$Deep
    )
    $items = New-Object System.Collections.ArrayList
    $keys = @($LocalIndex.Keys) + @($CloudIndex.Keys) | Sort-Object -Unique

    foreach ($rel in $keys) {
        $l = if ($LocalIndex.ContainsKey($rel)) { $LocalIndex[$rel] } else { $null }
        $c = if ($CloudIndex.ContainsKey($rel)) { $CloudIndex[$rel] } else { $null }

        # 冲突副本单独归类，绝不参与"本地新/云端新"计数，否则会把状态误判成双向分歧
        if (($l -and $l.Conflict) -or ($c -and $c.Conflict)) {
            $ll = if ($l) { $l.Lines } else { 0 }
            $cc = if ($c) { $c.Lines } else { 0 }
            [void]$items.Add([pscustomobject]@{ RelPath=$rel; LocalLines=$ll; CloudLines=$cc; Category="conflictCopy"; PrefixOk=$null; Detail="同步冲突副本，不是独立对话；建议确认后隔离或删除" })
            continue
        }

        if ($l -and -not $c) {
            [void]$items.Add([pscustomobject]@{ RelPath=$rel; LocalLines=$l.Lines; CloudLines=0; Category="localOnly"; PrefixOk=$true; Detail="仅本地存在，推送后可到云端" })
            continue
        }
        if ($c -and -not $l) {
            [void]$items.Add([pscustomobject]@{ RelPath=$rel; LocalLines=0; CloudLines=$c.Lines; Category="cloudOnly"; PrefixOk=$true; Detail="仅云端存在，拉取后可到本机" })
            continue
        }

        if ($l.Lines -eq $c.Lines -and $l.Bytes -eq $c.Bytes) {
            [void]$items.Add([pscustomobject]@{ RelPath=$rel; LocalLines=$l.Lines; CloudLines=$c.Lines; Category="same"; PrefixOk=$true; Detail="完全一致" })
            continue
        }

        $cat = "uncertain"; $prefixOk = $null; $detail = ""
        if ($Deep) {
            $diffAt = Test-WBPrefixMatch -PathA $l.Path -PathB $c.Path
            if ($diffAt -eq -1) { $cat = "uncertain"; $detail = "读取失败" }
            elseif ($diffAt -eq 0) {
                $prefixOk = $true
                if ($l.Lines -gt $c.Lines) { $cat = "localNewer"; $detail = "本地是云端超集，多 $($l.Lines - $c.Lines) 行" }
                elseif ($c.Lines -gt $l.Lines) { $cat = "cloudNewer"; $detail = "云端是本地超集，多 $($c.Lines - $l.Lines) 行" }
                else { $cat = "same"; $detail = "行数相同，内容一致" }
            } else {
                $prefixOk = $false; $cat = "diverged"; $detail = "第 $diffAt 行起内容不同，需人工确认"
                # 语义层：识别 WorkBuddy 上下文压缩造成的双分支——摘要正文相同则不算真分叉
                $comp = Test-WBCompressedDivergence -PathA $l.Path -PathB $c.Path -DiffAt $diffAt
                if ($comp.IsCompressed) {
                    $cat = "compressed"; $detail = $comp.Detail + "，可自动合并"
                }
            }
        } else {
            if ($l.Lines -gt $c.Lines) { $cat = "localNewer"; $detail = "本地行数更多（未逐行验证）" }
            elseif ($c.Lines -gt $l.Lines) { $cat = "cloudNewer"; $detail = "云端行数更多（未逐行验证）" }
            else { $cat = "uncertain"; $detail = "行数相同但内容不同" }
        }
        [void]$items.Add([pscustomobject]@{ RelPath=$rel; LocalLines=$l.Lines; CloudLines=$c.Lines; Category=$cat; PrefixOk=$prefixOk; Detail=$detail })
    }
    return $items.ToArray()
}

function Get-WBFriendlyName {
    param([string]$RelPath)
    if (-not $RelPath) { return "" }
    $parts = $RelPath.Split("\")
    if ($parts.Count -ge 2) {
        $id = [System.IO.Path]::GetFileNameWithoutExtension($parts[-1])
        return "{0}  {1}" -f $id.Substring(0, [Math]::Min(8, $id.Length)), $parts[0]
    }
    return $RelPath
}

function Get-WBStatusVerdict {
    <#
        汇总所有信号，给出：
          Level      ok | info | warn | danger
          Headline   一句话结论
          Detail     补充说明
          Actions    操作清单（含是否可用、原因、处置建议、是否推荐）
          Blockers   阻断项
    #>
    param(
        $TranscriptDiff = $null,
        $DbDiff = $null,
        [switch]$Deep
    )
    $cfg = Get-WBConfig
    $snap = Get-WBSnapshot
    $procCount = Get-WBProcessCount
    $admin = Test-WBAdmin

    if ($null -eq $TranscriptDiff) {
        $li = Get-WBTranscriptIndex -Dir $cfg.LocalProjects
        $ci = Get-WBTranscriptIndex -Dir $cfg.CloudProjects
        $TranscriptDiff = Compare-WBTranscripts -LocalIndex $li -CloudIndex $ci -Deep:$Deep
    }
    if ($null -eq $DbDiff) {
        try { $DbDiff = Get-WBDbSessionDiff -LocalDb (Join-Path $cfg.LocalRoot "workbuddy.db") -CloudDb (Join-Path $cfg.SharedDir "workbuddy.db") } catch { $DbDiff = $null }
    }

    $counts = @{ same=0; localNewer=0; cloudNewer=0; localOnly=0; cloudOnly=0; compressed=0; diverged=0; uncertain=0; conflictCopy=0 }
    foreach ($d in $TranscriptDiff) { if ($counts.ContainsKey($d.Category)) { $counts[$d.Category]++ } }

    $localAhead = $counts.localNewer + $counts.localOnly
    $cloudAhead = $counts.cloudNewer + $counts.cloudOnly
    $diverged = $counts.diverged
    $compressed = $counts.compressed
    $conflictCopy = $counts.conflictCopy
    $onlyLocalDb = if ($DbDiff) { @($DbDiff.OnlyLocal).Count } else { 0 }
    $onlyCloudDb = if ($DbDiff) { @($DbDiff.OnlyCloud).Count } else { 0 }

    $blockers = @()
    if ($procCount -gt 0) { $blockers += "WorkBuddy 仍在运行（$procCount 个进程），写操作需先完全退出（含托盘图标）" }
    if ($diverged -gt 0) { $blockers += "存在 $diverged 段对话内容分叉，自动合并已禁用，需人工确认" }

    $level = "ok"; $headline = "两边已同步"; $detail = "对话与数据库一致，可以正常使用。"
    if ($diverged -gt 0) {
        $level = "danger"; $headline = "存在内容分叉，不能自动合并"
        $detail = "有 $diverged 段对话两端各自写入了不同内容。请先导出差异清单人工确认，再决定保留哪一侧。"
    } elseif ($compressed -gt 0) {
        $level = "warn"; $headline = "检测到压缩分叉，可智能合并"
        $detail = "有 $compressed 段对话因两端各自压缩上下文而分叉，摘要正文相同。智能合并会自动保留两端内容，不会丢失对话。"
    } elseif ($localAhead -gt 0 -and $cloudAhead -gt 0) {
        $level = "warn"; $headline = "双向都有新内容，需要合并"
        $detail = "本机有 $localAhead 段更新/独有，云端有 $cloudAhead 段更新/独有。直接拉取或推送都会丢一侧，应使用智能双向合并。"
    } elseif ($localAhead -gt 0) {
        $level = "info"; $headline = "本机有 $localAhead 段对话待推送"
        $detail = "云端没有更新的内容，推送即可把本机进度发布上去。"
    } elseif ($cloudAhead -gt 0) {
        $level = "info"; $headline = "云端有 $cloudAhead 段对话待拉取"
        $detail = "本机没有更新内容，拉取即可取得云端进度。"
    } elseif (-not $snap.InSync) {
        $level = "info"; $headline = "快照编号不一致，但对话内容一致"
        $detail = "通常只需一次拉取同步状态文件；对话本身没有差异。"
    }

    if ($onlyLocalDb -gt 0 -and $level -ne "danger") {
        $detail += " 注意：本机数据库比云端多 $onlyLocalDb 条会话记录，直接用云端数据库覆盖会导致这些对话在列表中消失，必须走合并。"
        if ($level -eq "info") { $level = "warn" }
    }

    if ($conflictCopy -gt 0) {
        $detail += " 另外发现 $conflictCopy 个同步冲突副本（不是独立对话），已从差异统计中排除，建议在「对话校验」页确认后隔离。"
    }

    $canWrite = ($procCount -eq 0)
    $actions = @()

    # 文案规则：每行只讲本按钮自己的状态，并就近指名该点的按钮（用「」标出）。
    # 禁用时 Reason=为何不可用，Fix=该点哪个按钮；启用推荐时 Reason=推荐理由。
    $fixClose = "请点顶部「一键关闭 WorkBuddy」"
    $fixPull  = "请点「拉取 PULL」"
    $fixPush  = "请点「推送 PUSH」"
    $fixMerge = "请点「智能双向合并」"
    $fixDiff  = "请先在「对话校验」页确认差异"

    # ---- 拉取 PULL ----
    $pullRec = ($cloudAhead -gt 0 -and $localAhead -eq 0)
    $pullEnabled = $canWrite
    $pullReason = ""; $pullFix = ""
    if (-not $canWrite) {
        $pullEnabled = $false; $pullReason = "WorkBuddy 仍在运行"; $pullFix = $fixClose
    } elseif ($diverged -gt 0) {
        $pullEnabled = $false; $pullReason = "存在内容分叉"; $pullFix = $fixDiff
    } elseif ($localAhead -gt 0 -and $cloudAhead -eq 0) {
        $pullEnabled = $false; $pullReason = "本机有更新内容，此时拉取不会带来云端进度"; $pullFix = $fixPush
    } elseif ($localAhead -gt 0 -and $cloudAhead -gt 0) {
        $pullEnabled = $false; $pullReason = "两端都有新内容，单独拉取会丢本机进度"; $pullFix = $fixMerge
    } elseif ($pullRec) {
        $pullReason = "云端有更新内容，可安全拉取到本机"
    }
    $actions += [pscustomobject]@{
        Key="pull"; Label="拉取 PULL"; Enabled=$pullEnabled; Recommended=$pullRec
        Reason=$pullReason; Fix=$pullFix
    }

    # ---- 推送 PUSH ----
    $pushRec = ($localAhead -gt 0 -and $cloudAhead -eq 0)
    $pushEnabled = $canWrite
    $pushReason = ""; $pushFix = ""
    if (-not $canWrite) {
        $pushEnabled = $false; $pushReason = "WorkBuddy 仍在运行"; $pushFix = $fixClose
    } elseif ($diverged -gt 0) {
        $pushEnabled = $false; $pushReason = "存在内容分叉"; $pushFix = $fixDiff
    } elseif ($cloudAhead -gt 0 -and $localAhead -eq 0) {
        $pushEnabled = $false; $pushReason = "云端有更新内容，此时推送会被守卫拦截"; $pushFix = $fixPull
    } elseif ($cloudAhead -gt 0 -and $localAhead -gt 0) {
        $pushEnabled = $false; $pushReason = "两端都有新内容，单独推送会丢云端进度"; $pushFix = $fixMerge
    } elseif ($pushRec) {
        $pushReason = "本机进度可直接发布到云端"
    }
    $actions += [pscustomobject]@{
        Key="push"; Label="推送 PUSH"; Enabled=$pushEnabled; Recommended=$pushRec
        Reason=$pushReason; Fix=$pushFix
    }

    # ---- 智能双向合并 ----
    $mergeRec = ($canWrite -and $diverged -eq 0 -and $localAhead -gt 0 -and $cloudAhead -gt 0)
    $mergeEnabled = $canWrite -and $diverged -eq 0
    $mergeReason = ""; $mergeFix = ""
    if (-not $canWrite) {
        $mergeReason = "WorkBuddy 仍在运行"; $mergeFix = $fixClose
    } elseif ($diverged -gt 0) {
        $mergeReason = "存在分叉，需人工确认"; $mergeFix = $fixDiff
    } elseif ($mergeRec) {
        $mergeReason = "两端都有新内容，各取超集后同步"
    }
    $actions += [pscustomobject]@{
        Key="merge"; Label="智能双向合并"; Enabled=$mergeEnabled; Recommended=$mergeRec
        Reason=$mergeReason; Fix=$mergeFix
    }

    $actions += [pscustomobject]@{
        Key="forcepush"; Label="强制推送"; Enabled=$canWrite
        Recommended=$false
        Reason=$(if(-not $canWrite){"WorkBuddy 未退出"}else{""})
        Fix="仅在确认本机数据最新、且接受覆盖云端时使用"
    }

    $actions += [pscustomobject]@{
        Key="fixgroups"; Label="修复分组归属"; Enabled=$canWrite
        Recommended=$false
        Reason=$(if(-not $canWrite){"WorkBuddy 未退出"}else{""}); Fix=""
    }

    $actions += [pscustomobject]@{
        Key="verify"; Label="深度校验"; Enabled=$true
        Recommended=($counts.uncertain -gt 0 -and -not $Deep); Reason=""; Fix=""
    }

    if ($conflictCopy -gt 0) {
        $actions += [pscustomobject]@{
            Key="conflicts"; Label="查看冲突副本"; Enabled=$true
            Recommended=$true; Reason=""; Fix=""
        }
    }

    $actions += [pscustomobject]@{
        Key="cleanup"; Label="清理旧备份"; Enabled=$true
        Recommended=$false; Reason=""; Fix=""
    }

    if (-not $admin) {
        $blockers += "当前非管理员权限：首次建立链接、修复分组可能失败，建议右键以管理员身份运行"
    }

    return [pscustomobject]@{
        Level = $level; Headline = $headline; Detail = $detail
        Counts = [pscustomobject]$counts
        LocalAhead = $localAhead; CloudAhead = $cloudAhead; Diverged = $diverged; Compressed = $compressed
        ConflictCopy = $conflictCopy
        OnlyLocalDb = $onlyLocalDb; OnlyCloudDb = $onlyCloudDb
        InSync = $snap.InSync; Snapshot = $snap
        ProcessCount = $procCount; IsAdmin = $admin
        Blockers = $blockers
        Actions = $actions
        TranscriptDiff = $TranscriptDiff
        DbDiff = $DbDiff
        GeneratedAt = (Get-Date)
    }
}

function Merge-WBCompressedTranscript {
    <#
        合并上下文压缩产生的双分支 jsonl（纯 PowerShell，无外部依赖）。
        主侧默认本地：本地整段在前，云端段跳过摘要后追加，直接子消息 parentId 改指主摘要。
        返回 @{ Ok; OutPath; Lines; LocalLines; CloudLines; Prefix; Merged; ReParented; Error }。
        不直接覆盖源文件，由调用方备份后再替换。
    #>
    param(
        [Parameter(Mandatory=$true)][string]$LocalPath,
        [Parameter(Mandatory=$true)][string]$CloudPath,
        [Parameter(Mandatory=$true)][string]$OutPath,
        [ValidateSet("local","cloud")][string]$Primary = "local"
    )
    $r = [pscustomobject]@{ Ok=$false; OutPath=$OutPath; Lines=0; LocalLines=0; CloudLines=0; Prefix=0; Merged=0; ReParented=0; Error="" }
    try {
        $L = [System.IO.File]::ReadAllLines($LocalPath)
        $C = [System.IO.File]::ReadAllLines($CloudPath)
        $r.LocalLines = $L.Count; $r.CloudLines = $C.Count

        $prefix = 0
        $n = [Math]::Min($L.Count, $C.Count)
        while ($prefix -lt $n -and $L[$prefix] -ceq $C[$prefix]) { $prefix++ }
        if ($prefix -eq 0) { $r.Error = "无共同前缀"; return $r }
        $r.Prefix = $prefix

        $ls = @(); for ($i=$prefix; $i -lt $L.Count; $i++) { $ls += $L[$i] }
        $cs = @(); for ($i=$prefix; $i -lt $C.Count; $i++) { $cs += $C[$i] }

        # 找各自第一条摘要
        $aIdx = -1; $aSum = $null; $aId = ""
        for ($i=0; $i -lt $ls.Count; $i++) {
            $o = $ls[$i] | ConvertFrom-Json -ErrorAction SilentlyContinue
            $t = Get-WBSummaryText $o
            if ($t) { $aIdx=$i; $aSum=$t; $aId=[string]$o.id; break }
        }
        $bIdx = -1; $bSum = $null; $bId = ""
        for ($i=0; $i -lt $cs.Count; $i++) {
            $o = $cs[$i] | ConvertFrom-Json -ErrorAction SilentlyContinue
            $t = Get-WBSummaryText $o
            if ($t) { $bIdx=$i; $bSum=$t; $bId=[string]$o.id; break }
        }
        if ($aIdx -lt 0 -or $bIdx -lt 0) { $r.Error = "分叉段未找到压缩摘要"; return $r }
        if ($aSum -cne $bSum) { $r.Error = "摘要正文不同，是真实内容分叉，拒绝合并"; return $r }

        if ($Primary -eq "local") {
            $prim = $ls; $sec = $cs; $pIdx=$aIdx; $sIdx=$bIdx; $pId=$aId; $sId=$bId
        } else {
            $prim = $cs; $sec = $ls; $pIdx=$bIdx; $sIdx=$aIdx; $pId=$bId; $sId=$aId
        }

        # 两端分叉段 id 交集必须为 0，否则可能有真冲突
        $pIds = New-Object 'System.Collections.Generic.HashSet[string]'
        foreach ($line in $prim) { $o=$line|ConvertFrom-Json -ErrorAction SilentlyContinue; if($o -and $o.id){[void]$pIds.Add([string]$o.id)} }
        foreach ($line in $sec) {
            $o=$line|ConvertFrom-Json -ErrorAction SilentlyContinue
            if($o -and $o.id -and $pIds.Contains([string]$o.id)) { $r.Error="两端分叉段存在共同 id $([string]$o.id)，拒绝合并"; return $r }
        }

        # 拆三段：head(共同前缀之后到分叉摘要，含摘要) + 主侧尾巴 + 从侧尾巴
        # 两条尾巴都挂在同一个分叉摘要 $pId 下，是平行分支。
        $head = @(); for ($i=0; $i -le $pIdx; $i++) { $head += $prim[$i] }
        $primTail = @(); for ($i=$pIdx+1; $i -lt $prim.Count; $i++) { $primTail += $prim[$i] }
        $secTail = @()
        for ($i=0; $i -lt $sec.Count; $i++) {
            if ($i -eq $sIdx) { continue }                              # 从侧摘要丢弃
            $line = $sec[$i]
            $o = $line | ConvertFrom-Json -ErrorAction SilentlyContinue
            if ($o) {
                $par = if ($o.parentId) { [string]$o.parentId } elseif ($o.logicalParentId) { [string]$o.logicalParentId } else { "" }
                if ($par -eq $sId) {                                    # 从侧首条重挂到主侧摘要
                    if ($o.PSObject.Properties.Name -contains "parentId") { $o.parentId = $pId }
                    elseif ($o.PSObject.Properties.Name -contains "logicalParentId") { $o.logicalParentId = $pId }
                    $line = ($o | ConvertTo-Json -Compress -Depth 100)
                    $r.ReParented++
                }
            }
            $secTail += $line
        }

        # WorkBuddy 以文件末尾的消息作为当前活动分支来渲染：时间更新的一侧必须放末尾。
        # 否则用户会看到旧的那一支（症状：合并后早上内容"消失"，实际停在昨天）。
        $getTailTs = {
            param($seg)
            $last = [double]0
            foreach ($line in $seg) {
                $o = $line | ConvertFrom-Json -ErrorAction SilentlyContinue
                if ($o -and $o.type -eq "message" -and $o.timestamp) {
                    try { $t = [double]$o.timestamp; if ($t -gt $last) { $last = $t } } catch { }
                }
            }
            return $last
        }
        $primTs = & $getTailTs $primTail
        $secTs  = & $getTailTs $secTail

        $out = New-Object System.Collections.Generic.List[string]
        for ($i=0; $i -lt $prefix; $i++) { $out.Add($L[$i]) }
        for ($i=0; $i -lt $head.Count; $i++) { $out.Add($head[$i]) }    # 共同根（含分叉摘要）
        if ($primTs -ge $secTs) {
            # 主侧更新：先旧(从侧)后新(主侧)，新的落末尾
            for ($i=0; $i -lt $secTail.Count; $i++)  { $out.Add($secTail[$i]) }
            for ($i=0; $i -lt $primTail.Count; $i++) { $out.Add($primTail[$i]) }
        } else {
            # 从侧更新：先旧(主侧)后新(从侧)
            for ($i=0; $i -lt $primTail.Count; $i++) { $out.Add($primTail[$i]) }
            for ($i=0; $i -lt $secTail.Count; $i++)  { $out.Add($secTail[$i]) }
        }

        $dir = Split-Path $OutPath -Parent
        if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllLines($OutPath, $out.ToArray(), $utf8)

        $r.Ok = $true; $r.Lines = $out.Count; $r.Merged = $sec.Count - 1
    } catch {
        $r.Error = $_.Exception.Message
    }
    return $r
}

Export-ModuleMember -Function *
