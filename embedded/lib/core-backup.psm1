#Requires -Version 5.1
<#
    core-backup.psm1
    备份枚举、大小统计、pinned 保护、清理计划与执行。
    安全约束：只处理名字匹配 yyyyMMdd-HHmmss 的目录，pinned 一律跳过。
#>

Import-Module (Join-Path $PSScriptRoot "core-common.psm1") -Force -DisableNameChecking

function Get-WBPinnedList {
    param($Config = $null)
    if (-not $Config) { $Config = Get-WBConfig }
    $out = @()
    if (Test-Path $Config.PinnedFile) {
        foreach ($line in (Get-Content $Config.PinnedFile -ErrorAction SilentlyContinue)) {
            $n = $line.Trim()
            if ($n -and -not $n.StartsWith("#")) { $out += $n }
        }
    }
    return $out
}

function Test-WBBackupName {
    param([string]$Name)
    return ($Name -match '^\d{8}-\d{6}')
}

function Get-WBBackups {
    <# 枚举一个备份根目录下的快照目录，返回名称/时间/大小/文件数/是否 pinned #>
    param(
        [Parameter(Mandatory=$true)][string]$Dir,
        [string]$Label = "",
        $Config = $null
    )
    if (-not $Config) { $Config = Get-WBConfig }
    if (-not (Test-Path $Dir)) { return @() }
    $pinned = Get-WBPinnedList -Config $Config
    $out = New-Object System.Collections.ArrayList
    foreach ($d in (Get-ChildItem $Dir -Directory -Force -ErrorAction SilentlyContinue)) {
        if (-not (Test-WBBackupName $d.Name)) { continue }
        $files = @(Get-ChildItem $d.FullName -Recurse -File -Force -ErrorAction SilentlyContinue)
        $size = ($files | Measure-Object Length -Sum).Sum
        if ($null -eq $size) { $size = 0 }
        [void]$out.Add([pscustomobject]@{
            Name     = $d.Name
            Label    = $Label
            Path     = $d.FullName
            Time     = $d.LastWriteTime
            Size     = [double]$size
            SizeText = Format-WBSize $size
            Files    = $files.Count
            Pinned   = ($pinned -contains $d.Name)
        })
    }
    return @($out | Sort-Object Name -Descending)
}

function Get-WBAllBackups {
    param($Config = $null)
    if (-not $Config) { $Config = Get-WBConfig }
    $local = Get-WBBackups -Dir $Config.LocalBackupDir -Label "本机" -Config $Config
    $cloud = Get-WBBackups -Dir $Config.CloudBackupDir -Label "云端" -Config $Config
    return @($local) + @($cloud)
}

function Get-WBCleanupPlan {
    <# 按保留份数计算待清理项（不执行删除） #>
    param($Config = $null)
    if (-not $Config) { $Config = Get-WBConfig }
    $plan = New-Object System.Collections.ArrayList
    foreach ($pair in @(
            @{ Dir=$Config.LocalBackupDir; Label="本机"; Keep=$Config.KeepLocal },
            @{ Dir=$Config.CloudBackupDir; Label="云端"; Keep=$Config.KeepCloud })) {
        $items = @(Get-WBBackups -Dir $pair.Dir -Label $pair.Label -Config $Config)
        $removable = @($items | Where-Object { -not $_.Pinned })
        if ($removable.Count -le $pair.Keep) { continue }
        $toDelete = @($removable | Select-Object -Skip $pair.Keep)
        $bytes = ($toDelete | Measure-Object Size -Sum).Sum
        if ($null -eq $bytes) { $bytes = 0 }
        [void]$plan.Add([pscustomobject]@{
            Dir      = $pair.Dir
            Label    = $pair.Label
            Keep     = $pair.Keep
            Total    = $items.Count
            Delete   = $toDelete.Count
            FreeBytes= [double]$bytes
            FreeText = Format-WBSize $bytes
            Items    = $toDelete
        })
    }
    return @($plan)
}

function Remove-WBBackups {
    <# 执行清理；只删计划内的目录，pinned 双重跳过 #>
    param(
        [Parameter(Mandatory=$true)]$Plan,
        $Config = $null,
        [scriptblock]$Log = $null
    )
    if (-not $Config) { $Config = Get-WBConfig }
    $pinned = Get-WBPinnedList -Config $Config
    $removed = 0; $freed = 0; $failed = 0
    foreach ($group in $Plan) {
        foreach ($item in $group.Items) {
            if ($pinned -contains $item.Name) { if ($Log) { & $Log ("跳过 pinned: {0}" -f $item.Name) }; continue }
            if (-not (Test-WBBackupName $item.Name)) { continue }
            try {
                Remove-Item -LiteralPath $item.Path -Recurse -Force -ErrorAction Stop
                $removed++; $freed += $item.Size
                if ($Log) { & $Log ("已删除 {0}\{1}（{2}）" -f $group.Label, $item.Name, $item.SizeText) }
            } catch {
                $failed++
                if ($Log) { & $Log ("删除失败 {0}: {1}" -f $item.Name, $_.Exception.Message) }
            }
        }
    }
    return [pscustomobject]@{ Removed=$removed; FreedBytes=[double]$freed; FreedText=(Format-WBSize $freed); Failed=$failed }
}

function Save-WBConfigValue {
    <# 修改 config.json 中的单个值（供设置页使用） #>
    param([string]$Key, $Value)
    $cfg = Get-WBConfig
    $path = Join-Path $cfg.SyncDir "config.json"
    $obj = $null
    if (Test-Path $path) { try { $obj = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } }
    if (-not $obj) { $obj = [pscustomobject]@{} }
    if ($obj.PSObject.Properties[$Key]) { $obj.$Key = $Value }
    else { $obj | Add-Member -NotePropertyName $Key -NotePropertyValue $Value -Force }
    $obj | ConvertTo-Json -Depth 6 | Set-Content $path -Encoding UTF8 -Force
}

Export-ModuleMember -Function *
