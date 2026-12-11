#Requires -Version 5.1
<#
    core-db.psm1
    SQLite 访问（winsqlite3.dll，系统自带，零依赖）与数据库并集合并。
    这是解决"PULL 用云端 DB 覆盖本地、丢掉本机独有 session 行"的关键模块。
#>

if (-not ("WbSqlite" -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class WbSqlite
{
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int ExecCallback(IntPtr userData, int nCols, IntPtr colTexts, IntPtr colNames);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_open_v2(byte[] filename, out IntPtr db, int flags, IntPtr vfs);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_busy_timeout(IntPtr db, int ms);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_exec(IntPtr db, byte[] sql, ExecCallback cb, IntPtr arg, out IntPtr err);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_close(IntPtr db);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr sqlite3_errmsg(IntPtr db);

    public class QueryResult
    {
        public string[] Columns = new string[0];
        public List<string[]> Rows = new List<string[]>();
    }

    private static byte[] Utf8z(string s)
    {
        if (s == null) s = "";
        var raw = Encoding.UTF8.GetBytes(s);
        var buf = new byte[raw.Length + 1];
        Array.Copy(raw, buf, raw.Length);
        return buf;
    }
    private static string PtrToUtf8(IntPtr p)
    {
        if (p == IntPtr.Zero) return "";
        int len = 0;
        while (Marshal.ReadByte(p, len) != 0) len++;
        var buf = new byte[len];
        Marshal.Copy(p, buf, 0, len);
        return Encoding.UTF8.GetString(buf);
    }

    public static IntPtr Open(string path, bool readOnly)
    {
        IntPtr db;
        int flags = readOnly ? 0x00000001 : 0x00000002;
        int rc = sqlite3_open_v2(Utf8z(path), out db, flags, IntPtr.Zero);
        if (rc != 0) throw new Exception("sqlite open failed rc=" + rc + " " + PtrToUtf8(sqlite3_errmsg(db)));
        sqlite3_busy_timeout(db, 8000);
        return db;
    }

    public static void Close(IntPtr db)
    {
        if (db != IntPtr.Zero) sqlite3_close(db);
    }

    public static void Exec(IntPtr db, string sql)
    {
        IntPtr err;
        int rc = sqlite3_exec(db, Utf8z(sql), null, IntPtr.Zero, out err);
        if (rc != 0)
        {
            string msg = err != IntPtr.Zero ? PtrToUtf8(err) : PtrToUtf8(sqlite3_errmsg(db));
            throw new Exception(msg);
        }
    }

    public static QueryResult Query(IntPtr db, string sql)
    {
        var res = new QueryResult();
        ExecCallback cb = delegate (IntPtr ud, int n, IntPtr texts, IntPtr names)
        {
            if (res.Columns.Length == 0)
            {
                res.Columns = new String[n];
                for (int i = 0; i < n; i++)
                {
                    IntPtr np = Marshal.ReadIntPtr(names, i * IntPtr.Size);
                    res.Columns[i] = PtrToUtf8(np);
                }
            }
            var parts = new String[n];
            for (int i = 0; i < n; i++)
            {
                IntPtr p = Marshal.ReadIntPtr(texts, i * IntPtr.Size);
                parts[i] = p == IntPtr.Zero ? null : PtrToUtf8(p);
            }
            res.Rows.Add(parts);
            return 0;
        };
        IntPtr err;
        int rc = sqlite3_exec(db, Utf8z(sql), cb, IntPtr.Zero, out err);
        if (rc != 0)
        {
            string msg = err != IntPtr.Zero ? PtrToUtf8(err) : PtrToUtf8(sqlite3_errmsg(db));
            throw new Exception(msg);
        }
        GC.KeepAlive(cb);
        return res;
    }
}
"@
}

function Invoke-WBDbQuery {
    <# 只读查询，返回 PSCustomObject 数组 #>
    param([string]$DbPath, [string]$Sql)
    if (-not (Test-Path $DbPath)) { throw "db not found: $DbPath" }
    $db = [WbSqlite]::Open($DbPath, $true)
    try {
        $r = [WbSqlite]::Query($db, $Sql)
        $out = New-Object System.Collections.ArrayList
        foreach ($row in $r.Rows) {
            $o = [ordered]@{}
            for ($i = 0; $i -lt $r.Columns.Length; $i++) { $o[$r.Columns[$i]] = $row[$i] }
            [void]$out.Add([pscustomobject]$o)
        }
        return $out.ToArray()
    } finally { [WbSqlite]::Close($db) }
}

function Invoke-WBDbExec {
    <# 写操作；调用方负责确保 WorkBuddy 已关闭 #>
    param([string]$DbPath, [string]$Sql)
    if (-not (Test-Path $DbPath)) { throw "db not found: $DbPath" }
    $db = [WbSqlite]::Open($DbPath, $false)
    try { [WbSqlite]::Exec($db, $Sql) } finally { [WbSqlite]::Close($db) }
}

function Invoke-WBDbCheckpoint {
    <#
      把 WAL 内容合并进主库（PRAGMA wal_checkpoint(TRUNCATE)）。
      仅用于 WorkBuddy 已完全关闭、且 WAL 比主库新的场景；调用方须先备份主库与 WAL。
      返回 @{ Ok; Result; Error }，Result 形如 "busy=0 log=1 checkpointed=5"。
    #>
    param([string]$DbPath)
    if (-not (Test-Path $DbPath)) { return [pscustomobject]@{ Ok=$false; Result=""; Error="db not found" } }
    try {
        $db = [WbSqlite]::Open($DbPath, $false)
        try {
            $rows = [WbSqlite]::Query($db, "PRAGMA wal_checkpoint(TRUNCATE);")
            $r = $rows.Rows[0]
            $busy = [string]$r[0]; $log = [string]$r[1]; $ck = [string]$r[2]
            $ok = ($busy -eq "0")
            return [pscustomobject]@{
                Ok=$ok; Result=("busy={0} log={1} checkpointed={2}" -f $busy,$log,$ck)
                Error=$(if($ok){""}else{"WAL checkpoint busy，仍有进程占用数据库"})
            }
        } finally { [WbSqlite]::Close($db) }
    } catch {
        return [pscustomobject]@{ Ok=$false; Result=""; Error=$_.Exception.Message }
    }
}

function Get-WBDbTableNames {
    param([string]$DbPath, [string]$Schema = "main")
    $sql = "select name from $Schema.sqlite_master where type='table' and name not like 'sqlite_%' order by name"
    return @(Invoke-WBDbQuery -DbPath $DbPath -Sql $sql | ForEach-Object { $_.name })
}

function Get-WBDbTableColumns {
    param([string]$DbPath, [string]$Table, [string]$Schema = "main")
    $sql = "pragma $Schema.table_info('$Table')"
    $rows = Invoke-WBDbQuery -DbPath $DbPath -Sql $sql
    $out = @()
    foreach ($r in $rows) {
        $out += [pscustomobject]@{ Name = $r.name; Type = $r.type; Pk = [int]$r.pk }
    }
    return $out
}

function Test-WBDbTable {
    param([string]$DbPath, [string]$Table, [string]$Schema = "main")
    $sql = "select count(*) as n from $Schema.sqlite_master where type='table' and name='$Table'"
    $r = Invoke-WBDbQuery -DbPath $DbPath -Sql $sql
    return ([int]$r[0].n -gt 0)
}

function Merge-WBDbUnion {
    <#
        把 SourceDb 中缺失的行并入 TargetDb；两边都有的行不动，仅 sessions.updated_at 取较新。
        调用前必须：WorkBuddy 已完全关闭，且两端 DB 已备份。
        返回统计对象。
    #>
    param(
        [Parameter(Mandatory=$true)][string]$TargetDb,
        [Parameter(Mandatory=$true)][string]$SourceDb,
        [scriptblock]$Log = $null
    )
    function Say($m) { if ($Log) { & $Log $m } }

    if (-not (Test-Path $TargetDb)) { throw "目标库不存在: $TargetDb" }
    if (-not (Test-Path $SourceDb)) { throw "来源库不存在: $SourceDb" }
    if ((Resolve-Path $TargetDb).Path -eq (Resolve-Path $SourceDb).Path) { throw "目标库与来源库是同一个文件" }

    $stats = [ordered]@{ Inserted = 0; Tables = @(); Error = $null }
    $esc = $SourceDb.Replace("'", "''")
    $db = [WbSqlite]::Open($TargetDb, $false)
    try {
        [WbSqlite]::Exec($db, "ATTACH DATABASE '$esc' AS src;")
        try {
            [WbSqlite]::Exec($db, "BEGIN;")
            try {
                $srcTables = @([WbSqlite]::Query($db, "select name, sql from src.sqlite_master where type='table' and name not like 'sqlite_%'").Rows)
                $tgtTables = @{}
                foreach ($row in [WbSqlite]::Query($db, "select name from main.sqlite_master where type='table'").Rows) { $tgtTables[$row[0]] = $true }

                foreach ($tr in $srcTables) {
                    $table = $tr[0]
                    $createSql = $tr[1]
                    if ([string]::IsNullOrWhiteSpace($table)) { continue }

                    $tgtCols = @()
                    if ($tgtTables.ContainsKey($table)) {
                        foreach ($r in [WbSqlite]::Query($db, "pragma main.table_info('$table')").Rows) { $tgtCols += $r[1] }
                    } else {
                        if (-not [string]::IsNullOrWhiteSpace($createSql)) {
                            [WbSqlite]::Exec($db, $createSql)
                            Say ("  创建缺失表: {0}" -f $table)
                            foreach ($r in [WbSqlite]::Query($db, "pragma main.table_info('$table')").Rows) { $tgtCols += $r[1] }
                        }
                    }
                    if ($tgtCols.Count -eq 0) { continue }

                    $srcCols = @(); $pkCols = @()
                    foreach ($r in [WbSqlite]::Query($db, "pragma src.table_info('$table')").Rows) {
                        $srcCols += $r[1]
                        if ([int]$r[5] -gt 0) { $pkCols += $r[1] }
                    }
                    $common = @($srcCols | Where-Object { $tgtCols -contains $_ })
                    if ($common.Count -eq 0) {
                        Say ("  跳过 {0}: 无共同列" -f $table)
                        continue
                    }

                    $colList = ($common | ForEach-Object { '"{0}"' -f $_ }) -join ", "
                    if ($pkCols.Count -gt 0) {
                        $on = ($pkCols | ForEach-Object { 'm."{0}" = s."{0}"' -f $_ }) -join " AND "
                        $insertSql = "INSERT INTO main.""$table"" ($colList) SELECT $colList FROM src.""$table"" s WHERE NOT EXISTS (SELECT 1 FROM main.""$table"" m WHERE $on);"
                    } else {
                        Say ("  跳过 {0}: 无主键，避免重复行" -f $table)
                        continue
                    }

                    $selCols = ($common | ForEach-Object { 's."{0}"' -f $_ }) -join ", "
                    $insertSql = "INSERT INTO main.""$table"" ($colList) SELECT $selCols FROM src.""$table"" s WHERE NOT EXISTS (SELECT 1 FROM main.""$table"" m WHERE $on);"

                    $before = [int]([WbSqlite]::Query($db, "select total_changes()").Rows[0][0])
                    [WbSqlite]::Exec($db, $insertSql)
                    $after = [int]([WbSqlite]::Query($db, "select total_changes()").Rows[0][0])
                    $added = $after - $before
                    $stats.Inserted += $added
                    $stats.Tables += [pscustomobject]@{ Table = $table; Added = $added }
                    Say ("  {0}: 补入 {1} 行" -f $table, $added)

                    # sessions: 两边都有的行，updated_at 取较新
                    if ($table -eq "sessions" -and ($common -contains "updated_at") -and ($pkCols.Count -eq 1)) {
                        $pk = $pkCols[0]
                        $upd = "UPDATE main.""sessions"" SET ""updated_at"" = (SELECT s.""updated_at"" FROM src.""sessions"" s WHERE s.""$pk"" = main.""sessions"".""$pk"") WHERE EXISTS (SELECT 1 FROM src.""sessions"" s WHERE s.""$pk"" = main.""sessions"".""$pk"" AND s.""updated_at"" > main.""sessions"".""updated_at"");"
                        [WbSqlite]::Exec($db, $upd)
                    }
                }
                [WbSqlite]::Exec($db, "COMMIT;")
            } catch {
                try { [WbSqlite]::Exec($db, "ROLLBACK;") } catch { }
                throw
            }
        } finally {
            try { [WbSqlite]::Exec($db, "DETACH DATABASE src;") } catch { }
        }
    } catch {
        $stats.Error = $_.Exception.Message
    } finally {
        [WbSqlite]::Close($db)
    }
    return [pscustomobject]$stats
}

function Get-WBDbSessionCount {
    param([string]$DbPath)
    if (-not (Test-Path $DbPath)) { return 0 }
    try {
        $r = Invoke-WBDbQuery -DbPath $DbPath -Sql "select count(*) as n from sessions"
        return [int]$r[0].n
    } catch { return 0 }
}

function Get-WBDbSessionDiff {
    <#
      对比两端 sessions 的 id 集合，返回仅本地/仅云端/更新时间不同。
      云端库位于 OneDrive 同步目录：SQLite 即使以只读方式打开 WAL 库，
      也会在同目录创建/更新 workbuddy.db-shm，导致 OneDrive 持续上传。
      因此先把云端库与 wal/shm 复制到系统临时目录做快照，再读取快照。
    #>
    param([string]$LocalDb, [string]$CloudDb)
    $l = @{}; $c = @{}
    $tmpDb = ""
    try {
        foreach ($r in Invoke-WBDbQuery -DbPath $LocalDb -Sql "select id, title, updated_at from sessions") { $l[$r.id] = $r }

        $tmpDir = Join-Path $env:TEMP ("wb-db-snapshot-" + $env:COMPUTERNAME)
        if (-not (Test-Path $tmpDir)) { New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null }
        $tmpDb = Join-Path $tmpDir "workbuddy.db"
        Copy-Item -LiteralPath $CloudDb -Destination $tmpDb -Force
        foreach ($suffix in @("-wal", "-shm")) {
            $src = $CloudDb + $suffix
            if (Test-Path $src) { Copy-Item -LiteralPath $src -Destination ($tmpDb + $suffix) -Force }
        }
        # 去掉云端的只读属性，避免 SQLite 无法在临时目录维护 shm
        try { (Get-Item $tmpDb -Force).IsReadOnly = $false } catch { }
        foreach ($r in Invoke-WBDbQuery -DbPath $tmpDb -Sql "select id, title, updated_at from sessions") { $c[$r.id] = $r }
    } catch { return $null }
    finally {
        if ($tmpDb) {
            foreach ($p in @($tmpDb, ($tmpDb + "-wal"), ($tmpDb + "-shm"))) {
                try { if (Test-Path $p) { Remove-Item -LiteralPath $p -Force } } catch { }
            }
        }
    }
    $onlyLocal = @(); $onlyCloud = @(); $newerLocal = @()
    foreach ($k in $l.Keys) {
        if (-not $c.ContainsKey($k)) { $onlyLocal += $l[$k] }
        elseif ([double]$l[$k].updated_at -gt [double]$c[$k].updated_at) { $newerLocal += $l[$k] }
    }
    foreach ($k in $c.Keys) { if (-not $l.ContainsKey($k)) { $onlyCloud += $c[$k] } }
    return [pscustomobject]@{
        LocalCount = $l.Count; CloudCount = $c.Count
        OnlyLocal = $onlyLocal; OnlyCloud = $onlyCloud; NewerLocal = $newerLocal
    }
}

Export-ModuleMember -Function *
