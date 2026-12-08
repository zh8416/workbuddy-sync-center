# WB Sync Center

Unofficial third-party desktop client for syncing WorkBuddy conversation data across multiple computers.
Not affiliated with, endorsed by, or connected to WorkBuddy or its publisher.

**中文用户**：[完整中文说明](README.zh-CN.md) · [更新记录（中英）](changelog.md)

---

## What it does

WorkBuddy stores conversation data in two places: `workbuddy.db` (session metadata) and
`projects/**/*.jsonl` (transcripts). Syncing only one of them loses data. This tool wraps the existing
PowerShell sync kernel in a Tauri 2 desktop app and adds:

- **Status verdict** on launch — reads local and cloud snapshots, process state, and gives a clear
  recommendation (pull / push / smart merge / resolve first). Status and process count refresh every 5 seconds.
- **Rust process detection** — Windows API (`EnumProcesses` + `GetModuleBaseNameW`) counts only the real
  `WorkBuddy` / `WorkBuddy-app` main processes; no PowerShell process is spawned for detection. Works on Windows 10 and 11.
- **Smart two-way merge** with structured progress and automatic backups.
- **Audit log** aggregated from every device (one JSONL file per machine, safe on OneDrive).
- **Backup management**, **transcript verification**, **runbook**, **auto update**, and **help**.
- **WorkBuddy exit reminder** — optional in-app dialog or native Windows toast, with a background monitor
  that keeps working after the client itself is closed.
- **First-run probe** — read-only detection of a brand-new PC, a returning machine, or an already-configured one.
- **Data-format compatibility check** — recognizes the known v1 format and warns on unknown formats.

## Requirements

| Item | Requirement |
|---|---|
| OS | Windows 10 64-bit (22H2 / build 19045+ recommended) or Windows 11 64-bit. Windows 7/8 and 32-bit are not supported. |
| Runtime | WebView2 Runtime (preinstalled on Windows 11 and recent Windows 10), VC++ 2015-2022 x64. |
| PowerShell | 5.1 (built into Windows 10/11) for the sync kernel; the app invokes it with `-ExecutionPolicy Bypass`. |
| WorkBuddy | Installed and signed in to the same cloud-drive account on every device. |
| Cloud drive | OneDrive (personal or work) with a shared folder that all devices point to. |
| Privileges | Administrator for installation only; normal use does not require elevation. |
| Network | Required for updates, remote help docs, and when cloud files are not fully downloaded. |
| Disk | Installer ~3 MB; allow several GB for sync data and backups. |

Chinese folder names and paths containing spaces are supported.

## What this app changes on your computer

Everything is scoped to the current user; nothing is written to system directories.

- **User data**: `%APPDATA%\com.wbsync.center\` — settings (`settings.json`, `config.json`), audit records,
  logs, update cache, and the remote help cache (`doc-cache\`). Uninstalling does **not** delete them.
- **Scheduled task**: `WB Sync Center Exit Monitor`, created by the NSIS installer at install/update time and
  deleted on uninstall. It starts at logon and runs `"<install dir>\sync-center.exe" --monitor` as the current
  user — a lightweight hidden background process with no console window.
- **Polling**: while the client is open, status and process count refresh every 5 seconds. The background
  monitor also checks every 5 seconds. Both use the Rust Windows API, so there is no repeated PowerShell spawn.
- **Exit reminder**: disabled by default on first install and on the first upgrade that introduces it; later
  upgrades preserve your choice. Settings are `WbExitReminder` and `WbExitReminderStyle` (`inapp` / `windows`)
  in `%APPDATA%\com.wbsync.center\config.json`. Native toasts use the installed Start Menu shortcut's AUMID
  `com.wbsync.center`; no extra protocol handler or COM registration is added.
- **Updates**: the updater downloads from GitHub official/mirror sources, shows byte-level progress, waits only
  for the main client process to exit (the background monitor is excluded), and uses a temporary scheduled task
  to run a hidden installer. The temporary task deletes itself after use.
- **Remote help**: the Help page fetches `doc/help.json` from GitHub (official source first, then mirrors) each
  time it opens, caches it under `%APPDATA%`, and falls back to the bundled copy when offline.
- **Backups**: `~\.workbuddy\sync-backups` locally and `<cloud>\shared-backups` in the cloud drive.

No credentials are stored in the repository or the cloud folder.

## Build from source

```bash
npm install
npm run tauri build
```

The installer appears in `src-tauri/target/release/bundle/nsis/`.
CI (`.github/workflows/build.yml`) builds on `windows-latest` and stamps the version with a Beijing-time
timestamp (for example `1.0.0+20261205.1830`), so older and newer installers are easy to distinguish.

See [changelog.md](changelog.md) for version history. Please update it together with every release commit.

## 中文速览

- 非官方第三方工具，与 WorkBuddy 官方无关；Windows 10/11 64 位。
- 首次启动只读探测本机状态，历史用户数据不会被覆盖。
- Rust 直接调用 Windows API 统计 WorkBuddy 主进程，不启动 PowerShell，支持 Win10/11。
- 退出提醒默认关闭；可在设置里选「客户端内提醒」或「Windows 原生弹窗」。
- 安装/更新时创建当前用户的登录计划任务 `WB Sync Center Exit Monitor`，卸载时删除；客户端退出后仍能提醒。
- 自动更新有下载进度条，且会排除后台监控进程，不会被它卡住。
- 使用说明从 GitHub `doc/help.json` 拉取，打开时自动检查更新，离线时用缓存。
- 配置、日志、缓存都在 `%APPDATA%`；备份在本机 `.workbuddy` 和云端目录，卸载不删数据。

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Issues and pull requests are welcome.

## License

MIT — see [LICENSE](LICENSE).
