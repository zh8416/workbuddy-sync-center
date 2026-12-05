# WorkBuddy 同步中心（Tauri 版）

多台电脑之间同步 WorkBuddy 对话数据的桌面客户端。界面仿「烟雨OTA工具箱」的主框架，业务逻辑完全复用现有 PowerShell 同步内核。

## 设计原则

1. **不重写业务逻辑**：所有同步逻辑（DB 并集合并、jsonl 校验、快照、备份）都在内置 PowerShell 模块里，Tauri 只负责界面和调用。
2. **零硬编码路径**：不再写死 `D:\OneDrive\WorkBuddy-Config`。首次启动时用户指定云端同步目录，配置保存在本机 `%APPDATA%\WorkBuddySyncCenter\settings.json`。
3. **脚本内置**：`embedded/lib/*.psm1`、`rules.json`、`help.json`、`workbuddy-sync.ps1` 随安装包分发，运行时从程序目录读取。
4. **敏感信息**：仓库中不含任何凭证/密钥。mock 数据里的机器名是占位符。详见下方"仓库与隐私"。

## 项目结构

```
SyncCenter-Tauri/
├── src/                      # React 前端
│   ├── App.tsx               # 全部界面（侧边栏/仪表盘/各视图/首启向导）
│   └── styles.css            # 明暗双主题，CSS 变量
├── src-tauri/
│   ├── src/lib.rs            # Rust 后端：命令桥接、配置读写、进度事件
│   ├── tauri.conf.json       # 窗口、打包、资源
│   └── icons/                # 应用图标
├── embedded/                 # 内置 PowerShell 内核（从 OneDrive 复制）
│   ├── lib/*.psm1
│   ├── rules.json
│   ├── help.json
│   └── workbuddy-sync.ps1
├── bridge.ps1                # PowerShell 桥接层（UTF-8 BOM + ASCII JSON 输出）
└── scripts/gen-icon.mjs      # 图标生成脚本
```

## 关键实现细节

### PowerShell 输出编码
PowerShell 5.1 子进程走 OEM 代码页（GBK），中文 JSON 会被截断。`bridge.ps1` 用 `ConvertTo-AsciiJson` 把所有非 ASCII 字符转成 `\uXXXX`，输出纯 ASCII。前端 `JSON.parse` 和 Rust `serde_json` 会自动还原中文。

### 路径注入
内置版 `core-common.psm1` 用环境变量 `WB_CLOUD_DIR` 覆盖云端目录，`WB_EMBEDDED_DIR` 指定内置资源目录。这两个变量由 Rust 后端在调用桥接脚本时注入。

### 配置存储
`settings.json` 存在 `%APPDATA%\WorkBuddySyncCenter\`，**不进 OneDrive，不进仓库**，避免同步冲突和隐私泄露。

## 仓库与隐私

- **建议使用私有仓库**（`github.com/zh8416/`，私有免费）
- 扫描结果：无 API key / token / 密码
- 低敏信息：mock 数据已脱敏为占位机器名、`<云端目录>`；`rules.json` 中仍有通用路径描述（非个人路径）
- 若将来转公开：需再处理 `embedded/` 里脚本注释中的通用路径文字，并加 `.gitignore` 排除 `settings.json`、`audit/`、`logs/`

## 构建

```bash
npm install
npm run tauri build
```

产物在 `src-tauri/target/release/bundle/nsis/`。

## 前置依赖

- Node.js 22+
- Rust（MSVC 或 GNU 工具链）
- WebView2 Runtime
- Windows 10 1809+
