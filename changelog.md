# Changelog / 更新记录

版本时间戳为北京时间（UTC+8），数字越大版本越新：`1.0.0+yyyyMMdd.HHmm`。
Version timestamps use Beijing time (UTC+8); a larger stamp means a newer build: `1.0.0+yyyyMMdd.HHmm`.

Please add an entry here for every release commit. / 每次提交编译新版本时请在此补充记录。

---

## Unreleased / 待发布

- **EN**: The Help page now loads `doc/help.json` from GitHub official/mirror sources on every open, caches it under `%APPDATA%`, and falls back to the bundled copy offline. Help typography is unified. README (EN/中文) rewritten for the current feature set and computer changes. This bilingual changelog added.
- **中文**: 使用说明页改为每次打开都从 GitHub 官方/镜像拉取 `doc/help.json`，带本地缓存与离线回退，文字格式统一；中英 README 按当前功能和对电脑的修改重写；新增本双语更新记录。
- **EN**: Fixed continuous OneDrive uploads caused by read-only checks: status refresh no longer writes audit records (moved to post-push), cloud DB session diff now reads a temp snapshot instead of opening the OneDrive copy, and the local DB lock probe opens read-only. Polling frequency is unchanged.
- **中文**: 修复只读检查导致 OneDrive 持续上传的问题：状态刷新不再写审计记录（改到推送后补写）；云端数据库对比改为读取临时快照，不再直接打开 OneDrive 里的库；本地数据库锁检测改为只读打开。轮询频率保持不变。
- **EN**: Smart merge no longer aborts on real transcript divergences. Both sides of each diverged transcript are backed up into a quarantine folder and the merge continues; a report opens afterwards with restore paths. Before merging, a newer WAL is safely checkpointed into the main database after a backup, so unsaved conversations are kept. Divergence is now a warning (not a blocker) in the status verdict.
- **中文**: 智能合并遇到真分叉不再中止：两端版本各自备份到隔离目录后继续合并，完成后弹出报告列出取回路径；合并前若 WAL 比主库新，先备份再自动 checkpoint，避免丢失未落盘对话。状态裁决把分叉从"阻断"改为"警告"。

---

## v1.0.0+20261208.1657 (manual-15)

- **EN**: Fixed auto-update hanging when the background monitor was running. The updater now waits only for the main client process and hides its console window.
- **中文**: 修复后台监控运行时在线更新卡住的问题；更新器只等待主客户端退出，并隐藏控制台窗口。

## v1.0.0+20261208.1648 (manual-14)

- **EN**: NSIS install/update creates the `WB Sync Center Exit Monitor` scheduled task immediately; uninstall removes it.
- **中文**: NSIS 安装/更新时立即创建 `WB Sync Center Exit Monitor` 计划任务，卸载时删除。

## v1.0.0+20261208.1638 (manual-13)

- **EN**: The monitor task is started immediately after creation instead of waiting for the next logon; added `[MON]` diagnostics.
- **中文**: 计划任务创建后立即启动，不再等到下次登录；新增 `[MON]` 诊断日志。

## v1.0.0+20261208.1621 (manual-12)

- **EN**: Rust/Windows API process detection replaces PowerShell polling; added exit reminder on/off and style settings (in-app or native Windows toast); native toast works even when the client is closed.
- **中文**: 进程检测改为 Rust 直接调用 Windows API；新增退出提醒开关与样式（客户端内 / Windows 原生弹窗）；原生提醒在客户端退出后仍有效。

## v1.0.0+20261208.1456 (manual-11)

- **EN**: Fixed exit-reminder debounce being reset on every poll; status and database health now refresh every 5 seconds; added client-side diagnostic logging.
- **中文**: 修复退出提醒去抖计时被轮询清零的问题；状态与数据库健康改为 5 秒刷新；新增客户端诊断日志。

## v1.0.0+20261208.1433 (manual-10)

- **EN**: Added WorkBuddy exit reminder and byte-level download progress bar for auto updates.
- **中文**: 新增 WorkBuddy 退出提醒，以及自动更新下载进度条。

## v1.0.0+20261208.1414 (manual-9)

- **EN**: Tray behaviour adjusted: no console window, double-click to open, refined right-click menu.
- **中文**: 托盘行为调整：去掉黑框、左键双击打开、右键菜单优化。

## v1.0.0+20261208.1150 (manual-8)

- **EN**: Fixed silent update installation failures caused by updater script encoding and launch context.
- **中文**: 修复更新器脚本编码与启动上下文导致的静默安装失败。

## v1.0.0+20261208.1129 (manual-7)

- **EN**: Auto update supports GitHub mirrors and latency probing; independent update module added; fixed stuck update-check state.
- **中文**: 自动更新支持 GitHub 镜像与延迟探测；新增独立更新模块；修复检查更新状态卡死。

## v1.0.0+20261206.0216 (manual-6)

- **EN**: WorkBuddy close flow and database health handling refined; one-click close reports clean exit vs force kill.
- **中文**: 完善 WorkBuddy 关闭流程与数据库健康检查；一键关闭会区分正常退出与强制结束。

## v1.0.0+20261205.2151 (manual-5)

- **EN**: Added database health check and safe auto-repair; db-health buttons now update the health card.
- **中文**: 新增数据库健康检查与安全自动修复；健康按钮会刷新健康卡片。

## v1.0.0+20261205.1906 (manual-4)

- **EN**: Unified WorkBuddy process detection across tools; added Chinese README.
- **中文**: 统一各工具的 WorkBuddy 进程判定口径；新增中文 README。

## v1.0.0+20261205.1833 (manual-3)

- **EN**: Open-source readiness: first-run read-only probe, i18n (中文/English), timestamped CI builds, releases published by default.
- **中文**: 开源准备：首次启动只读探测、中英双语、CI 时间戳版本、Release 默认发布。

## Initial development / 初始开发

- **EN**: Initial Tauri client wrapping the existing PowerShell sync kernel: status verdict, smart merge, audit log, backup management, runbook, themes, and progress UI.
- **中文**: 初始 Tauri 客户端，封装既有 PowerShell 同步内核：状态裁决、智能合并、操作记录、备份管理、问题处置、主题与进度展示。
