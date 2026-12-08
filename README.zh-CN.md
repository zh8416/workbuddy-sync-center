# WB Sync Center（中文说明）

跨多台电脑同步 WorkBuddy 对话数据的第三方桌面客户端。

非官方工具，与 WorkBuddy 及其发行方无关联、未获背书。

[English README](README.md) · [更新记录（中英）](changelog.md) · [贡献指南](CONTRIBUTING.md) · [许可证](LICENSE)

---

## 它是做什么的

WorkBuddy 把对话数据存在两个地方：`workbuddy.db` 记录会话列表与更新时间，`projects/**/*.jsonl` 保存真正的对话正文。只同步其中一个会丢数据。本工具把已有的 PowerShell 同步内核包进 Tauri 2 桌面程序，并补充了：

- **打开即状态裁决** — 读取本机与云端快照、进程状态，给出明确建议（拉取 / 推送 / 智能合并 / 先处理冲突）。状态和进程数每 5 秒刷新一次。
- **Rust 进程检测** — 通过 Windows API（`EnumProcesses` + `GetModuleBaseNameW`）只统计真正占用数据库的 `WorkBuddy` / `WorkBuddy-app` 主程序，检测时不启动 PowerShell，支持 Windows 10/11。
- **智能双向合并** — 带结构化进度，全程自动备份。
- **操作记录** — 汇总所有设备（每台机器一个 JSONL 文件，在 OneDrive 上不会产生冲突副本）。
- **备份管理 / 对话校验 / 问题处置 / 自动更新 / 使用说明**。
- **WorkBuddy 退出提醒** — 可选客户端内弹窗或 Windows 原生通知；即使同步客户端已经退出，后台仍会提醒。
- **首次启动探测** — 判断这是一台全新电脑、已有同步数据的旧机器、还是已配置的机器，并列出判断依据。探测过程**只读**，不改任何文件。
- **数据格式兼容检查** — 识别已知的 v1 格式（`spaces.device_id` + JSONL），遇到无法识别的 WorkBuddy 格式会明确提示。

## 运行要求

| 项目 | 要求 |
|---|---|
| 操作系统 | Windows 10 64 位（建议 22H2 / build 19045 以上）或 Windows 11 64 位。不支持 Windows 7/8 和 32 位系统。 |
| 运行时 | WebView2 Runtime（Win11 及较新 Win10 自带）、VC++ 2015-2022 x64。 |
| PowerShell | 5.1（Windows 10/11 自带）。同步内核仍在用它，程序用 `-ExecutionPolicy Bypass` 调用，**不需要**你改执行策略。 |
| WorkBuddy | 必须已安装，并在每台电脑上登录同一个网盘账号。 |
| 网盘 | OneDrive（个人版或工作版），所有电脑指向同一个共享目录。 |
| 权限 | 仅安装时需要管理员权限，日常使用不需要。 |
| 网络 | 更新、拉取远端使用说明、以及网盘文件未完全下载时需要。 |
| 磁盘 | 安装包约 3 MB；同步数据和备份请预留数 GB 空间。 |

支持中文目录名和带空格的路径。

## 下载与安装

到 [Releases 页面](https://github.com/zh8416/workbuddy-sync-center/releases) 下载最新安装包（文件名带时间戳，例如 `WB.Sync.Center_1.0.0+20261208.1648_x64-setup.exe`，数字越大越新）。双击安装即可，安装位置可自选。

- 未签名的安装包会触发 Windows SmartScreen 警告，属正常现象，选择"更多信息 → 仍要运行"即可；自行编译的版本同样如此。
- 安装需要管理员权限，日常运行不需要。
- 从旧版（`WorkBuddy同步中心` / `com.zh.synccenter`）升级时，配置会自动迁移到新标识 `com.wbsync.center`；数据目录不受影响。

## 首次使用

1. 确保 WorkBuddy 和 OneDrive 都已安装并登录**同一个账号**，且 WorkBuddy 至少启动登录过一次。
2. 启动本程序。首次运行会只读探测本机状态：
   - **全新电脑**：未发现 WorkBuddy 数据，按提示选择云端同步目录后完成设置。
   - **历史用户**：发现旧同步痕迹（快照、旧 cmd 脚本、操作记录等），会自动推荐云端目录，接入时**不会覆盖**任何数据。
   - **已配置**：本机已有配置，直接进入主界面。
3. 向导会显示判断依据和数据格式兼容状态，确认无误后点"完成设置"。

## 标准操作流程

**核心原则：pull → 使用 → 完全退出 WorkBuddy → push。每台电脑都按这个顺序。**

1. 在一台电脑上工作前，先看「状态总览」页的状态裁决，按建议操作（通常是拉取）。
2. 使用 WorkBuddy。
3. 切换电脑前，**完全退出 WorkBuddy（含托盘图标）**，然后推送。
4. 等 OneDrive 把 `sync-state.json` 和 `shared` 目录同步完成（通常 1–5 分钟），再到另一台电脑操作。

**绝对不要两台电脑同时使用 WorkBuddy**，也不要同时执行写操作（推送 / 合并 / 拉取），否则可能同时改动 `sync-state.json`，在 OneDrive 里生成冲突副本。

## 界面功能

- **状态总览**：设备信息、状态裁决、同步操作入口；顶部显示 WorkBuddy 进程数与快捷按钮。
- **对话校验**：对比本地与云端 jsonl 行数，找出缺失或被回滚的对话；支持深度校验和会话记录恢复。
- **同步操作**：拉取、推送、智能双向合并、修复分组归属、修复项目目录、强制推送。所有写操作都有自动备份。
- **操作记录**：按设备、动作筛选，可导出 CSV。
- **备份管理**：查看本机 / 云端备份列表与清理计划；pinned 的备份不会被清理。
- **自动更新**：检查 GitHub 官方与镜像源，显示下载进度条并静默安装。
- **问题处置**：内置历史问题的标准处置步骤，可直接执行对应操作。
- **使用说明**：从 GitHub `doc/help.json` 拉取，打开时自动检查更新，离线时用缓存。
- **设置**：云端同步目录、同步根目录、备份保留份数、深度校验、退出提醒开关与样式等。
- **主题**：深色 / 浅色 / 跟随系统（跟随 Windows 主题，实时切换）。
- **语言**：中文 / English，切换后保持。

进度反馈：点击写操作按钮后，顶部会显示"第 N / M 步 + 百分比 + 当前阶段"，操作卡片本身也显示执行进度。

## 关于进程检测

首页状态、写操作守卫和退出提醒使用同一套判定：只统计真正占用数据库的 `WorkBuddy` / `WorkBuddy-app` 主程序。

WorkBuddy 新版会常驻 `WorkBuddyUpdateService.exe`、`WorkBuddy-updater.exe`、computer-use 辅助进程等，它们**不锁数据库**，且主程序退出后仍可能残留。这些进程不计入"WorkBuddy 运行中"，否则拉取 / 推送会被永久误锁。

检测由 Rust 直接调用 Windows API 完成，不启动 PowerShell；后台监控也复用这套逻辑。点击"一键关闭 WorkBuddy"时会清理所有相关进程（含辅助进程）。

## WorkBuddy 退出提醒

设置页提供两个选项：

- **WorkBuddy 退出提醒开关**：首次安装、以及首次升级到该功能时默认关闭；后续升级保留你的选择。配置项为 `%APPDATA%\com.wbsync.center\config.json` 中的 `WbExitReminder`。
- **WorkBuddy 退出提醒样式**：
  - `客户端内提醒`：保持现有客户端弹窗和按钮样式，由客户端每 5 秒检测进程并在退出后提醒。
  - `Windows 原生弹窗`：由后台计划任务发送系统通知，点击通知会打开同步客户端；客户端已退出时仍能提醒。

后台进程只统计主程序，且会排除辅助进程；提醒有 3 秒去抖，避免 WorkBuddy 更新重启时误报。

## 本程序对电脑做了哪些修改

所有修改都限定在当前用户范围，不写系统目录：

- **用户数据目录**：`%APPDATA%\com.wbsync.center\`，保存设置（`settings.json`、`config.json`）、审计记录、日志、更新缓存、远端说明缓存（`doc-cache\`）。卸载程序**不会**删除它们。
- **计划任务**：`WB Sync Center Exit Monitor`，安装/更新时由 NSIS 创建，卸载时删除。登录后以当前用户身份运行 `"<安装目录>\sync-center.exe" --monitor`，无黑框、无控制台窗口。
- **轮询**：客户端运行时每 5 秒刷新状态与进程数；后台监控也是 5 秒一次，均使用 Rust Windows API，不会反复启动 PowerShell。
- **原生通知**：使用安装快捷方式的 AUMID `com.wbsync.center`，不注册额外协议，不注册 COM 组件，不修改系统通知设置。
- **自动更新**：从 GitHub 官方与镜像源下载，显示字节级进度；只等待主客户端退出，后台监控进程不会被误判；通过临时计划任务在交互会话中静默安装，临时任务用完即删。
- **远端说明**：使用说明页每次打开都尝试从 GitHub 官方及镜像拉取 `doc/help.json`，缓存到 `%APPDATA%`；离线时使用缓存或安装包内嵌副本。
- **备份目录**：本机 `~\.workbuddy\sync-backups`，云端 `<云端目录>\shared-backups`。

仓库和云端目录都**不含**凭证、密钥或密码。

## 从源码编译

```bash
npm install
npm run tauri build
```

安装包生成在 `src-tauri/target/release/bundle/nsis/`。

CI 配置 `.github/workflows/build.yml` 在 `windows-latest` 上构建，并把版本号盖上北京时间时间戳（例如 `1.0.0+20261205.1830`），便于区分新旧安装包。版本历史见 [changelog.md](changelog.md)；每次发版提交请同步更新该文件。

## 与其他工具共存

旧版 WPF 程序（`Start-SyncCenter-Admin.vbs` / `Start-SyncCenter.cmd`）和本程序操作的是**同一份**云端数据，格式一致，先后使用不会冲突。注意：

- 不要两台电脑**同时**执行写操作。
- 旧版 vbs 用的是云端那份较旧的内核脚本；本程序内置的是新版。核心同步逻辑相同，建议逐步统一到本程序，vbs 留作应急。
- 操作记录分两处：vbs 写在云端 `SyncCenter\audit`（所有机器可见），本程序写在本机 `%APPDATA%`。都不会丢，但查看时会分开显示。

## 参与贡献

见 [CONTRIBUTING.md](CONTRIBUTING.md)。欢迎提交 Issue 和 Pull Request。

## 许可证

MIT — 见 [LICENSE](LICENSE)。
