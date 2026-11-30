//! The landed gifts' click targets: one tiny window over each gift (the overlay itself never takes a
//! click). Nearly invisible (alpha 1/255: fully clear windows don't get clicks), a hand cursor,
//! hover in and out, a click. Events go to a queue the main loop drains.

use std::collections::HashMap;
use std::sync::Mutex;
use windows::core::w;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::{GetStockObject, HBRUSH, WHITE_BRUSH};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::Input::KeyboardAndMouse::{TrackMouseEvent, TME_LEAVE, TRACKMOUSEEVENT};
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::model::Rect;

/// winuser.h (the crate puts it under UI::Controls, a large feature for one number).
const WM_MOUSELEAVE: u32 = 0x02A3;

pub enum Event { Hover(i32, bool), Click(i32) }
static EVENTS: Mutex<Vec<Event>> = Mutex::new(Vec::new());

fn push(e: Event) { if let Ok(mut q) = EVENTS.lock() { q.push(e); } }

/// What happened to the gifts since the last call.
pub fn events() -> Vec<Event> { EVENTS.lock().map(|mut q| std::mem::take(&mut *q)).unwrap_or_default() }

unsafe extern "system" fn proc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    let id = unsafe { GetWindowLongPtrW(hwnd, GWLP_USERDATA) } as i32;
    match msg {
        WM_SETCURSOR => { unsafe { SetCursor(LoadCursorW(None, IDC_HAND).unwrap_or_default()); } LRESULT(1) }
        WM_MOUSEACTIVATE => LRESULT(MA_NOACTIVATE as isize),
        WM_MOUSEMOVE => {
            let mut t = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE, hwndTrack: hwnd, dwHoverTime: 0 };
            unsafe { let _ = TrackMouseEvent(&mut t); }
            push(Event::Hover(id, true));
            LRESULT(0)
        }
        WM_MOUSELEAVE => { push(Event::Hover(id, false)); LRESULT(0) }
        WM_LBUTTONUP => { push(Event::Click(id)); LRESULT(0) }
        _ => unsafe { DefWindowProcW(hwnd, msg, wp, lp) },
    }
}

/// One window per clickable gift, kept in step with `Visit::clickable`.
#[derive(Default)]
pub struct GiftWindows { windows: HashMap<i32, (HWND, Rect)> }

impl GiftWindows {
    /// `gifts`: id and box in global DIPs; `scale`: DIPs → pixels.
    pub fn update(&mut self, gifts: &[(i32, Rect)], scale: f32) {
        let gone: Vec<i32> = self.windows.keys().filter(|id| !gifts.iter().any(|g| g.0 == **id)).copied().collect();
        for id in gone {
            if let Some((hwnd, _)) = self.windows.remove(&id) { unsafe { let _ = DestroyWindow(hwnd); } }
        }
        for &(id, r) in gifts {
            let px = |v: f32| (v * scale).round() as i32;
            match self.windows.get_mut(&id) {
                Some((hwnd, last)) => {
                    // Moves only when the window under the gift moved.
                    if (last.x - r.x).abs() > 0.5 || (last.y - r.y).abs() > 0.5 {
                        unsafe { let _ = SetWindowPos(*hwnd, HWND_TOPMOST, px(r.x), px(r.y), 0, 0, SWP_NOSIZE | SWP_NOACTIVATE); }
                        *last = r;
                    }
                }
                None => {
                    if let Some(hwnd) = create(id, px(r.x), px(r.y), px(r.w), px(r.h)) { self.windows.insert(id, (hwnd, r)); }
                }
            }
        }
    }
}

impl Drop for GiftWindows {
    fn drop(&mut self) { self.update(&[], 1.0); }
}

fn create(id: i32, x: i32, y: i32, w: i32, h: i32) -> Option<HWND> {
    static REGISTER: std::sync::Once = std::sync::Once::new();
    unsafe {
        let hinstance: HINSTANCE = GetModuleHandleW(None).ok()?.into();
        REGISTER.call_once(|| {
            let class = WNDCLASSW { lpfnWndProc: Some(proc), hInstance: hinstance, lpszClassName: w!("SnowdriftGift"),
                                    hbrBackground: HBRUSH(GetStockObject(WHITE_BRUSH).0), ..Default::default() };
            RegisterClassW(&class);
        });
        let hwnd = CreateWindowExW(WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, w!("SnowdriftGift"), w!("Gift"),
                                   WS_POPUP, x, y, w, h, None, None, hinstance, None).ok()?;
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, id as isize);
        let _ = SetLayeredWindowAttributes(hwnd, COLORREF(0), 1, LWA_ALPHA);
        let _ = SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
        Some(hwnd)
    }
}
