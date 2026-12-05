# WB Sync Center

Unofficial third-party desktop client for syncing WorkBuddy conversation data across multiple computers.
Not affiliated with, endorsed by, or connected to WorkBuddy or its publisher.

**中文用户**：[查看完整中文说明 README.zh-CN.md](README.zh-CN.md)（含安装、首次使用、标准操作流程、界面功能、进程检测说明、与其他工具共存等）。下方仅有中文速览。

---

## What it does

WorkBuddy stores conversation data in two places: a `workbuddy.db` metadata file and `projects/**/*.jsonl`
transcripts. Syncing only one of them loses data. This tool wraps the existing PowerShell sync kernel in a
Tauri 2 desktop app and adds:

- **Status verdict** on launch — reads local and cloud snapshots, process state, and gives a clear
  recommendation (pull / push / smart merge / resolve first).
- **Smart two-way merge** with structured progress (step N of M) and automatic backups.
- **Audit log** aggregated from every device (one JSONL file per machine, safe on OneDrive).
- **Backup management**, **transcript verification**, **runbook**, and **help** — all reading bundled resources.
- **First-run probe** — detects whether this is a brand-new PC, a returning machine with existing sync data,
  or an already-configured machine, and shows the evidence. It never modifies files during detection.
- **Data-format compatibility check** — recognizes the known v1 format (`spaces.device_id` + JSONL) and
  warns when WorkBuddy's format is unrecognized, instead of failing silently.

## Requirements

| Item | Requirement |
|---|---|
| OS | Windows 10 64-bit (22H2 / build 19045+ recommended) or Windows 11 64-bit. Windows 7/8 and 32-bit are not supported. |
| Runtime | WebView2 Runtime (preinstalled on Windows 11 and recent Windows 10), VC++ 2015-2022 x64. |
| PowerShell | 5.1 (built into Windows 10/11). The app invokes it with `-ExecutionPolicy Bypass`; you do **not** need to change your execution policy. |
| WorkBuddy | Must be installed and signed in to the same cloud-drive account on every device. |
| Cloud drive | OneDrive (personal or work) with a shared folder that all devices point to. |
| Privileges | Administrator for installation only; normal use does not require elevation. |
| Network | Required for the first sync and whenever the cloud drive is not fully downloaded. |
| Disk | Installer ~3 MB; allow several GB for sync data and backups. |

Chinese folder names and paths containing spaces are supported.

## Build from source

```bash
npm install
npm run tauri build
```

The installer appears in `src-tauri/target/release/bundle/nsis/`.
For CI, `.github/workflows/build.yml` builds on `windows-latest` and stamps the version with a Beijing-time
timestamp (e.g. `1.0.0+20261205.1830`) so older and newer installers are easy to distinguish.

## Repository and privacy

- The repository contains **no credentials, tokens, or passwords**.
- Settings live in `%APPDATA%\com.wbsync.center\settings.json` on each machine — never in the cloud folder or the repo.
- Audit records and logs live under `%APPDATA%`, so uninstalling the app does **not** delete them.
- Backups live in `~\.workbuddy\sync-backups` (local) and `<cloud>\shared-backups` (cloud), outside the install directory.

## 中文速览

- 非官方第三方工具，与 WorkBuddy 官方无关。
- 需要：Windows 10/11 64 位、WebView2、PowerShell 5.1、OneDrive、已安装并登录同一账号的 WorkBuddy。
- 安装需管理员，日常使用不需要；中文路径已支持。
- 首次启动会**只读探测**本机状态（全新机 / 历史用户 / 已配置），历史用户不会覆盖任何数据。
- 配置和日志放在 `%APPDATA%`，备份放在 `.workbuddy` 和云端目录——卸载程序不会删除它们。
- 未签名安装包会触发 SmartScreen 警告，这是正常的；自行编译时也一样。

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Issues and pull requests are welcome.

## License

MIT — see [LICENSE](LICENSE).
