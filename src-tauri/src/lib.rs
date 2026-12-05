use std::io::{BufRead, BufReader};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
#[cfg(windows)]
use std::os::windows::process::CommandExt;
use tauri::{Emitter, Manager};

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

/// 用户配置存到 %APPDATA%\WorkBuddySyncCenter\settings.json（不进 OneDrive，避免同步冲突）
#[derive(serde::Serialize, serde::Deserialize, Clone)]
#[serde(default)]
struct Settings {
    cloud_dir: String,
    local_root: String,
    keep_local: i32,
    keep_cloud: i32,
    deep_verify: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            cloud_dir: String::new(),
            local_root: String::new(),
            keep_local: 3,
            keep_cloud: 3,
            deep_verify: false,
        }
    }
}

fn settings_path(app: &tauri::AppHandle) -> Result<std::path::PathBuf, String> {
    let base = app.path().app_data_dir().map_err(|e| e.to_string())?;
    std::fs::create_dir_all(&base).map_err(|e| e.to_string())?;
    Ok(base.join("settings.json"))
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
    ];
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
        .invoke_handler(tauri::generate_handler![
            run_action,
            get_settings,
            save_settings,
            validate_cloud_dir
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}
