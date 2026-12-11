import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { open } from "@tauri-apps/plugin-dialog";
import { t, getLang, applyLang } from "./lang";
import type { Lang } from "./i18n";
import { initTheme, getThemeMode, setThemeMode, subscribeTheme, effectiveTheme, type ThemeMode } from "./theme";

/* ------------------------------ 类型定义 ------------------------------ */
type NavKey =
  | "dashboard" | "verify" | "sync" | "audit" | "backup" | "update" | "runbook" | "help" | "settings";

interface Verdict {
  level: string;
  headline: string;
  detail: string;
  processCount: number;
  isAdmin: boolean;
  inSync: boolean;
  localAhead: boolean;
  cloudAhead: boolean;
  diverged: boolean;
  compressed: number;
  snapshot: any;
  blockers: string[];
  actions: any[];
  lastPush: any;
  machines: any[];
  skills: number;
  localShow: string;
  cloudShow: string;
  localMachineName: string;
}

interface ActionOutcome {
  ok: boolean;
  data?: any;
  error?: string;
  logs: string[];
}

interface UpdateSourceProbe {
  id: string;
  name: string;
  prefix: string;
  rawUrl: string;
  ok: boolean;
  latencyMs: number;
  status: number;
  error: string;
  apiCapable: boolean;
  builtin: boolean;
}

interface UpdateInfo {
  ok: boolean;
  hasUpdate: boolean;
  localVersion: string;
  localStampText: string;
  remoteStampText: string;
  remoteTime: string;
  source: string;
  sourceName: string;
  autoSelected: boolean;
  downloadUrls: string[];
  sources: UpdateSourceProbe[];
  probeCheckedAt: string;
  size: number;
  error: string;
  githubError: string;
  checkedAt: string;
}

function normalizeUpdateSources(d: any): UpdateSourceProbe[] {
  const raw = Array.isArray(d?.Sources) ? d.Sources : Array.isArray(d?.sources) ? d.sources : [];
  return raw.map((s: any) => ({
    id: s.Id ?? s.id ?? "",
    name: s.Name ?? s.name ?? "",
    prefix: s.Prefix ?? s.prefix ?? "",
    rawUrl: s.RawUrl ?? s.rawUrl ?? "",
    ok: !!(s.Ok ?? s.ok ?? false),
    latencyMs: Number(s.LatencyMs ?? s.latencyMs ?? 0),
    status: Number(s.Status ?? s.status ?? 0),
    error: s.Error ?? s.error ?? "",
    apiCapable: !!(s.ApiCapable ?? s.apiCapable ?? false),
    builtin: s.Builtin ?? s.builtin ?? true,
  }));
}

interface ProgressState {
  action: string;
  step: number;
  total: number;
  label: string;
  phase: "start" | "step" | "done" | "error" | "";
}

// 数据库健康状态（只读检查 / 修复结果）
interface DbHealth {
  status: "healthy" | "warning" | "critical" | "skipped" | "";
  headline: string;
  details: string[];
  suggestions: string[];
  canFix: boolean;
  files: { name: string; exists: boolean; size: number; time: string }[];
  workBuddyRunning: boolean;
  dbPath: string;
  checkedAt: string;
}

// 数据库修复结果
interface DbFixResult {
  ok: boolean;
  code: string;
  message: string;
  renamed: string[];
  skipped: string[];
  backupDir: string;
  status: string;
  headline: string;
}

function normalizeDbHealth(d: any): DbHealth {
  const files = Array.isArray(d?.Files) ? d.Files : Array.isArray(d?.files) ? d.files : [];
  return {
    status: d?.Status ?? d?.status ?? "",
    headline: d?.Headline ?? d?.headline ?? "",
    details: Array.isArray(d?.Details) ? d.Details : Array.isArray(d?.details) ? d.details : [],
    suggestions: Array.isArray(d?.Suggestions) ? d.Suggestions : Array.isArray(d?.suggestions) ? d.suggestions : [],
    canFix: !!(d?.CanFix ?? d?.canFix ?? false),
    files: files.map((f: any) => ({
      name: f.Name ?? f.name ?? "",
      exists: !!(f.Exists ?? f.exists ?? false),
      size: Number(f.Size ?? f.size ?? 0),
      time: f.Time ?? f.time ?? "",
    })),
    workBuddyRunning: !!(d?.WorkBuddyRunning ?? d?.workBuddyRunning ?? false),
    dbPath: d?.DbPath ?? d?.dbPath ?? "",
    checkedAt: d?.CheckedAt ?? d?.checkedAt ?? "",
  };
}

function normalizeDbFix(d: any): DbFixResult {
  return {
    ok: !!(d?.Ok ?? d?.ok),
    code: d?.Code ?? d?.code ?? "",
    message: d?.Message ?? d?.message ?? "",
    renamed: Array.isArray(d?.Renamed) ? d.Renamed : Array.isArray(d?.renamed) ? d.renamed : [],
    skipped: Array.isArray(d?.Skipped) ? d.Skipped : Array.isArray(d?.skipped) ? d.skipped : [],
    backupDir: d?.BackupDir ?? d?.backupDir ?? "",
    status: d?.Status ?? d?.status ?? "",
    headline: d?.Headline ?? d?.headline ?? "",
  };
}

const ACTION_LABELS: Record<string, string> = {
  merge: "智能双向合并",
  pull: "拉取 PULL",
  push: "推送 PUSH",
  verify: "对话校验",
  fixgroups: "修复分组归属",
  fixdir: "修复项目目录",
  cleanup: "备份清理",
  "cleanup-preview": "预览清理计划",
  "cleanup-run": "执行备份清理",
  restoresessions: "恢复缺失会话",
  closewb: "关闭 WorkBuddy",
  "db-health": "数据库健康检查",
  "db-fix": "修复数据库",
};

function progressPercent(p: ProgressState | null, action?: string): number {
  if (!p || (action && p.action !== action)) return 0;
  if (p.phase === "done") return 100;
  if (p.total <= 0) return 0;
  return Math.max(0, Math.min(100, Math.round((p.step / p.total) * 100)));
}

/* ------------------------------ 调用封装 ------------------------------ */
const isTauri = typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;

// 诊断日志：写到客户端 AppData/diagnostic.log，便于用户退出 WorkBuddy 后回查程序是否按预期执行。
async function diag(line: string) {
  if (!isTauri) return;
  try {
    await invoke("append_diagnostic_log", { line: `[${new Date().toISOString()}] ${line}` });
  } catch { /* 诊断失败不影响主流程 */ }
}

// Rust 后端用全局 BUSY 标志拒绝并发 run_action（"已有操作正在执行，请等待完成"）。
// 前端在这里串行排队，避免进入某个页面时多个查询互相打架。
let actionQueue: Promise<unknown> = Promise.resolve();

async function runAction(action: string, opts: { force?: boolean; deep?: boolean; extra?: Record<string, any> } = {}): Promise<ActionOutcome> {
  if (!isTauri) {
    // 浏览器预览的模拟数据
    return mockAction(action);
  }
  const call = () => invoke<ActionOutcome>("run_action", {
    action,
    force: !!opts.force,
    deep: !!opts.deep,
    extra: opts.extra ? JSON.stringify(opts.extra) : null,
  });
  const result = actionQueue.then(call, call);
  actionQueue = result.then(() => undefined, () => undefined);
  return await result;
}

// 后端桥接返回 PascalCase 字段，前端统一用 camelCase。
// 这里做一次适配，避免字段对不上导致界面永远显示占位默认值。
function normalizeVerdict(d: any): Verdict {
  const s = d?.Snapshot ?? {};
  const lp = d?.LastPush ?? {};
  const machinesRaw: any[] = d?.Machines ?? d?.machines ?? [];
  const machines = machinesRaw.map((m: any) => ({
    machine: m.Machine ?? m.machine ?? m.Name ?? m.name ?? "—",
    count: m.Count ?? m.count ?? m.Total ?? m.total ?? "—",
    last: m.Last ?? m.last ?? m.LastTime ?? m.lastTime ?? "—",
  }));
  return {
    ...d,
    level:          d?.Level ?? d?.level ?? "ok",
    headline:       d?.Headline ?? d?.headline ?? "",
    detail:         d?.Detail ?? d?.detail ?? "",
    processCount:   d?.ProcessCount ?? d?.processCount ?? 0,
    isAdmin:        d?.IsAdmin ?? d?.isAdmin ?? false,
    inSync:         d?.InSync ?? d?.inSync ?? false,
    localAhead:     d?.LocalAhead ?? d?.localAhead ?? false,
    cloudAhead:     d?.CloudAhead ?? d?.cloudAhead ?? false,
    diverged:       d?.Diverged ?? d?.diverged ?? false,
    compressed:     d?.Compressed ?? d?.compressed ?? 0,
    snapshot: {
      ...s,
      machine: s.CloudMachine ?? s.LocalMachine ?? s.machine ?? "—",
      cloud:   s.CloudSnapshot ?? s.cloud ?? "—",
      local:   s.LocalSnapshot ?? s.local ?? "—",
    },
    blockers:   d?.Blockers ?? d?.blockers ?? [],
    actions:    d?.Actions ?? d?.actions ?? [],
    lastPush: {
      ...lp,
      // 云端快照代表最近一次真正推送到云端的设备；审计记录只在本机，跨机器会过时
      machine: lp.SnapshotMachine ?? lp.LastPushMachine ?? lp.machine ?? "—",
      time:    lp.SnapshotTimeLocal ?? lp.LastPushTime ?? lp.SnapshotTime ?? lp.time ?? "",
    },
    machines,
    skills:     d?.Skills ?? d?.skills ?? 0,
    localShow:  d?.LocalShow ?? d?.localShow ?? "",
    cloudShow:  d?.CloudShow ?? d?.cloudShow ?? "",
    // 本机名必须来自本机 COMPUTERNAME，不能用快照里的机器名（那是最后一次写入云端的设备）
    localMachineName: d?.LocalMachineName ?? d?.localMachineName ?? "",
  };
}

function mockAction(action: string): ActionOutcome {
  if (action === "status") {
    return {
      ok: true,
      logs: [],
      data: {
        level: "ok",
        headline: "本机与云端同步",
        detail: "最近快照一致，无待处理冲突。",
        processCount: 0,
        isAdmin: true,
        inSync: true,
        localAhead: false,
        cloudAhead: false,
        diverged: false,
        compressed: 0,
        blockers: [],
        actions: [],
        snapshot: { cloud: "20261205-131836-本机", local: "20261205-131836-本机" },
        lastPush: { machine: "本机", time: "2026-12-05 13:18" },
        machines: [
          { machine: "本机", count: 128, last: "2026-12-05 13:18" },
          { machine: "另一台设备", count: 96, last: "2026-12-04 21:02" },
        ],
        skills: 12,
        localShow: "C:\\Users\\demo\\.workbuddy\\projects",
        cloudShow: "<云端目录>\\shared\\projects",
        localMachineName: "本机",
      },
    };
  }
  if (action === "audit") {
    return { ok: true, logs: [], data: { Items: [
      { Time: "2026-12-05 13:18", Machine: "本机", Action: "push", Result: "ok", ElapsedSec: 12.3, Snapshot: "20261205-131836-本机", Summary: "推送完成" },
      { Time: "2026-12-04 21:02", Machine: "另一台设备", Action: "merge", Result: "ok", ElapsedSec: 28.6, Snapshot: "20261204-210200-另一台设备", Summary: "双向合并完成" },
    ] } };
  }
  if (action === "backups") {
    return { ok: true, logs: [], data: {
      KeepLocal: 3, KeepCloud: 3,
      Backups: [
        { Name: "20261205-131800", Label: "云端", Time: "2026-12-05 13:18", SizeText: "182.4 MB", Size: 191200000, Files: 42, Pinned: false },
        { Name: "20261204-210100", Label: "本机", Time: "2026-12-04 21:01", SizeText: "176.1 MB", Size: 184600000, Files: 40, Pinned: true },
      ],
      Plan: [{ Label: "云端", Keep: 3, Total: 5, Delete: 2, FreeText: "360 MB" }],
    } };
  }
  if (action === "rules") {
    return { ok: true, logs: [], data: { Rules: [
      { id: "wb-running", title: "WorkBuddy 尚未完全退出", cause: "数据库只能在应用完全关闭时复制。", hint: "完全退出后再重试。", severity: "error", action: "none", steps: ["关闭主窗口", "退出托盘图标", "点刷新确认进程 0"] },
    ] } };
  }
  if (action === "help") {
    return { ok: true, logs: [], data: { Sections: [
      { title: "这是什么", body: ["预览模式：实际说明从程序内置 help.json 读取。"] },
    ] } };
  }
  if (action === "config-get") {
    return { ok: true, logs: [], data: {
      KeepLocal: 3, KeepCloud: 3, DeepVerifyDefault: false, ConfirmBeforeWrite: true,
      IncludeSettings: false, IncludeCache: false, AutoRefresh: 0,
      CloudDir: "D:/OneDrive/WorkBuddy-Config", LocalRoot: "C:/Users/demo/.workbuddy",
    } };
  }
  if (action === "config-set") return { ok: true, logs: [], data: { Ok: true } };
  return { ok: true, logs: ["（预览模式）操作已模拟执行"], data: {} };
}

/* ------------------------------ 图标 ------------------------------ */
const ICONS: Record<NavKey, string> = {
  dashboard: "◫",
  verify: "◇",
  sync: "⇅",
  audit: "☷",
  backup: "▣",
  update: "↑",
  runbook: "✚",
  help: "?",
  settings: "⚙",
};

const NAV_ITEMS: { key: NavKey; label: string; group: string }[] = [
  { key: "dashboard", label: "状态总览", group: "main" },
  { key: "verify", label: "对话校验", group: "main" },
  { key: "sync", label: "同步操作", group: "main" },
  { key: "audit", label: "操作记录", group: "main" },
  { key: "backup", label: "备份管理", group: "main" },
  { key: "update", label: "自动更新", group: "tools" },
  { key: "runbook", label: "问题处置", group: "tools" },
  { key: "help", label: "使用说明", group: "tools" },
  { key: "settings", label: "设置", group: "tools" },
];

// 英文模式显示译文；中文模式显示原文。字典未命中的条目回退中文。
const L = (s: string) => t(s);

/* ------------------------------ 主组件 ------------------------------ */
export default function App() {
  const [active, setActive] = useState<NavKey>("dashboard");
  const [verdict, setVerdict] = useState<Verdict | null>(null);
  const [themeMode, setThemeModeState] = useState<ThemeMode>(getThemeMode());
  const [theme, setTheme] = useState<"dark" | "light">(effectiveTheme());
  const [lang, setLang] = useState<Lang>(getLang());
  const [busy, setBusy] = useState(false);
  const [logs, setLogs] = useState<string[]>([]);
  const [toast, setToast] = useState<{ kind: "ok" | "err"; text: string } | null>(null);
  const [mergeReport, setMergeReport] = useState<{ diverged: any[]; wal: any } | null>(null);
  const [setupDone, setSetupDone] = useState(false);
  const [statusReady, setStatusReady] = useState(false);
  const [progress, setProgress] = useState<ProgressState | null>(null);
  // 数据库健康：启动时 / 同步操作后检查，必要时自动修复
  const [dbHealth, setDbHealth] = useState<DbHealth | null>(null);
  const [dbFix, setDbFix] = useState<DbFixResult | null>(null);
  const [autoFixDb, setAutoFixDb] = useState(false);
  // 自动更新：应用信息（版本 + exe 路径）、检查结果、更新动作是否进行中
  const [appInfo, setAppInfo] = useState<{ version: string; exePath: string }>({ version: "", exePath: "" });
  const appInfoRef = useRef<{ version: string; exePath: string }>({ version: "", exePath: "" });
  const [updateInfo, setUpdateInfo] = useState<UpdateInfo | null>(null);
  const [updating, setUpdating] = useState(false);
  const [checkingUpdate, setCheckingUpdate] = useState(false);
  // 更新检查串行链：启动静默检查与进入模块时的主动检查可能同时触发，
  // 排队执行可避免 UI 状态互相覆盖，也保证每次检查都能走到 finally 复位。
  const updateCheckChainRef = useRef<Promise<UpdateInfo | null>>(Promise.resolve(null));
  const [updateDismissed, setUpdateDismissed] = useState(false);

  // WorkBuddy 退出提醒：轮询主进程数，运行中→退出且持续一段时间后弹窗提醒推送。
  const [wbExitPrompt, setWbExitPrompt] = useState(false);
  const wbPrevRunning = useRef<boolean | null>(null);
  const wbStopSince = useRef<number | null>(null);
  const wbPrompted = useRef(false);
  const wbLastCount = useRef<number | null>(null);
  const [reminderCfg, setReminderCfg] = useState({ enabled: false, style: "inapp" });
  const reminderCfgRef = useRef(reminderCfg);
  reminderCfgRef.current = reminderCfg;
  const busyRef = useRef(busy);
  const updatingRef = useRef(updating);
  const refreshInFlight = useRef(false);
  busyRef.current = busy;
  updatingRef.current = updating;

  // 主题：模块加载时读取选择并跟随系统；系统主题变化时自动更新实际主题
  useEffect(() => {
    initTheme();
    setTheme(effectiveTheme());
    return subscribeTheme((t) => setTheme(t));
  }, []);
  const chooseTheme = (m: ThemeMode) => {
    setThemeModeState(m);
    setTheme(setThemeMode(m));
  };

  const refresh = useCallback(async () => {
    try {
      const r = await runAction("status");
      if (r.ok && r.data) {
        const v = normalizeVerdict(r.data);
        setVerdict(v);
        setStatusReady(true);
        // 窗口标题同步显示当前同步结论
        if (typeof document !== "undefined" && v.headline) document.title = L("WorkBuddy 同步中心 - ") + v.headline;
      }
    } catch (e: any) {
      setToast({ kind: "err", text: "状态读取失败: " + String(e?.message || e) });
    }
  }, []);

  // 数据库健康检查：只读；当发现可安全修复的残留且已开启自动修复时，紧接着修复一次。
  // autoFixEnabled 显式传入，避免依赖 state 闭包导致首次启动读到旧值。
  const checkDbHealth = useCallback(async (opts: { deep?: boolean; quiet?: boolean } = {}) => {
    try {
      // 每次检查都读一次配置，确保设置页改了自动修复开关后立即生效
      let autoFix = false;
      if (isTauri) {
        try {
          const cfg = await runAction("config-get");
          autoFix = !!(cfg.data?.AutoFixDb ?? cfg.data?.autoFixDb ?? false);
        } catch { /* 读不到配置时按关闭处理，安全优先 */ }
      }
      setAutoFixDb(autoFix);
      const r = await runAction("db-health", { deep: !!opts.deep });
      if (!r.ok || !r.data) return;
      let h = normalizeDbHealth(r.data);
      setDbHealth(h);
      if (autoFix && h.canFix && !h.workBuddyRunning) {
        const fx = await runAction("db-fix");
        if (fx.data) {
          const fr = normalizeDbFix(fx.data);
          fr.ok = fr.ok || !!fx.ok;
          setDbFix(fr);
          // 修复后重新检查，刷新为 healthy
          const r2 = await runAction("db-health");
          if (r2.ok && r2.data) setDbHealth(normalizeDbHealth(r2.data));
          if (!opts.quiet) {
            setToast({ kind: fr.ok ? "ok" : "err", text: fr.ok ? L("已自动修复数据库残留") : fr.message });
          }
        }
      }
    } catch {
      // 健康检查失败不应影响主流程，静默即可
    }
    // autoFixDb 总是由调用方显式传入，故不列入依赖，避免 state 变化触发循环检查
  }, []);

  // 自动更新检查：读取本机版本（含构建戳），交给后端与 GitHub 官方/镜像源比较。
  // quiet=true 时只更新状态、不弹 toast（启动自动检查用）。
  // probeAll=true 时并行探测所有更新源延迟，仿 OpenClash 展示。
  const checkUpdate = useCallback((opts: { quiet?: boolean; force?: boolean; probeAll?: boolean; source?: string } = {}) => {
    if (!isTauri) return Promise.resolve(null);

    const perform = async (): Promise<UpdateInfo | null> => {
      setCheckingUpdate(true);
      try {
        let info = appInfoRef.current;
        if (!info.version) {
          info = await invoke<{ version: string; exePath: string }>("get_app_info");
          appInfoRef.current = info;
          setAppInfo(info);
        }
        if (!info.version) return null;
        const r = await runAction("update-check", {
          extra: {
            localVersion: info.version,
            noCache: !!opts.force,
            probeAll: !!opts.probeAll,
            source: opts.source || "",
          },
        });
        if (r.ok && r.data) {
          const d = r.data;
          const u: UpdateInfo = {
            ok: !!(d.Ok ?? d.ok),
            hasUpdate: !!(d.HasUpdate ?? d.hasUpdate),
            localVersion: d.LocalVersion ?? d.localVersion ?? "",
            localStampText: d.LocalStampText ?? d.localStampText ?? "",
            remoteStampText: d.RemoteStampText ?? d.remoteStampText ?? "",
            remoteTime: d.RemoteTime ?? d.remoteTime ?? "",
            source: d.Source ?? d.source ?? "",
            sourceName: d.SourceName ?? d.sourceName ?? "",
            autoSelected: !!(d.AutoSelected ?? d.autoSelected ?? false),
            downloadUrls: Array.isArray(d.DownloadUrls) ? d.DownloadUrls : Array.isArray(d.downloadUrls) ? d.downloadUrls : [],
            sources: normalizeUpdateSources(d),
            probeCheckedAt: d.ProbeCheckedAt ?? d.probeCheckedAt ?? "",
            size: d.Size ?? d.size ?? 0,
            error: d.Error ?? d.error ?? "",
            githubError: d.GitHubError ?? d.githubError ?? "",
            checkedAt: d.CheckedAt ?? d.checkedAt ?? "",
          };
          setUpdateInfo(u);
          if (u.hasUpdate) setUpdateDismissed(false);
          if (!opts.quiet && !u.ok) setToast({ kind: "err", text: u.error || L("检查更新失败") });
          return u;
        }
        if (!opts.quiet) setToast({ kind: "err", text: r.error || L("检查更新失败") });
      } catch (e: any) {
        if (!opts.quiet) setToast({ kind: "err", text: String(e?.message || e) });
      } finally {
        // 无论成功、失败还是后端被占用，都必须复位，否则按钮永远停在"检测中…"
        setCheckingUpdate(false);
      }
      return null;
    };

    // 与上一次检查串行；前一次失败也不能阻塞后一次
    const prev = updateCheckChainRef.current;
    const task = prev.then(perform, perform);
    updateCheckChainRef.current = task.catch(() => null);
    return task;
  }, []);

  // 立即更新：后端下载安装包并启动独立更新器（等本程序退出→静默装→重启）。
  const applyUpdate = useCallback(async () => {
    if (updating) return;
    setUpdating(true);
    try {
      const r = await runAction("update-apply", {
        extra: {
          localVersion: appInfoRef.current.version,
          exePath: appInfoRef.current.exePath,
          source: updateInfo?.source || "",
        },
      });
      if (r.ok && r.data) {
        setToast({ kind: "ok", text: L("更新包已下载并启动安装，客户端稍后会自动重启") });
        // 更新器等待本进程退出，这里主动结束自己
        window.setTimeout(async () => {
          try { await invoke("exit_app"); } catch { window.close(); }
        }, 1200);
      } else {
        setToast({ kind: "err", text: r.error || L("更新失败") });
      }
    } catch (e: any) {
      setToast({ kind: "err", text: String(e?.message || e) });
    } finally {
      setUpdating(false);
    }
  }, [updating, updateInfo?.source]);

  useEffect(() => {
    // 首次启动：检查是否已配置云端目录
    // 加超时兜底：即使 invoke 卡住/失败，也绝不让它把界面卡在空白状态
    let settled = false;
    const finish = (done: boolean) => { if (!settled) { settled = true; setSetupDone(done); } };
    const timer = setTimeout(() => finish(true), 1500);
    if (!isTauri) { clearTimeout(timer); finish(true); return; }
    invoke<any>("get_settings").then((s) => {
      clearTimeout(timer);
      finish(!!s?.cloud_dir);
    }).catch(() => { clearTimeout(timer); finish(true); });
    return () => clearTimeout(timer);
  }, []);

  useEffect(() => {
    if (!setupDone) return;
    refresh();
    // 启动时：做一次数据库健康检查（静默，不打断用户；开关由检查函数自行读取）
    void checkDbHealth({ quiet: true });
    if (!isTauri) return;
    void diag("APP monitor started");
    void invoke("ensure_monitor_task")
      .then(() => void diag("MONITOR task ensured"))
      .catch((e) => void diag(`MONITOR task failed: ${String(e)}`));
    // 启动时：延迟 4 秒做一次静默更新检查，避开首次 status 读取，
    // 有新版时顶部横幅提示，不打断当前操作。
    const updateTimer = window.setTimeout(() => { void checkUpdate({ quiet: true }); }, 4000);
    // 定时刷新状态与数据库健康：顶部 WorkBuddy 徽标、卡片黄字提示不再依赖手动刷新。
    // 每 5 秒一次；正在执行操作或更新时跳过，避免和 run_action 的全局 BUSY 锁打架。
    const statusTimer = window.setInterval(() => {
      if (busyRef.current || updatingRef.current || refreshInFlight.current) {
        void diag("STATUS skip (busy/updating/inflight)");
        return;
      }
      refreshInFlight.current = true;
      void (async () => {
        try {
          await refresh();
          await checkDbHealth({ quiet: true });
          void diag("STATUS tick done");
        } catch (e) {
          void diag(`STATUS tick error: ${String(e)}`);
        } finally { refreshInFlight.current = false; }
      })();
    }, 5000);
    let unlisten: (() => void) | undefined;
    listen<{ action: string; line?: string; step?: number; total?: number; label?: string; phase?: string }>("sync-progress", (e) => {
      const p = e.payload;
      if (p.line !== undefined) {
        setLogs((prev) => [...prev, p.line!]);
        return;
      }
      if (p.step !== undefined) {
        setProgress({
          action: p.action,
          step: p.step,
          total: p.total ?? 1,
          label: p.label ?? "",
          phase: (p.phase as ProgressState["phase"]) ?? "step",
        });
      }
    }).then((fn) => { unlisten = fn; });
    return () => {
      if (updateTimer) window.clearTimeout(updateTimer);
      if (statusTimer) window.clearInterval(statusTimer);
      unlisten?.();
    };
  }, [refresh, setupDone, checkDbHealth, checkUpdate]);

  // 读取提醒开关与样式；设置页保存后通过事件即时刷新，不额外增加轮询。
  useEffect(() => {
    if (!isTauri || !setupDone) return;
    let alive = true;
    const load = () => {
      void runAction("config-get").then((r) => {
        if (!alive || !r.ok || !r.data) return;
        setReminderCfg({
          enabled: !!(r.data.WbExitReminder ?? r.data.wbExitReminder),
          style: String(r.data.WbExitReminderStyle ?? r.data.wbExitReminderStyle ?? "inapp"),
        });
      }).catch(() => { });
    };
    load();
    window.addEventListener("wbsync-config-changed", load);
    return () => { alive = false; window.removeEventListener("wbsync-config-changed", load); };
  }, [setupDone]);

  // WorkBuddy 退出提醒：5 秒轮询轻量进程探测；运行中→退出持续 3 秒才弹窗，
  // 避免自动更新重启误报。客户端在托盘后台时自动拉起主界面再提示。
  useEffect(() => {
    if (!isTauri || !setupDone) return;
    let inFlight = false;
    const poll = async () => {
      if (inFlight || busyRef.current || updatingRef.current) {
        void diag("EXIT skip (busy/updating/inflight)");
        return;
      }
      inFlight = true;
      try {
        // 直接调用 Rust/Windows API 计数，不再启动 PowerShell 子进程。
        const n = await invoke<number>("get_workbuddy_process_count");
        if (!Number.isFinite(n)) {
          void diag(`EXIT probe failed: ${String(n)}`);
          return;
        }
        if (wbLastCount.current !== n) {
          void diag(`EXIT count=${n} running=${n > 0} (rust)`);
          wbLastCount.current = n;
        }
        setVerdict((prev) => (prev ? { ...prev, processCount: n } : prev));
        const running = n > 0;
        const prev = wbPrevRunning.current;
        wbPrevRunning.current = running;
        if (prev === null) {
          wbStopSince.current = null;
          void diag(`EXIT baseline running=${running} count=${n}`);
          return;
        }
        if (running) {
          wbStopSince.current = null;
          if (wbPrompted.current) {
            wbPrompted.current = false;
            setWbExitPrompt(false);
            void diag("EXIT cancelled: WorkBuddy restarted");
          }
          return;
        }
        const cfg = reminderCfgRef.current;
        if (!cfg.enabled) return;
        // 原生样式交给后台计划任务统一提醒，避免客户端与后台重复弹窗。
        if (cfg.style === "windows") return;
        if (wbPrompted.current) return;
        const now = Date.now();
        if (prev) {
          // 刚刚从运行变为退出：开始去抖计时。后续轮询必须保留这个时间，不能清零。
          wbStopSince.current = now;
          void diag("EXIT stopped detected, debounce started");
          return;
        }
        if (wbStopSince.current === null) return; // 启动时 WorkBuddy 就是关闭状态，不提醒
        const elapsed = now - wbStopSince.current;
        void diag(`EXIT debounce elapsed=${elapsed}ms`);
        if (elapsed >= 3000) {
          wbPrompted.current = true;
          setWbExitPrompt(true);
          void diag("EXIT debounce passed, popup shown");
          try {
            const w = getCurrentWindow();
            await w.show();
            await w.setFocus();
            void diag("EXIT window shown + focused");
          } catch (e) { void diag(`EXIT window focus failed: ${String(e)}`); }
        }
      } catch (e) {
        void diag(`EXIT poll error: ${String(e)}`);
      } finally { inFlight = false; }
    };
    const interval = window.setInterval(() => { void poll(); }, 5000);
    const kickoff = window.setTimeout(() => { void poll(); }, 1200);
    return () => { window.clearInterval(interval); window.clearTimeout(kickoff); };
  }, [setupDone]);

  const doAction = useCallback(async (action: string, opts: { force?: boolean; deep?: boolean } = {}) => {
    if (busy) return;
    // 用户已手动推送，本次退出不再重复提醒
    if (action === "push" || action === "forcepush") {
      wbPrompted.current = true;
      setWbExitPrompt(false);
    }
    if (action !== "status") {
      setBusy(true);
      setLogs([`==== ${new Date().toLocaleTimeString()}  ${action} ====`]);
      // 点击瞬间就给出反馈，不必等 PowerShell 第一行日志回来
      setProgress({ action, step: 0, total: action === "merge" ? 6 : 1, label: "准备中…", phase: "start" });
    }
    try {
      const r = await runAction(action, opts);
      if (r.logs.length) setLogs((prev) => [...prev, ...r.logs]);
      if (!r.ok) {
        setToast({ kind: "err", text: r.error || "操作失败" });
        return r;
      }
      if (action !== "status") {
        // 数据库动作的结果必须写回卡片，否则只走进度条、界面一直显示「尚未检查」
        if (action === "db-health" && r.data) {
          setDbHealth(normalizeDbHealth(r.data));
        } else if (action === "db-fix" && r.data) {
          const fr = normalizeDbFix(r.data);
          fr.ok = fr.ok || !!r.ok;
          setDbFix(fr);
          // 修复后重检一次，让卡片刷新为修复后的真实状态
          void checkDbHealth({ quiet: true });
        }
        setToast({ kind: "ok", text: "操作完成" });
        if (action === "merge") {
          const dv = r.data?.Diverged ?? r.data?.diverged ?? [];
          const wal = r.data?.WalCheckpoint ?? r.data?.walCheckpoint;
          const dvList: any[] = Array.isArray(dv) ? dv : [];
          if (dvList.length > 0 || wal) setMergeReport({ diverged: dvList, wal: wal || null });
        }
        await refresh();
        // 同步操作完成后做一次数据库健康检查（拉取/推送/合并最易留下锁残留）
        if (action === "pull" || action === "push" || action === "merge") {
          void checkDbHealth({ quiet: false });
        }
      }
      return r;
    } catch (e: any) {
      setToast({ kind: "err", text: String(e?.message || e) });
    } finally {
      setBusy(false);
      // 完成后把 100% 保留一会儿，让用户看清「确实点过、确实做完了」
      if (action !== "status") window.setTimeout(() => setProgress(null), 2500);
    }
  }, [busy, refresh, checkDbHealth]);

  useEffect(() => {
    if (!toast) return;
    const t = setTimeout(() => setToast(null), 4000);
    return () => clearTimeout(t);
  }, [toast]);

  const pc = verdict?.processCount ?? 0;
  const level = verdict?.level ?? "ok";

  if (!setupDone) return <div data-theme={theme}><SetupWizard onDone={() => setSetupDone(true)} /></div>;

  return (
    <div className="app" data-theme={theme}>
      <aside className="sidebar">
        <div className="brand">
          <div className="brand-mark">⇅</div>
          <div className="brand-text">
            <strong>WB</strong>
            <span>{L("同步中心")}</span>
          </div>
        </div>
        <nav className="nav">
          <div className="nav-group-label">工作台</div>
          {NAV_ITEMS.filter((n) => n.group === "main").map((n) => (
            <NavButton key={n.key} item={n} active={active === n.key} onClick={() => setActive(n.key)} />
          ))}
          <div className="nav-group-label">工具</div>
          {NAV_ITEMS.filter((n) => n.group === "tools").map((n) => (
            <NavButton key={n.key} item={n} active={active === n.key} onClick={() => setActive(n.key)} />
          ))}
        </nav>
        <div className="sidebar-foot">
          <div className="theme-group" role="group" aria-label={L("主题")}>
            <button className={`theme-btn ${themeMode === "dark" ? "on" : ""}`} title={L("深色")} onClick={() => chooseTheme("dark")}>☾</button>
            <button className={`theme-btn ${themeMode === "light" ? "on" : ""}`} title={L("浅色")} onClick={() => chooseTheme("light")}>☀</button>
            <button className={`theme-btn ${themeMode === "auto" ? "on" : ""}`} title={L("跟随系统")} onClick={() => chooseTheme("auto")}>◇</button>
          </div>
          <button className="theme-btn" onClick={() => { const next: Lang = lang === "zh" ? "en" : "zh"; applyLang(next); setLang(next); }}>
            {lang === "zh" ? "EN" : "中文"}
          </button>
          <span className="version">v1.1.0</span>
        </div>
      </aside>

      <main className="main">
        <header className="topbar">
          <div className="topbar-title">
            <span className="dot" data-level={level} />
            <strong>{NAV_ITEMS.find((n) => n.key === active)?.label}</strong>
            <span className="host">{L("本机")}</span>
          </div>
          <div className="topbar-right">
            <span className={`badge ${!statusReady ? "warn" : pc > 0 ? "warn" : "ok"}`}>
              {!statusReady ? L("状态检测中…") : pc > 0 ? t("WorkBuddy 运行中 ({n})", { n: pc }) : L("WorkBuddy 已关闭")}
            </span>
            <button className="btn ghost" onClick={() => doAction("closewb")} disabled={busy}>
              {L("一键关闭 WorkBuddy")}
            </button>
          </div>
        </header>

        <ProgressBanner progress={progress} busy={busy} />
        <UpdateBanner
          info={updateInfo}
          dismissed={updateDismissed}
          onApply={applyUpdate}
          onDismiss={() => setUpdateDismissed(true)}
          onCheck={() => void checkUpdate({ force: true, probeAll: true })}
          busy={updating}
          checking={checkingUpdate}
        />
        <div className="content">
          {active === "dashboard" && <Dashboard v={verdict} doAction={doAction} onRefresh={refresh} busy={busy} progress={progress} dbHealth={dbHealth} dbFix={dbFix} />}
          {active === "verify" && <VerifyView doAction={doAction} />}
          {active === "sync" && <SyncView doAction={doAction} busy={busy} logs={logs} v={verdict} progress={progress} dbHealth={dbHealth} />}
          {active === "audit" && <AuditView />}
          {active === "backup" && <BackupView doAction={doAction} />}
          {active === "update" && (
            <UpdateView
              updateInfo={updateInfo}
              onCheckUpdate={() => void checkUpdate({ force: true, probeAll: true })}
              onApplyUpdate={applyUpdate}
              updating={updating}
              checking={checkingUpdate}
              appVersion={appInfo.version}
              progress={progress}
            />
          )}
          {active === "runbook" && <RunbookView doAction={doAction} />}
          {active === "help" && <HelpView />}
          {active === "settings" && <SettingsView />}
        </div>

        <footer className="statusbar">
          <span>{toast ? toast.text : L("就绪 · 状态已裁决")}</span>
          <span className="status-right">{verdict?.localMachineName || "本机"}</span>
        </footer>
      </main>

      {toast && <div className={`toast ${toast.kind}`}>{toast.text}</div>}

      {mergeReport && (
        <div className="modal-mask" role="presentation">
          <div className="modal-card report-card" role="dialog" aria-modal="true" aria-label={L("合并报告")}>
            <div className="modal-head">
              <strong>{L("合并报告：分叉已双份保留")}</strong>
              <button className="modal-close" aria-label={L("关闭")} onClick={() => setMergeReport(null)}>×</button>
            </div>
            <div className="modal-body">
              {mergeReport.wal && (
                <p>{mergeReport.wal.Ok
                  ? `${L("WAL 已自动合并进主库")}：${mergeReport.wal.Result}`
                  : `${L("WAL 合并失败")}：${mergeReport.wal.Error || ""}`}</p>
              )}
              {mergeReport.diverged.length > 0 && (
                <>
                  <p>{t("检测到 {a} 段内容分叉，两端版本已各自备份，未丢失任何一侧。合并已继续完成。", {a: mergeReport.diverged.length})}</p>
                  <div className="report-list">
                    {mergeReport.diverged.map((d: any, i: number) => (
                      <div className="report-item" key={i}>
                        <strong>{d.Friendly || d.RelPath}</strong>
                        <span>{d.Detail}</span>
                        <code>{L("本地备份")}：{d.LocalBackup}</code>
                        <code>{L("云端备份")}：{d.CloudBackup}</code>
                      </div>
                    ))}
                  </div>
                  <p className="report-hint">{L("后续方案：如需只保留一侧，请到上述隔离目录取回对应版本，覆盖 projects 下的同名对话后重新同步；确认无误后可删除隔离目录。")}</p>
                </>
              )}
            </div>
            <div className="modal-foot">
              <button className="btn primary" onClick={() => setMergeReport(null)}>{L("知道了")}</button>
            </div>
          </div>
        </div>
      )}

      {wbExitPrompt && (
        <div className="modal-mask" role="presentation">
          <div className="modal-card" role="dialog" aria-modal="true" aria-label={L("WorkBuddy 已退出")}>
            <div className="modal-head">
              <strong>{L("WorkBuddy 已退出")}</strong>
              <button className="modal-close" aria-label={L("关闭")} onClick={() => { void diag("EXIT modal closed by X"); setWbExitPrompt(false); }}>×</button>
            </div>
            <p className="modal-body">{L("对话改动可能尚未推送到云端。现在执行 PUSH，避免本机进度丢失。")}</p>
            <div className="modal-foot">
              <button className="btn ghost" onClick={() => { void diag("EXIT modal later clicked"); setWbExitPrompt(false); }}>{L("稍后再说")}</button>
              <button className="btn primary" disabled={busy} onClick={() => { void diag("EXIT modal push clicked"); setWbExitPrompt(false); void doAction("push"); }}>
                {L("立即推送")}
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

function NavButton({ item, active, onClick }: { item: any; active: boolean; onClick: () => void }) {
  return (
    <button className={`nav-item ${active ? "active" : ""}`} onClick={onClick}>
      <span className="nav-icon">{ICONS[item.key as NavKey]}</span>
      <span>{L(item.label)}</span>
    </button>
  );
}

/* ------------------------------ 操作进度 ------------------------------ */
function UpdateBanner({ info, dismissed, onApply, onDismiss, onCheck, busy, checking }: {
  info: UpdateInfo | null;
  dismissed: boolean;
  onApply: () => void;
  onDismiss: () => void;
  onCheck: () => void;
  busy: boolean;
  checking: boolean;
}) {
  if (!info || dismissed || !info.hasUpdate) return null;
  const src = info.sourceName || (info.source === "github" ? "GitHub" : info.source);
  return (
    <div className="update-banner">
      <span className="update-icon" aria-hidden="true">↑</span>
      <div className="update-text">
        <strong>{L("发现新版本")}</strong>
        <span>
          {L("当前")} {info.localStampText || info.localVersion} → {L("最新")} {info.remoteStampText}
          {src ? ` · ${src}` : ""}
        </span>
      </div>
      <div className="update-actions">
        <button className="btn primary" onClick={onApply} disabled={busy}>
          {busy ? L("更新中…") : L("立即更新")}
        </button>
        <button className="btn ghost" onClick={onCheck} disabled={busy || checking}>
          {checking ? L("检测中…") : L("重新检测")}
        </button>
        <button className="btn ghost" onClick={onDismiss} disabled={busy}>{L("稍后")}</button>
      </div>
    </div>
  );
}

function ProgressBanner({ progress, busy }: { progress: ProgressState | null; busy: boolean }) {
  if (!busy || !progress) return null;
  const pct = progressPercent(progress);
  const multi = progress.total > 1;
  const text =
    progress.phase === "done" ? "已完成" :
    progress.phase === "error" ? "执行失败" :
    progress.phase === "start" ? "正在准备…" :
    progress.label || (multi ? `第 ${progress.step} / ${progress.total} 步` : "正在执行…");
  return (
    <div className={`progress-banner ${progress.phase}`}>
      <div className="progress-head">
        <strong className="progress-name">{ACTION_LABELS[progress.action] || progress.action}</strong>
        <span className="progress-text">{text}</span>
        <span className="progress-pct">{pct}%</span>
      </div>
      <div className="progress-track"><div className="progress-fill" style={{ width: `${pct}%` }} /></div>
      {multi && (
        <div className="progress-steps">
          第 {Math.min(progress.step, progress.total)} / {progress.total} 步
          {progress.label && progress.phase !== "done" ? ` · ${progress.label}` : ""}
        </div>
      )}
    </div>
  );
}

/* ------------------------------ 数据库健康卡片 ------------------------------ */
function DbHealthCard({ health, fix, doAction, busy }: {
  health: DbHealth | null; fix: DbFixResult | null; doAction: any; busy: boolean;
}) {
  const status = health?.status || "";
  const icon = status === "healthy" ? "✓" : status === "critical" ? "✕" : status === "warning" ? "!" : "·";
  const tone = status || "idle";
  const canFix = !!health?.canFix && !health?.workBuddyRunning;
  return (
    <div className={`db-health ${tone}`}>
      <div className="db-health-head">
        <span className="db-health-icon">{icon}</span>
        <div className="db-health-title">
          <strong>{L("数据库健康")}</strong>
          <span>{health?.headline || L("尚未检查")}</span>
        </div>
        <div className="db-health-actions">
          <button className="btn ghost small" disabled={busy} onClick={() => doAction("db-health")}>{L("重新检查")}</button>
          <button className="btn small" disabled={busy || !canFix} title={canFix ? "" : L("仅在 WorkBuddy 关闭且存在可安全清理的残留时可用")}
            onClick={() => doAction("db-fix")}>{L("修复数据库")}</button>
        </div>
      </div>
      {!!health?.details?.length && (
        <ul className="db-health-list">
          {health.details.map((d, i) => <li key={i}>{d}</li>)}
        </ul>
      )}
      {!!health?.suggestions?.length && (
        <ul className="db-health-list suggest">
          {health.suggestions.map((s, i) => <li key={i}>{s}</li>)}
        </ul>
      )}
      {fix && (
        <div className={`db-fix-result ${fix.ok ? "ok" : "err"}`}>
          {fix.ok ? `${L("已清理")} ${fix.renamed.length} ${L("个残留文件")}` : fix.message}
          {fix.backupDir && <span className="muted"> · {L("备份")}: {fix.backupDir}</span>}
        </div>
      )}
      {health?.workBuddyRunning && (
        <div className="db-health-note">{L("WorkBuddy 运行中，检查已跳过；完全退出后可重新检查。")}</div>
      )}
    </div>
  );
}

/* ------------------------------ 仪表盘 ------------------------------ */
function Dashboard({ v, doAction, onRefresh, busy, progress, dbHealth, dbFix }: {
  v: Verdict | null; doAction: any; onRefresh: any; busy: boolean; progress: ProgressState | null;
  dbHealth: DbHealth | null; dbFix: DbFixResult | null;
}) {
  const level = v?.level ?? "ok";
  const localAhead = !!v?.localAhead;
  const cloudAhead = !!v?.cloudAhead;
  const diverged = !!v?.diverged;
  const compressed = v?.compressed ?? 0;
  const pc = v?.processCount ?? 0;
  const localMachineEntry = (v?.machines ?? []).find((m) => m.machine === v?.localMachineName);

  const pullReason = diverged
    ? "双向都有新内容，单独拉取会丢失本机进度 → 请点「智能双向合并」"
    : compressed
      ? `检测到 ${compressed} 段压缩分叉，单独拉取会丢失一端对话 → 请点「智能双向合并」`
      : cloudAhead
      ? "云端有本机没有的新进度 → 推荐执行 PULL"
      : localAhead
        ? "本机有更新内容，此时拉取不会带来云端进度 → 请点「推送 PUSH」"
        : "本机与云端快照一致，无需拉取";
  const pushReason = diverged
    ? "双向都有新内容，单独推送会覆盖云端进度 → 请点「智能双向合并」"
    : compressed
      ? `检测到 ${compressed} 段压缩分叉，单独推送会覆盖一端对话 → 请点「智能双向合并」`
      : localAhead
      ? "推荐执行 · 本机进度可直接发布到云端"
      : cloudAhead
        ? "云端更新在前，请先拉取再推送"
        : "本机与云端快照一致，无需推送";

  return (
    <div className="dash">
      <div className={`verdict ${level}`}>
        <div className="verdict-icon">{level === "ok" ? "✓" : level === "warn" ? "!" : "✕"}</div>
        <div className="verdict-body">
          <h2>{v?.headline ?? L("正在检测本机与云端状态…")}</h2>
          <p>{v?.detail ?? "首次读取约需 3 秒，请稍候"}</p>
          {!!v?.blockers?.length && (
            <ul className="blockers">
              {v.blockers.map((b, i) => <li key={i}>{b}</li>)}
            </ul>
          )}
        </div>
        <button className="btn ghost small" onClick={onRefresh}>{L("刷新状态")}</button>
      </div>

      <DbHealthCard health={dbHealth} fix={dbFix} doAction={doAction} busy={busy} />

      <div className="section-title">{L("设备信息")}</div>
      <div className="info-grid">
        <InfoCard label="设备名称" value={v?.localMachineName || "—"} hint="本机" />
        <InfoCard label="云端快照" value={v?.snapshot?.cloud || "—"} hint={v?.snapshot?.machine || ""} />
        <InfoCard label="同步状态" value={v?.inSync ? "已同步" : "未同步"} hint={v?.inSync ? "快照一致" : "存在分歧"} tone={v?.inSync ? "ok" : "warn"} />
        <InfoCard label="最近推送" value={v?.lastPush?.machine || "—"} hint={v?.lastPush?.time || ""} />
      </div>

      <div className="mid-row">
        <div className="panel">
          <div className="section-title">{L("资源监控")}</div>
          <div className="gauges">
            <Gauge label="本机对话" value={localMachineEntry?.count ?? 0} unit="条" pct={Math.min(100, (localMachineEntry?.count ?? 0) / 3)} />
            <Gauge label="本机备份" value={3} unit="份" pct={30} />
            <Gauge label="技能" value={v?.skills ?? 0} unit="个" pct={Math.min(100, (v?.skills ?? 0) * 5)} />
          </div>
          <div className="path-row"><span>本地项目</span><code>{v?.localShow || "—"}</code></div>
          <div className="path-row"><span>云端项目</span><code>{v?.cloudShow || "—"}</code></div>
        </div>
        <div className="panel">
          <div className="section-title">{L("各设备操作记录")}</div>
          <div className="machine-list">
            {(v?.machines ?? []).map((m, i) => (
              <div className="machine-row" key={i}>
                <span className="machine-dot" />
                <strong>{m.machine}</strong>
                <span className="muted">{m.count ?? "—"} 条</span>
                <span className="muted right">{m.last ?? "—"}</span>
              </div>
            ))}
            {!v?.machines?.length && <div className="empty">{L("暂无记录")}</div>}
          </div>
        </div>
      </div>

      <div className="section-title">{L("同步操作")}</div>
      <div className="action-grid">
        <ActionCard
          title="拉取 PULL" desc={pullReason} tone={cloudAhead ? "rec" : "dim"}
          disabled={pc > 0} disabledReason={pc > 0 ? "请先关闭 WorkBuddy（顶部按钮）" : ""}
          active={busy && progress?.action === "pull"} progress={progressPercent(progress, "pull")}
          onClick={() => doAction("pull")}
        />
        <ActionCard
          title="推送 PUSH" desc={pushReason} tone={localAhead ? "rec" : "dim"}
          disabled={pc > 0} disabledReason={pc > 0 ? "请先关闭 WorkBuddy（顶部按钮）" : ""}
          active={busy && progress?.action === "push"} progress={progressPercent(progress, "push")}
          onClick={() => doAction("push")}
        />
        <ActionCard
          title="智能双向合并" desc={diverged ? "存在分叉：两端各留一份后继续合并，不丢数据" : "拉取云端 + 补回本机独有会话 + 推送，全程自动备份"} tone="primary"
          disabled={pc > 0} disabledReason={pc > 0 ? "请先关闭 WorkBuddy（顶部按钮）" : ""}
          active={busy && progress?.action === "merge"} progress={progressPercent(progress, "merge")}
          onClick={() => doAction("merge")}
        />
        <ActionCard
          title="强制推送" desc="跳过冲突守卫，仅在确认本机数据最新时使用" tone="danger"
          disabled={pc > 0} disabledReason={pc > 0 ? "请先关闭 WorkBuddy（顶部按钮）" : ""}
          active={busy && progress?.action === "push"} progress={progressPercent(progress, "push")}
          onClick={() => doAction("push", { force: true })}
        />
      </div>
    </div>
  );
}

function InfoCard({ label, value, hint, tone }: { label: string; value: string; hint?: string; tone?: string }) {
  return (
    <div className={`info-card ${tone || ""}`}>
      <div className="info-label">{label}</div>
      <div className="info-value" title={value}>{value}</div>
      <div className="info-hint">{hint || ""}</div>
    </div>
  );
}

function Gauge({ label, value, unit, pct }: { label: string; value: number; unit: string; pct: number }) {
  const deg = Math.max(0, Math.min(360, pct * 3.6));
  return (
    <div className="gauge">
      <div className="gauge-ring" style={{ background: `conic-gradient(var(--accent) ${deg}deg, var(--track) ${deg}deg)` }}>
        <div className="gauge-inner"><strong>{value}</strong><span>{unit}</span></div>
      </div>
      <span className="gauge-label">{label}</span>
    </div>
  );
}

function ActionCard({ title, desc, tone, disabled, disabledReason, onClick, active, progress }: {
  title: string; desc: string; tone: string; disabled?: boolean; disabledReason?: string; onClick: () => void;
  active?: boolean; progress?: number;
}) {
  return (
    <button className={`action-card ${tone} ${disabled ? "disabled" : ""} ${active ? "running" : ""}`} onClick={onClick} disabled={disabled}>
      <div className="action-title">{title}{active && <span className="card-spinner">◌</span>}</div>
      <div className="action-desc">
        {active && progress !== undefined ? `执行中 ${progress}% · 请稍候` : disabled ? disabledReason : desc}
      </div>
      {active && <div className="card-progress"><div style={{ width: `${progress ?? 0}%` }} /></div>}
    </button>
  );
}

/* ------------------------------ 对话校验 ------------------------------ */
function VerifyView({ doAction }: { doAction: any }) {
  const [items, setItems] = useState<any[]>([]);
  const [ran, setRan] = useState(false);
  const run = async (deep: boolean) => {
    const r = await doAction("verify", { deep });
    if (r?.ok && r.data) setItems(r.data.Items ?? r.data.items ?? []);
    setRan(true);
  };
  return (
    <div className="view">
      <div className="view-head">
        <div><h2>{L("对话校验")}</h2><p>{L("对比本地与云端 jsonl 行数，找出缺失或被回滚的对话")}</p></div>
        <div className="row">
          <button className="btn" onClick={() => run(false)}>{L("快速校验")}</button>
          <button className="btn primary" onClick={() => run(true)}>{L("深度校验")}</button>
        </div>
      </div>
      {ran ? (
        <div className="table-wrap">
          <table>
            <thead><tr><th>{L("对话")}</th><th>{L("本地")}</th><th>{L("云端")}</th><th>{L("判定")}</th><th>{L("说明")}</th></tr></thead>
            <tbody>
              {items.map((it, i) => (
                <tr key={i}><td className="path">{it.RelPath || it.relPath}</td><td>{it.Local ?? it.local}</td><td>{it.Cloud ?? it.cloud}</td><td><span className={`tag ${it.Category || it.category}`}>{it.Category || it.category}</span></td><td>{it.Detail || it.detail}</td></tr>
              ))}
              {!items.length && <tr><td colSpan={5} className="empty">{L("未发现差异")}</td></tr>}
            </tbody>
          </table>
        </div>
      ) : <div className="placeholder">{L("点击上方按钮开始校验")}</div>}
    </div>
  );
}

/* ------------------------------ 同步操作 ------------------------------ */
function SyncView({ doAction, busy, logs, v, progress, dbHealth }: {
  doAction: any; busy: boolean; logs: string[]; v: Verdict | null; progress: ProgressState | null;
  dbHealth: DbHealth | null;
}) {
  return (
    <div className="view">
      <div className="view-head">
        <div><h2>{L("同步操作")}</h2><p>{L("所有操作均有自动备份，执行前请确认 WorkBuddy 已完全退出")}</p></div>
        <button className="btn ghost small" onClick={() => doAction("restoresessions")}>{L("恢复会话记录")}</button>
      </div>
      <div className="action-grid compact">
        <ActionCard title="拉取 PULL" desc="用云端快照更新本机" tone="dim" active={busy && progress?.action === "pull"} progress={progressPercent(progress, "pull")} onClick={() => doAction("pull")} />
        <ActionCard title="推送 PUSH" desc="把本机数据发布到云端" tone="dim" active={busy && progress?.action === "push"} progress={progressPercent(progress, "push")} onClick={() => doAction("push")} />
        <ActionCard title="智能双向合并" desc="双向分歧时首选" tone="primary" active={busy && progress?.action === "merge"} progress={progressPercent(progress, "merge")} onClick={() => doAction("merge")} />
        <ActionCard title="修复分组归属" desc="分组认领到本机并清理重复" tone="dim" active={busy && progress?.action === "fixgroups"} progress={progressPercent(progress, "fixgroups")} onClick={() => doAction("fixgroups")} />
        <ActionCard title="修复项目目录" desc="修正 slug 不匹配的目录名" tone="dim" active={busy && progress?.action === "fixdir"} progress={progressPercent(progress, "fixdir")} onClick={() => doAction("fixdir")} />
        <ActionCard title="数据库健康检查" desc={dbHealth?.headline || "只读检查数据库残留锁文件"} tone={dbHealth?.status === "warning" ? "rec" : "dim"} active={busy && progress?.action === "db-health"} progress={progressPercent(progress, "db-health")} onClick={() => doAction("db-health")} />
        <ActionCard title="修复数据库" desc="关闭 WorkBuddy 后清理残留锁文件（先备份）" tone={dbHealth?.canFix ? "rec" : "dim"} disabled={!dbHealth?.canFix} disabledReason={dbHealth?.workBuddyRunning ? "请先关闭 WorkBuddy" : "未发现可安全清理的残留"} active={busy && progress?.action === "db-fix"} progress={progressPercent(progress, "db-fix")} onClick={() => doAction("db-fix")} />
        <ActionCard title="强制推送" desc="跳过守卫，谨慎使用" tone="danger" active={busy && progress?.action === "push"} progress={progressPercent(progress, "push")} onClick={() => doAction("push", { force: true })} />
      </div>
      <div className="log-panel">
        <div className="log-head">执行日志 {busy && <span className="pulse">运行中…</span>}</div>
        <div className="log-body">
          {logs.length ? logs.map((l, i) => <div key={i} className="log-line">{l}</div>) : <div className="muted">暂无日志</div>}
        </div>
      </div>
    </div>
  );
}

/* ------------------------------ 通用查询 ------------------------------ */
function useQuery(action: string) {
  const [data, setData] = useState<any>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const load = useCallback(async () => {
    setLoading(true);
    setError("");
    try {
      const r = await runAction(action);
      if (r.ok) setData(r.data ?? null);
      else setError(r.error || "读取失败");
    } catch (e: any) {
      setError(String(e?.message || e));
    } finally {
      setLoading(false);
    }
  }, [action]);
  useEffect(() => { void load(); }, [load]);
  return { data, loading, error, reload: load };
}

function QueryState({ loading, error }: { loading: boolean; error: string }) {
  if (loading) return <div className="placeholder">读取中…</div>;
  if (error) return <div className="placeholder err">{error}</div>;
  return null;
}

/* ------------------------------ 操作记录 ------------------------------ */
function AuditView() {
  const { data, loading, error, reload } = useQuery("audit");
  const [machine, setMachine] = useState("");
  const [act, setAct] = useState("");
  const [kw, setKw] = useState("");
  const items: any[] = data?.Items ?? data?.items ?? [];
  const machines = Array.from(new Set(items.map((i) => String(i.Machine ?? i.machine ?? "—"))));
  const actions = Array.from(new Set(items.map((i) => String(i.Action ?? i.action ?? "—"))));
  const filtered = items.filter((i) => {
    const m = String(i.Machine ?? i.machine ?? "");
    const a = String(i.Action ?? i.action ?? "");
    if (machine && m !== machine) return false;
    if (act && a !== act) return false;
    if (kw && !`${m} ${a} ${i.Summary ?? i.summary ?? ""} ${i.Snapshot ?? i.snapshot ?? ""}`.toLowerCase().includes(kw.toLowerCase())) return false;
    return true;
  });
  const exportCsv = () => {
    const head = "时间,设备,动作,结果,耗时(秒),快照,摘要";
    const rows = filtered.map((i) => [
      i.Time ?? i.time, i.Machine ?? i.machine, i.Action ?? i.action, i.Result ?? i.result,
      i.ElapsedSec ?? i.elapsedSec, i.Snapshot ?? i.snapshot, i.Summary ?? i.summary,
    ].map((x) => `"${String(x ?? "").replace(/"/g, '""')}"`).join(","));
    const blob = new Blob(["\ufeff" + [head, ...rows].join("\r\n")], { type: "text/csv;charset=utf-8" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `sync-audit-${new Date().toISOString().slice(0, 10)}.csv`;
    a.click();
    URL.revokeObjectURL(url);
  };
  return (
    <div className="view">
      <div className="view-head">
        <div><h2>{L("操作记录")}</h2><p>{L("汇总所有设备的操作历史（按机器分文件，避免 OneDrive 冲突）")}</p></div>
        <div className="row">
          <select value={machine} onChange={(e) => setMachine(e.target.value)}>
            <option value="">{L("全部设备")}</option>
            {machines.map((m) => <option key={m} value={m}>{m}</option>)}
          </select>
          <select value={act} onChange={(e) => setAct(e.target.value)}>
            <option value="">{L("全部动作")}</option>
            {actions.map((a) => <option key={a} value={a}>{a}</option>)}
          </select>
          <input className="filter-input" value={kw} onChange={(e) => setKw(e.target.value)} placeholder={L("搜索摘要")} />
          <button className="btn ghost small" onClick={exportCsv}>{L("导出 CSV")}</button>
          <button className="btn ghost small" onClick={reload}>{L("刷新")}</button>
        </div>
      </div>
      <QueryState loading={loading} error={error} />
      {!loading && !error && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>{L("时间")}</th><th>{L("设备")}</th><th>{L("动作")}</th><th>{L("结果")}</th><th>{L("耗时")}</th><th>{L("快照")}</th><th>{L("摘要")}</th></tr></thead>
            <tbody>
              {filtered.map((i, n) => (
                <tr key={n}>
                  <td>{i.Time ?? i.time}</td>
                  <td>{i.Machine ?? i.machine}</td>
                  <td>{i.Action ?? i.action}</td>
                  <td><span className={`tag ${i.Result === "fail" || i.result === "fail" ? "error" : "ok"}`}>{i.Result ?? i.result}</span></td>
                  <td>{i.ElapsedSec ?? i.elapsedSec}s</td>
                  <td className="path">{i.Snapshot ?? i.snapshot}</td>
                  <td>{i.Summary ?? i.summary}</td>
                </tr>
              ))}
              {!filtered.length && <tr><td colSpan={7} className="empty">{L("暂无记录")}</td></tr>}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

/* ------------------------------ 备份管理 ------------------------------ */
function BackupView({ doAction }: { doAction: any }) {
  const { data, loading, error, reload } = useQuery("backups");
  const [preview, setPreview] = useState<any[] | null>(null);
  const backups: any[] = data?.Backups ?? data?.backups ?? [];
  const plan: any[] = data?.Plan ?? data?.plan ?? [];
  const keepLocal = data?.KeepLocal ?? data?.keepLocal ?? 3;
  const keepCloud = data?.KeepCloud ?? data?.keepCloud ?? 3;
  const runCleanup = async (execute: boolean) => {
    const r = await doAction(execute ? "cleanup-run" : "cleanup-preview");
    if (!r?.ok) return;
    if (execute) { setPreview(null); await reload(); }
    else setPreview(r.data?.Plan ?? r.data?.plan ?? []);
  };
  return (
    <div className="view">
      <div className="view-head">
        <div><h2>{L("备份管理")}</h2><p>{t("本机保留最近 {a} 份、云端保留最近 {b} 份；pinned 的备份永不清理", {a: keepLocal, b: keepCloud})}</p></div>
        <div className="row">
          <button className="btn ghost" onClick={() => runCleanup(false)}>{L("预览清理")}</button>
          <button className="btn danger" onClick={() => runCleanup(true)}>{L("执行清理")}</button>
          <button className="btn ghost small" onClick={reload}>刷新</button>
        </div>
      </div>
      <QueryState loading={loading} error={error} />
      {!loading && !error && (
        <>
          <div className="section-title">{L("现有备份")}</div>
          <div className="table-wrap">
            <table>
              <thead><tr><th>{L("位置")}</th><th>{L("名称")}</th><th>{L("时间")}</th><th>{L("大小")}</th><th>{L("文件数")}</th><th>{L("标记")}</th></tr></thead>
              <tbody>
                {backups.map((b, i) => (
                  <tr key={i}>
                    <td>{b.Label ?? b.label}</td>
                    <td className="path">{b.Name ?? b.name}</td>
                    <td>{b.Time ?? b.time}</td>
                    <td>{b.SizeText ?? b.sizeText}</td>
                    <td>{b.Files ?? b.files}</td>
                    <td>{b.Pinned || b.pinned ? <span className="tag ok">pinned</span> : "—"}</td>
                  </tr>
                ))}
                {!backups.length && <tr><td colSpan={6} className="empty">{L("暂无备份")}</td></tr>}
              </tbody>
            </table>
          </div>
          <div className="section-title">{L("清理计划")}</div>
          <div className="plan-grid">
            {(preview ?? plan).map((p, i) => (
              <div className="plan-card" key={i}>
                <strong>{p.Label ?? p.label}</strong>
                <span>共 {p.Total ?? p.total} 份 · 保留 {p.Keep ?? p.keep} 份</span>
                <span className="warn-text">待清理 {p.Delete ?? p.delete} 份 · 可释放 {p.FreeText ?? p.freeText}</span>
              </div>
            ))}
            {!(preview ?? plan).length && <div className="placeholder">{L("当前无需清理的备份")}</div>}
          </div>
        </>
      )}
    </div>
  );
}

/* ------------------------------ 问题处置 ------------------------------ */
function RunbookView({ doAction }: { doAction: any }) {
  const { data, loading, error } = useQuery("rules");
  const [q, setQ] = useState("");
  const [openId, setOpenId] = useState<string | null>(null);
  const rules: any[] = data?.Rules ?? data?.rules ?? [];
  const filtered = rules.filter((r) => !q ||
    `${r.title ?? ""} ${r.cause ?? ""} ${r.hint ?? ""} ${(r.steps ?? []).join(" ")}`.toLowerCase().includes(q.toLowerCase()));
  const runnable = (a: string) => ["pull", "push", "forcepush", "merge", "fixgroups", "fixdir", "restoresessions"].includes(a);
  const run = (r: any) => {
    const a = String(r.action ?? "none");
    if (a === "forcepush") doAction("push", { force: true });
    else if (runnable(a)) doAction(a);
  };
  return (
    <div className="view">
      <div className="view-head">
        <div><h2>{L("问题处置")}</h2><p>{L("内置历史遇到的全部问题与标准处置步骤（读取自 rules.json）")}</p></div>
        <input className="filter-input" value={q} onChange={(e) => setQ(e.target.value)} placeholder={L("搜索问题")} />
      </div>
      <QueryState loading={loading} error={error} />
      {!loading && !error && (
        <div className="rule-list">
          {filtered.map((r, i) => {
            const id = String(r.id ?? i);
            const open = openId === id;
            const a = String(r.action ?? "none");
            return (
              <div className={`rule-card ${open ? "open" : ""}`} key={id}>
                <button className="rule-head" onClick={() => setOpenId(open ? null : id)}>
                  <span className={`tag ${r.severity === "error" ? "error" : "warn"}`}>{r.severity === "error" ? L("错误") : L("提醒")}</span>
                  <strong>{r.title ?? id}</strong>
                  <span className="rule-arrow">{open ? "▾" : "▸"}</span>
                </button>
                {open && (
                  <div className="rule-body">
                    {r.cause && <p><b>{L("原因：")}</b>{r.cause}</p>}
                    {r.hint && <p><b>{L("建议：")}</b>{r.hint}</p>}
                    {!!(r.steps ?? []).length && (
                      <ol>{r.steps.map((s: string, n: number) => <li key={n}>{s}</li>)}</ol>
                    )}
                    {runnable(a) && <button className="btn primary small" onClick={() => run(r)}>{L("执行对应操作")}</button>}
                  </div>
                )}
              </div>
            );
          })}
          {!filtered.length && <div className="placeholder">{L("没有匹配的问题")}</div>}
        </div>
      )}
    </div>
  );
}

/* ------------------------------ 使用说明 ------------------------------ */
function HelpView() {
  const [doc, setDoc] = useState<any>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  useEffect(() => {
    let alive = true;
    setLoading(true);
    setError("");
    void runAction("doc-get", { extra: { name: "help" } }).then((r) => {
      if (!alive) return;
      if (r.ok && r.data) setDoc(r.data);
      else setError(r.error || L("文档加载失败"));
    }).catch((e) => {
      if (alive) setError(String(e));
    }).finally(() => { if (alive) setLoading(false); });
    return () => { alive = false; };
  }, []);
  const sections: any[] = doc?.Sections ?? [];
  return (
    <div className="view">
      <div className="view-head">
        <div>
          <h2>{doc?.Title || L("使用说明")}</h2>
          <p>
            {doc?.Subtitle || L("换机流程、标准操作顺序、常见问题")}
            {doc?.Source ? ` · ${L("来源")}：${doc.Source}${doc.Updated ? ` · ${L("已更新")}` : ""}` : ""}
          </p>
        </div>
      </div>
      {loading && <div className="placeholder">{L("正在获取说明文档…")}</div>}
      {!loading && error && <div className="placeholder warn-text">{error}</div>}
      {!loading && !error && (
        <div className="help-list">
          {sections.map((s, i) => (
            <div className="help-card" key={i}>
              <h3>{s.title ?? `${L("第")} ${i + 1} ${L("节")}`}</h3>
              {(s.body ?? []).map((p: string, n: number) => <p key={`b${n}`}>{p}</p>)}
              {!!(s.steps ?? []).length && (
                <ol>{s.steps.map((step: string, n: number) => <li key={`s${n}`}>{step}</li>)}</ol>
              )}
            </div>
          ))}
          {!sections.length && <div className="placeholder">{L("暂无说明内容")}</div>}
        </div>
      )}
    </div>
  );
}

/* ------------------------------ 自动更新 ------------------------------ */
function UpdateView({ updateInfo, onCheckUpdate, onApplyUpdate, updating, checking, appVersion, progress }: {
  updateInfo: UpdateInfo | null;
  onCheckUpdate: () => void;
  onApplyUpdate: () => void;
  updating: boolean;
  checking: boolean;
  appVersion: string;
  progress: ProgressState | null;
}) {
  const { data, loading, error, reload } = useQuery("config-get");
  const [form, setForm] = useState<any>(null);
  const [msg, setMsg] = useState("");
  const [saving, setSaving] = useState(false);
  const [sourceOptions, setSourceOptions] = useState<any[]>([]);
  const autoChecked = useRef(false);
  useEffect(() => { if (data) setForm(data); }, [data]);
  useEffect(() => {
    let alive = true;
    runAction("update-sources").then((r) => {
      if (alive && r.ok && r.data) {
        setSourceOptions(Array.isArray(r.data.Sources) ? r.data.Sources : []);
      }
    }).catch(() => { });
    return () => { alive = false; };
  }, []);
  useEffect(() => {
    if (autoChecked.current) return;
    autoChecked.current = true;
    onCheckUpdate();
  }, [onCheckUpdate]);

  const set = (k: string, v: any) => setForm((f: any) => ({ ...(f || {}), [k]: v }));
  const saveSource = async () => {
    if (!form) return;
    setSaving(true);
    setMsg("");
    try {
      const r = await runAction("config-set", {
        extra: {
          updateSource: String(form.UpdateSource ?? form.updateSource ?? "auto"),
          updateCustomMirror: String(form.UpdateCustomMirror ?? form.updateCustomMirror ?? ""),
        },
      });
      setMsg(r.ok ? L("✓ 已保存") : `保存失败：${r.error}`);
      if (r.ok) { await reload(); onCheckUpdate(); }
    } catch (e: any) {
      setMsg(`保存失败：${e?.message || e}`);
    } finally {
      setSaving(false);
    }
  };
  const useSource = async (s: UpdateSourceProbe) => {
    if (!s.ok || saving) return;
    setSaving(true);
    try {
      const r = await runAction("config-set", { extra: { updateSource: s.id } });
      if (r.ok) {
        setForm((f: any) => ({ ...(f || {}), UpdateSource: s.id }));
        setMsg(L("✓ 已保存"));
        await reload();
        onCheckUpdate();
      } else {
        setMsg(`保存失败：${r.error}`);
      }
    } catch (e: any) {
      setMsg(`保存失败：${e?.message || e}`);
    } finally {
      setSaving(false);
    }
  };

  return (
    <div className="view update-view">
      <div className="view-head">
        <div><h2>{L("自动更新")}</h2><p>{L("检查 GitHub 官方与镜像源，下载并安装最新版本")}</p></div>
      </div>

      <div className="settings-card update-card">
        <div className="setting-head"><strong>{L("版本状态")}</strong></div>
        <div className="setting-row">
          <div><strong>{L("当前版本")}</strong><span>{appVersion || updateInfo?.localVersion || "—"}</span></div>
        </div>
        <div className="setting-row">
          <div>
            <strong>{L("最新版本")}</strong>
            <span>
              {updateInfo?.hasUpdate
                ? `${updateInfo.remoteStampText}${updateInfo.remoteTime ? " · " + updateInfo.remoteTime : ""}`
                : updateInfo?.ok ? L("已是最新版本") : "—"}
            </span>
            {updateInfo?.githubError ? (
              <span className="hint-text">{L("GitHub 官方不可用，已尝试镜像源")}</span>
            ) : null}
          </div>
        </div>
        <div className="setting-row source-row">
          <div>
            <strong>{L("当前下载源")}</strong>
            <span>{L("检查更新时并行测试所有源的延迟，下载失败会自动尝试其它源")}</span>
          </div>
          <span className="source-summary">
            {updateInfo
              ? `${updateInfo.sourceName || updateInfo.source || "—"}${updateInfo.autoSelected ? " · " + L("自动选择") : ""}`
              : "—"}
          </span>
        </div>
        {updating && progress?.action === "update-apply" && (
          <div className="update-download">
            <div className="download-head">
              <span>{L("正在下载安装包")}</span>
              <span>{progress.label || `${progressPercent(progress)}%`}</span>
            </div>
            <div className="progress-track"><div className="progress-fill" style={{ width: `${progressPercent(progress)}%` }} /></div>
          </div>
        )}
        <div className="setting-foot">
          <span className="hint-text">
            {updateInfo?.checkedAt ? `${L("检查于")} ${new Date(updateInfo.checkedAt).toLocaleString()}` : ""}
          </span>
          <div className="update-btns">
            <button className="btn ghost" onClick={onCheckUpdate} disabled={updating || checking || saving}>
              {checking ? L("检测中…") : L("检查更新")}
            </button>
            {updateInfo?.hasUpdate && (
              <button className="btn primary" onClick={onApplyUpdate} disabled={updating}>
                {updating ? L("更新中…") : L("立即更新")}
              </button>
            )}
          </div>
        </div>
      </div>

      <div className="settings-card">
        <div className="setting-head"><strong>{L("更新源设置")}</strong></div>
        <QueryState loading={loading} error={error} />
        {!loading && !error && form && (
          <>
            <div className="setting-row">
              <div><strong>{L("更新源")}</strong><span>{L("选择 GitHub 原始地址、镜像，或自动选择延迟最低的源")}</span></div>
              <select value={form.UpdateSource ?? form.updateSource ?? "auto"} onChange={(e) => set("UpdateSource", e.target.value)}>
                <option value="auto">{L("自动（延迟最低）")}</option>
                {sourceOptions.map((s) => (
                  <option key={s.Id} value={s.Id}>{s.Name}</option>
                ))}
              </select>
            </div>
            <div className="setting-row">
              <div><strong>{L("自定义镜像地址")}</strong><span>{L("例如 https://gh-proxy.com/；留空则不启用")}</span></div>
              <input
                type="text"
                value={form.UpdateCustomMirror ?? form.updateCustomMirror ?? ""}
                onChange={(e) => set("UpdateCustomMirror", e.target.value)}
                placeholder="https://gh-proxy.com/"
                style={{ width: 280 }}
              />
            </div>
            <div className="setting-foot">
              <span className={msg.startsWith("✓") ? "ok-text" : "warn-text"}>{msg}</span>
              <button className="btn primary" onClick={saveSource} disabled={saving}>
                {saving ? L("保存中…") : L("保存设置")}
              </button>
            </div>
          </>
        )}
      </div>

      <div className="settings-card">
        <div className="setting-head">
          <strong>{L("镜像延迟")}</strong>
          <span className="hint-text">
            {L("检查更新时并行测试；jsDelivr 类 CDN 只代理仓库 raw 文件，不能下载 Release 安装包，因此未列入更新源")}
          </span>
        </div>
        {updateInfo?.sources?.length ? (
          <div className="source-table-wrap">
            <table className="source-table">
              <thead>
                <tr>
                  <th>#</th>
                  <th>{L("地址")}</th>
                  <th>{L("延迟")}</th>
                  <th>{L("状态")}</th>
                  <th>{L("操作")}</th>
                </tr>
              </thead>
              <tbody>
                {updateInfo.sources.map((s, i) => (
                  <tr key={s.id} className={s.ok ? "source-ok" : "source-bad"}>
                    <td>{i + 1}</td>
                    <td>
                      <code>{s.name}</code>
                      <small>{s.prefix || "raw.githubusercontent.com"}</small>
                    </td>
                    <td>
                      <span className={`latency-pill ${s.ok ? "ok" : "bad"}`}>
                        {s.ok ? `${s.latencyMs} ms` : "—"}
                      </span>
                    </td>
                    <td>{s.ok ? L("可用") : (s.error || L("不可用"))}</td>
                    <td>
                      <button className="btn ghost small" disabled={!s.ok || saving} onClick={() => void useSource(s)}>
                        {L("使用")}
                      </button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <div className="placeholder">{L("点击「检查更新」后显示各源延迟")}</div>
        )}
      </div>
    </div>
  );
}

/* ------------------------------ 设置 ------------------------------ */
function SettingsView() {
  const { data, loading, error, reload } = useQuery("config-get");
  const [form, setForm] = useState<any>(null);
  const [msg, setMsg] = useState("");
  const [saving, setSaving] = useState(false);
  const [closeAction, setCloseAction] = useState<string>("exit");
  useEffect(() => { if (data) setForm(data); }, [data]);
  // 关闭窗口行为存于 Rust settings.json，与 PowerShell 配置分离，切换即时生效。
  useEffect(() => {
    if (!isTauri) return;
    invoke<any>("get_settings")
      .then((s) => setCloseAction(s.close_action === "tray" ? "tray" : "exit"))
      .catch(() => { });
  }, []);
  const changeCloseAction = async (v: string) => {
    setCloseAction(v);
    if (!isTauri) return;
    try {
      const s = await invoke<any>("get_settings");
      await invoke("save_settings", { settings: { ...s, close_action: v } });
      setMsg("✓ " + L("已切换，下次关闭窗口生效"));
    } catch (e: any) {
      setMsg(`保存失败：${e?.message || e}`);
    }
  };
  const set = (k: string, v: any) => setForm((f: any) => ({ ...f, [k]: v }));
  const save = async () => {
    if (!form) return;
    setSaving(true);
    setMsg("");
    try {
      const r = await runAction("config-set", {
        extra: {
          keepLocalBackups: Number(form.KeepLocal ?? form.keepLocal),
          keepCloudBackups: Number(form.KeepCloud ?? form.keepCloud),
          deepVerifyByDefault: !!form.DeepVerifyDefault,
          confirmBeforeWrite: !!form.ConfirmBeforeWrite,
          includeSettings: !!form.IncludeSettings,
          includeCache: !!form.IncludeCache,
          autoRefreshSeconds: Number(form.AutoRefresh),
          autoFixDb: !!form.AutoFixDb,
          wbExitReminder: !!form.WbExitReminder,
          wbExitReminderStyle: String(form.WbExitReminderStyle || "inapp"),
        },
      });
      // 同步根目录属于本机设置，写入 settings.json（桥接环境变量据此注入）
      if (r.ok && isTauri && form.SyncRoot !== undefined) {
        const cur = await invoke<any>("get_settings");
        await invoke("save_settings", { settings: { ...cur, sync_root: String(form.SyncRoot || "") } });
      }
      setMsg(r.ok ? "✓ 已保存" : `保存失败：${r.error}`);
      if (r.ok) {
        await reload();
        window.dispatchEvent(new Event("wbsync-config-changed"));
      }
    } catch (e: any) {
      setMsg(`保存失败：${e?.message || e}`);
    } finally {
      setSaving(false);
    }
  };
  const pickCloud = async () => {
    if (!isTauri) return;
    const selected = await open({ directory: true, multiple: false, title: "重新选择云端同步目录" });
    if (typeof selected !== "string") return;
    const v = await invoke<any>("validate_cloud_dir", { path: selected });
    if (!v.valid) { setMsg("⚠ 该目录未找到同步脚本或状态文件，请确认选对"); return; }
    const s = await invoke<any>("get_settings");
    await invoke("save_settings", { settings: { ...s, cloud_dir: selected } });
    setForm((f: any) => ({ ...f, CloudDir: selected }));
    setMsg("✓ 云端目录已更新，请刷新状态");
  };
  return (
    <div className="view">
      <div className="view-head"><div><h2>{L("设置")}</h2><p>{L("同步行为的全局配置（保存在本机，不上传云端）")}</p></div></div>
      <QueryState loading={loading} error={error} />
      {!loading && !error && form && (
        <div className="settings-card">
          <div className="setting-row">
            <div><strong>{L("云端同步目录")}</strong><span>{L("所有设备必须指向同一目录")}</span></div>
            <div className="row">
              <code>{form.CloudDir ?? form.cloudDir ?? "—"}</code>
              <button className="btn ghost small" onClick={pickCloud}>{L("重新选择…")}</button>
            </div>
          </div>
          <div className="setting-row">
            <div><strong>同步根目录</strong><span>OneDrive 根目录；留空时按旧逻辑推导（兼容老配置）</span></div>
            <div className="row">
              <input type="text" value={form.SyncRoot ?? ""} onChange={(e) => set("SyncRoot", e.target.value)} placeholder="例如 D:/OneDrive" style={{width:180}} />
            </div>
          </div>
          <div className="setting-row">
            <div><strong>{L("本机备份保留份数")}</strong><span>{L("超出份数的备份在清理时优先删除，pinned 不受影响")}</span></div>
            <input type="number" min="1" max="50" value={form.KeepLocal ?? form.keepLocal ?? 3} onChange={(e) => set("KeepLocal", e.target.value)} />
          </div>
          <div className="setting-row">
            <div><strong>{L("云端备份保留份数")}</strong><span>{L("同上，针对云端备份目录")}</span></div>
            <input type="number" min="1" max="50" value={form.KeepCloud ?? form.keepCloud ?? 3} onChange={(e) => set("KeepCloud", e.target.value)} />
          </div>
          <div className="setting-row">
            <div><strong>{L("默认深度校验")}</strong><span>{L("校验时逐行验证对话前缀，更准但更慢")}</span></div>
            <input type="checkbox" checked={!!form.DeepVerifyDefault} onChange={(e) => set("DeepVerifyDefault", e.target.checked)} />
          </div>
          <div className="setting-row">
            <div><strong>{L("写操作前二次确认")}</strong><span>{L("拉取/推送/合并前再确认一次")}</span></div>
            <input type="checkbox" checked={!!form.ConfirmBeforeWrite} onChange={(e) => set("ConfirmBeforeWrite", e.target.checked)} />
          </div>
          <div className="setting-row">
            <div><strong>{L("包含设置文件")}</strong><span>{L("同步时带上 WorkBuddy 设置")}</span></div>
            <input type="checkbox" checked={!!form.IncludeSettings} onChange={(e) => set("IncludeSettings", e.target.checked)} />
          </div>
          <div className="setting-row">
            <div><strong>{L("包含缓存")}</strong><span>{L("同步时带上缓存目录（通常不需要）")}</span></div>
            <input type="checkbox" checked={!!form.IncludeCache} onChange={(e) => set("IncludeCache", e.target.checked)} />
          </div>
          <div className="setting-row">
            <div><strong>{L("状态自动刷新间隔")}</strong><span>{L("0 表示不自动刷新")}</span></div>
            <input type="number" min="0" max="3600" value={form.AutoRefresh ?? 0} onChange={(e) => set("AutoRefresh", e.target.value)} />
          </div>
          <div className="setting-row">
            <div><strong>{L("自动修复数据库残留")}</strong><span>{L("启动时及同步操作后检查；发现可安全清理的残留时自动备份并改名，绝不删除数据")}</span></div>
            <input type="checkbox" checked={!!form.AutoFixDb} onChange={(e) => set("AutoFixDb", e.target.checked)} />
          </div>
          <div className="setting-row">
            <div><strong>{L("WorkBuddy 退出提醒开关")}</strong><span>{L("检测到 WorkBuddy 完全退出后提醒及时推送对话改动")}</span></div>
            <input type="checkbox" checked={!!form.WbExitReminder} onChange={(e) => set("WbExitReminder", e.target.checked)} />
          </div>
          <div className="setting-row">
            <div><strong>{L("WorkBuddy 退出提醒样式")}</strong><span>{L("客户端内显示弹窗，或使用 Windows 原生通知")}</span></div>
            <select
              value={form.WbExitReminderStyle || "inapp"}
              disabled={!form.WbExitReminder}
              onChange={(e) => set("WbExitReminderStyle", e.target.value)}
            >
              <option value="inapp">{L("客户端内提醒")}</option>
              <option value="windows">{L("Windows 原生弹窗")}</option>
            </select>
          </div>
          <div className="setting-row">
            <div><strong>{L("关闭窗口时")}</strong><span>{L("关闭窗口后继续后台运行，从托盘图标退出")}</span></div>
            <select value={closeAction} onChange={(e) => void changeCloseAction(e.target.value)}>
              <option value="exit">{L("退出程序")}</option>
              <option value="tray">{L("隐藏到托盘")}</option>
            </select>
          </div>
          <div className="setting-foot">
            <span className={msg.startsWith("✓") ? "ok-text" : "warn-text"}>{msg}</span>
            <button className="btn primary" onClick={save} disabled={saving}>{saving ? L("保存中…") : L("保存设置")}</button>
          </div>
        </div>
      )}

    </div>
  );
}

/* ------------------------------ 首次启动向导 ------------------------------ */
interface ProbeResult {
  state: "fresh" | "historical" | "configured";
  configured: boolean;
  hasHistory: boolean;
  historySignals: string[];
  recommendedCloudDir: string;
  cloudCandidates: any[];
  localRoot: string;
  localFormat: { version: string; compatible: string; detail: string; jsonlCount: number };
  machineName: string;
  checkedAt: string;
}

/** PowerShell 桥接返回 PascalCase，统一适配为前端 camelCase（与 status 同样的问题） */
function normalizeProbe(d: any): ProbeResult {
  const lf = d?.LocalFormat ?? d?.localFormat ?? {};
  return {
    state: d?.State ?? d?.state ?? "fresh",
    configured: d?.Configured ?? d?.configured ?? false,
    hasHistory: d?.HasHistory ?? d?.hasHistory ?? false,
    historySignals: Array.isArray(d?.HistorySignals) ? d.HistorySignals
      : Array.isArray(d?.historySignals) ? d.historySignals : [],
    recommendedCloudDir: d?.RecommendedCloudDir ?? d?.recommendedCloudDir ?? "",
    cloudCandidates: Array.isArray(d?.CloudCandidates) ? d.CloudCandidates
      : Array.isArray(d?.cloudCandidates) ? d.cloudCandidates : [],
    localRoot: d?.LocalRoot ?? d?.localRoot ?? "",
    localFormat: {
      version: lf?.Version ?? lf?.version ?? "none",
      compatible: lf?.Compatible ?? lf?.compatible ?? "unknown",
      detail: lf?.Detail ?? lf?.detail ?? "",
      jsonlCount: lf?.JsonlCount ?? lf?.jsonlCount ?? 0,
    },
    machineName: d?.MachineName ?? d?.machineName ?? "",
    checkedAt: d?.CheckedAt ?? d?.checkedAt ?? "",
  };
}

function SetupWizard({ onDone }: { onDone: () => void }) {
  const [probe, setProbe] = useState<ProbeResult | null>(null);
  const [probing, setProbing] = useState(true);
  const [dir, setDir] = useState("");
  const [check, setCheck] = useState<any>(null);
  const [saving, setSaving] = useState(false);
  const [initializing, setInitializing] = useState(false);
  const [err, setErr] = useState("");
  const [mode, setMode] = useState<"join" | "init">("join");

  useEffect(() => {
    let cancelled = false;
    const finish = (p: ProbeResult | null) => { if (!cancelled) { setProbe(p); setProbing(false); } };
    const timer = setTimeout(() => finish(null), 8000);
    if (!isTauri) { clearTimeout(timer); finish(null); return; }
    invoke<any>("probe_machine").then((raw) => {
      clearTimeout(timer);
      const p = normalizeProbe(raw);
      finish(p);
      // 已配置过（含从旧版本迁移来的配置）无需再走向导，直接进入主界面
      if (p.configured && p.state === "configured") { onDone(); return; }
      if (p.recommendedCloudDir) setDir(p.recommendedCloudDir);
      if (p.state === "historical") setMode("join");
      if (p.state === "fresh") setMode("init");
    }).catch(() => { clearTimeout(timer); finish(null); });
    return () => { cancelled = true; clearTimeout(timer); };
  }, []);

  const pick = async () => {
    if (!isTauri) { setDir(getLang() === "en" ? "D:/OneDrive/WorkBuddy-Config" : "D:/OneDrive/WorkBuddy-Config"); return; }
    const selected = await open({ directory: true, multiple: false, title: L("选择云端同步目录") });
    if (typeof selected === "string") {
      setDir(selected);
      if (isTauri) setCheck(await invoke<any>("validate_cloud_dir", { path: selected }));
    }
  };

  const doInit = async () => {
    setInitializing(true);
    try {
      const r = await runAction("init-machine", { extra: { JoinOnly: mode === "join" } });
      if (!r.ok) setErr(r.error || L("初始化失败"));
      else if (r.logs.some((l) => l.includes("[FAIL]"))) setErr(L("初始化失败"));
    } catch (e: any) { setErr(String(e?.message || e)); }
    finally { setInitializing(false); }
  };

  const save = async () => {
    if (!dir.trim()) return;
    setSaving(true);
    setErr("");
    try {
      if (isTauri) {
        const s = await invoke<any>("get_settings");
        await invoke("save_settings", {
          settings: {
            ...s,
            cloud_dir: dir.trim(),
            sync_root: probe?.recommendedCloudDir ? probe.recommendedCloudDir.replace(/[\\/]WorkBuddy-Config$/i, "") : (s.sync_root || ""),
            local_root: "",
          },
        });
      }
      if (doInitOnSave) await doInit();
      onDone();
    } catch (e: any) {
      setErr(String(e?.message || e));
    } finally { setSaving(false); }
  };
  const [doInitOnSave, setDoInitOnSave] = useState(false);

  const stateKey = probe?.state ?? "fresh";
  const fmt = probe?.localFormat;
  const stateLabel = stateKey === "historical" ? L("历史用户") : stateKey === "configured" ? L("已配置") : L("全新电脑");
  const stateHint = stateKey === "historical"
    ? L("检测到本机或云端已有同步数据，接入后不会覆盖任何内容。")
    : stateKey === "configured"
      ? L("本机已配置同步目录，可直接进入主界面。")
      : L("本机未发现 WorkBuddy 数据，将引导你完成初始化。");

  return (
    <div className="setup">
      <div className="setup-card">
        <div className="setup-mark">⇅</div>
        <h1>{L("欢迎使用 WB Sync Center")}</h1>
        <p className="setup-sub">{L("首次使用需要指定云端同步目录。这个目录存放快照、会话正文和备份，通常位于 OneDrive 下的 WorkBuddy-Config。")}</p>

        <div className="setup-step">
          <div className="step-num">1</div>
          <div className="step-body">
            <strong>{L("正在检测本机环境…")}</strong>
            {probing ? <span>{L("检测云端与本机…")}</span> : probe ? (
              <>
                <div className={`dir-check ${probe.hasHistory ? "ok" : "warn"}`}>
                  <strong>{stateLabel}</strong> · {stateHint}
                </div>
                {!!probe.historySignals.length && (
                  <div className="probe-signals">
                    <b>{L("识别依据")}：</b>{probe.historySignals.join("；")}
                  </div>
                )}
                {fmt && (
                  <div className="probe-signals">
                    <b>{L("数据格式")}：</b>{fmt.compatible === "known" ? L("已知格式 v1") : L("未识别")}
                    {fmt.detail ? " · " + fmt.detail : ""}
                  </div>
                )}
              </>
            ) : <span>{L("检测完成")}</span>}
          </div>
        </div>

        <div className="setup-step">
          <div className="step-num">2</div>
          <div className="step-body">
            <strong>{L("选择云端同步目录")}</strong>
            <span>{L("所有电脑必须指向同一个 OneDrive 目录")}</span>
            <div className="dir-row">
              <input value={dir} onChange={(e) => setDir(e.target.value)} placeholder={L("例如 D:/OneDrive/WorkBuddy-Config")} />
              <button className="btn" onClick={pick}>{L("浏览…")}</button>
            </div>
            {check && (
              <div className={`dir-check ${check.valid ? "ok" : "warn"}`}>
                {check.valid ? L("✓ 识别到有效的同步目录") : L("⚠ 该目录未找到 workbuddy-sync.ps1 或 sync-state.json，请确认选对")}
              </div>
            )}
          </div>
        </div>

        {probe?.hasHistory && (
          <div className="setup-note">
            {L("这是一台历史设备，初始化时请选择「接入已有同步」，避免覆盖云端数据。")}
          </div>
        )}
        {probe && !probe.hasHistory && (
          <div className="setup-note">
            <label className="inline-check">
              <input type="checkbox" checked={doInitOnSave} onChange={(e) => setDoInitOnSave(e.target.checked)} />
              {L("新机初始化")}（{L("接入已有同步")} / {L("初始化")}）
            </label>
          </div>
        )}
        <div className="setup-note">
          {L("程序和安装位置由你决定；同步数据只写到你选的这个目录。配置保存在本机，不上传云端。")}
        </div>

        {err && <div className="dir-check warn">{err}</div>}

        <button className="btn primary big" onClick={save} disabled={!dir.trim() || saving || initializing}>
          {saving || initializing ? L("保存中…") : L("完成设置，进入同步中心")}
        </button>
      </div>
    </div>
  );
}
