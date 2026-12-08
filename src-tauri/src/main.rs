// release 构建使用 Windows GUI 子系统，避免 Windows 额外分配 conhost 黑框。
// dev 模式保留控制台，方便查看 Rust 侧日志。
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.iter().any(|a| a == "--monitor") {
        sync_center_lib::run_monitor();
        return;
    }
    if args.iter().any(|a| a == "--once") {
        sync_center_lib::run_monitor_once();
        return;
    }
    if args.iter().any(|a| a == "--toast") {
        sync_center_lib::show_exit_toast();
        return;
    }
    sync_center_lib::run();
}
