#Requires -Version 5.1
<#
    core-doc.psm1
    从 GitHub 仓库 doc/ 目录读取客户端文档，带缓存与镜像回退。
    失败时使用本地缓存，再失败时使用安装包内嵌 help.json。
#>

Import-Module (Join-Path $PSScriptRoot "core-common.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot "core-update.psm1") -Force -DisableNameChecking

function Get-WBDocHash([string]$Text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        return [System.BitConverter]::ToString($sha.ComputeHash($bytes)).Replace("-", "")
    } finally { $sha.Dispose() }
}

function Get-WBDoc {
    param([string]$Name = "help")

    $cfg = Get-WBConfig
    $cacheDir = Join-Path $cfg.SyncDir "doc-cache"
    if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null }
    $cache = Join-Path $cacheDir ($Name + ".json")
    $raw = "https://raw.githubusercontent.com/zh8416/workbuddy-sync-center/main/doc/" + $Name + ".json"
    $sources = @(Get-WBUpdateSourceList -CustomMirror ([string]$cfg.UpdateCustomMirror))
    Add-Type -AssemblyName System.Net.Http -ErrorAction SilentlyContinue

    foreach ($s in $sources) {
        $url = if ($s.Prefix) { $s.Prefix + $raw } else { $raw }
        try {
            $client = New-Object System.Net.Http.HttpClient
            $client.Timeout = [TimeSpan]::FromSeconds(8)
            $client.DefaultRequestHeaders.UserAgent.ParseAdd("WB-Sync-Center-Doc")
            $text = $client.GetStringAsync($url).GetAwaiter().GetResult()
            if (-not $text) { continue }
            $obj = $text | ConvertFrom-Json
            if (-not $obj -or @($obj.sections).Count -eq 0) { continue }

            $hash = Get-WBDocHash $text
            $updated = $true
            if (Test-Path $cache) {
                $old = [System.IO.File]::ReadAllText($cache, [System.Text.Encoding]::UTF8)
                if ((Get-WBDocHash $old) -eq $hash) { $updated = $false }
            }
            if ($updated) {
                [System.IO.File]::WriteAllText($cache, $text, (New-Object System.Text.UTF8Encoding($false)))
            }
            return [pscustomobject]@{
                Ok = $true
                Sections = @($obj.sections)
                Title = if ($obj.title) { [string]$obj.title } else { "Usage" }
                Subtitle = if ($obj.subtitle) { [string]$obj.subtitle } else { "" }
                Updated = $updated
                Source = [string]$s.Name
                FromCache = $false
                FetchedAt = (Get-Date).ToString("o")
            }
        } catch { continue }
    }

    if (Test-Path $cache) {
        try {
            $obj = [System.IO.File]::ReadAllText($cache, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            return [pscustomobject]@{
                Ok = $true
                Sections = @($obj.sections)
                Title = if ($obj.title) { [string]$obj.title } else { "Usage" }
                Subtitle = if ($obj.subtitle) { [string]$obj.subtitle } else { "" }
                Updated = $false
                Source = "local cache"
                FromCache = $true
                FetchedAt = (Get-Item $cache).LastWriteTime.ToString("o")
            }
        } catch { }
    }

    $embedded = $env:WB_EMBEDDED_DIR
    if (-not $embedded) { $embedded = Split-Path $PSScriptRoot -Parent }
    $fallback = Join-Path $embedded ($Name + ".json")
    if (Test-Path $fallback) {
        try {
            $obj = Get-Content $fallback -Raw -Encoding UTF8 | ConvertFrom-Json
            return [pscustomobject]@{
                Ok = $true
                Sections = @($obj.sections)
                Title = if ($obj.title) { [string]$obj.title } else { "Usage" }
                Subtitle = if ($obj.subtitle) { [string]$obj.subtitle } else { "" }
                Updated = $false
                Source = "embedded fallback"
                FromCache = $true
                FetchedAt = ""
            }
        } catch { }
    }

    return [pscustomobject]@{ Ok=$false; Error="document unavailable"; Sections=@() }
}

Export-ModuleMember -Function *
