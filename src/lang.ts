import { translate, type Lang } from "./i18n";

const KEY = "wb-sync-lang";
let current: Lang = (typeof localStorage !== "undefined" && localStorage.getItem(KEY) === "en") ? "en" : "zh";

export function getLang(): Lang { return current; }

export function applyLang(lang: Lang): void {
  current = lang;
  if (typeof localStorage !== "undefined") localStorage.setItem(KEY, lang);
  if (typeof document !== "undefined") document.documentElement.lang = lang;
}

/** 模块级翻译函数：所有组件可直接调用，语言切换后由 App 顶层 state 触发重渲染。 */
export function t(text: string, vars?: Record<string, string | number>): string {
  return translate(text, current, vars);
}
