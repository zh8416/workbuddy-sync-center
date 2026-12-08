use std::fs::OpenOptions;
use std::io::{BufRead, BufReader, Write};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
#[cfg(windows)]
use std::os::windows::process::CommandExt;
use tauri::{Emitter, Manager};
use tauri::image::Image;
use tauri::menu::{Menu, MenuItem};
use tauri::tray::{MouseButton, TrayIconBuilder, TrayIconEvent};

static BUSY: AtomicBool = AtomicBool::new(false);

/// 安装包内资源目录
fn resource_dir(app: &tauri::AppHandle) -> std::path::PathBuf {
    if let Ok(d) = app.path().resource_dir() {
        if d.join("bridge.ps1").exists() {
            return d;
        }
    }
    // 开发模式：项目根
    let manifest = std::path::Path::new(env!("CARGO_MANIFEST_DIR"));
    manifest.parent().unwrap_or(manifest).to_path_buf()
}

fn bridge_path(app: &tauri::AppHandle) -> std::path::PathBuf {
    resource_dir(app).join("bridge.ps1")
}

fn embedded_path(app: &tauri::AppHandle) -> std::path::PathBuf {
    resource_dir(app).join("embedded")
}

/// 去掉 Windows 的 \\?\ 长路径前缀，否则 PowerShell 5.1 的 Join-Path 会报「drive 为空」
fn clean_path(p: &std::path::Path) -> String {
    let s = p.to_string_lossy().into_owned();
    s.strip_prefix(r"\\?\").unwrap_or(&s).to_string()
}

/// 用户配置存到 %APPDATA% 下（不进 OneDrive，避免同步冲突）。
/// v1.1 起 identifier 改为 com.wbsync.center，首次读取时自动迁移旧版配置。
#[derive(serde::Serialize, serde::Deserialize, Clone)]
#[serde(default)]
struct Settings {
    cloud_dir: String,
    /// 显式同步根目录。为空时脚本仍按旧逻辑推导，但不作为产品假设。
    sync_root: String,
    local_root: String,
    /// 本机 WorkBuddy 数据目录，默认 %USERPROFILE%\.workbuddy
    local_root_override: String,
    keep_local: i32,
    keep_cloud: i32,
    deep_verify: bool,
    /// 关闭主窗口时的行为：exit=退出进程；tray=隐藏窗口、托盘后台运行。
    /// 默认 exit，保持既有行为；用户可在设置页即时切换。
    close_action: String,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            cloud_dir: String::new(),
            sync_root: String::new(),
            local_root: String::new(),
            local_root_override: String::new(),
            keep_local: 3,
            keep_cloud: 3,
            deep_verify: false,
            close_action: "exit".into(),
        }
    }
}

fn settings_path(app: &tauri::AppHandle) -> Result<std::path::PathBuf, String> {
    let base = app.path().app_data_dir().map_err(|e| e.to_string())?;
    std::fs::create_dir_all(&base).map_err(|e| e.to_string())?;
    let current = base.join("settings.json");
    if !current.exists() {
        // 从旧 identifier / 旧产品名迁移配置，避免老用户升级后"设置丢失"
        if let Some(parent) = base.parent() {
            for legacy in ["com.zh.synccenter", "WorkBuddySyncCenter"] {
                let old = parent.join(legacy).join("settings.json");
                if old.exists() {
                    let _ = std::fs::copy(&old, &current);
                    break;
                }
            }
        }
    }
    Ok(current)
}

#[tauri::command]
fn get_settings(app: tauri::AppHandle) -> Result<Settings, String> {
    let p = settings_path(&app)?;
    if !p.exists() {
        return Ok(Settings::default());
    }
    let text = std::fs::read_to_string(&p).map_err(|e| e.to_string())?;
    serde_json::from_str(&text).map_err(|e| e.to_string())
}

#[tauri::command]
fn save_settings(app: tauri::AppHandle, settings: Settings) -> Result<(), String> {
    let p = settings_path(&app)?;
    let text = serde_json::to_string_pretty(&settings).map_err(|e| e.to_string())?;
    std::fs::write(&p, text).map_err(|e| e.to_string())
}

/// 用 Windows API 直接统计占用 workbuddy.db 的主程序进程。
/// 口径与 PowerShell 内核 Get-WBProcessCount 一致：只算 WorkBuddy / WorkBuddy-app，
/// 排除 WorkBuddyUpdateService、workbuddy-cu* 等辅助/更新进程。
#[cfg(windows)]
pub fn count_workbuddy_main_processes() -> i32 {
    use windows_sys::Win32::Foundation::{CloseHandle, HANDLE};
    use windows_sys::Win32::System::ProcessStatus::{EnumProcesses, GetModuleBaseNameW};
    use windows_sys::Win32::System::Threading::{
        OpenProcess, PROCESS_QUERY_INFORMATION, PROCESS_VM_READ,
    };

    let debug = std::env::var_os("WB_MONITOR_DEBUG").is_some();
    let mut pids: Vec<u32> = vec![0; 512];
    let mut needed: u32;
    loop {
        let mut current: u32 = 0;
        let ok = unsafe {
            EnumProcesses(
                pids.as_mut_ptr(),
                (pids.len() * std::mem::size_of::<u32>()) as u32,
                &mut current,
            )
        };
        if debug {
            eprintln!("MONITOR enum ok={} current={}", ok, current);
        }
        if ok == 0 { return 0; }
        needed = current;
        let n = (needed as usize) / std::mem::size_of::<u32>();
        if n <= pids.len() { break; }
        pids.resize(n + 64, 0);
    }

    let total = (needed as usize) / std::mem::size_of::<u32>();
    let mut count = 0i32;
    for &pid in pids.iter().take(total) {
        if pid == 0 { continue; }
        let handle: HANDLE = unsafe {
            OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ, 0, pid)
        };
        if handle.is_null() {
            if debug {
                eprintln!("MONITOR pid={} open failed", pid);
            }
            continue;
        }
        let mut name = [0u16; 260];
        let len = unsafe {
            GetModuleBaseNameW(handle, std::ptr::null_mut(), name.as_mut_ptr(), name.len() as u32)
        };
        unsafe { CloseHandle(handle); }
        if len == 0 {
            if debug {
                eprintln!("MONITOR pid={} name len=0", pid);
            }
            continue;
        }
        let s = String::from_utf16_lossy(&name[..len as usize]);
        if debug {
            eprintln!("MONITOR pid={} name={}", pid, s);
        }
        let lower = s.to_ascii_lowercase();
        let base = lower.strip_suffix(".exe").unwrap_or(&lower);
        if base.eq_ignore_ascii_case("workbuddy") || base.eq_ignore_ascii_case("workbuddy-app") {
            count += 1;
        }
    }
    count
}

#[cfg(not(windows))]
pub fn count_workbuddy_main_processes() -> i32 { 0 }

/// 后台监控：读取桥接配置；只有开关打开且样式为 windows 时才弹原生 Toast。
fn read_reminder_config() -> (bool, String) {
    let appdata = std::env::var("APPDATA").unwrap_or_default();
    let path = std::path::Path::new(&appdata).join("com.wbsync.center").join("config.json");
    let text = std::fs::read_to_string(path).unwrap_or_default();
    let text = text.trim_start_matches('\u{feff}');
    let v: serde_json::Value = serde_json::from_str(text).unwrap_or_default();
    let enabled = v
        .get("WbExitReminder")
        .or_else(|| v.get("wbExitReminder"))
        .and_then(|x| x.as_bool())
        .unwrap_or(false);
    let style = v
        .get("WbExitReminderStyle")
        .or_else(|| v.get("wbExitReminderStyle"))
        .and_then(|x| x.as_str())
        .unwrap_or("inapp")
        .to_string();
    (enabled, style)
}

#[cfg(windows)]
pub fn show_exit_toast() {
    use tauri_winrt_notification::Toast;
    let exe = std::env::current_exe().unwrap_or_default();
    let launch_exe = exe.clone();
    let _ = Toast::new("com.wbsync.center")
        .title("WorkBuddy 已退出")
        .text1("对话改动可能尚未推送，请打开同步中心执行 PUSH。")
        .on_activated(move |_| {
            let exe = launch_exe.clone();
            if exe.exists() {
                let _ = Command::new(exe).spawn();
            }
            Ok(())
        })
        .show();
}

#[cfg(not(windows))]
pub fn show_exit_toast() {}

/// 后台监控单次探测，供命令行自测：`sync-center.exe --once`
pub fn run_monitor_once() {
    println!("{}", count_workbuddy_main_processes());
}

/// 后台监控独立日志（无 AppHandle，直接写客户端 AppData）。
fn monitor_log(line: &str) {
    use std::time::{SystemTime, UNIX_EPOCH};
    let appdata = std::env::var("APPDATA").unwrap_or_default();
    let dir = std::path::Path::new(&appdata).join("com.wbsync.center");
    if std::fs::create_dir_all(&dir).is_err() { return; }
    let secs = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs();
    if let Ok(mut f) = OpenOptions::new().create(true).append(true).open(dir.join("diagnostic.log")) {
        let _ = writeln!(f, "[MON] {} {}", secs, line);
    }
}

/// 后台监控主循环：由计划任务在用户登录时以 `--monitor` 启动。
pub fn run_monitor() {
    use std::thread;
    use std::time::{Duration, Instant};

    let interval = std::env::var("WB_MONITOR_INTERVAL")
        .ok()
        .and_then(|s| s.parse::<u64>().ok())
        .unwrap_or(5)
        .max(1);
    let debounce = Duration::from_secs(3);
    let mut prev: Option<bool> = None;
    let mut stop_since: Option<Instant> = None;
    let mut prompted = false;
    let mut last_count: i32 = -1;
    monitor_log("started");

    loop {
        let n = count_workbuddy_main_processes();
        if n != last_count {
            monitor_log(&format!("count={} running={}", n, n > 0));
            last_count = n;
        }
        let running = n > 0;
        match prev {
            None => {}
            Some(true) if !running => {
                stop_since = Some(Instant::now());
                monitor_log("stopped detected, debounce started");
            }
            Some(false) if running => {
                stop_since = None;
                prompted = false;
                monitor_log("WorkBuddy restarted, reminder cancelled");
            }
            _ => {}
        }
        prev = Some(running);

        if !running && !prompted {
            let (enabled, style) = read_reminder_config();
            if enabled && style == "windows" {
                if let Some(since) = stop_since {
                    if since.elapsed() >= debounce {
                        show_exit_toast();
                        prompted = true;
                        monitor_log("native toast shown");
                    }
                }
            }
        }
        thread::sleep(Duration::from_secs(interval));
    }
}

/// 读取关闭窗口行为（托盘/关闭事件回调使用）；任何异常都回退到 exit，避免"关不掉"。
fn read_close_action(app: &tauri::AppHandle) -> String {
    match get_settings(app.clone()) {
        Ok(s) if s.close_action == "tray" => "tray".into(),
        _ => "exit".into(),
    }
}

#[tauri::command]
fn validate_cloud_dir(path: String) -> Result<serde_json::Value, String> {
    let p = std::path::Path::new(&path);
    let exists = p.exists();
    let has_sync_script = p.join("workbuddy-sync.ps1").exists();
    let has_state = p.join("sync-state.json").exists();
    Ok(serde_json::json!({
        "exists": exists,
        "hasSyncScript": has_sync_script,
        "hasState": has_state,
        "valid": exists && (has_sync_script || has_state)
    }))
}

/// 首次启动探测：判断本机是全新机 / 历史用户 / 已配置，并检测 WorkBuddy 数据格式兼容性。
/// 探测只读，不修改任何文件；不要求已设置云端目录。
#[tauri::command]
fn probe_machine(app: tauri::AppHandle) -> Result<serde_json::Value, String> {
    let script = bridge_path(&app);
    if !script.exists() {
        return Err(format!("找不到内置桥接脚本: {}", script.display()));
    }
    let embedded = embedded_path(&app);
    let mut args: Vec<String> = vec![
        "-NoProfile".into(), "-NonInteractive".into(),
        "-ExecutionPolicy".into(), "Bypass".into(),
        "-File".into(), clean_path(&script),
        "-Action".into(), "probe".into(),
        "-EmbeddedDir".into(), clean_path(&embedded),
    ];
    // 已配置用户：带上目录，探测其格式；新机：留空让脚本自行扫描常见位置
    let settings = get_settings(app.clone()).unwrap_or_default();
    if !settings.cloud_dir.is_empty() {
        args.push("-CloudDir".into());
        args.push(settings.cloud_dir.clone());
    }
    let user_data = app.path().app_data_dir().unwrap_or_default();
    args.push("-UserDataDir".into());
    args.push(clean_path(&user_data));

    let out = Command::new("powershell.exe")
        .args(&args)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .map_err(|e| e.to_string())?;
    let text = String::from_utf8_lossy(&out.stdout);
    for line in text.lines() {
        if let Some(rest) = line.strip_prefix("@@RESULT@@") {
            return serde_json::from_str::<serde_json::Value>(rest).map_err(|e| e.to_string());
        }
    }
    Err(String::from_utf8_lossy(&out.stderr).trim().to_string())
}

/// 客户端自身信息：版本（含构建戳）与 exe 路径，供自动更新使用。
#[tauri::command]
fn get_app_info(app: tauri::AppHandle) -> Result<serde_json::Value, String> {
    let version = app.package_info().version.to_string();
    let exe = std::env::current_exe()
        .map(|p| clean_path(&p))
        .unwrap_or_default();
    Ok(serde_json::json!({ "version": version, "exePath": exe }))
}

/// 主动退出客户端，供自动更新流程调用（更新器会在外部等待本进程退出后再安装）。
#[tauri::command]
fn exit_app(app: tauri::AppHandle) {
    app.exit(0);
}

/// 确保当前用户计划在登录时启动退出监控（重复执行会覆盖同名任务）。
#[tauri::command]
fn ensure_monitor_task() -> Result<(), String> {
    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    let exe = clean_path(&exe);
    let tr = format!("\"{}\" --monitor", exe);
    let mut cmd = Command::new("schtasks.exe");
    cmd.args([
        "/Create", "/TN", "WB Sync Center Exit Monitor",
        "/TR", &tr, "/SC", "ONLOGON", "/RL", "LIMITED", "/F",
    ]);
    cmd.creation_flags(CREATE_NO_WINDOW);
    let out = cmd.output().map_err(|e| e.to_string())?;
    if !out.status.success() {
        return Err(String::from_utf8_lossy(&out.stderr).trim().to_string());
    }
    // ONLOGON 触发器不会在任务刚创建时运行，必须立即拉起一次，
    // 否则本次登录期间后台提醒完全不存在。
    let mut run = Command::new("schtasks.exe");
    run.args(["/Run", "/TN", "WB Sync Center Exit Monitor"]);
    run.creation_flags(CREATE_NO_WINDOW);
    let _ = run.output();
    Ok(())
}

/// 进程计数：替代 PowerShell 轮询，零子进程开销。
#[tauri::command]
fn get_workbuddy_process_count() -> i32 {
    count_workbuddy_main_processes()
}

/// 前端诊断日志：写入本客户端 AppData 下的 diagnostic.log，
/// 用于事后核对退出提醒/状态轮询是否按预期执行（用户测试时客户端可能被关闭）。
#[tauri::command]
fn append_diagnostic_log(app: tauri::AppHandle, line: String) -> Result<(), String> {
    let dir = app.path().app_data_dir().map_err(|e| e.to_string())?;
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let file = dir.join("diagnostic.log");
    let mut f = OpenOptions::new()
        .create(true)
        .append(true)
        .open(&file)
        .map_err(|e| e.to_string())?;
    writeln!(f, "{}", line).map_err(|e| e.to_string())
}

#[derive(Clone, serde::Serialize)]
struct ProgressPayload {
    action: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    line: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    step: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    total: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    label: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    phase: Option<String>,
}

#[derive(serde::Serialize)]
struct ActionOutcome {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    data: Option<serde_json::Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
    logs: Vec<String>,
}

/// 执行同步动作。所有业务逻辑都在内置 bridge.ps1 中复用现有 PowerShell 内核。
#[tauri::command]
async fn run_action(
    app: tauri::AppHandle,
    action: String,
    force: bool,
    deep: bool,
    extra: Option<String>,
) -> Result<ActionOutcome, String> {
    if BUSY.swap(true, Ordering::SeqCst) {
        return Ok(ActionOutcome {
            ok: false,
            data: None,
            error: Some("已有操作正在执行，请等待完成".into()),
            logs: vec![],
        });
    }
    let guard = BusyGuard;

    let script = bridge_path(&app);
    if !script.exists() {
        return Ok(ActionOutcome {
            ok: false,
            data: None,
            error: Some(format!("找不到内置桥接脚本: {}", script.display())),
            logs: vec![],
        });
    }

    // 读取用户指定的云端目录；未配置时给出友好提示（首次启动向导会拦住）
    let settings = get_settings(app.clone()).unwrap_or_default();
    if settings.cloud_dir.is_empty() {
        return Ok(ActionOutcome {
            ok: false,
            data: None,
            error: Some("尚未设置云端同步目录，请在首次启动向导中指定".into()),
            logs: vec![],
        });
    }

    let embedded = embedded_path(&app);
    let mut args: Vec<String> = vec![
        "-NoProfile".into(),
        "-NonInteractive".into(),
        "-ExecutionPolicy".into(),
        "Bypass".into(),
        "-File".into(),
        clean_path(&script),
        "-Action".into(),
        action.clone(),
        "-CloudDir".into(),
        settings.cloud_dir.clone(),
        "-EmbeddedDir".into(),
        clean_path(&embedded),
        "-UserDataDir".into(),
        clean_path(&app.path().app_data_dir().unwrap_or_default()),
    ];
    if !settings.sync_root.is_empty() {
        args.push("-RootDir".into());
        args.push(settings.sync_root.clone());
    }
    if deep {
        args.push("-Deep".into());
    }
    if let Some(e) = extra {
        args.push("-ExtraJson".into());
        args.push(e);
    } else if force {
        args.push("-ExtraJson".into());
        args.push(r#"{"force":true}"#.into());
    }

    let action_for_emit = action.clone();
    let app_for_emit = app.clone();

    let result = tauri::async_runtime::spawn_blocking(move || {
        let mut child = match Command::new("powershell.exe")
            .args(&args)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()
        {
            Ok(c) => c,
            Err(e) => {
                return ActionOutcome {
                    ok: false,
                    data: None,
                    error: Some(format!("无法启动 PowerShell: {}", e)),
                    logs: vec![],
                }
            }
        };

        let mut logs: Vec<String> = Vec::new();
        let mut final_data: Option<serde_json::Value> = None;
        let mut stderr_text = String::new();

        if let Some(out) = child.stdout.take() {
            for line in BufReader::new(out).lines().map_while(Result::ok) {
                if let Some(rest) = line.strip_prefix("@@LOG@@") {
                    logs.push(rest.to_string());
                    let _ = app_for_emit.emit(
                        "sync-progress",
                        ProgressPayload {
                            action: action_for_emit.clone(),
                            line: Some(rest.to_string()),
                            step: None,
                            total: None,
                            label: None,
                            phase: None,
                        },
                    );
                } else if let Some(rest) = line.strip_prefix("@@PROGRESS@@") {
                    if let Ok(v) = serde_json::from_str::<serde_json::Value>(rest) {
                        let act = v
                            .get("action")
                            .and_then(|x| x.as_str())
                            .map(|s| s.to_string())
                            .unwrap_or_else(|| action_for_emit.clone());
                        let _ = app_for_emit.emit(
                            "sync-progress",
                            ProgressPayload {
                                action: act,
                                line: None,
                                step: v.get("step").and_then(|x| x.as_i64()).map(|x| x as i32),
                                total: v.get("total").and_then(|x| x.as_i64()).map(|x| x as i32),
                                label: v.get("label").and_then(|x| x.as_str()).map(|s| s.to_string()),
                                phase: v.get("phase").and_then(|x| x.as_str()).map(|s| s.to_string()),
                            },
                        );
                    }
                } else if let Some(rest) = line.strip_prefix("@@RESULT@@") {
                    if let Ok(v) = serde_json::from_str::<serde_json::Value>(rest) {
                        final_data = Some(v);
                    }
                }
            }
        }
        if let Some(mut err) = child.stderr.take() {
            use std::io::Read;
            let _ = err.read_to_string(&mut stderr_text);
        }
        let status = child.wait().ok();

        match final_data {
            Some(v) => {
                let ok = v
                    .get("ok")
                    .and_then(|x| x.as_bool())
                    .or_else(|| v.get("Ok").and_then(|x| x.as_bool()))
                    .unwrap_or(true);
                let err = v.get("error").and_then(|x| x.as_str()).map(|s| s.to_string());
                ActionOutcome { ok, data: Some(v), error: err, logs }
            }
            None => {
                let detail = if stderr_text.trim().is_empty() {
                    format!("桥接脚本未返回结果（退出码 {:?}）", status.map(|s| s.code()))
                } else {
                    stderr_text.trim().to_string()
                };
                ActionOutcome { ok: false, data: None, error: Some(detail), logs }
            }
        }
    })
    .await;

    drop(guard);
    result.map_err(|e| e.to_string())
}

struct BusyGuard;
impl Drop for BusyGuard {
    fn drop(&mut self) {
        BUSY.store(false, Ordering::SeqCst);
    }
}

#[cfg(windows)]
const CREATE_NO_WINDOW: u32 = 0x08000000;
#[cfg(not(windows))]
const CREATE_NO_WINDOW: u32 = 0;

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_shell::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            // 重复启动时只激活已有窗口，不再开第二个实例
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.show();
                let _ = w.set_focus();
            }
        }))
        // 拦截主窗口关闭：按用户设置决定退出进程还是隐藏到托盘后台运行。
        // 自动更新调用 exit_app 走的是直接 exit，不触发此事件，不受影响。
        .on_window_event(|window, event| {
            if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                let app = window.app_handle();
                if read_close_action(&app) == "tray" {
                    api.prevent_close();
                    if let Some(w) = app.get_webview_window("main") {
                        let _ = w.hide();
                    }
                } else {
                    app.exit(0);
                }
            }
        })
        .setup(|app| {
            let show_item = MenuItem::with_id(app, "show_window", "显示主窗口", true, None::<&str>)?;
            let quit_item = MenuItem::with_id(app, "quit_app", "退出", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&show_item, &quit_item])?;
            // Tauri 已把 bundle.icon 嵌入为默认窗口图标，直接复用作为托盘图标。
            let icon = app
                .default_window_icon()
                .cloned()
                .unwrap_or_else(|| Image::new_owned(vec![0, 0, 0, 0], 1, 1));
            let tray = TrayIconBuilder::new()
                .icon(icon)
                .menu(&menu)
                .tooltip("WB Sync Center")
                .show_menu_on_left_click(false)
                .show_menu_on_right_click(true)
                // 左键单击不再弹菜单；左键双击打开并聚焦主窗口。
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::DoubleClick {
                        button: MouseButton::Left,
                        ..
                    } = event
                    {
                        let app = tray.app_handle();
                        if let Some(w) = app.get_webview_window("main") {
                            let _ = w.show();
                            let _ = w.set_focus();
                        }
                    }
                })
                .on_menu_event(|app, event| match event.id.as_ref() {
                    "show_window" => {
                        if let Some(w) = app.get_webview_window("main") {
                            let _ = w.show();
                            let _ = w.set_focus();
                        }
                    }
                    "quit_app" => app.exit(0),
                    _ => {}
                })
                .build(app)?;
            // AppHandle 持有托盘图标，避免 setup 结束即被 drop 导致图标消失。
            app.manage(tray);
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            run_action,
            get_settings,
            save_settings,
            validate_cloud_dir,
            probe_machine,
            get_app_info,
            exit_app,
            append_diagnostic_log,
            get_workbuddy_process_count,
            ensure_monitor_task
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}
