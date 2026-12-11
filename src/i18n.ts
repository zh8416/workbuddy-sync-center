// 轻量双语字典：以中文原文作 key，英文模式返回对应译文。
// 未命中的条目回退中文，保证任何新增文案都不会变成空白。

export type Lang = "zh" | "en";

const DICT: Record<string, string> = {
  // 导航 / 通用
  "状态总览": "Overview", "对话校验": "Verify transcripts", "同步操作": "Sync actions",
  "操作记录": "Audit log", "备份管理": "Backups", "问题处置": "Runbook",
  "使用说明": "Help", "设置": "Settings", "工作台": "Workspace", "工具": "Tools",
  "本机": "This PC", "设备信息": "Device info", "资源监控": "Resources",
  "各设备操作记录": "Activity by device",
  "主题": "Theme", "深色": "Dark", "浅色": "Light", "跟随系统": "Follow system",
  "刷新状态": "Refresh status", "刷新": "Refresh", "导出 CSV": "Export CSV",
  "执行中": "Running", "请稍候": "please wait", "就绪 · 状态已裁决": "Ready · status resolved",
  "正在检测本机与云端状态…": "Checking local and cloud status…",
  "首次读取约需 3 秒，请稍候": "First read takes about 3 seconds.",
  "暂无记录": "No records", "读取中…": "Loading…", "读取失败": "Load failed",
  "暂无日志": "No log yet", "运行中…": "Running…", "执行日志": "Execution log",

  // 顶部
  "状态检测中…": "Checking status…",
  "WorkBuddy 运行中 ({n})": "WorkBuddy running ({n})",
  "WorkBuddy 已关闭": "WorkBuddy closed",
  "一键关闭 WorkBuddy": "Close WorkBuddy",
  "WorkBuddy 同步中心 - ": "WB Sync Center - ",

  // 动作
  "智能双向合并": "Smart two-way merge", "拉取 PULL": "Pull", "推送 PUSH": "Push",
  "强制推送": "Force push", "关闭 WorkBuddy": "Close WorkBuddy",
  "修复分组归属": "Fix group ownership", "修复项目目录": "Fix project folders",
  "预览清理计划": "Preview cleanup", "执行备份清理": "Run cleanup",
  "恢复缺失会话": "Restore sessions", "备份清理": "Backup cleanup",
  "操作完成": "Done", "操作失败": "Failed",
  "WorkBuddy 已退出": "WorkBuddy has exited",
  "对话改动可能尚未推送到云端。现在执行 PUSH，避免本机进度丢失。": "Conversation changes may not be pushed yet. Run PUSH now so local progress is not lost.",
  "稍后再说": "Later", "立即推送": "Push now", "关闭": "Close",
  "正在下载安装包": "Downloading installer",
  "WorkBuddy 退出提醒开关": "WorkBuddy exit reminder",
  "检测到 WorkBuddy 完全退出后提醒及时推送对话改动": "Remind to push conversation changes after WorkBuddy fully exits",
  "WorkBuddy 退出提醒样式": "Exit reminder style",
  "客户端内显示弹窗，或使用 Windows 原生通知": "Show an in-app dialog or a native Windows notification",
  "客户端内提醒": "In-app dialog", "Windows 原生弹窗": "Windows notification",
  "文档加载失败": "Failed to load document", "来源": "Source", "已更新": "updated",
  "合并报告": "Merge report", "合并报告：分叉已双份保留": "Merge report: diverged transcripts kept in both copies",
  "WAL 已自动合并进主库": "WAL has been merged into the main database", "WAL 合并失败": "WAL merge failed",
  "检测到 {a} 段内容分叉，两端版本已各自备份，未丢失任何一侧。合并已继续完成。": "Detected {a} diverged transcript(s). Both sides are backed up separately; nothing was lost. Merge completed.",
  "本地备份": "Local backup", "云端备份": "Cloud backup",
  "后续方案：如需只保留一侧，请到上述隔离目录取回对应版本，覆盖 projects 下的同名对话后重新同步；确认无误后可删除隔离目录。": "Next steps: to keep only one side, restore the desired copy from the quarantine folder above, overwrite the same-named transcript under projects, and sync again. Delete the quarantine folder once verified.",
  "正在获取说明文档…": "Fetching documentation...", "第": "Section", "节": "",
  "数据库健康检查": "DB health check", "修复数据库": "Repair database",
  "数据库健康": "Database health", "尚未检查": "Not checked yet",
  "重新检查": "Re-check", "已清理": "Cleaned", "个残留文件": "stale files",
  "备份": "Backup", "已自动修复数据库残留": "Database residue auto-repaired",
  "仅在 WorkBuddy 关闭且存在可安全清理的残留时可用": "Available only when WorkBuddy is closed and safe-to-clean residue exists",
  "WorkBuddy 运行中，检查已跳过；完全退出后可重新检查。": "WorkBuddy is running; check skipped. Exit it fully to re-check.",
  "只读检查数据库残留锁文件": "Read-only check for stale database lock files",
  "关闭 WorkBuddy 后清理残留锁文件（先备份）": "Clean stale lock files after closing WorkBuddy (backup first)",
  "未发现可安全清理的残留": "No safely-cleanable residue found",
  "请先关闭 WorkBuddy": "Close WorkBuddy first",
  "自动修复数据库残留": "Auto-repair database residue",
  "启动时及同步操作后检查；发现可安全清理的残留时自动备份并改名，绝不删除数据":
    "Check on startup and after sync; if safe residue is found, back up and rename it automatically — never delete data",
  "准备中…": "Preparing…", "已完成": "Completed", "执行失败": "Failed",
  "正在准备…": "Preparing…", "正在执行…": "Working…",
  "第 {a} / {b} 步": "Step {a} of {b}",

  // 仪表盘
  "双向都有新内容，单独拉取会丢失本机进度 → 请点「智能双向合并」":
    "Both sides have new data; pulling alone loses local progress → use Smart merge",
  "云端有本机没有的新进度 → 推荐执行 PULL": "Cloud has newer data → Pull recommended",
  "本机有更新内容，此时拉取不会带来云端进度 → 请点「推送 PUSH」":
    "Local has newer data; pulling won't bring cloud progress → Push recommended",
  "本机与云端快照一致，无需拉取": "Snapshots match; nothing to pull",
  "双向都有新内容，单独推送会覆盖云端进度 → 请点「智能双向合并」":
    "Both sides have new data; pushing alone overwrites cloud → use Smart merge",
  "推荐执行 · 本机进度可直接发布到云端": "Recommended · publish local progress to cloud",
  "云端更新在前，请先拉取再推送": "Cloud is ahead; pull before pushing",
  "本机与云端快照一致，无需推送": "Snapshots match; nothing to push",
  "设备名称": "Device name", "云端快照": "Cloud snapshot", "同步状态": "Sync status",
  "最近推送": "Last push", "已同步": "In sync", "未同步": "Out of sync",
  "快照一致": "Snapshots match", "存在分歧": "Diverged",
  "本机对话": "Local chats", "本机备份": "Local backups", "技能": "Skills",
  "条": "", "份": "", "个": "",
  "本地项目": "Local projects", "云端项目": "Cloud projects",
  "请先关闭 WorkBuddy（顶部按钮）": "Close WorkBuddy first (top button)",
  "拉取云端 + 补回本机独有会话 + 推送，全程自动备份": "Pull cloud + restore local-only sessions + push, with automatic backups",
  "跳过冲突守卫，仅在确认本机数据最新时使用": "Bypass conflict guard; only when local data is definitely newest",
  "用云端快照更新本机": "Update this PC from cloud snapshot",
  "把本机数据发布到云端": "Publish local data to cloud",
  "双向分歧时首选": "Best choice when both sides diverged",
  "分组认领到本机并清理重复": "Claim groups to this PC and remove duplicates",
  "修正 slug 不匹配的目录名": "Fix folder names with mismatched slugs",
  "跳过守卫，谨慎使用": "Bypass guard; use with care",

  // 视图标题
  "对比本地与云端 jsonl 行数，找出缺失或被回滚的对话":
    "Compare local and cloud jsonl line counts to find missing or rolled-back chats",
  "快速校验": "Quick check", "深度校验": "Deep check",
  "对话": "Conversation", "本地": "Local", "云端": "Cloud", "判定": "Verdict",
  "说明": "Details", "未发现差异": "No differences found", "点击上方按钮开始校验": "Click a button above to start",
  "所有操作均有自动备份，执行前请确认 WorkBuddy 已完全退出":
    "All actions create automatic backups; make sure WorkBuddy is fully closed first",
  "恢复会话记录": "Restore sessions",
  "汇总所有设备的操作历史（按机器分文件，避免 OneDrive 冲突）":
    "History from all devices (one file per machine to avoid OneDrive conflicts)",
  "全部设备": "All devices", "全部动作": "All actions", "搜索摘要": "Search summary",
  "时间": "Time", "设备": "Device", "动作": "Action", "结果": "Result", "耗时": "Duration",
  "快照": "Snapshot", "摘要": "Summary",
  "本机保留最近 {a} 份、云端保留最近 {b} 份；pinned 的备份永不清理":
    "Keep last {a} locally and {b} in cloud; pinned backups are never removed",
  "预览清理": "Preview cleanup", "执行清理": "Run cleanup", "现有备份": "Existing backups",
  "位置": "Location", "名称": "Name", "大小": "Size", "文件数": "Files", "标记": "Flag",
  "暂无备份": "No backups", "清理计划": "Cleanup plan",
  "共 {a} 份 · 保留 {b} 份": "{a} total · keep {b}",
  "待清理 {a} 份 · 可释放 {b}": "{a} to remove · free {b}",
  "当前无需清理的备份": "Nothing to clean up",
  "内置历史遇到的全部问题与标准处置步骤（读取自 rules.json）":
    "Known issues and standard fixes (from rules.json)",
  "搜索问题": "Search issues", "错误": "Error", "提醒": "Warning",
  "原因：": "Cause: ", "建议：": "Suggestion: ", "执行对应操作": "Run the fix",
  "没有匹配的问题": "No matching issues",
  "换机流程、标准操作顺序、常见问题（读取自 help.json）":
    "Migration flow, standard order, FAQ (from help.json)",
  "第 {n} 节": "Section {n}", "暂无说明内容": "No help content",
  "同步行为的全局配置（保存在本机，不上传云端）":
    "Global sync settings (stored locally, never uploaded)",
  "云端同步目录": "Cloud sync folder", "所有设备必须指向同一目录": "All devices must use the same folder",
  "重新选择…": "Change…", "重新选择云端同步目录": "Choose cloud sync folder",
  "本机备份保留份数": "Local backups to keep",
  "超出份数的备份在清理时优先删除，pinned 不受影响": "Oldest backups beyond this count are removed first; pinned are safe",
  "云端备份保留份数": "Cloud backups to keep", "同上，针对云端备份目录": "Same, for the cloud backup folder",
  "默认深度校验": "Deep verify by default", "校验时逐行验证对话前缀，更准但更慢": "Slower but more accurate line-by-line check",
  "写操作前二次确认": "Confirm before writes", "拉取/推送/合并前再确认一次": "Ask again before pull / push / merge",
  "包含设置文件": "Include settings files", "同步时带上 WorkBuddy 设置": "Include WorkBuddy settings in sync",
  "包含缓存": "Include cache", "同步时带上缓存目录（通常不需要）": "Include cache folders (usually unnecessary)",
  "状态自动刷新间隔": "Auto-refresh interval", "0 表示不自动刷新": "0 disables auto-refresh",
  "关闭窗口时": "On window close", "退出程序": "Exit application",
  "隐藏到托盘": "Hide to tray",
  "关闭窗口后继续后台运行，从托盘图标退出": "Keep running in background after closing; quit from the tray icon",
  "已切换，下次关闭窗口生效": "Saved. Takes effect next time you close the window",
  "保存中…": "Saving…", "保存设置": "Save settings", "✓ 已保存": "✓ Saved",
  "✓ 云端目录已更新，请刷新状态": "✓ Cloud folder updated; refresh status",
  "⚠ 该目录未找到同步脚本或状态文件，请确认选对": "⚠ No sync script or state file found; check the folder",

  // 向导
  "欢迎使用 WB Sync Center": "Welcome to WB Sync Center",
  "欢迎使用 WorkBuddy 同步中心": "Welcome to WB Sync Center",
  "正在检测本机环境…": "Checking this computer…",
  "检测完成": "Detection complete",
  "全新电脑": "New computer", "历史用户": "Returning user", "已配置": "Configured",
  "本机未发现 WorkBuddy 数据，将引导你完成初始化。": "No WorkBuddy data found; we'll guide you through setup.",
  "检测到本机或云端已有同步数据，接入后不会覆盖任何内容。": "Existing sync data found; joining will not overwrite anything.",
  "本机已配置同步目录，可直接进入主界面。": "This PC is already configured; you can continue to the dashboard.",
  "识别依据": "Evidence", "数据格式": "Data format",
  "已知格式 v1": "Known format v1", "未识别": "Unrecognized",
  "选择云端同步目录": "Choose cloud sync folder",
  "所有电脑必须指向同一个 OneDrive 目录": "All computers must point to the same OneDrive folder",
  "例如 D:/OneDrive/WorkBuddy-Config": "e.g. D:/OneDrive/WorkBuddy-Config",
  "浏览…": "Browse…", "✓ 识别到有效的同步目录": "✓ Valid sync folder found",
  "完成设置，进入同步中心": "Finish and open dashboard",
  "程序和安装位置由你决定；同步数据只写到你选的这个目录。配置保存在本机，不上传云端。":
    "You choose where to install; sync data is written only to the folder you select. Config stays local.",
  "检测到历史数据": "Existing data detected",
  "这是一台历史设备，初始化时请选择「接入已有同步」，避免覆盖云端数据。":
    "This is a returning device. Choose 'join existing' during setup to avoid overwriting cloud data.",
  "新机初始化": "Initialize this PC", "接入已有同步": "Join existing sync",
  "检测云端与本机…": "Checking cloud and local…",
  "正在初始化…": "Initializing…",
  "初始化完成": "Initialization complete",
  "初始化失败": "Initialization failed",

  // 自动更新
  "发现新版本": "New version available", "当前": "Current", "最新": "Latest",
  "立即更新": "Update now", "稍后": "Later", "更新中…": "Updating…",
  "检查更新": "Check for updates", "自动更新": "Auto update",
  "当前版本": "Current version", "最新版本": "Latest version",
  "已是最新版本": "You are up to date", "检查于": "Checked at",
  "检查更新失败": "Update check failed", "更新失败": "Update failed",
  "更新包已下载并启动安装，客户端稍后会自动重启": "Update downloaded and installer started. The client will restart shortly.",
  "GitHub 不可用，已使用备用源": "GitHub unavailable; using fallback source",
  "GitHub 官方不可用，已尝试镜像源": "GitHub official unavailable; mirrors were tried",
  "更新源": "Update source", "当前下载源": "Active download source",
  "选择 GitHub 原始地址、镜像，或自动选择延迟最低的源": "Use official GitHub, a mirror, or auto-pick the fastest source",
  "自动（延迟最低）": "Auto (lowest latency)", "自动选择": "auto-selected",
  "自定义镜像地址": "Custom mirror URL", "例如 https://gh-proxy.com/；留空则不启用": "e.g. https://gh-proxy.com/; leave blank to disable",
  "检查更新时并行测试所有源的延迟，下载失败会自动尝试其它源": "Latency is tested in parallel on check; failed downloads fall back to other sources",
  "地址": "Address", "延迟": "Latency", "状态": "Status", "操作": "Action",
  "可用": "Available", "不可用": "Unavailable", "使用": "Use",
  "已选择，请保存设置": "Selected; click Save settings to apply",
  "检测中…": "Testing…", "重新检测": "Re-check",
  "jsDelivr 类 CDN 只代理仓库 raw 文件，不能下载 Release 安装包，因此未列入更新源":
    "jsDelivr-style CDNs only mirror raw repo files, not Release installers, so they are not listed as update sources",
  "检查 GitHub 官方与镜像源，下载并安装最新版本": "Check official GitHub and mirrors, then download and install the latest version",
  "版本状态": "Version status", "更新源设置": "Update source settings",
  "检查更新时并行测试；jsDelivr 类 CDN 只代理仓库 raw 文件，不能下载 Release 安装包，因此未列入更新源":
    "Sources are tested in parallel on check; jsDelivr-style CDNs only mirror raw repo files, not Release installers",
  "点击「检查更新」后显示各源延迟": "Click Check for updates to test and show source latency",

  // 语言切换
  "中文": "中文", "English": "English", "语言": "Language",
};

export function translate(text: string, lang: Lang, vars?: Record<string, string | number>): string {
  let out = lang === "en" ? (DICT[text] ?? text) : text;
  if (vars) {
    for (const [k, v] of Object.entries(vars)) out = out.split(`{${k}}`).join(String(v));
  }
  return out;
}
