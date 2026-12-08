#Requires -Version 5.1
<#
    core-update.psm1
    自动更新核心：GitHub 官方源 + 可选 GitHub 加速镜像。
    不再使用 OneDrive Releases 作为备用更新源。

    版本约定：1.0.0+yyyyMMdd.HHmm
    比较时不走 semver（build metadata 不参与比较），而是把 yyyyMMdd.HHmm
    去掉点当整数比较，定长时间戳，数值大小 == 新旧。

    设计要点：
      - 元数据（Latest Release）优先从官方 API 读；失败时依次尝试支持 API 的镜像。
      - 安装包下载优先走用户选择的镜像前缀；失败时自动尝试官方与其它镜像。
      - 检查更新时可并行探测所有源的 raw 文件延迟，仿 OpenClash 展示。
      - 只写临时目录与用户 APPDATA，不改动云端同步目录。
#>

Import-Module (Join-Path $PSScriptRoot "core-common.psm1") -Force -DisableNameChecking

$script:GitHubRepo = "zh8416/workbuddy-sync-center"
$script:ReleaseApi = "https://api.github.com/repos/$script:GitHubRepo/releases/latest"
$script:RawProbe   = "https://raw.githubusercontent.com/$script:GitHubRepo/main/README.md"
$script:ProbeTimeoutMs = 3500
$script:ProbeCacheMinutes = 10

# 从任意文本里提取 yyyyMMdd.HHmm，返回可比较整数；找不到返回 0
function Get-WBStampFromText([string]$text) {
    if (-not $text) { return [long]0 }
    $m = [regex]::Match($text, '(\d{8})\.(\d{4})')
    if (-not $m.Success) { return [long]0 }
    $digits = $m.Groups[1].Value + $m.Groups[2].Value
    try { return [long]::Parse($digits) } catch { return [long]0 }
}

# 把 202612081000 格式化成 2026-12-08 10:00
function Format-WBStamp([long]$stamp) {
    if ($stamp -le 0) { return "" }
    $s = $stamp.ToString().PadLeft(12, '0')
    try {
        $d = [datetime]::ParseExact($s, 'yyyyMMddHHmm', [System.Globalization.CultureInfo]::InvariantCulture)
        return $d.ToString('yyyy-MM-dd HH:mm')
    } catch { return $s }
}

function New-WBUpdateSource {
    param(
        [Parameter(Mandatory=$true)][string]$Id,
        [Parameter(Mandatory=$true)][string]$Name,
        [string]$Prefix = "",
        [bool]$ApiCapable = $false,
        [bool]$Builtin = $true
    )
    if ($Prefix -and -not $Prefix.EndsWith('/')) { $Prefix += '/' }
    $apiUrl = ""
    if ($ApiCapable) { $apiUrl = $Prefix + $script:ReleaseApi }
    $rawUrl = if ($Prefix) { $Prefix + $script:RawProbe } else { $script:RawProbe }
    [pscustomobject]@{
        Id         = $Id
        Name       = $Name
        Prefix     = $Prefix
        ApiUrl     = $apiUrl
        RawUrl     = $rawUrl
        ApiCapable = [bool]$ApiCapable
        Builtin    = [bool]$Builtin
    }
}

<#
    内置源来自常见 GitHub 加速列表，并筛掉只代理 raw 文件、不能代理
    Releases 安装包的 jsDelivr 类 CDN。ApiCapable 表示实测可代理 api.github.com。
#>
function Get-WBUpdateSourceList {
    param([string]$CustomMirror = "")

    $sources = @(
        (New-WBUpdateSource -Id "github"           -Name "GitHub 官方"        -Prefix ""                                 -ApiCapable $true)
        (New-WBUpdateSource -Id "gh-proxy"         -Name "gh-proxy.com"       -Prefix "https://gh-proxy.com/"            -ApiCapable $false)
        (New-WBUpdateSource -Id "chenc"            -Name "github.chenc.dev"   -Prefix "https://github.chenc.dev/"        -ApiCapable $false)
        (New-WBUpdateSource -Id "acmsz"            -Name "gh.acmsz.top"       -Prefix "https://gh.acmsz.top/"            -ApiCapable $false)
        (New-WBUpdateSource -Id "yylx"             -Name "git.yylx.win"       -Prefix "https://git.yylx.win/"            -ApiCapable $true)
        (New-WBUpdateSource -Id "sixyin"           -Name "gh.sixyin.com"      -Prefix "https://gh.sixyin.com/"           -ApiCapable $true)
        (New-WBUpdateSource -Id "felicity"         -Name "ghproxy.felicity"   -Prefix "https://ghproxy.felicity.land/"   -ApiCapable $false)
        (New-WBUpdateSource -Id "akaere"           -Name "cdn.akaere.online"  -Prefix "https://cdn.akaere.online/"       -ApiCapable $true)
        (New-WBUpdateSource -Id "ghm"              -Name "ghm.078465.xyz"     -Prefix "https://ghm.078465.xyz/"          -ApiCapable $false)
        (New-WBUpdateSource -Id "tbap"             -Name "github.tbap.top"    -Prefix "https://github.tbap.top/"         -ApiCapable $false)
        (New-WBUpdateSource -Id "jjj"              -Name "gh.jjj.gv.uy"       -Prefix "https://gh.jjj.gv.uy/"            -ApiCapable $true)
    )

    if ($CustomMirror) {
        $prefix = [string]$CustomMirror
        $prefix = $prefix.Trim()
        if ($prefix -and -not ($prefix -match '^https?://')) { $prefix = "https://" + $prefix }
        if ($prefix -and -not $prefix.EndsWith('/')) { $prefix += '/' }
        $sources += (New-WBUpdateSource -Id "custom" -Name "自定义镜像" -Prefix $prefix -ApiCapable $true -Builtin $false)
    }
    return $sources
}

function Get-WBUserDataBase {
    $base = $env:WB_USER_DATA_DIR
    if (-not $base) { $base = Join-Path $env:APPDATA "com.wbsync.center" }
    if (-not (Test-Path $base)) { New-Item -ItemType Directory -Path $base -Force | Out-Null }
    return $base
}

function Get-WBProbeCacheFilePath { return Join-Path (Get-WBUserDataBase) "update-probe-cache.json" }
function Get-WBUpdateCacheFilePath { return Join-Path (Get-WBUserDataBase) "update-cache.json" }

function Save-WBProbeCache {
    param([array]$Results)
    try {
        $obj = [pscustomobject]@{ CheckedAt = ([datetime]::Now.ToString('o')); Results = @($Results) }
        $obj | ConvertTo-Json -Compress -Depth 10 | Set-Content -Path (Get-WBProbeCacheFilePath) -Encoding UTF8
    } catch { }
}

function Get-WBProbeCache {
    try {
        $p = Get-WBProbeCacheFilePath
        if (-not (Test-Path $p)) { return @() }
        $c = Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json
        $age = ((Get-Date) - ([datetime]$c.CheckedAt)).TotalMinutes
        if ($age -ge 0 -and $age -lt $script:ProbeCacheMinutes) { return @($c.Results) }
    } catch { }
    return @()
}

# 并行探测所有源：取仓库 README.md 的第 0 字节，仿 OpenClash 的延迟列表。
function Test-WBUpdateSources {
    param([array]$Sources, [int]$TimeoutMs = 3500)

    Add-Type -AssemblyName System.Net.Http -ErrorAction SilentlyContinue
    $results = @()
    $probes  = @()

    foreach ($s in @($Sources)) {
        $client = $null
        try {
            $client = New-Object System.Net.Http.HttpClient
            $client.Timeout = [TimeSpan]::FromMilliseconds($TimeoutMs)
            $client.DefaultRequestHeaders.UserAgent.ParseAdd("WB-Sync-Center-Updater")
            $request = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, $s.RawUrl)
            $request.Headers.Range = [System.Net.Http.Headers.RangeHeaderValue]::new(0, 0)
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $task = $client.SendAsync($request, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead)
            $probes += [pscustomobject]@{ Source=$s; Client=$client; Task=$task; Stopwatch=$sw }
        } catch {
            if ($client) { $client.Dispose() }
            $results += [pscustomobject]@{
                Id=$s.Id; Name=$s.Name; Prefix=$s.Prefix; RawUrl=$s.RawUrl
                Ok=$false; LatencyMs=0; Status=0; Error=$_.Exception.Message
                ApiCapable=[bool]$s.ApiCapable; Builtin=[bool]$s.Builtin
            }
        }
    }

    $deadline = (Get-Date).AddMilliseconds($TimeoutMs + 1500)
    foreach ($p in $probes) {
        $remaining = [int](($deadline - (Get-Date)).TotalMilliseconds)
        if ($remaining -lt 100) { $remaining = 100 }
        try { $p.Task.Wait($remaining) | Out-Null } catch { }
        $p.Stopwatch.Stop()
        $ok = $false; $status = 0; $err = ""
        try {
            if ($p.Task.IsCompleted -and -not $p.Task.IsFaulted -and -not $p.Task.IsCanceled) {
                $resp = $p.Task.Result
                $status = [int]$resp.StatusCode
                $ok = ($status -ge 200 -and $status -lt 400)
                if (-not $ok) { $err = "HTTP $status" }
                $resp.Dispose()
            } else {
                $err = "超时或连接失败"
            }
        } catch {
            $err = $_.Exception.Message
            if ($err.Length -gt 120) { $err = $err.Substring(0, 120) }
        }
        $results += [pscustomobject]@{
            Id=$p.Source.Id; Name=$p.Source.Name; Prefix=$p.Source.Prefix; RawUrl=$p.Source.RawUrl
            Ok=[bool]$ok; LatencyMs=[long]$p.Stopwatch.ElapsedMilliseconds; Status=$status; Error=$err
            ApiCapable=[bool]$p.Source.ApiCapable; Builtin=[bool]$p.Source.Builtin
        }
        try { $p.Client.Dispose() } catch { }
    }
    return $results
}

# 从 Latest Release JSON 里挑出 x64 NSIS setup 包
function Select-WBSetupAsset($assets) {
    foreach ($a in @($assets)) {
        $n = [string]$a.name
        if ($n -match 'setup\.exe$' -and $n -match 'x64' -and (Get-WBStampFromText $n) -gt 0) { return $a }
    }
    foreach ($a in @($assets)) {
        $n = [string]$a.name
        if ($n -match 'setup\.exe$' -and (Get-WBStampFromText $n) -gt 0) { return $a }
    }
    return $null
}

function Get-WBReleaseFromApi([string]$ApiUrl) {
    if (-not $ApiUrl) { return $null }
    $orig = [System.Net.ServicePointManager]::SecurityProtocol
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
        $headers = @{ 'User-Agent'='WB-Sync-Center-Updater'; 'Accept'='application/vnd.github+json' }
        return Invoke-RestMethod -Uri $ApiUrl -Headers $headers -TimeoutSec 8
    } catch {
        return $null
    } finally {
        if ([System.Net.ServicePointManager]::SecurityProtocol -ne $orig) {
            [System.Net.ServicePointManager]::SecurityProtocol = $orig
        }
    }
}

function Get-WBSourceById([array]$Sources, [string]$Id) {
    foreach ($s in @($Sources)) { if ($s.Id -eq $Id) { return $s } }
    return $null
}

# 对外：检查更新。LocalVersion 形如 1.0.0+20261208.1000
function Get-WBUpdateCheck {
    param(
        [string]$LocalVersion = "",
        [switch]$NoCache,
        [string]$Source = "",
        [switch]$ProbeAll
    )

    $localStamp = Get-WBStampFromText $LocalVersion
    $cfg = Get-WBConfig
    $sourceId = if ($Source) { $Source } else { [string]$cfg.UpdateSource }
    if (-not $sourceId) { $sourceId = "auto" }
    $customMirror = [string]$cfg.UpdateCustomMirror
    $sources = @(Get-WBUpdateSourceList -CustomMirror $customMirror)

    # 延迟探测：显式检查时全量探测并缓存；启动静默检查只复用缓存。
    $probes = @()
    if ($ProbeAll) {
        $probes = @(Test-WBUpdateSources -Sources $sources -TimeoutMs $script:ProbeTimeoutMs)
        if ($probes.Count) {
            Save-WBProbeCache $probes
            $probeCheckedAt = ([datetime]::Now.ToString('o'))
        }
    } else {
        $probes = @(Get-WBProbeCache)
    }
    $probeCheckedAt = ""
    if ($probes.Count) {
        $pc = Get-WBProbeCache
        if ($pc.Count) { $probeCheckedAt = [string]$pc[0].CheckedAt }
    }

    # 缓存绑定本地版本、所选源、自定义镜像，避免切换源后拿旧结果。
    $cacheFile = Get-WBUpdateCacheFilePath
    if (-not $NoCache -and (Test-Path $cacheFile)) {
        try {
            $c = Get-Content $cacheFile -Raw -Encoding UTF8 | ConvertFrom-Json
            $age = ((Get-Date) - ([datetime]$c.CheckedAt)).TotalMinutes
            if ($age -ge 0 -and $age -lt 10 -and $c.LocalVersion -eq $LocalVersion -and
                $c.Source -eq $sourceId -and $c.CustomMirror -eq $customMirror -and $c.Result) {
                $cached = $c.Result
                return [pscustomobject]@{
                    Ok=$cached.Ok; LocalVersion=$cached.LocalVersion; LocalStamp=$localStamp
                    LocalStampText=$cached.LocalStampText; HasUpdate=$cached.HasUpdate
                    RemoteVersion=$cached.RemoteVersion; RemoteStamp=[long]$cached.RemoteStamp
                    RemoteStampText=$cached.RemoteStampText; RemoteTime=$cached.RemoteTime
                    Source=$cached.Source; SourceName=$cached.SourceName
                    AutoSelected=[bool]$cached.AutoSelected
                    DownloadUrl=$cached.DownloadUrl; DownloadUrls=@($cached.DownloadUrls)
                    Size=[long]$cached.Size; Notes=$cached.Notes; Error=$cached.Error
                    GitHubError=$cached.GitHubError; CheckedAt=$cached.CheckedAt
                    Sources=@($probes); ProbeCheckedAt=$probeCheckedAt
                }
            }
        } catch { }
    }

    $r = [pscustomobject]@{
        Ok=$true; LocalVersion=$LocalVersion; LocalStamp=$localStamp
        LocalStampText=$(Format-WBStamp $localStamp); HasUpdate=$false
        RemoteVersion=""; RemoteStamp=$localStamp; RemoteStampText=""; RemoteTime=""
        Source=$sourceId; SourceName=""; AutoSelected=$false
        DownloadUrl=""; DownloadUrls=@(); Size=0; Notes=""; Error=""; GitHubError=""
        CheckedAt=([datetime]::Now.ToString('o')); Sources=@($probes); ProbeCheckedAt=$probeCheckedAt
    }

    # 选源：auto 按探测延迟排序；指定源优先，失败再回退其它源。
    $chosen = $null
    $autoSelected = $false
    if ($sourceId -eq "auto") {
        $okIds = @($probes | Where-Object { $_.Ok } | Sort-Object LatencyMs | ForEach-Object { $_.Id })
        foreach ($id in $okIds) {
            $candidate = Get-WBSourceById $sources $id
            if ($candidate) { $chosen = $candidate; $autoSelected = $true; break }
        }
        if (-not $chosen) { $chosen = Get-WBSourceById $sources "github" }
    } else {
        $chosen = Get-WBSourceById $sources $sourceId
        if (-not $chosen) { $chosen = Get-WBSourceById $sources "github" }
    }
    if (-not $chosen) { $chosen = $sources[0] }
    $r.Source = $chosen.Id
    $r.SourceName = $chosen.Name
    $r.AutoSelected = [bool]$autoSelected

    # 元数据：先试所选源（若支持 API），再试官方与其它支持 API 的镜像。
    $apiUrls = @()
    if ($chosen.ApiCapable -and $chosen.ApiUrl) { $apiUrls += $chosen.ApiUrl }
    foreach ($s in @($sources)) {
        if ($s.ApiCapable -and $s.ApiUrl -and ($apiUrls -notcontains $s.ApiUrl)) { $apiUrls += $s.ApiUrl }
    }
    $release = $null
    foreach ($apiUrl in $apiUrls) {
        $release = Get-WBReleaseFromApi $apiUrl
        if ($release) { break }
    }
    if (-not $release) {
        $r.Ok = $false
        $r.Error = "检查失败：GitHub 官方与所有可用镜像均无法读取 Latest Release"
        $r.GitHubError = $r.Error
        return $r
    }

    $asset = Select-WBSetupAsset $release.assets
    if (-not $asset) { $r.Ok = $false; $r.Error = "Latest Release 里没有 x64 setup.exe"; return $r }

    $stampText = [string]$asset.name
    $stamp = Get-WBStampFromText $stampText
    if ($stamp -le 0) { $stamp = Get-WBStampFromText ([string]$release.name); $stampText = [string]$release.name }
    if ($stamp -le 0) { $r.Ok = $false; $r.Error = "无法从 Release 解析时间戳版本"; return $r }

    $assetUrl = [string]$asset.browser_download_url
    $downloadUrls = @()
    # 用户所选源优先，其次官方，再其它镜像；全部指向同一个 Release 资产。
    if ($chosen.Prefix) { $downloadUrls += ($chosen.Prefix + $assetUrl) }
    $downloadUrls += $assetUrl
    foreach ($s in @($sources)) {
        if ($s.Id -ne $chosen.Id -and $s.Prefix -and -not ($downloadUrls -contains ($s.Prefix + $assetUrl))) {
            $downloadUrls += ($s.Prefix + $assetUrl)
        }
    }

    $r.RemoteVersion = [string]$release.tag_name
    $r.RemoteStamp = $stamp
    $r.RemoteStampText = $stampText
    $r.RemoteTime = [string]$release.published_at
    $r.DownloadUrl = $downloadUrls[0]
    $r.DownloadUrls = @($downloadUrls)
    $r.Size = [long]$asset.size
    $r.Notes = [string]$release.body
    $r.HasUpdate = ($stamp -gt $localStamp)

    # 只缓存成功结果（失败要下次重试，避免一次网络故障被缓存 10 分钟）
    try {
        $cache = [pscustomobject]@{
            LocalVersion=$LocalVersion; Source=$sourceId; CustomMirror=$customMirror
            CheckedAt=$r.CheckedAt; Result=$r
        }
        $cache | ConvertTo-Json -Compress -Depth 10 | Set-Content -Path $cacheFile -Encoding UTF8
    } catch { }
    return $r
}

# 下载安装包到临时目录；多个候选地址依次尝试，返回本地文件路径。
function Save-WBUpdatePackage {
    param(
        [string]$DownloadUrl = "",
        [string[]]$DownloadUrls = @(),
        [long]$ExpectedSize = 0,
        # 可选进度回调：param($bytesRead, $totalBytes, $label)，由 bridge 转成 @@PROGRESS@@ 事件。
        [scriptblock]$EmitProgress = $null
    )

    function Format-WBMB([double]$bytes) {
        if ($bytes -le 0) { return "0 MB" }
        return ("{0:N1} MB" -f ($bytes / 1MB))
    }

    $tmp = Join-Path $env:TEMP "wb-update"
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $urls = @()
    foreach ($u in @($DownloadUrls)) { if ($u -and $u -notmatch '^\s*$') { $urls += $u } }
    if ($DownloadUrl -and $DownloadUrl -notmatch '^\s*$' -and ($urls -notcontains $DownloadUrl)) { $urls += $DownloadUrl }
    if (-not $urls.Count) { throw "没有可用的下载地址" }

    $lastError = ""
    foreach ($url in $urls) {
        $name = [System.IO.Path]::GetFileName(($url -replace '\?.*$',''))
        if (-not $name -or $name -notmatch '\.exe$') { $name = "wb-update-setup.exe" }
        $dest = Join-Path $tmp $name
        try {
            if (Test-Path $dest) { Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue }
            if ($EmitProgress) { & $EmitProgress 0 0 "正在连接镜像…" }
            # Windows PowerShell 5.1 不会自动加载 System.Net.Http，必须显式加载。
            Add-Type -AssemblyName System.Net.Http -ErrorAction SilentlyContinue

            # 流式下载：老版本 Invoke-WebRequest -OutFile 无法回传进度，
            # 这里用 HttpClient + ResponseHeadersRead 边读边写，并节流上报字节数。
            $client = New-Object System.Net.Http.HttpClient
            $client.Timeout = [TimeSpan]::FromSeconds(300)
            try {
                $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, ([Uri]$url))
                $req.Headers.UserAgent.ParseAdd("WB-Sync-Center-Updater")
                $resp = $client.SendAsync($req, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
                try {
                    if (-not $resp.IsSuccessStatusCode) { throw ("HTTP " + [int]$resp.StatusCode) }
                    $total = [long]0
                    if ($resp.Content.Headers.ContentLength.HasValue) {
                        $total = [long]$resp.Content.Headers.ContentLength.Value
                    }
                    if ($total -le 0) { $total = [long]$ExpectedSize }
                    $stream = $resp.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
                    $fs = [System.IO.File]::Create($dest)
                    try {
                        $buf = New-Object 'System.Byte[]' 262144
                        $readTotal = [long]0
                        $lastEmit = [DateTime]::MinValue
                        while (($n = $stream.Read($buf, 0, $buf.Length)) -gt 0) {
                            $fs.Write($buf, 0, $n)
                            $readTotal += $n
                            $now = Get-Date
                            if ($EmitProgress -and ($now - $lastEmit).TotalMilliseconds -ge 200) {
                                $lastEmit = $now
                                $label = if ($total -gt 0) {
                                    (Format-WBMB $readTotal) + " / " + (Format-WBMB $total)
                                } else {
                                    Format-WBMB $readTotal
                                }
                                & $EmitProgress ([int]$readTotal) ([int]$total) $label
                            }
                        }
                        if ($EmitProgress) {
                            & $EmitProgress ([int]$readTotal) ([int]$total) ((Format-WBMB $readTotal) + " 下载完成")
                        }
                    } finally {
                        if ($fs) { $fs.Dispose() }
                        if ($stream) { $stream.Dispose() }
                    }
                } finally {
                    if ($resp) { $resp.Dispose() }
                }
            } finally {
                if ($client) { $client.Dispose() }
            }

            if (-not (Test-Path $dest)) { throw "下载后文件不存在: $dest" }
            $len = (Get-Item $dest).Length
            if ($ExpectedSize -gt 0 -and $len -ne $ExpectedSize) {
                throw "文件大小不符：期望 $ExpectedSize，实际 $len"
            }
            return $dest
        } catch {
            if ($EmitProgress) { & $EmitProgress 0 0 "切换镜像重试…" }
            $lastError = "下载失败 [$url]: " + $_.Exception.Message
        }
    }
    throw $lastError
}

<#
    生成延迟更新器脚本并启动它。
    更新器是独立 powershell 进程（-WindowStyle Hidden），不随客户端退出而终止。
    流程：等客户端主进程退出（最多 60 秒）→ 静默运行 NSIS /S → 重启客户端。
#>
function Start-WBUpdateApply {
    param(
        [Parameter(Mandatory=$true)][string]$PackagePath,
        [string]$ExePath = ""
    )

    if (-not (Test-Path $PackagePath)) { throw "安装包不存在: $PackagePath" }

    $tmp = Join-Path $env:TEMP "wb-update"
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $ps1 = Join-Path $tmp "wb-apply.ps1"
    $log = Join-Path $tmp "wb-apply.log"

    $procName = "sync-center"
    if ($ExePath) {
        $leaf = [System.IO.Path]::GetFileNameWithoutExtension($ExePath)
        if ($leaf) { $procName = $leaf }
    }

    function Q([string]$s) { return "'" + ($s -replace "'", "''") + "'" }

    # 更新器脚本里的字面量一律用 ASCII：PowerShell 5.1 读取无 BOM 的 .ps1 时按 ANSI 解码，
    # 中文会变乱码，甚至吞掉引号导致脚本语法错误（曾导致更新静默失败）。
    $lines = @(
        '$ErrorActionPreference = "Stop"'
        '$log = ' + (Q $log)
        'function L($m){ try { Add-Content -Path $log -Value ((Get-Date -Format "HH:mm:ss")+" "+$m) -Encoding UTF8 } catch {} }'
        'L "updater started"'
        '$proc = ' + (Q $procName)
        'L ("waiting for client exit: " + $proc)'
        '$waited = 0'
        'while ($waited -lt 60) {'
        '  $p = @(Get-CimInstance Win32_Process | Where-Object { $_.Name -eq ($proc + ".exe") -and $_.CommandLine -notlike "*--monitor*" -and $_.CommandLine -notlike "*--toast*" -and $_.CommandLine -notlike "*--once*" })'
        '  if ($p.Count -eq 0) { break }'
        '  Start-Sleep -Seconds 1; $waited++'
        '}'
        'L ("main client processes: " + $p.Count)'
        'L ("wait finished, seconds=" + $waited)'
        'if ($waited -ge 60) { L "timeout: client still running, abort install"; exit 1 }'
        '$pkg = ' + (Q $PackagePath)
        'L ("silent install: " + $pkg)'
        'try {'
        '  $p = Start-Process -FilePath $pkg -ArgumentList "/S" -Wait -PassThru'
        '  $code = $p.ExitCode'
        '  L ("install exit code: " + $code)'
        '  if ($code -ne 0) {'
        '    Start-Sleep -Seconds 2'
        '    L "install failed, retry once"'
        '    $p = Start-Process -FilePath $pkg -ArgumentList "/S" -Wait -PassThru'
        '    $code = $p.ExitCode'
        '    L ("retry exit code: " + $code)'
        '  }'
        '  if ($code -ne 0) { L ("install failed finally, code=" + $code); exit 1 }'
        '} catch { L ("install failed: " + $_.Exception.Message); exit 1 }'
    )
    if ($ExePath) {
        $lines += @(
            '$exe = ' + (Q $ExePath)
            'if (Test-Path $exe) { L ("restart client: " + $exe); Start-Process -FilePath $exe } else { L "client path missing, skip restart" }'
        )
    } else {
        $lines += 'L "no client path provided, restart manually"'
    }
    $lines += 'L "updater done"'
    $taskName = "WBUpdateApply_" + (Get-Date -Format "yyyyMMddHHmmss")
    $lines += '$taskName = ' + (Q $taskName)
    $lines += 'try { & schtasks.exe /Delete /TN $taskName /F | Out-Null } catch {}'

    # 即使路径里含中文也要保证 PowerShell 5.1 正确解码：写 UTF-8 BOM。
    [System.IO.File]::WriteAllLines($ps1, $lines, (New-Object System.Text.UTF8Encoding($true)))

    # 由任务计划程序在用户交互会话中启动更新器（/IT）：
    # 直接 Start-Process 隐藏窗口时 NSIS /S 会返回退出码 5，任务计划有正常窗口站。
    $action = 'powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $ps1 + '"'
    & schtasks.exe /Create /TN $taskName /TR $action /SC ONCE /ST "00:00" /IT /F | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "创建更新任务失败: $LASTEXITCODE" }
    & schtasks.exe /Run /TN $taskName | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "启动更新任务失败: $LASTEXITCODE" }

    return [pscustomobject]@{
        Started=$true; ApplyScript=$ps1; LogPath=$log; PackagePath=$PackagePath
        ProcessName=$procName; WillRestart=[bool]$ExePath
    }
}

Export-ModuleMember -Function Get-WBUpdateCheck, Save-WBUpdatePackage, Start-WBUpdateApply, Get-WBUpdateSourceList, Test-WBUpdateSources, Get-WBStampFromText, Format-WBStamp
