// 主题模块：深色 / 浅色 / 跟随系统（自动）
// 自动模式读取 Windows 系统主题（Webview2 的 prefers-color-scheme），并实时跟随切换。
// 选择持久化到 localStorage；每次启动先按选择应用，避免浅色闪一下深色。

export type ThemeMode = "dark" | "light" | "auto";

const KEY = "wb-sync-theme";

let mode: ThemeMode = "dark";
let systemDark = false;
let subscribers = new Set<(t: "dark" | "light") => void>();

function readMode(): ThemeMode {
  try {
    const v = localStorage.getItem(KEY);
    return v === "light" || v === "auto" ? v : "dark";
  } catch { return "dark"; }
}

export function getThemeMode(): ThemeMode { return mode; }

export function effectiveTheme(): "dark" | "light" {
  return mode === "auto" ? (systemDark ? "dark" : "light") : mode;
}

function applyToDom(): void {
  const t = effectiveTheme();
  if (typeof document !== "undefined") document.documentElement.setAttribute("data-theme", t);
  subscribers.forEach((fn) => fn(t));
}

/** 模块加载时调用一次：读取选择、探测系统主题、注册监听、应用到 DOM。 */
export function initTheme(): void {
  mode = readMode();
  if (typeof window !== "undefined" && window.matchMedia) {
    const mq = window.matchMedia("(prefers-color-scheme: dark)");
    systemDark = mq.matches;
    const onChange = (e: MediaQueryListEvent) => { systemDark = e.matches; if (mode === "auto") applyToDom(); };
    if (mq.addEventListener) mq.addEventListener("change", onChange);
    else mq.addListener(onChange);
  }
  applyToDom();
}

export function setThemeMode(m: ThemeMode): "dark" | "light" {
  mode = m;
  try { localStorage.setItem(KEY, m); } catch { }
  applyToDom();
  return effectiveTheme();
}

export function subscribeTheme(fn: (t: "dark" | "light") => void): () => void {
  subscribers.add(fn);
  return () => { subscribers.delete(fn); };
}
