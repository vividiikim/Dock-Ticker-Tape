// Dock TickerTape Beta — Windows (Tauri)
// © 2026 vividii kim · Version 1.0
// Mac v1.0 (Native/WebView) parity except all menu-bar items (removed).
// Data engine/settings live in src/*.js (same logic as Mac Swift);
// Rust provides tray, windows, HTTP proxy (CORS-free like Swift
// URLSession), and local logo file reading. No menu-bar ticker/flash.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use serde::Serialize;
use tauri::{
    menu::{CheckMenuItem, Menu, MenuItem, PredefinedMenuItem},
    tray::TrayIconBuilder,
    Emitter, Listener, Manager,
};

#[derive(Serialize)]
struct HttpResult {
    status: u16,
    text: Option<String>,
}

#[tauri::command]
async fn http_text(url: String, timeout_ms: Option<u64>) -> HttpResult {
    let timeout = std::time::Duration::from_millis(timeout_ms.unwrap_or(8000));
    let client = match reqwest::Client::builder().timeout(timeout).build() {
        Ok(c) => c,
        Err(_) => return HttpResult { status: 0, text: None },
    };
    let resp = client
        .get(&url)
        .header(
            "User-Agent",
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 \
             (KHTML, like Gecko) Chrome/124.0 Safari/537.36",
        )
        .header("Accept", "application/json,text/plain,*/*")
        .send()
        .await;
    match resp {
        Ok(r) => {
            let status = r.status().as_u16();
            let text = if status == 200 {
                r.text().await.ok()
            } else {
                None
            };
            HttpResult { status, text }
        }
        Err(_) => HttpResult { status: 0, text: None },
    }
}

#[tauri::command]
fn read_logo_file(path: String) -> Option<String> {
    // Same rules as Mac resolvedLogo: check extension and size (2MB)
    // BEFORE reading the file into memory.
    let mut p = path.trim().to_string();
    if let Some(rest) = p.strip_prefix("file://") {
        p = rest.trim_start_matches('/').to_string();
        // file:///C:/... -> C:/...
        if p.len() > 2 && p.as_bytes()[1] == b':' {
            // already drive path
        }
    }
    if let Some(rest) = p.strip_prefix("~/").or_else(|| p.strip_prefix("~\\")) {
        if let Ok(home) = std::env::var("USERPROFILE") {
            p = format!("{}\\{}", home, rest.replace('/', "\\"));
        }
    }
    let ext = std::path::Path::new(&p)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_lowercase();
    let mime = match ext.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "svg" => "image/svg+xml",
        _ => return None,
    };
    let meta = std::fs::metadata(&p).ok()?;
    if meta.len() > 2_000_000 {
        return None;
    }
    let data = std::fs::read(&p).ok()?;
    if data.len() > 2_000_000 {
        return None;
    }
    use base64::Engine;
    Some(format!(
        "data:{};base64,{}",
        mime,
        base64::engine::general_purpose::STANDARD.encode(&data)
    ))
}

#[tauri::command]
fn open_url(url: String) {
    // Only the support/homepage links may be opened externally.
    if url != "https://buymeacoffee.com/vividiikim" && url != "https://muse.ai/s/dock-tickertape-baepo-hompeiji-xkl74xgxoxqqkxmxm/MvNK5q5lmoSAE3G9UBtJI2PZ9eEe0vVyL83fRo_ybj0" {
        return;
    }
    #[cfg(target_os = "windows")]
    {
        let _ = std::process::Command::new("cmd")
            .args(["/C", "start", "", &url])
            .spawn();
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = url;
    }
}

// Settings -> ticker delivery guarantee: frontend window-to-window
// events / storage events are not reliable across WebView2 windows,
// so settings invoke these commands and Rust drives the main window
// directly (full config for Save & Apply, live payload for live
// options). Save & Apply sends the whole config instead of only
// reloading, because the main window re-reading its own localStorage
// would revert saved values (e.g. badge font size) whenever the two
// windows do not share storage.
#[tauri::command]
fn reload_main(app: tauri::AppHandle) {
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.eval("location.reload()");
    }
}

#[tauri::command]
fn apply_config(app: tauri::AppHandle, config: serde_json::Value) {
    if let Some(w) = app.get_webview_window("main") {
        let json = serde_json::to_string(&config).unwrap_or_else(|_| "{}".into());
        // Fallback inline: if __applyConfig is not defined yet (main
        // window still booting / script error), write the config to
        // the main window's storage directly and reload, instead of
        // silently dropping the saved settings.
        let json_str = serde_json::to_string(&json).unwrap_or_else(|_| "\"{}\"".into());
        let _ = w.eval(&format!(
            "window.__applyConfig?window.__applyConfig({json}):\
             (localStorage.setItem('docktickertape.config',{json_str}),\
              localStorage.setItem('docktickertape.config.bak',{json_str}),\
              localStorage.removeItem('docktickertape.pendingLive'),\
              location.reload())"
        ));
    }
}

// Actual taskbar rectangle (physical px) via Shell_TrayWnd, so the
// ticker can anchor to the empty space below the taskbar when it is
// dragged taller or upward instead of following it into the air.
// Returns null off Windows / when the taskbar window is not found;
// the frontend then falls back to screen.availHeight math.
#[cfg(target_os = "windows")]
#[repr(C)]
struct WinRect {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
}

#[cfg(target_os = "windows")]
#[link(name = "user32")]
extern "system" {
    fn FindWindowW(
        class_name: *const u16,
        window_name: *const u16,
    ) -> *mut std::ffi::c_void;
    fn GetWindowRect(hwnd: *mut std::ffi::c_void, rect: *mut WinRect) -> i32;
}

#[tauri::command]
fn taskbar_rect() -> Option<serde_json::Value> {
    #[cfg(target_os = "windows")]
    {
        unsafe {
            let class: Vec<u16> = "Shell_TrayWnd\0".encode_utf16().collect();
            let hwnd = FindWindowW(class.as_ptr(), std::ptr::null());
            if hwnd.is_null() {
                return None;
            }
            let mut rect = WinRect {
                left: 0,
                top: 0,
                right: 0,
                bottom: 0,
            };
            if GetWindowRect(hwnd, &mut rect) == 0 {
                return None;
            }
            Some(serde_json::json!({
                "left": rect.left,
                "top": rect.top,
                "right": rect.right,
                "bottom": rect.bottom,
            }))
        }
    }
    #[cfg(not(target_os = "windows"))]
    {
        None
    }
}

// ------------------------------------------------------------------
// AppBar: reserve the ticker strip's screen edge with the shell
// (SHAppBarMessage), the same mechanism the taskbar itself uses.
// The work area shrinks by exactly the strip height, so maximized
// windows stop at the ticker instead of sliding underneath it and
// having their bottom edge (status bar, scroll buttons, window
// drag handles) covered. The frontend still computes the desired
// height/edge (tickerGeometry: taskbar height + heightAdjust, top
// or bottom) and calls appbar_sync after every placement; changing
// the height or the top/bottom position therefore re-reserves the
// new size/edge. QUERYPOS lets the shell slide the strip past the
// taskbar (or another appbar) instead of overlapping it, and
// ABN_POSCHANGED re-applies the reservation when the taskbar moves
// or resizes. ABM_REMOVE on quit/destroy gives the space back.
// ------------------------------------------------------------------
#[cfg(target_os = "windows")]
mod appbar {
    use std::ffi::c_void;
    use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
    use std::sync::Mutex;

    pub type Hwnd = *mut c_void;

    #[repr(C)]
    #[derive(Clone, Copy, Default)]
    struct Rect {
        left: i32,
        top: i32,
        right: i32,
        bottom: i32,
    }

    #[repr(C)]
    struct AppBarData {
        cb_size: u32,
        hwnd: Hwnd,
        callback_message: u32,
        edge: u32,
        rc: Rect,
        lparam: isize,
    }

    #[repr(C)]
    struct MonitorInfo {
        cb_size: u32,
        rc_monitor: Rect,
        rc_work: Rect,
        flags: u32,
    }

    const ABM_NEW: u32 = 0;
    const ABM_REMOVE: u32 = 1;
    const ABM_QUERYPOS: u32 = 2;
    const ABM_SETPOS: u32 = 3;
    pub const ABE_TOP: u32 = 1;
    pub const ABE_BOTTOM: u32 = 3;
    const ABN_STATECHANGE: usize = 0;
    const ABN_POSCHANGED: usize = 1;
    const ABN_FULLSCREENAPP: usize = 2;
    const WM_DESTROY: u32 = 0x0002;
    const WM_DISPLAYCHANGE: u32 = 0x007E;
    const MONITOR_DEFAULTTONEAREST: u32 = 2;
    const SWP_NOSIZE: u32 = 0x0001;
    const SWP_NOMOVE: u32 = 0x0002;
    const SWP_NOACTIVATE: u32 = 0x0010;
    const SUBCLASS_ID: usize = 0xD77_1;

    #[link(name = "shell32")]
    extern "system" {
        fn SHAppBarMessage(message: u32, data: *mut AppBarData) -> usize;
    }
    #[link(name = "user32")]
    extern "system" {
        fn RegisterWindowMessageW(name: *const u16) -> u32;
        fn MonitorFromWindow(hwnd: Hwnd, flags: u32) -> Hwnd;
        fn GetMonitorInfoW(monitor: Hwnd, info: *mut MonitorInfo) -> i32;
        fn GetWindowRect(hwnd: Hwnd, rect: *mut Rect) -> i32;
        fn MoveWindow(hwnd: Hwnd, x: i32, y: i32, w: i32, h: i32, repaint: i32) -> i32;
        fn SetWindowPos(
            hwnd: Hwnd,
            insert_after: Hwnd,
            x: i32,
            y: i32,
            w: i32,
            h: i32,
            flags: u32,
        ) -> i32;
    }
    type SubclassProc = unsafe extern "system" fn(
        Hwnd,
        u32,
        usize,
        isize,
        usize,
        usize,
    ) -> isize;
    #[link(name = "comctl32")]
    extern "system" {
        fn SetWindowSubclass(
            hwnd: Hwnd,
            proc_: Option<SubclassProc>,
            id: usize,
            ref_data: usize,
        ) -> i32;
        fn RemoveWindowSubclass(hwnd: Hwnd, proc_: Option<SubclassProc>, id: usize) -> i32;
        fn DefSubclassProc(hwnd: Hwnd, msg: u32, wparam: usize, lparam: isize) -> isize;
    }

    struct State {
        hwnd: usize, // Hwnd as usize so the static is Sync
        registered: bool,
        subclassed: bool,
        callback_message: u32,
        edge: u32,
        height_px: i32,
        applying: bool,
    }

    static STATE: Mutex<State> = Mutex::new(State {
        hwnd: 0,
        registered: false,
        subclassed: false,
        callback_message: 0,
        edge: ABE_BOTTOM,
        height_px: 0,
        applying: false,
    });
    // Read from the subclass proc without locking STATE: MoveWindow /
    // SHAppBarMessage inside apply() deliver messages to this window
    // synchronously on the same thread, so locking there would
    // deadlock against the apply() call already holding the lock.
    static CALLBACK_MSG: AtomicU32 = AtomicU32::new(0);
    static APPLYING: AtomicBool = AtomicBool::new(false);
    // Set when an apply request arrives while one is already running
    // (e.g. ABN_POSCHANGED delivered re-entrantly from our own
    // SETPOS): the running apply loops once more with the latest
    // state instead of the request being silently dropped.
    static PENDING: AtomicBool = AtomicBool::new(false);

    fn data(hwnd: Hwnd, callback_message: u32, edge: u32, rc: Rect) -> AppBarData {
        AppBarData {
            cb_size: std::mem::size_of::<AppBarData>() as u32,
            hwnd,
            callback_message,
            edge,
            rc,
            lparam: 0,
        }
    }

    // QUERYPOS -> restore the requested height on the free edge ->
    // SETPOS -> move the window to the rect the shell approved.
    // Caller holds STATE and has set applying=true.
    unsafe fn apply_locked(state: &mut State) -> bool {
        let hwnd = state.hwnd as Hwnd;
        if hwnd.is_null() || state.height_px <= 0 {
            return false;
        }
        if state.callback_message == 0 {
            let name: Vec<u16> = "DockTickerTapeBetaAppBarCallback\0"
                .encode_utf16()
                .collect();
            state.callback_message = RegisterWindowMessageW(name.as_ptr());
            CALLBACK_MSG.store(state.callback_message, Ordering::SeqCst);
            if state.callback_message == 0 {
                return false;
            }
        }
        if !state.subclassed {
            if SetWindowSubclass(hwnd, Some(subclass_proc), SUBCLASS_ID, 0) == 0 {
                return false;
            }
            state.subclassed = true;
        }
        if !state.registered {
            let mut abd = data(hwnd, state.callback_message, state.edge, Rect::default());
            if SHAppBarMessage(ABM_NEW, &mut abd) == 0 {
                return false;
            }
            state.registered = true;
        }
        // Full width of the monitor the strip currently sits on.
        let monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        let mut info = MonitorInfo {
            cb_size: std::mem::size_of::<MonitorInfo>() as u32,
            rc_monitor: Rect::default(),
            rc_work: Rect::default(),
            flags: 0,
        };
        if monitor.is_null() || GetMonitorInfoW(monitor, &mut info) == 0 {
            return false;
        }
        let mon = info.rc_monitor;
        let height = state.height_px.min((mon.bottom - mon.top).max(1));
        let mut rc = Rect {
            left: mon.left,
            right: mon.right,
            top: if state.edge == ABE_TOP {
                mon.top
            } else {
                mon.bottom - height
            },
            bottom: if state.edge == ABE_TOP {
                mon.top + height
            } else {
                mon.bottom
            },
        };
        let mut abd = data(hwnd, state.callback_message, state.edge, rc);
        SHAppBarMessage(ABM_QUERYPOS, &mut abd);
        rc = abd.rc;
        // The shell may have slid the rect past the taskbar; take
        // the height back on the edge facing the work area.
        if state.edge == ABE_TOP {
            rc.bottom = rc.top + height;
        } else {
            rc.top = rc.bottom - height;
        }
        abd.rc = rc;
        SHAppBarMessage(ABM_SETPOS, &mut abd);
        rc = abd.rc;
        let mut current = Rect::default();
        if GetWindowRect(hwnd, &mut current) == 0
            || current.left != rc.left
            || current.top != rc.top
            || current.right != rc.right
            || current.bottom != rc.bottom
        {
            MoveWindow(
                hwnd,
                rc.left,
                rc.top,
                (rc.right - rc.left).max(1),
                (rc.bottom - rc.top).max(1),
                1,
            );
        }
        true
    }

    fn apply() -> bool {
        if APPLYING.load(Ordering::SeqCst) {
            // Re-entrant ABN_POSCHANGED from our own SETPOS, or a
            // concurrent sync: do not claim success. The running
            // apply re-runs with the latest state (PENDING), and a
            // false return makes the frontend retry on its 1s check
            // instead of believing the strip is placed.
            PENDING.store(true, Ordering::SeqCst);
            return false;
        }
        let mut state = match STATE.lock() {
            Ok(s) => s,
            Err(_) => return false,
        };
        if APPLYING.swap(true, Ordering::SeqCst) {
            PENDING.store(true, Ordering::SeqCst);
            return false;
        }
        state.applying = true;
        let mut ok = false;
        // Cap the loop: each SETPOS can trigger another
        // ABN_POSCHANGED, but a same-rect SETPOS settles quickly.
        for _ in 0..4 {
            PENDING.store(false, Ordering::SeqCst);
            ok = unsafe { apply_locked(&mut state) };
            if !PENDING.load(Ordering::SeqCst) {
                break;
            }
        }
        state.applying = false;
        APPLYING.store(false, Ordering::SeqCst);
        ok
    }

    // Frontend placement sync: desired edge + physical height.
    pub fn sync(hwnd: Hwnd, edge: u32, height_px: i32) -> bool {
        if hwnd.is_null() || height_px <= 0 {
            return false;
        }
        {
            let mut state = match STATE.lock() {
                Ok(s) => s,
                Err(_) => return false,
            };
            if state.hwnd != hwnd as usize {
                // New main window (old one gone): start over.
                state.registered = false;
                state.subclassed = false;
            }
            if state.registered && state.edge != edge {
                // Edge change (top<->bottom): unregister first.
                // QUERYPOS/SETPOS on a registration the shell still
                // holds for the old edge can leave the strip floating
                // off the new edge until the user toggles again;
                // REMOVE + fresh NEW makes the first sync stick.
                let mut abd = data(
                    hwnd,
                    state.callback_message,
                    state.edge,
                    Rect::default(),
                );
                unsafe { SHAppBarMessage(ABM_REMOVE, &mut abd) };
                state.registered = false;
            }
            state.hwnd = hwnd as usize;
            state.edge = edge;
            state.height_px = height_px;
        }
        apply()
    }

    pub fn remove() {
        let mut state = match STATE.lock() {
            Ok(s) => s,
            Err(_) => return,
        };
        if state.hwnd != 0 && state.registered {
            let mut abd = data(
                state.hwnd as Hwnd,
                state.callback_message,
                state.edge,
                Rect::default(),
            );
            unsafe { SHAppBarMessage(ABM_REMOVE, &mut abd) };
        }
        state.registered = false;
    }

    unsafe extern "system" fn subclass_proc(
        hwnd: Hwnd,
        msg: u32,
        wparam: usize,
        lparam: isize,
        _id: usize,
        _ref_data: usize,
    ) -> isize {
        let callback = CALLBACK_MSG.load(Ordering::SeqCst);
        if callback != 0 && msg == callback {
            match wparam {
                // Taskbar moved/resized or another appbar changed:
                // re-reserve at the same edge/height.
                ABN_POSCHANGED | ABN_STATECHANGE => {
                    apply();
                }
                // Fullscreen app: drop below it, restore on exit.
                ABN_FULLSCREENAPP => {
                    let insert_after = if lparam != 0 {
                        1isize as Hwnd // HWND_BOTTOM
                    } else {
                        -1isize as Hwnd // HWND_TOPMOST
                    };
                    SetWindowPos(
                        hwnd,
                        insert_after,
                        0,
                        0,
                        0,
                        0,
                        SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
                    );
                }
                _ => {}
            }
            return 0;
        }
        if msg == WM_DISPLAYCHANGE {
            apply();
        }
        if msg == WM_DESTROY {
            remove();
            RemoveWindowSubclass(hwnd, Some(subclass_proc), SUBCLASS_ID);
            if let Ok(mut state) = STATE.lock() {
                state.subclassed = false;
            }
        }
        DefSubclassProc(hwnd, msg, wparam, lparam)
    }
}

#[cfg(target_os = "windows")]
fn main_hwnd(app: &tauri::AppHandle) -> Option<*mut std::ffi::c_void> {
    app.get_webview_window("main")?
        .hwnd()
        .ok()
        .map(|h| h.0 as isize as *mut std::ffi::c_void)
}

// Called by the ticker frontend after every placement (boot, height
// or top/bottom change, taskbar drag): reserves exactly this strip
// height on this edge. No-op off Windows.
#[tauri::command]
fn appbar_sync(app: tauri::AppHandle, edge: String, height_px: f64) -> bool {
    #[cfg(target_os = "windows")]
    {
        let edge = if edge == "top" {
            appbar::ABE_TOP
        } else {
            appbar::ABE_BOTTOM
        };
        match main_hwnd(&app) {
            Some(hwnd) => appbar::sync(hwnd, edge, height_px.round() as i32),
            None => false,
        }
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = (app, edge, height_px);
        false
    }
}

fn appbar_remove() {
    #[cfg(target_os = "windows")]
    appbar::remove();
}

#[tauri::command]
fn apply_live_config(app: tauri::AppHandle, payload: serde_json::Value) {
    if let Some(w) = app.get_webview_window("main") {
        let json = serde_json::to_string(&payload).unwrap_or_else(|_| "{}".into());
        // Fallback inline: if __applyLiveConfig is not defined yet
        // (main window still booting / script error), stash the
        // payload where the boot sequence picks it up, instead of
        // silently dropping the live change (e.g. badge font size).
        let json_str = serde_json::to_string(&json).unwrap_or_else(|_| "\"{}\"".into());
        let _ = w.eval(&format!(
            "window.__applyLiveConfig?window.__applyLiveConfig({json}):\
             localStorage.setItem('docktickertape.pendingLive',{json_str})"
        ));
    }
}

fn open_window(app: &tauri::AppHandle, label: &str, url: &str, title: &str, w: f64, h: f64) {
    if let Some(win) = app.get_webview_window(label) {
        let _ = win.show();
        let _ = win.set_focus();
    } else {
        let mut builder =
            tauri::WebviewWindowBuilder::new(app, label, tauri::WebviewUrl::App(url.into()))
                .title(title)
                .inner_size(w, h);
        if label == "settings" {
            builder = builder.min_inner_size(760.0, 480.0);
        }
        let _ = builder.build();
    }
}

// Launch at Login (Windows): direct registry registration, same toggle
// position as Mac (Settings / Refresh / divider / Launch at Login /
// About / Quit). No plugin and no Settings app involved: some Windows
// 10 editions block the startup-apps settings page, so we write the
// per-user Run key ourselves (HKCU, no admin needed) and also reset
// the Explorer StartupApproved flag to "enabled" — otherwise an entry
// once switched off in Task Manager/Settings stays disabled even with
// the Run value present. The tray item is a CheckMenuItem whose check
// mark mirrors this registry state; the menu is rebuilt after toggling
// and whenever tray labels are (re)sent, so the check stays truthful.
// The value stores the current exe path, so for the portable exe,
// moving the file means toggling off/on once to re-register.
const RUN_KEY: &str = r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run";
const STARTUP_APPROVED_KEY: &str =
    r"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";
const RUN_VALUE: &str = "Dock TickerTape Beta";
// StartupApproved binary: first byte 0x02 = enabled, 0x03 = disabled,
// followed by a FILETIME (zeroed here; Windows rewrites it itself).
const STARTUP_APPROVED_ENABLED: &str = "020000000000000000000000";

fn current_exe_path() -> Option<String> {
    std::env::current_exe().ok().map(|p| p.to_string_lossy().to_string())
}

#[cfg(target_os = "windows")]
fn reg(args: &[&str]) -> Option<std::process::Output> {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    std::process::Command::new("reg")
        .args(args)
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .ok()
}

fn launch_at_login_enabled() -> bool {
    #[cfg(target_os = "windows")]
    {
        let exe = match current_exe_path() { Some(e) => e, None => return false };
        // Run value must point at this exe...
        let run_ok = reg(&["query", RUN_KEY, "/v", RUN_VALUE])
            .map(|out| {
                out.status.success()
                    && String::from_utf8_lossy(&out.stdout)
                        .to_lowercase()
                        .contains(&exe.to_lowercase())
            })
            .unwrap_or(false);
        if !run_ok {
            return false;
        }
        // ...and StartupApproved must not mark it disabled (03...).
        // Missing value means enabled (default for a fresh Run entry).
        if let Some(out) = reg(&["query", STARTUP_APPROVED_KEY, "/v", RUN_VALUE]) {
            if out.status.success() {
                let text = String::from_utf8_lossy(&out.stdout).to_uppercase();
                if text.contains("REG_BINARY") && text.contains("03") {
                    // Only the first data byte decides; reg prints the
                    // hex blob after REG_BINARY, so check its start.
                    if let Some(pos) = text.find("REG_BINARY") {
                        let blob: String = text[pos + "REG_BINARY".len()..]
                            .chars()
                            .filter(|c| c.is_ascii_hexdigit())
                            .collect();
                        if blob.starts_with("03") {
                            return false;
                        }
                    }
                }
            }
        }
        true
    }
    #[cfg(not(target_os = "windows"))]
    { false }
}

fn set_launch_at_login(enable: bool) -> bool {
    #[cfg(target_os = "windows")]
    {
        if enable {
            let exe = match current_exe_path() { Some(e) => e, None => return false };
            let data = format!("\"{}\"", exe);
            let run_ok = reg(&["add", RUN_KEY, "/v", RUN_VALUE, "/t", "REG_SZ", "/d", &data, "/f"])
                .map(|o| o.status.success())
                .unwrap_or(false);
            // Bypass a blocked/disabled startup setting: force the
            // StartupApproved flag back to enabled for this entry.
            let approved_ok = reg(&[
                "add", STARTUP_APPROVED_KEY, "/v", RUN_VALUE, "/t", "REG_BINARY",
                "/d", STARTUP_APPROVED_ENABLED, "/f",
            ])
            .map(|o| o.status.success())
            .unwrap_or(false);
            run_ok && approved_ok
        } else {
            let run_ok = reg(&["delete", RUN_KEY, "/v", RUN_VALUE, "/f"])
                .map(|o| o.status.success())
                .unwrap_or(false);
            // Remove the approval flag too so no stale disabled entry
            // is left behind; absence here is not a failure.
            let _ = reg(&["delete", STARTUP_APPROVED_KEY, "/v", RUN_VALUE, "/f"]);
            run_ok
        }
    }
    #[cfg(not(target_os = "windows"))]
    { let _ = enable; false }
}

static TRAY_LABELS: std::sync::Mutex<Option<[String; 5]>> = std::sync::Mutex::new(None);

fn tray_menu(app: &tauri::AppHandle, labels: &[String; 5]) -> tauri::Result<Menu<tauri::Wry>> {
    if let Ok(mut slot) = TRAY_LABELS.lock() {
        *slot = Some(labels.clone());
    }
    let header = MenuItem::with_id(app, "header", "Dock TickerTape Beta", false, None::<&str>)?;
    let settings = MenuItem::with_id(app, "settings", &labels[0], true, None::<&str>)?;
    let refresh = MenuItem::with_id(app, "refresh", &labels[1], true, None::<&str>)?;
    let launch = CheckMenuItem::with_id(
        app,
        "launch-at-login",
        &labels[2],
        true,
        launch_at_login_enabled(),
        None::<&str>,
    )?;
    let about = MenuItem::with_id(app, "about", &labels[3], true, None::<&str>)?;
    let quit = MenuItem::with_id(app, "quit", &labels[4], true, None::<&str>)?;
    Menu::with_items(
        app,
        &[
            &header,
            &PredefinedMenuItem::separator(app)?,
            &settings,
            &refresh,
            &PredefinedMenuItem::separator(app)?,
            &launch,
            &about,
            &quit,
        ],
    )
}

fn rebuild_tray_menu(app: &tauri::AppHandle) {
    let labels = TRAY_LABELS.lock().ok().and_then(|slot| slot.clone());
    if let Some(labels) = labels {
        if let Ok(menu) = tray_menu(app, &labels) {
            if let Some(tray) = app.tray_by_id("main-tray") {
                let _ = tray.set_menu(Some(menu));
            }
        }
    }
}

fn main() {
    tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![http_text, read_logo_file, open_url, reload_main, apply_config, apply_live_config, taskbar_rect, appbar_sync])
        .setup(|app| {
            // Ticker window starts hidden (tauri.conf visible:false).
            // The frontend places it on the saved edge (top/bottom)
            // from the actual taskbar rect plus heightAdjust, syncs
            // the AppBar reservation, and only then shows it. The
            // old code pre-positioned it at the bottom and
            // pre-reserved the BOTTOM edge here; with a saved "top"
            // position that wrong-edge registration left the strip
            // floating below the top edge at boot until the user
            // toggled top/bottom in Settings.
            if let Some(window) = app.get_webview_window("main") {
                let _ = window.set_ignore_cursor_events(true);
            }
            // Safety net: if the frontend never shows the strip
            // (script failure), show it anyway after a few seconds
            // instead of leaving an invisible app.
            let handle = app.handle().clone();
            std::thread::spawn(move || {
                std::thread::sleep(std::time::Duration::from_secs(5));
                if let Some(window) = handle.get_webview_window("main") {
                    if !window.is_visible().unwrap_or(true) {
                        let _ = window.show();
                    }
                }
            });

            let labels: [String; 5] = [
                "Settings…".into(),
                "Refresh".into(),
                "Launch at Login".into(),
                "About Dock TickerTape Beta".into(),
                "Quit Dock TickerTape Beta".into(),
            ];
            let menu = tray_menu(app.handle(), &labels)?;
            let icon = tauri::image::Image::from_bytes(include_bytes!("../icons/icon.png"))
                .unwrap_or_else(|_| app.default_window_icon().unwrap().clone());
            TrayIconBuilder::with_id("main-tray")
                .icon(icon)
                .menu(&menu)
                .tooltip("Dock TickerTape Beta")
                .on_menu_event(|app, event| match event.id.as_ref() {
                    "settings" => open_window(
                        app,
                        "settings",
                        "settings.html",
                        "Dock TickerTape Beta — Settings",
                        980.0,
                        // Initial height 30% shorter than before
                        // (780 -> 546), user-requested 2026-12-24.
                        // Min height stays 480 (< 546, does not block it).
                        546.0,
                    ),
                    "refresh" => {
                        if let Some(w) = app.get_webview_window("main") {
                            let _ = w.eval("location.reload()");
                        }
                    }
                    "launch-at-login" => {
                        let _ = set_launch_at_login(!launch_at_login_enabled());
                        rebuild_tray_menu(app);
                    }
                    "about" => open_window(app, "about", "about.html", "Dock TickerTape Beta", 380.0, 600.0),
                    "quit" => {
                        // Give the reserved edge back before exiting.
                        appbar_remove();
                        app.exit(0);
                    }
                    _ => {}
                })
                .build(app)?;

            // JS sends localized tray labels (language setting)
            let handle = app.handle().clone();
            app.listen("tray-labels", move |event| {
                if let Ok(v) = serde_json::from_str::<Vec<String>>(event.payload()) {
                    if v.len() == 5 {
                        let labels: [String; 5] = [
                            v[0].clone(),
                            v[1].clone(),
                            v[2].clone(),
                            v[3].clone(),
                            v[4].clone(),
                        ];
                        if let Ok(menu) = tray_menu(&handle, &labels) {
                            if let Some(tray) = handle.tray_by_id("main-tray") {
                                let _ = tray.set_menu(Some(menu));
                            }
                        }
                    }
                }
            });
            let _ = app.emit("ready", ());
            Ok(())
        })
        .on_window_event(|window, event| {
            if window.label() == "main"
                && matches!(event, tauri::WindowEvent::Destroyed)
            {
                appbar_remove();
            }
        })
        .run(tauri::generate_context!())
        .expect("error while running Dock TickerTape Beta");
}
