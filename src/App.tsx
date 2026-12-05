import { useCallback, useEffect, useMemo, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { open } from "@tauri-apps/plugin-dialog";

/* ------------------------------ 类型定义 ------------------------------ */
type NavKey =
  | "dashboard" | "verify" | "sync" | "audit" | "backup" | "runbook" | "help" | "settings";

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
  snapshot: any;
  blockers: string[];
  actions: any[];
  lastPush: any;
  machines: any[];
  skills: number;
  localShow: string;
  cloudShow: string;
}

interface ActionOutcome {
  ok: boolean;
  data?: any;
  error?: string;
  logs: string[];
}

interface ProgressState {
  action: string;
  step: number;
  total: number;
  label: string;
  phase: "start" | "step" | "done" | "error" | "";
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
};

function progressPercent(p: ProgressState | null, action?: string): number {
  if (!p || (action && p.action !== action)) return 0;
  if (p.phase === "done") return 100;
  if (p.total <= 0) return 0;
  return Math.max(0, Math.min(100, Math.round((p.step / p.total) * 100)));
}

/* ------------------------------ 调用封装 ------------------------------ */
const isTauri = typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;

async function runAction(action: string, opts: { force?: boolean; deep?: boolean; extra?: Record<string, any> } = {}): Promise<ActionOutcome> {
  if (!isTauri) {
    // 浏览器预览的模拟数据
    return mockAction(action);
  }
  return await invoke<ActionOutcome>("run_action", {
    action,
    force: !!opts.force,
    deep: !!opts.deep,
    extra: opts.extra ? JSON.stringify(opts.extra) : null,
  });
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
      machine: lp.LastPushMachine ?? lp.SnapshotMachine ?? lp.machine ?? "—",
      time:    lp.LastPushTime ?? lp.SnapshotTime ?? lp.time ?? "",
    },
    machines,
    skills:     d?.Skills ?? d?.skills ?? 0,
    localShow:  d?.LocalShow ?? d?.localShow ?? "",
    cloudShow:  d?.CloudShow ?? d?.cloudShow ?? "",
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
  { key: "runbook", label: "问题处置", group: "tools" },
  { key: "help", label: "使用说明", group: "tools" },
  { key: "settings", label: "设置", group: "tools" },
];

/* ------------------------------ 主组件 ------------------------------ */
export default function App() {
  const [active, setActive] = useState<NavKey>("dashboard");
  const [verdict, setVerdict] = useState<Verdict | null>(null);
  const [theme, setTheme] = useState<"dark" | "light">("dark");
  const [busy, setBusy] = useState(false);
  const [logs, setLogs] = useState<string[]>([]);
  const [toast, setToast] = useState<{ kind: "ok" | "err"; text: string } | null>(null);
  const [setupDone, setSetupDone] = useState(false);
  const [statusReady, setStatusReady] = useState(false);
  const [progress, setProgress] = useState<ProgressState | null>(null);

  const refresh = useCallback(async () => {
    try {
      const r = await runAction("status");
      if (r.ok && r.data) {
        const v = normalizeVerdict(r.data);
        setVerdict(v);
        setStatusReady(true);
        // 窗口标题同步显示当前同步结论
        if (typeof document !== "undefined" && v.headline) document.title = "WorkBuddy 同步中心 - " + v.headline;
      }
    } catch (e: any) {
      setToast({ kind: "err", text: "状态读取失败: " + String(e?.message || e) });
    }
  }, []);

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
    if (!isTauri) return;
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
    return () => { unlisten?.(); };
  }, [refresh, setupDone]);

  const doAction = useCallback(async (action: string, opts: { force?: boolean; deep?: boolean } = {}) => {
    if (busy) return;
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
        setToast({ kind: "ok", text: "操作完成" });
        await refresh();
      }
      return r;
    } catch (e: any) {
      setToast({ kind: "err", text: String(e?.message || e) });
    } finally {
      setBusy(false);
      // 完成后把 100% 保留一会儿，让用户看清「确实点过、确实做完了」
      if (action !== "status") window.setTimeout(() => setProgress(null), 2500);
    }
  }, [busy, refresh]);

  useEffect(() => {
    if (!toast) return;
    const t = setTimeout(() => setToast(null), 4000);
    return () => clearTimeout(t);
  }, [toast]);

  const pc = verdict?.processCount ?? 0;
  const level = verdict?.level ?? "ok";

  if (!setupDone) return <SetupWizard onDone={() => setSetupDone(true)} />;

  return (
    <div className="app" data-theme={theme}>
      <aside className="sidebar">
        <div className="brand">
          <div className="brand-mark">⇅</div>
          <div className="brand-text">
            <strong>WorkBuddy</strong>
            <span>同步中心</span>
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
          <button className="theme-btn" onClick={() => setTheme(theme === "dark" ? "light" : "dark")}>
            {theme === "dark" ? "☀ 浅色" : "☾ 深色"}
          </button>
          <span className="version">v1.0.0</span>
        </div>
      </aside>

      <main className="main">
        <header className="topbar">
          <div className="topbar-title">
            <span className="dot" data-level={level} />
            <strong>{NAV_ITEMS.find((n) => n.key === active)?.label}</strong>
            <span className="host">本机</span>
          </div>
          <div className="topbar-right">
            <span className={`badge ${!statusReady ? "warn" : pc > 0 ? "warn" : "ok"}`}>
              {!statusReady ? "状态检测中…" : pc > 0 ? `WorkBuddy 运行中 (${pc})` : "WorkBuddy 已关闭"}
            </span>
            <button className="btn ghost" onClick={() => doAction("closewb")} disabled={busy}>
              一键关闭 WorkBuddy
            </button>
          </div>
        </header>

        <ProgressBanner progress={progress} busy={busy} />
        <div className="content">
          {active === "dashboard" && <Dashboard v={verdict} doAction={doAction} onRefresh={refresh} busy={busy} progress={progress} />}
          {active === "verify" && <VerifyView doAction={doAction} />}
          {active === "sync" && <SyncView doAction={doAction} busy={busy} logs={logs} v={verdict} progress={progress} />}
          {active === "audit" && <AuditView />}
          {active === "backup" && <BackupView doAction={doAction} />}
          {active === "runbook" && <RunbookView doAction={doAction} />}
          {active === "help" && <HelpView />}
          {active === "settings" && <SettingsView />}
        </div>

        <footer className="statusbar">
          <span>{toast ? toast.text : "就绪 · 状态已裁决"}</span>
          <span className="status-right">{verdict?.snapshot?.cloud ?? "—"}</span>
        </footer>
      </main>

      {toast && <div className={`toast ${toast.kind}`}>{toast.text}</div>}
    </div>
  );
}

function NavButton({ item, active, onClick }: { item: any; active: boolean; onClick: () => void }) {
  return (
    <button className={`nav-item ${active ? "active" : ""}`} onClick={onClick}>
      <span className="nav-icon">{ICONS[item.key as NavKey]}</span>
      <span>{item.label}</span>
    </button>
  );
}

/* ------------------------------ 操作进度 ------------------------------ */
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

/* ------------------------------ 仪表盘 ------------------------------ */
function Dashboard({ v, doAction, onRefresh, busy, progress }: {
  v: Verdict | null; doAction: any; onRefresh: any; busy: boolean; progress: ProgressState | null;
}) {
  const level = v?.level ?? "ok";
  const localAhead = !!v?.localAhead;
  const cloudAhead = !!v?.cloudAhead;
  const diverged = !!v?.diverged;
  const pc = v?.processCount ?? 0;

  const pullReason = diverged
    ? "双向都有新内容，单独拉取会丢失本机进度 → 请点「智能双向合并」"
    : cloudAhead
      ? "云端有本机没有的新进度 → 推荐执行 PULL"
      : localAhead
        ? "本机有更新内容，此时拉取不会带来云端进度 → 请点「推送 PUSH」"
        : "本机与云端快照一致，无需拉取";
  const pushReason = diverged
    ? "双向都有新内容，单独推送会覆盖云端进度 → 请点「智能双向合并」"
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
          <h2>{v?.headline ?? "正在检测本机与云端状态…"}</h2>
          <p>{v?.detail ?? "首次读取约需 3 秒，请稍候"}</p>
          {!!v?.blockers?.length && (
            <ul className="blockers">
              {v.blockers.map((b, i) => <li key={i}>{b}</li>)}
            </ul>
          )}
        </div>
        <button className="btn ghost small" onClick={onRefresh}>刷新状态</button>
      </div>

      <div className="section-title">设备信息</div>
      <div className="info-grid">
        <InfoCard label="设备名称" value={v?.snapshot?.machine || (typeof location !== "undefined" ? location.hostname : "本机")} hint="本机" />
        <InfoCard label="云端快照" value={v?.snapshot?.cloud || "—"} hint={v?.snapshot?.machine || ""} />
        <InfoCard label="同步状态" value={v?.inSync ? "已同步" : "未同步"} hint={v?.inSync ? "快照一致" : "存在分歧"} tone={v?.inSync ? "ok" : "warn"} />
        <InfoCard label="最近推送" value={v?.lastPush?.machine || "—"} hint={v?.lastPush?.time || ""} />
      </div>

      <div className="mid-row">
        <div className="panel">
          <div className="section-title">资源监控</div>
          <div className="gauges">
            <Gauge label="本机对话" value={v?.machines?.[0]?.count ?? 0} unit="条" pct={Math.min(100, (v?.machines?.[0]?.count ?? 0) / 3)} />
            <Gauge label="本机备份" value={3} unit="份" pct={30} />
            <Gauge label="技能" value={v?.skills ?? 0} unit="个" pct={Math.min(100, (v?.skills ?? 0) * 5)} />
          </div>
          <div className="path-row"><span>本地项目</span><code>{v?.localShow || "—"}</code></div>
          <div className="path-row"><span>云端项目</span><code>{v?.cloudShow || "—"}</code></div>
        </div>
        <div className="panel">
          <div className="section-title">各设备操作记录</div>
          <div className="machine-list">
            {(v?.machines ?? []).map((m, i) => (
              <div className="machine-row" key={i}>
                <span className="machine-dot" />
                <strong>{m.machine}</strong>
                <span className="muted">{m.count ?? "—"} 条</span>
                <span className="muted right">{m.last ?? "—"}</span>
              </div>
            ))}
            {!v?.machines?.length && <div className="empty">暂无记录</div>}
          </div>
        </div>
      </div>

      <div className="section-title">同步操作</div>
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
          title="智能双向合并" desc="拉取云端 + 补回本机独有会话 + 推送，全程自动备份" tone="primary"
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
        <div><h2>对话校验</h2><p>对比本地与云端 jsonl 行数，找出缺失或被回滚的对话</p></div>
        <div className="row">
          <button className="btn" onClick={() => run(false)}>快速校验</button>
          <button className="btn primary" onClick={() => run(true)}>深度校验</button>
        </div>
      </div>
      {ran ? (
        <div className="table-wrap">
          <table>
            <thead><tr><th>对话</th><th>本地</th><th>云端</th><th>判定</th><th>说明</th></tr></thead>
            <tbody>
              {items.map((it, i) => (
                <tr key={i}><td className="path">{it.RelPath || it.relPath}</td><td>{it.Local ?? it.local}</td><td>{it.Cloud ?? it.cloud}</td><td><span className={`tag ${it.Category || it.category}`}>{it.Category || it.category}</span></td><td>{it.Detail || it.detail}</td></tr>
              ))}
              {!items.length && <tr><td colSpan={5} className="empty">未发现差异</td></tr>}
            </tbody>
          </table>
        </div>
      ) : <div className="placeholder">点击上方按钮开始校验</div>}
    </div>
  );
}

/* ------------------------------ 同步操作 ------------------------------ */
function SyncView({ doAction, busy, logs, v, progress }: {
  doAction: any; busy: boolean; logs: string[]; v: Verdict | null; progress: ProgressState | null;
}) {
  return (
    <div className="view">
      <div className="view-head">
        <div><h2>同步操作</h2><p>所有操作均有自动备份，执行前请确认 WorkBuddy 已完全退出</p></div>
        <button className="btn ghost small" onClick={() => doAction("restoresessions")}>恢复会话记录</button>
      </div>
      <div className="action-grid compact">
        <ActionCard title="拉取 PULL" desc="用云端快照更新本机" tone="dim" active={busy && progress?.action === "pull"} progress={progressPercent(progress, "pull")} onClick={() => doAction("pull")} />
        <ActionCard title="推送 PUSH" desc="把本机数据发布到云端" tone="dim" active={busy && progress?.action === "push"} progress={progressPercent(progress, "push")} onClick={() => doAction("push")} />
        <ActionCard title="智能双向合并" desc="双向分歧时首选" tone="primary" active={busy && progress?.action === "merge"} progress={progressPercent(progress, "merge")} onClick={() => doAction("merge")} />
        <ActionCard title="修复分组归属" desc="分组认领到本机并清理重复" tone="dim" active={busy && progress?.action === "fixgroups"} progress={progressPercent(progress, "fixgroups")} onClick={() => doAction("fixgroups")} />
        <ActionCard title="修复项目目录" desc="修正 slug 不匹配的目录名" tone="dim" active={busy && progress?.action === "fixdir"} progress={progressPercent(progress, "fixdir")} onClick={() => doAction("fixdir")} />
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
        <div><h2>操作记录</h2><p>汇总所有设备的操作历史（按机器分文件，避免 OneDrive 冲突）</p></div>
        <div className="row">
          <select value={machine} onChange={(e) => setMachine(e.target.value)}>
            <option value="">全部设备</option>
            {machines.map((m) => <option key={m} value={m}>{m}</option>)}
          </select>
          <select value={act} onChange={(e) => setAct(e.target.value)}>
            <option value="">全部动作</option>
            {actions.map((a) => <option key={a} value={a}>{a}</option>)}
          </select>
          <input className="filter-input" value={kw} onChange={(e) => setKw(e.target.value)} placeholder="搜索摘要" />
          <button className="btn ghost small" onClick={exportCsv}>导出 CSV</button>
          <button className="btn ghost small" onClick={reload}>刷新</button>
        </div>
      </div>
      <QueryState loading={loading} error={error} />
      {!loading && !error && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>时间</th><th>设备</th><th>动作</th><th>结果</th><th>耗时</th><th>快照</th><th>摘要</th></tr></thead>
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
              {!filtered.length && <tr><td colSpan={7} className="empty">暂无记录</td></tr>}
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
        <div><h2>备份管理</h2><p>本机保留最近 {keepLocal} 份、云端保留最近 {keepCloud} 份；pinned 的备份永不清理</p></div>
        <div className="row">
          <button className="btn ghost" onClick={() => runCleanup(false)}>预览清理</button>
          <button className="btn danger" onClick={() => runCleanup(true)}>执行清理</button>
          <button className="btn ghost small" onClick={reload}>刷新</button>
        </div>
      </div>
      <QueryState loading={loading} error={error} />
      {!loading && !error && (
        <>
          <div className="section-title">现有备份</div>
          <div className="table-wrap">
            <table>
              <thead><tr><th>位置</th><th>名称</th><th>时间</th><th>大小</th><th>文件数</th><th>标记</th></tr></thead>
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
                {!backups.length && <tr><td colSpan={6} className="empty">暂无备份</td></tr>}
              </tbody>
            </table>
          </div>
          <div className="section-title">清理计划</div>
          <div className="plan-grid">
            {(preview ?? plan).map((p, i) => (
              <div className="plan-card" key={i}>
                <strong>{p.Label ?? p.label}</strong>
                <span>共 {p.Total ?? p.total} 份 · 保留 {p.Keep ?? p.keep} 份</span>
                <span className="warn-text">待清理 {p.Delete ?? p.delete} 份 · 可释放 {p.FreeText ?? p.freeText}</span>
              </div>
            ))}
            {!(preview ?? plan).length && <div className="placeholder">当前无需清理的备份</div>}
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
        <div><h2>问题处置</h2><p>内置历史遇到的全部问题与标准处置步骤（读取自 rules.json）</p></div>
        <input className="filter-input" value={q} onChange={(e) => setQ(e.target.value)} placeholder="搜索问题" />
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
                  <span className={`tag ${r.severity === "error" ? "error" : "warn"}`}>{r.severity === "error" ? "错误" : "提醒"}</span>
                  <strong>{r.title ?? id}</strong>
                  <span className="rule-arrow">{open ? "▾" : "▸"}</span>
                </button>
                {open && (
                  <div className="rule-body">
                    {r.cause && <p><b>原因：</b>{r.cause}</p>}
                    {r.hint && <p><b>建议：</b>{r.hint}</p>}
                    {!!(r.steps ?? []).length && (
                      <ol>{r.steps.map((s: string, n: number) => <li key={n}>{s}</li>)}</ol>
                    )}
                    {runnable(a) && <button className="btn primary small" onClick={() => run(r)}>执行对应操作</button>}
                  </div>
                )}
              </div>
            );
          })}
          {!filtered.length && <div className="placeholder">没有匹配的问题</div>}
        </div>
      )}
    </div>
  );
}

/* ------------------------------ 使用说明 ------------------------------ */
function HelpView() {
  const { data, loading, error } = useQuery("help");
  const sections: any[] = data?.Sections ?? data?.sections ?? [];
  return (
    <div className="view">
      <div className="view-head"><div><h2>使用说明</h2><p>换机流程、标准操作顺序、常见问题（读取自 help.json）</p></div></div>
      <QueryState loading={loading} error={error} />
      {!loading && !error && (
        <div className="help-list">
          {sections.map((s, i) => (
            <div className="help-card" key={i}>
              <h3>{s.title ?? `第 ${i + 1} 节`}</h3>
              {(s.body ?? []).map((p: string, n: number) => <p key={n}>{p}</p>)}
              {!!(s.steps ?? []).length && (
                <ol>{s.steps.map((step: string, n: number) => <li key={n}>{step}</li>)}</ol>
              )}
            </div>
          ))}
          {!sections.length && <div className="placeholder">暂无说明内容</div>}
        </div>
      )}
    </div>
  );
}

/* ------------------------------ 设置 ------------------------------ */
function SettingsView() {
  const { data, loading, error, reload } = useQuery("config-get");
  const [form, setForm] = useState<any>(null);
  const [msg, setMsg] = useState("");
  const [saving, setSaving] = useState(false);
  useEffect(() => { if (data) setForm(data); }, [data]);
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
        },
      });
      setMsg(r.ok ? "✓ 已保存" : `保存失败：${r.error}`);
      if (r.ok) await reload();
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
      <div className="view-head"><div><h2>设置</h2><p>同步行为的全局配置（保存在本机，不上传云端）</p></div></div>
      <QueryState loading={loading} error={error} />
      {!loading && !error && form && (
        <div className="settings-card">
          <div className="setting-row">
            <div><strong>云端同步目录</strong><span>所有设备必须指向同一目录</span></div>
            <div className="row">
              <code>{form.CloudDir ?? form.cloudDir ?? "—"}</code>
              <button className="btn ghost small" onClick={pickCloud}>重新选择…</button>
            </div>
          </div>
          <div className="setting-row">
            <div><strong>本机备份保留份数</strong><span>超出份数的备份在清理时优先删除，pinned 不受影响</span></div>
            <input type="number" min="1" max="50" value={form.KeepLocal ?? form.keepLocal ?? 3} onChange={(e) => set("KeepLocal", e.target.value)} />
          </div>
          <div className="setting-row">
            <div><strong>云端备份保留份数</strong><span>同上，针对云端备份目录</span></div>
            <input type="number" min="1" max="50" value={form.KeepCloud ?? form.keepCloud ?? 3} onChange={(e) => set("KeepCloud", e.target.value)} />
          </div>
          <div className="setting-row">
            <div><strong>默认深度校验</strong><span>校验时逐行验证对话前缀，更准但更慢</span></div>
            <input type="checkbox" checked={!!form.DeepVerifyDefault} onChange={(e) => set("DeepVerifyDefault", e.target.checked)} />
          </div>
          <div className="setting-row">
            <div><strong>写操作前二次确认</strong><span>拉取/推送/合并前再确认一次</span></div>
            <input type="checkbox" checked={!!form.ConfirmBeforeWrite} onChange={(e) => set("ConfirmBeforeWrite", e.target.checked)} />
          </div>
          <div className="setting-row">
            <div><strong>包含设置文件</strong><span>同步时带上 WorkBuddy 设置</span></div>
            <input type="checkbox" checked={!!form.IncludeSettings} onChange={(e) => set("IncludeSettings", e.target.checked)} />
          </div>
          <div className="setting-row">
            <div><strong>包含缓存</strong><span>同步时带上缓存目录（通常不需要）</span></div>
            <input type="checkbox" checked={!!form.IncludeCache} onChange={(e) => set("IncludeCache", e.target.checked)} />
          </div>
          <div className="setting-row">
            <div><strong>状态自动刷新间隔</strong><span>0 表示不自动刷新</span></div>
            <input type="number" min="0" max="3600" value={form.AutoRefresh ?? 0} onChange={(e) => set("AutoRefresh", e.target.value)} />
          </div>
          <div className="setting-foot">
            <span className={msg.startsWith("✓") ? "ok-text" : "warn-text"}>{msg}</span>
            <button className="btn primary" onClick={save} disabled={saving}>{saving ? "保存中…" : "保存设置"}</button>
          </div>
        </div>
      )}
    </div>
  );
}

/* ------------------------------ 首次启动向导 ------------------------------ */
function SetupWizard({ onDone }: { onDone: () => void }) {
  const [dir, setDir] = useState("");
  const [check, setCheck] = useState<any>(null);
  const [saving, setSaving] = useState(false);

  const pick = async () => {
    if (!isTauri) { setDir("D://OneDrive//WorkBuddy-Config"); return; }
    const selected = await open({ directory: true, multiple: false, title: "选择云端同步目录" });
    if (typeof selected === "string") {
      setDir(selected);
      const v = await invoke<any>("validate_cloud_dir", { path: selected });
      setCheck(v);
    }
  };

  const save = async () => {
    if (!dir.trim()) return;
    setSaving(true);
    try {
      if (isTauri) {
        await invoke("save_settings", {
          settings: {
            cloud_dir: dir.trim(),
            local_root: "",
            keep_local: 3,
            keep_cloud: 3,
            deep_verify: false,
          },
        });
      }
      onDone();
    } catch (e: any) {
      setToastErr(String(e?.message || e));
    } finally {
      setSaving(false);
    }
  };

  const [err, setToastErr] = useState("");

  return (
    <div className="setup">
      <div className="setup-card">
        <div className="setup-mark">⇅</div>
        <h1>欢迎使用 WorkBuddy 同步中心</h1>
        <p className="setup-sub">首次使用需要指定云端同步目录。这个目录存放快照、会话正文和备份，通常位于 OneDrive 下的 WorkBuddy-Config。</p>

        <div className="setup-step">
          <div className="step-num">1</div>
          <div className="step-body">
            <strong>选择云端同步目录</strong>
            <span>所有电脑必须指向同一个 OneDrive 目录</span>
            <div className="dir-row">
              <input value={dir} onChange={(e) => setDir(e.target.value)} placeholder="例如 D:/OneDrive/WorkBuddy-Config" />
              <button className="btn" onClick={pick}>浏览…</button>
            </div>
            {check && (
              <div className={`dir-check ${check.valid ? "ok" : "warn"}`}>
                {check.valid ? "✓ 识别到有效的同步目录" : "⚠ 该目录未找到 workbuddy-sync.ps1 或 sync-state.json，请确认选对"}
              </div>
            )}
          </div>
        </div>

        <div className="setup-note">
          程序和安装位置由你决定；同步数据只写到你选的这个目录。配置保存在本机，不上传云端。
        </div>

        {err && <div className="dir-check warn">{err}</div>}

        <button className="btn primary big" onClick={save} disabled={!dir.trim() || saving}>
          {saving ? "保存中…" : "完成设置，进入同步中心"}
        </button>
      </div>
    </div>
  );
}
