//! Everything read from the Windows desktop: monitors, windows (event-driven), the taskbar, full
//! screen, the mouse. All results in global DIPs (physical pixels ÷ the primary monitor's scale).
//! Reads only: no permissions, nothing written.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Dwm::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::Threading::GetCurrentProcessId;
use windows::Win32::UI::Accessibility::*;
use windows::Win32::UI::HiDpi::*;
use windows::Win32::UI::Input::KeyboardAndMouse::{GetAsyncKeyState, VK_LBUTTON};
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::model::Rect;
use crate::physics::CORNER_RADIUS;
use crate::snowpack::TrackedWindow;

/// A monitor: physical rect and DPI scale.
pub struct Monitor { pub rect: RECT, pub scale: f32 }

pub fn monitors() -> Vec<Monitor> {
    unsafe extern "system" fn each(hmon: HMONITOR, _: HDC, _: *mut RECT, data: LPARAM) -> BOOL {
        let list = unsafe { &mut *(data.0 as *mut Vec<Monitor>) };
        let mut info = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        if unsafe { GetMonitorInfoW(hmon, &mut info) }.as_bool() {
            let (mut dx, mut dy) = (96u32, 96u32);
            let _ = unsafe { GetDpiForMonitor(hmon, MDT_EFFECTIVE_DPI, &mut dx, &mut dy) };
            // Primary first: the global coordinate scale comes from it.
            let primary = info.dwFlags & MONITORINFOF_PRIMARY != 0;
            let m = Monitor { rect: info.rcMonitor, scale: dx as f32 / 96.0 };
            if primary { list.insert(0, m) } else { list.push(m) }
        }
        TRUE
    }
    let mut list: Vec<Monitor> = Vec::new();
    unsafe { let _ = EnumDisplayMonitors(None, None, Some(each), LPARAM(&mut list as *mut _ as isize)); }
    list
}

pub fn to_dip(r: RECT, scale: f32) -> Rect {
    Rect { x: r.left as f32 / scale, y: r.top as f32 / scale, w: (r.right - r.left) as f32 / scale, h: (r.bottom - r.top) as f32 / scale }
}

/// DIPs per centimetre on the primary monitor, from its physical size (EDID).
pub fn dips_per_cm(primary: &Monitor) -> f32 {
    unsafe {
        let hdc = GetDC(None);
        let mm = GetDeviceCaps(hdc, HORZSIZE);
        ReleaseDC(None, hdc);
        let dips = (primary.rect.right - primary.rect.left) as f32 / primary.scale;
        if mm > 0 { dips / (mm as f32 / 10.0) } else { 38.0 }   // 96 DPI ≈ 37.8 per cm
    }
}

/// The taskbar's rect if it's at the bottom and not auto-hidden.
pub fn taskbar(scale: f32) -> Option<Rect> {
    let mut abd = APPBARDATA { cbSize: std::mem::size_of::<APPBARDATA>() as u32, ..Default::default() };
    unsafe {
        if SHAppBarMessage(ABM_GETSTATE, &mut abd) as u32 & ABS_AUTOHIDE != 0 { return None; }
        if SHAppBarMessage(ABM_GETTASKBARPOS, &mut abd) == 0 || abd.uEdge != ABE_BOTTOM { return None; }
    }
    Some(to_dip(abd.rc, scale))
}

/// True while an app runs in full screen (the shell's own notion: games, videos, presentations).
pub fn full_screen() -> (bool, i32) {
    match unsafe { SHQueryUserNotificationState() } {
        Ok(s) => (s == QUNS_BUSY || s == QUNS_RUNNING_D3D_FULL_SCREEN || s == QUNS_PRESENTATION_MODE, s.0),
        Err(_) => (false, -1),
    }
}

pub fn screensaver_running() -> bool {
    let mut on = BOOL(0);
    unsafe { let _ = SystemParametersInfoW(SPI_GETSCREENSAVERRUNNING, 0, Some(&mut on as *mut _ as *mut _), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0)); }
    on.as_bool()
}

/// Energy saver (battery saver) is on.
pub fn energy_saver() -> bool {
    let mut s = windows::Win32::System::Power::SYSTEM_POWER_STATUS::default();
    unsafe { windows::Win32::System::Power::GetSystemPowerStatus(&mut s).is_ok() && s.SystemStatusFlag == 1 }
}

pub fn mouse(scale: f32) -> Option<((f32, f32), bool)> {
    let mut p = POINT::default();
    unsafe { GetCursorPos(&mut p).ok()?; }
    let down = unsafe { GetAsyncKeyState(VK_LBUTTON.0 as i32) } as u16 & 0x8000 != 0;
    Some(((p.x as f32 / scale, p.y as f32 / scale), down))
}

/// Hides the real pointer while the candy cane stands in for it, with the Magnification API's
/// MagShowSystemCursor: documented, Windows 8+, no special rights (only the input transform needs
/// UIAccess). It isn't reference-counted: the last call wins. Shown again when the cane ends, the
/// snow pauses, the tray menu opens, on quit, and at every start (backstop in case an earlier run was
/// killed mid-cane; Windows reportedly restores it then anyway, still to be checked on a real machine).
pub struct CursorHider { ready: bool, hidden: bool }

impl CursorHider {
    pub fn new() -> CursorHider {
        use windows::Win32::UI::Magnification::*;
        let ready = unsafe { MagInitialize() }.as_bool();
        if ready { unsafe { let _ = MagShowSystemCursor(true); } }
        CursorHider { ready, hidden: false }
    }

    pub fn set(&mut self, hide: bool) {
        use windows::Win32::UI::Magnification::MagShowSystemCursor;
        if self.ready && hide != self.hidden && unsafe { MagShowSystemCursor(!hide) }.as_bool() { self.hidden = hide; }
    }
}

impl Drop for CursorHider {
    fn drop(&mut self) {
        use windows::Win32::UI::Magnification::*;
        if self.ready { unsafe { let _ = MagShowSystemCursor(true); let _ = MagUninitialize(); } }
    }
}

/// Whether a window still exists (on another virtual desktop or minimized counts), for keeping its snow.
pub fn window_exists(id: isize) -> bool { unsafe { IsWindow(HWND(id as *mut _)).as_bool() } }

/// Windows 11 rounds normal frames, except when maximized or snapped. DWM exposes a
/// preference, not a measured radius. Older systems without this attribute have square frames.
fn corner_radius(id: isize, scale: f32) -> f32 {
    let hwnd = HWND(id as *mut _);
    let mut pref = DWMWCP_DEFAULT;
    unsafe {
        if IsZoomed(hwnd).as_bool() || DwmGetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE,
            &mut pref as *mut _ as *mut _, std::mem::size_of_val(&pref) as u32).is_err() || pref == DWMWCP_DONOTROUND {
            return 0.0;
        }
        // Resolve at run time so that older Windows 10 builds can still load Snowdrift.
        use windows::Win32::System::LibraryLoader::{GetModuleHandleW, GetProcAddress};
        use windows::core::{s, w};
        type Arranged = unsafe extern "system" fn(HWND) -> BOOL;
        static ARRANGED: std::sync::OnceLock<Option<Arranged>> = std::sync::OnceLock::new();
        let arranged = ARRANGED.get_or_init(|| {
            let user32 = GetModuleHandleW(w!("user32.dll")).ok()?;
            let f = GetProcAddress(user32, s!("IsWindowArranged"))?;
            Some(std::mem::transmute::<unsafe extern "system" fn() -> isize, Arranged>(f))
        });
        if arranged.is_some_and(|f| f(hwnd).as_bool()) { return 0.0; }
        let radius = if pref == DWMWCP_ROUNDSMALL { 4.0 } else { CORNER_RADIUS };
        // Convert this window's DIPs to the global coordinate system used by the overlays.
        let dpi = GetDpiForWindow(hwnd);
        if dpi == 0 { radius } else { radius * dpi as f32 / (96.0 * scale) }
    }
}

// MARK: Windows

/// Set by the event hook whenever a window moves, appears, hides, minimizes or changes order.
static DIRTY: AtomicBool = AtomicBool::new(true);

unsafe extern "system" fn on_event(_: HWINEVENTHOOK, _: u32, _: HWND, id_object: i32, id_child: i32, _: u32, _: u32) {
    if id_object == OBJID_WINDOW.0 && id_child == CHILDID_SELF as i32 { DIRTY.store(true, Ordering::Relaxed); }
}

/// Window positions, read only when something changed (event-driven), while the mouse button is
/// down (windows are dragged with it) or as a 4 Hz fallback.
pub struct Tracker {
    hooks: Vec<HWINEVENTHOOK>,
    last: HashMap<isize, TrackedWindow>,
    windows: Vec<TrackedWindow>,
    last_poll: f64,
    last_corners: f64,
    own_pid: u32,
    pub include_own: bool,              // tests only: track this process's own windows
    pub log: bool,                      // --log: print windows appearing, vanishing and jumping
}

impl Tracker {
    pub fn new() -> Tracker {
        // Out-of-context hooks: delivered through this thread's message loop; nothing is injected.
        let ranges = [
            (EVENT_OBJECT_CREATE, EVENT_OBJECT_HIDE),           // create, destroy, show, hide
            (EVENT_OBJECT_LOCATIONCHANGE, EVENT_OBJECT_LOCATIONCHANGE),
            (EVENT_OBJECT_CLOAKED, EVENT_OBJECT_UNCLOAKED),     // virtual desktops
            (EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND), // z-order
            (EVENT_SYSTEM_MINIMIZESTART, EVENT_SYSTEM_MINIMIZEEND),
        ];
        let hooks = ranges.iter().map(|(a, b)| unsafe {
            SetWinEventHook(*a, *b, None, Some(on_event), 0, 0, WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS)
        }).collect();
        Tracker { hooks, last: HashMap::new(), windows: Vec::new(), last_poll: -1.0, last_corners: -1.0,
                  own_pid: unsafe { GetCurrentProcessId() }, include_own: false, log: false }
    }

    /// The windows, front to back, in global DIPs, with smoothed speeds.
    pub fn poll(&mut self, now: f64, mouse_down: bool, scale: f32) -> &[TrackedWindow] {
        let dirty = DIRTY.swap(false, Ordering::Relaxed);
        if !(dirty || mouse_down || now - self.last_poll >= 0.25) { return &self.windows; }
        let dt = (now - self.last_poll) as f32;
        self.last_poll = now;

        let mut found: Vec<(isize, Rect)> = Vec::new();
        let ctx = (&mut found as *mut Vec<(isize, Rect)>, self.own_pid, self.include_own, scale);
        unsafe { let _ = EnumWindows(Some(each_window), LPARAM(&ctx as *const _ as isize)); }

        let mut next = HashMap::with_capacity(found.len());
        // Query on appearance/resize, plus once a second for a DPI or preference change.
        let refresh = now - self.last_corners >= 1.0;
        if refresh { self.last_corners = now; }
        self.windows.clear();
        for (id, r) in found {
            let (mut vx, mut vy) = (0.0, 0.0);
            let previous = self.last.get(&id);
            let radius = match previous {
                Some(p) if !refresh && r.w == p.frame.w && r.h == p.frame.h => p.radius,
                _ => corner_radius(id, scale),
            };
            if let Some(p) = previous && r.w == p.frame.w && r.h == p.frame.h {
                // Two polls close together would divide by ~0: keep the last speed then.
                // Resize (including maximize/restore) is not a throw.
                if (0.005..0.1).contains(&dt) {
                    vx = p.vx * 0.5 + (r.x - p.frame.x) / dt * 0.5;
                    vy = p.vy * 0.5 + (r.y - p.frame.y) / dt * 0.5;
                } else if dt < 0.005 { vx = p.vx; vy = p.vy; }
            }
            if vx.abs() + vy.abs() > 1.0 { DIRTY.store(true, Ordering::Relaxed); }   // moving: keep reading
            if self.log {
                match previous.map(|w| w.frame) {
                    None => println!("[{now:.2}] window {id:#x} ({}) appears at {:?}, corner {radius:.1} DIP", class_of(id), r),
                    Some(p) if (r.x - p.x).abs() + (r.y - p.y).abs() + (r.w - p.w).abs() + (r.h - p.h).abs() > 80.0 =>
                        println!("[{now:.2}] window {id:#x} ({}) jumps {:?} -> {:?} in {:.3} s (speed {vx:.0}, {vy:.0})", class_of(id), p, r, dt),
                    _ => {}
                }
            }
            let window = TrackedWindow { id, frame: r, vx, vy, radius };
            next.insert(id, window);
            self.windows.push(window);
        }
        if self.log { for id in self.last.keys().filter(|k| !next.contains_key(k)) { println!("[{now:.2}] window {id:#x} gone"); } }
        self.last = next;
        &self.windows
    }
}

impl Drop for Tracker {
    fn drop(&mut self) { for h in &self.hooks { unsafe { let _ = UnhookWinEvent(*h); } } }
}

/// `--log`: every visible top-level window once, with why the tracker keeps or skips it (class
/// names only, never titles).
pub fn dump_windows(scale: f32) {
    unsafe extern "system" fn each(hwnd: HWND, data: LPARAM) -> BOOL {
        let scale = unsafe { *(data.0 as *const f32) };
        unsafe {
            if !shown(hwnd) { return TRUE; }
            let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
            let mut cloaked = 0u32;
            let _ = DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &mut cloaked as *mut _ as *mut _, 4);
            let mut r = RECT::default();
            let _ = GetWindowRect(hwnd, &mut r);
            let rect = to_dip(r, scale);
            if rect.w < 40.0 || rect.h < 40.0 { return TRUE; }
            let mut kept: Vec<(isize, Rect)> = Vec::new();
            let ctx = (&mut kept as *mut Vec<(isize, Rect)>, GetCurrentProcessId(), false, scale);
            let _ = each_window(hwnd, LPARAM(&ctx as *const _ as isize));
            let why = if !kept.is_empty() { "kept".to_string() } else {
                let mut w = Vec::new();
                if IsIconic(hwnd).as_bool() { w.push("minimized"); }
                if ex & WS_EX_TOOLWINDOW.0 != 0 { w.push("toolwindow"); }
                if ex & WS_EX_NOACTIVATE.0 != 0 { w.push("noactivate"); }
                if cloaked != 0 { w.push("cloaked"); }
                if w.is_empty() { w.push("owner/popup rule or shell"); }
                format!("skipped: {}", w.join(", "))
            };
            println!("  {} {:?} topmost {} -> {why}", class_of(hwnd.0 as isize), rect, ex & WS_EX_TOPMOST.0 != 0);
        }
        TRUE
    }
    println!("visible top-level windows, front to back:");
    unsafe { let _ = EnumWindows(Some(each), LPARAM(&scale as *const f32 as isize)); }
}

fn class_of(id: isize) -> String {
    let mut class = [0u16; 64];
    let len = unsafe { GetClassNameW(HWND(id as *mut _), &mut class) } as usize;
    String::from_utf16_lossy(&class[..len])
}

/// Top-level windows only: their parent is the desktop, which is always visible on a real desktop
/// (IsWindowVisible would also check it, and it's hidden in a service session, breaking tests).
fn shown(hwnd: HWND) -> bool { unsafe { GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & WS_VISIBLE.0 != 0 } }

/// EnumWindows callback (top to bottom = front to back): keeps the windows Alt+Tab would show.
unsafe extern "system" fn each_window(hwnd: HWND, data: LPARAM) -> BOOL {
    let (list, own_pid, include_own, scale) = unsafe { *(data.0 as *const (*mut Vec<(isize, Rect)>, u32, bool, f32)) };
    unsafe {
        if !shown(hwnd) || IsIconic(hwnd).as_bool() { return TRUE; }
        let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
        if ex & WS_EX_TOOLWINDOW.0 != 0 || ex & WS_EX_NOACTIVATE.0 != 0 { return TRUE; }
        let mut pid = 0u32;
        GetWindowThreadProcessId(hwnd, Some(&mut pid));
        if pid == own_pid && !include_own { return TRUE; }
        // Hidden on another virtual desktop, or a suspended app: DWM "cloaks" it.
        let mut cloaked = 0u32;
        if DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &mut cloaked as *mut _ as *mut _, 4).is_ok() && cloaked != 0 { return TRUE; }
        // Alt+Tab's rule: the window must be the last active popup of its root owner.
        if ex & WS_EX_APPWINDOW.0 == 0 {
            let mut walk = GetAncestor(hwnd, GA_ROOTOWNER);
            loop {
                let popup = GetLastActivePopup(walk);
                if popup == walk || shown(popup) { walk = popup; break; }
                walk = popup;
            }
            if walk != hwnd { return TRUE; }
        }
        let mut class = [0u16; 32];
        let len = GetClassNameW(hwnd, &mut class) as usize;
        let class = String::from_utf16_lossy(&class[..len]);
        if matches!(class.as_str(), "Progman" | "WorkerW" | "Shell_TrayWnd" | "Shell_SecondaryTrayWnd") { return TRUE; }
        // The visible frame (DWM), not the window rect with its invisible resize borders.
        let mut r = RECT::default();
        if DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, &mut r as *mut _ as *mut _, std::mem::size_of::<RECT>() as u32).is_err() {
            let _ = GetWindowRect(hwnd, &mut r);
        }
        let rect = to_dip(r, scale);
        if rect.w < 40.0 || rect.h < 40.0 || !rect.x.is_finite() || !rect.y.is_finite() { return TRUE; }
        (*list).push((hwnd.0 as isize, rect));
    }
    TRUE
}
