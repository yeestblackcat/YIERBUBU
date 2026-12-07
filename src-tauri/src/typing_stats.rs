use serde::Serialize;
use tauri::WebviewWindow;

extern "C" {
    fn pet_typing_stats_set_enabled(enabled: bool);
    fn pet_typing_stats_snapshot(count: *mut u64) -> u8;
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TypingStats {
    enabled: bool,
    authorized: bool,
    today: u64,
}

fn snapshot() -> TypingStats {
    let mut today = 0;
    let flags = unsafe { pet_typing_stats_snapshot(&mut today) };
    TypingStats {
        enabled: flags & 1 != 0,
        authorized: flags & 2 != 0,
        today,
    }
}

fn check_window(window: &WebviewWindow) -> Result<(), String> {
    if window.label() == "settings" {
        Ok(())
    } else {
        Err("请从桌宠设置管理中文统计".into())
    }
}

#[tauri::command]
pub fn get_typing_stats(window: WebviewWindow) -> Result<TypingStats, String> {
    check_window(&window)?;
    Ok(snapshot())
}

#[tauri::command]
pub fn set_typing_stats_enabled(window: WebviewWindow, enabled: bool) -> Result<TypingStats, String> {
    check_window(&window)?;
    unsafe { pet_typing_stats_set_enabled(enabled) };
    Ok(snapshot())
}

pub fn stop() {
    unsafe { pet_typing_stats_set_enabled(false) };
}
