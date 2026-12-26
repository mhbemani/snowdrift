#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
//! Snowdrift for Windows: snow that falls over the desktop and piles up on windows and the taskbar.
//! Run: snowdrift.exe [options]
//!   --seconds N        quit after N seconds (safety net for test runs)
//!   --fps F            frame rate cap, 1–120 (default 60)
//!   --lead L           predict window positions L frames ahead, 0–5 (default 1)
//!   --snowrate R       pile growth speed multiplier, 0–100 (default 1; 20 to see piles quickly)
//!   --log              print why snow leaves a window
//!   --santa S          send Santa S seconds after start (otherwise he comes every 20–45 minutes)
//!   --santa-every S    a visit every S seconds, for testing (only one sleigh flies at a time)
//!   --surprise NAME    every gift brings this (snowman, blizzard, snowball, wish, cane)
//!   --surprise-cycle   gifts bring the surprises in turn
//!   --auto-open S      landed gifts open themselves after S seconds (snowmen get pushed 3 s later)
//!   --selftest         check the physics invariants (same scenarios as macOS) and exit
//!   --render-test P    save off-screen BMPs of snow, Santa, a cane, corners and window jumps, exit
//!   --track-test       move and minimize two test windows, print what the tracker sees, exit
//!   --bench S          run the whole frame pipeline off-screen for S seconds, print CPU and memory
//!   --busy-at P        count CPU at P% as busy (default 85), to see the busy notice in tests
//! --selftest, --render-test, --track-test and --bench work without a desktop (e.g. over SSH).

mod atlas;
mod desktop;
mod giftwin;
mod gpu;
mod load;
mod model;
mod overlay;
mod physics;
mod selftest;
mod settings;
mod shaders;
mod snowpack;
mod tray;
mod visit;

use std::sync::atomic::Ordering;
use std::time::Instant;
use windows::core::{w, Result};
use windows::Win32::Foundation::*;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::*;
use windows::Win32::UI::HiDpi::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use gpu::{Gpu, Occ, Offscreen, PileDraw, Scene, ScreenRenderer, SpriteGpu};
use model::{Rect, ScreenInfo, SurfaceKey};
use overlay::Overlay;
use settings::{Settings, SNOWFALL, WIND};
use snowpack::{FrameInput, Snowpack, TrackedWindow};

/// Command-line options, clamped to safe ranges.
struct Options {
    seconds: Option<f64>, fps: u32, lead: f32, snow_rate: f32, log: bool, santa: Option<f64>, santa_every: Option<f64>,
    surprise: Option<visit::Surprise>, surprise_cycle: bool, auto_open: Option<f64>,
    selftest: bool, render_test: Option<String>, track_test: bool, bench: Option<f64>, busy_at: f64,
}

impl Options {
    fn parse() -> Options {
        let args: Vec<String> = std::env::args().collect();
        let value = |name: &str| args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned();
        let num = |name: &str| value(name).and_then(|v| v.parse::<f64>().ok()).filter(|v| v.is_finite());
        let flag = |name: &str| args.iter().any(|a| a == name);
        Options {
            seconds: num("--seconds").map(|s| s.max(0.0)),
            fps: num("--fps").map(|f| f.clamp(1.0, 120.0) as u32).unwrap_or(60),
            lead: num("--lead").map(|l| l.clamp(0.0, 5.0) as f32).unwrap_or(1.0),
            snow_rate: num("--snowrate").map(|r| r.clamp(0.0, 100.0) as f32).unwrap_or(1.0),
            santa: num("--santa").map(|s| s.clamp(0.0, 3600.0)),
            santa_every: num("--santa-every").map(|s| s.clamp(1.0, 3600.0)),
            surprise: value("--surprise").and_then(|s| visit::Surprise::parse(&s)), surprise_cycle: flag("--surprise-cycle"),
            auto_open: num("--auto-open").map(|s| s.clamp(0.0, 600.0)),
            log: flag("--log"), selftest: flag("--selftest"), render_test: value("--render-test"), track_test: flag("--track-test"),
            bench: num("--bench").map(|s| s.clamp(1.0, 600.0)),
            busy_at: num("--busy-at").map(|p| p.clamp(0.0, 100.0)).unwrap_or(85.0),
        }
    }
}

/// What one screen draws: occluders, piles, lumps, its landing map and Santa's visit, in its local DIPs.
fn build_scene(sp: &Snowpack, index: usize, items: &[visit::Item], scene: &mut Scene) {
    scene.occluders.clear(); scene.piles.clear(); scene.heights.clear(); scene.clumps.clear(); scene.sprites.clear();
    let Some(screen) = sp.screens.get(index).map(|s| s.frame) else { return };
    let (ox, oy) = (screen.x, screen.y);
    for (r, depth) in &sp.covers {
        scene.occluders.push(Occ { r: [r.x - ox, r.y - oy, r.w, r.h], depth: *depth, ..Default::default() });
    }
    for s in &sp.surfaces {
        if let SurfaceKey::Ground(g) = s.key { if g != index { continue; } } else {
            scene.occluders.push(Occ { r: [s.x - ox, s.y - oy, s.width, s.height], depth: s.depth, radius: s.radius, ..Default::default() });
        }
        if s.x >= screen.max_x() || s.x + s.width <= screen.x { continue; }
        let Some(p) = sp.piles.get(&s.key) else { continue };
        let offset = scene.heights.len() as u32;
        scene.heights.extend_from_slice(&p.h);
        scene.piles.push(PileDraw {
            // The slide's part of a column not applied yet is drawn too, so sliding snow glides.
            origin: [s.x - ox + p.slide_offset, s.y - oy - p.lift], col_w: physics::COL_W,
            // Just behind its own frame, so leaning snow can't paint over a rounded corner.
            depth: s.depth + 0.0005, radius: s.radius,
            start_x: 0.0, width: s.width, count: p.h.len() as u32, offset, lean: p.lean, squash: p.squash, pad: 0.0,
        });
    }
    for c in &sp.clumps {
        if c.x < screen.x || c.x >= screen.max_x() { continue; }
        let a = c.alpha();
        scene.clumps.push([c.x - ox, c.y - oy, c.size * (0.6 + 0.4 * a), 0.95 * a]);
    }
    scene.maps.clear();
    scene.maps.extend_from_slice(&sp.maps[index]);
    visit_sprites(items, screen, &mut scene.sprites);
}

/// Santa's visit as GPU sprites for one screen: atlas UVs, premultiplied tints; each rope becomes 8
/// thin segments along its curve, sampling the atlas's white block.
fn visit_sprites(items: &[visit::Item], screen: Rect, out: &mut Vec<SpriteGpu>) {
    let [aw, ah] = atlas::ATLAS_SIZE;
    let near = |x: f32, y: f32| x > screen.x - 200.0 && x < screen.max_x() + 200.0 && y > screen.y - 200.0 && y < screen.max_y() + 200.0;
    for item in items {
        match item {
            visit::Item::Sprite(s) => {
                if !near(s.x, s.y) { continue; }
                let [x, y, w, h] = atlas::RECTS[s.art];
                let (a, k) = (s.alpha, s.alpha * s.shade);
                out.push(SpriteGpu {
                    c: [s.x - screen.x, s.y - screen.y], half: [s.w / 2.0, s.h / 2.0],
                    uv: [x / aw, y / ah, (x + w) / aw, (y + h) / ah], rot: [s.angle.cos(), s.angle.sin()],
                    depth: s.depth, pad: 0.0, tint: [k, k, k, a],
                });
            }
            visit::Item::Shade { alpha, rect } => {               // the wishing star's darker sky, on its screen
                if (rect.x + rect.w / 2.0 - (screen.x + screen.w / 2.0)).abs() > 1.0 || (rect.y + rect.h / 2.0 - (screen.y + screen.h / 2.0)).abs() > 1.0 { continue; }
                let [wu, wv] = atlas::WHITE;
                out.push(SpriteGpu {
                    c: [rect.w / 2.0, rect.h / 2.0], half: [rect.w / 2.0, rect.h / 2.0], uv: [wu / aw, wv / ah, wu / aw, wv / ah], rot: [1.0, 0.0],
                    depth: 0.0, pad: 0.0, tint: [0.02 * alpha, 0.04 * alpha, 0.1 * alpha, *alpha],
                });
            }
            visit::Item::Caption { alpha, x, y, size } => {      // "Make a wish", baked into the atlas at 2 px per DIP
                if !near(*x, *y) { continue; }
                let [cx, cy, cw, ch] = atlas::RECTS[visit::CAPTION];
                let k = size / 52.0 / 2.0;
                out.push(SpriteGpu {
                    c: [x - screen.x, y - screen.y], half: [cw * k / 2.0, ch * k / 2.0], uv: [cx / aw, cy / ah, (cx + cw) / aw, (cy + ch) / ah],
                    rot: [1.0, 0.0], depth: 0.0, pad: 0.0, tint: [*alpha; 4],
                });
            }
            visit::Item::Rope(r) => {
                if !near(r.a.x, r.a.y) { continue; }
                let (color, width) = if r.far { ([0.66, 0.47, 0.16], 1.3) } else { ([0.79, 0.54, 0.17], 1.6) };
                let [wu, wv] = atlas::WHITE;
                let at = |t: f32| r.a * ((1.0 - t) * (1.0 - t)) + r.c * (2.0 * (1.0 - t) * t) + r.b * (t * t);
                for i in 0..8 {
                    let (p, q) = (at(i as f32 / 8.0), at((i + 1) as f32 / 8.0));
                    let d = q - p;
                    let len = d.x.hypot(d.y).max(0.01);
                    out.push(SpriteGpu {
                        c: [(p.x + q.x) / 2.0 - screen.x, (p.y + q.y) / 2.0 - screen.y], half: [len / 2.0 + 0.5, width / 2.0],
                        uv: [wu / aw, wv / ah, wu / aw, wv / ah], rot: [d.x / len, d.y / len],
                        depth: 0.0, pad: 0.0, tint: [color[0], color[1], color[2], 1.0],
                    });
                }
            }
        }
    }
}

/// Off-screen check: 5 s of snow on a 640×400 scene with a ledge, saved as a BMP.
fn render_test(path: &str) -> Result<()> {
    let mut gpu = Gpu::new()?;
    println!("device: {}", if gpu.software { "software (WARP)" } else { "graphics card" });
    let target = Offscreen::new(&gpu, 640, 400)?;
    let renderer = ScreenRenderer::new(&gpu, [640.0, 400.0], 1.0, 6.0, 42)?;
    let mut maps = vec![400.0f32; 1024];
    for m in maps.iter_mut().take(256) { *m = 250.0; }
    let scene = Scene { maps, ..Default::default() };
    let dt = 1.0 / 60.0;
    for frame in 0..300 { renderer.draw(&mut gpu, &target.rtv, &target.dsv, target.px, frame as f32 * dt, dt, &scene)?; }
    target.save_bmp(&gpu, path, [40, 60, 90])?;
    println!("saved {path} (landing rate {:.1}/s)", renderer.landing_rate);

    // Santa: a visit over a window, through the real sprite pass: the team mid-flight, then the gift
    // on the window. (Windows only write depth here, so the window shows as the snow pile on its top.)
    let screen = ScreenInfo { frame: Rect { x: 0.0, y: 0.0, w: 640.0, h: 400.0 }, landing_rate: renderer.landing_rate };
    let mut sp = Snowpack::new(vec![screen], 0.0, 20.0, 38.0);
    let win = [TrackedWindow { id: 7, frame: Rect { x: 170.0, y: 300.0, w: 320.0, h: 90.0 }, vx: 0.0, vy: 0.0, radius: physics::CORNER_RADIUS }];
    let mut visit = visit::Visit::new(3);
    visit.window_chance = 1.0;                       // aim at the window
    visit.forced_surprise = Some(visit::Surprise::Cane);
    visit.auto_open = Some(10.0);
    visit.send_now(Some(0.0));
    let mut items = Vec::new();
    let mut scene = Scene::default();
    let shots = [(1.6, "team"), (10.0, "gift"), (21.0, "cane")];
    let mut k = 0;
    for i in 1..=(21 * 60) {
        let t = i as f64 / 60.0;
        let mouse = (320.0 + 120.0 * (t as f32 * 2.0).sin(), 220.0);
        sp.frame(t, &FrameInput { windows: &win, taskbar: None, full_screen_hint: false, mouse, mouse_down: false });
        visit.frame(t, &mut sp, 6.0);
        if k < shots.len() && t >= shots[k].0 {
            gpu.want_atlas(true);
            if !gpu.has_atlas() { return Err(windows::core::Error::new(E_FAIL, "render-test: sprite atlas unavailable")); }
            if shots[k].1 == "cane" && !visit.cane_ready(&sp.screens) {
                return Err(windows::core::Error::new(E_FAIL, "render-test: no visible cane"));
            }
            visit.items(&mut items);
            build_scene(&sp, 0, &items, &mut scene);
            renderer.draw(&mut gpu, &target.rtv, &target.dsv, target.px, t as f32, dt, &scene)?;
            let p = path.replace(".bmp", &format!("-{}.bmp", shots[k].1));
            target.save_bmp(&gpu, &p, [40, 60, 90])?;
            println!("saved {p} ({} sprites)", scene.sprites.len());
            k += 1;
        }
    }

    // Compare identical piles on square, small and normal corners, with a ledge behind them.
    let mut sp = Snowpack::new(vec![screen], 0.0, 0.0, 38.0);
    let mut ledges: Vec<_> = [0.0, 4.0, physics::CORNER_RADIUS].into_iter().enumerate().map(|(i, radius)| TrackedWindow {
        id: i as isize, frame: Rect { x: 30.0 + i as f32 * 200.0, y: 150.0, w: 180.0, h: 130.0 }, radius, vx: 0.0, vy: 0.0,
    }).collect();
    ledges.push(TrackedWindow { id: 4, frame: Rect { x: 10.0, y: 157.0, w: 620.0, h: 130.0 }, radius: 0.0, vx: 0.0, vy: 0.0 });
    sp.frame(0.01, &FrameInput { windows: &ledges, taskbar: None, full_screen_hint: false, mouse: (0.0, 0.0), mouse_down: false });
    for w in &ledges { sp.piles.get_mut(&SurfaceKey::Window(w.id)).unwrap().h.fill(6.0); }
    build_scene(&sp, 0, &[], &mut scene);
    renderer.draw(&mut gpu, &target.rtv, &target.dsv, target.px, 22.0, dt, &scene)?;
    target.save_bmp(&gpu, &path.replace(".bmp", "-corners.bmp"), [40, 60, 90])?;

    // Window jumps (what Chrome does when it opens, maximizes or restores): a snowy window
    // maximizes, comes back, then jumps 150 down; frames right after each jump.
    let mut sp = Snowpack::new(vec![screen], 1.0 / 60.0, 60.0, 38.0);
    sp.window_exists = |id| id == 9;
    let normal = Rect { x: 100.0, y: 150.0, w: 440.0, h: 200.0 };
    let events = [(0.0, normal), (20.0, Rect { x: 0.0, y: 0.0, w: 640.0, h: 400.0 }), (24.0, normal), (34.0, Rect { y: 300.0, ..normal })];
    let shots = [19.98, 20.05, 20.3, 20.8, 24.05, 34.02, 34.1, 34.3, 34.8];
    let (mut k, mut prev, mut v) = (0, normal, (0.0f32, 0.0f32));
    for i in 1..=(35 * 60) {
        let t = i as f64 / 60.0;
        let frame = events.iter().rev().find(|e| t >= e.0).unwrap().1;
        v = if frame.w != prev.w || frame.h != prev.h { (0.0, 0.0) } else {
            (v.0 * 0.5 + (frame.x - prev.x) * 30.0, v.1 * 0.5 + (frame.y - prev.y) * 30.0)
        };
        prev = frame;
        let win = [TrackedWindow { id: 9, frame, vx: v.0, vy: v.1, radius: physics::CORNER_RADIUS }];
        sp.frame(t, &FrameInput { windows: &win, taskbar: None, full_screen_hint: false, mouse: (-100.0, -100.0), mouse_down: false });
        if k < shots.len() && t >= shots[k] {
            build_scene(&sp, 0, &[], &mut scene);
            renderer.draw(&mut gpu, &target.rtv, &target.dsv, target.px, t as f32, dt, &scene)?;
            let p = path.replace(".bmp", &format!("-jump-{:.2}.bmp", shots[k]));
            target.save_bmp(&gpu, &p, [40, 60, 90])?;
            println!("saved {p}");
            k += 1;
        }
    }
    Ok(())
}

/// CPU and memory of the full per-frame work: the snow model with a window sliding back and forth
/// and the pointer plowing, plus drawing a 1920×1080 screen on the GPU, paced at `fps`. (The live
/// overlay adds only DirectComposition's Present.)
fn bench(seconds: f64, fps: u32, opts: &Options) -> Result<()> {
    use windows::Win32::System::ProcessStatus::*;
    let cpu = || unsafe {
        let (mut a, mut b, mut k, mut u) = Default::default();
        let _ = GetProcessTimes(GetCurrentProcess(), &mut a, &mut b, &mut k, &mut u);
        let v = |f: FILETIME| ((f.dwHighDateTime as u64) << 32 | f.dwLowDateTime as u64) as f64 / 1e7;
        v(k) + v(u)
    };
    let mut gpu = Gpu::new()?;
    println!("device: {}", if gpu.software { "software (WARP)" } else { "graphics card" });
    let target = Offscreen::new(&gpu, 1920, 1080)?;
    let mut renderer = ScreenRenderer::new(&gpu, [1920.0, 1080.0], 1.0, 6.0, 7)?;
    let screen = ScreenInfo { frame: Rect { x: 0.0, y: 0.0, w: 1920.0, h: 1080.0 }, landing_rate: renderer.landing_rate };
    let mut sp = Snowpack::new(vec![screen], 1.0 / fps as f32, 20.0, 38.0);
    // With --santa-every: Santa's visits and their surprises too (gifts open themselves).
    let mut visit = visit::Visit::new(7);
    visit.enabled = opts.santa_every.is_some();
    if let Some(s) = opts.santa_every { visit.test_interval = Some(s); visit.send_now(Some(1.0)); }
    (visit.forced_surprise, visit.cycle_surprises, visit.auto_open) = (opts.surprise, opts.surprise_cycle, opts.auto_open.or(Some(1.0)));
    let mut items = Vec::new();
    let timer = unsafe { CreateWaitableTimerExW(None, None, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS.0)? };
    let mut scene = Scene::default();
    let start = Instant::now();
    let (cpu0, mut frames, mut last) = (cpu(), 0u32, 0.0f64);
    let taskbar = Some(Rect { x: 0.0, y: 1032.0, w: 1920.0, h: 48.0 });
    trim_memory();
    loop {
        unsafe { SetWaitableTimer(timer, &-(10_000_000i64 / fps as i64), 0, None, None, false)?; WaitForSingleObject(timer, INFINITE); }
        let t = start.elapsed().as_secs_f64();
        if t >= seconds { break; }
        let dt = (t - last) as f32; last = t;
        let x = 300.0 + 200.0 * (t * 0.5).sin() as f32;
        let windows = [
            TrackedWindow { id: 1, frame: Rect { x, y: 420.0, w: 700.0, h: 500.0 }, vx: 100.0 * (t * 0.5).cos() as f32, vy: 0.0, radius: physics::CORNER_RADIUS },
            TrackedWindow { id: 2, frame: Rect { x: 1150.0, y: 260.0, w: 600.0, h: 600.0 }, vx: 0.0, vy: 0.0, radius: physics::CORNER_RADIUS },
        ];
        let mouse = (1150.0 + 600.0 * ((t * 0.3).fract() as f32), 255.0);
        sp.frame(t, &FrameInput { windows: &windows, taskbar, full_screen_hint: false, mouse, mouse_down: false });
        if visit.enabled {
            visit.frame(t, &mut sp, 6.0);
            visit.found.clear();
            sp.growth_boost = 1.0 + 49.0 * visit.blizzard();
            renderer.set_blizzard(&gpu, visit.blizzard());
            if gpu.want_atlas(visit.is_active()) { trim_memory(); }
            visit.items(&mut items);
        }
        build_scene(&sp, 0, &items, &mut scene);
        renderer.draw(&mut gpu, &target.rtv, &target.dsv, target.px, t as f32, dt.min(0.1), &scene)?;
        frames += 1;
    }
    let wall = start.elapsed().as_secs_f64();
    let mut m = PROCESS_MEMORY_COUNTERS_EX { cb: std::mem::size_of::<PROCESS_MEMORY_COUNTERS_EX>() as u32, ..Default::default() };
    unsafe { let _ = K32GetProcessMemoryInfo(GetCurrentProcess(), &mut m as *mut _ as *mut _, m.cb); }
    println!("{frames} frames in {wall:.1} s ({:.0} fps); CPU {:.2}% of one core; memory: working set {:.1} MB (peak {:.1}), private {:.1} MB",
             frames as f64 / wall, (cpu() - cpu0) / wall * 100.0, m.WorkingSetSize as f64 / 1e6, m.PeakWorkingSetSize as f64 / 1e6, m.PrivateUsage as f64 / 1e6);
    Ok(())
}

/// Drops the pages only setup touched (driver init, shader compiler) from the working set: measured
/// 47 → 16 MB steady with no CPU cost. Pages still in use come straight back.
fn trim_memory() { unsafe { let _ = SetProcessWorkingSetSize(GetCurrentProcess(), usize::MAX, usize::MAX); } }

fn pump() -> bool {
    let mut msg = MSG::default();
    while unsafe { PeekMessageW(&mut msg, None, 0, 0, PM_REMOVE) }.as_bool() {
        if msg.message == WM_QUIT { return false; }
        unsafe { let _ = TranslateMessage(&msg); DispatchMessageW(&msg); }
    }
    true
}

/// Tracker check without a desktop: two windows of our own, one moved down, one minimized.
fn track_test() -> Result<()> {
    unsafe {
        let hinstance: HINSTANCE = GetModuleHandleW(None)?.into();
        unsafe extern "system" fn proc(h: HWND, m: u32, w: WPARAM, l: LPARAM) -> LRESULT { unsafe { DefWindowProcW(h, m, w, l) } }
        let class = WNDCLASSW { lpfnWndProc: Some(proc), hInstance: hinstance, lpszClassName: w!("SnowdriftTest"), ..Default::default() };
        RegisterClassW(&class);
        let make = |x: i32| CreateWindowExW(WINDOW_EX_STYLE(0), w!("SnowdriftTest"), w!("test"), WS_OVERLAPPEDWINDOW,
                                            x, 200, 400, 300, None, None, hinstance, None);
        let a = make(100)?;
        let b = make(600)?;
        // Only set preferences on our own test windows. Older Windows lacks this attribute.
        use windows::Win32::Graphics::Dwm::*;
        let set_corner = |h, pref: DWM_WINDOW_CORNER_PREFERENCE| DwmSetWindowAttribute(h, DWMWA_WINDOW_CORNER_PREFERENCE,
            &pref as *const _ as *const _, std::mem::size_of_val(&pref) as u32).is_ok();
        let corners = set_corner(a, DWMWCP_DONOTROUND) && set_corner(b, DWMWCP_ROUNDSMALL);
        for h in [a, b] { SetWindowPos(h, None, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW)?; }
        let mut tracker = desktop::Tracker::new();
        tracker.include_own = true;
        let start = Instant::now();
        let mut fails = Vec::new();
        pump();
        let initial = tracker.poll(0.0, false, 1.0);
        let n0 = initial.len();
        for h in [a, b] {
            let Some(w) = initial.iter().find(|w| w.id == h.0 as isize) else {
                fails.push("missed a test window".into());
                continue;
            };
            if corners {
                let expected = if h == a { 0.0 } else { 4.0 * GetDpiForWindow(h) as f32 / 96.0 };
                if (w.radius - expected).abs() > 0.01 { fails.push(format!("corner radius {} instead of {expected}", w.radius)); }
            }
        }
        let mut max_vy = 0.0f32;
        for i in 1..=30 {
            SetWindowPos(a, None, 100, 200 + i * 8, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE)?;
            pump();
            std::thread::sleep(std::time::Duration::from_millis(16));
            let t = start.elapsed().as_secs_f64();
            let ws = tracker.poll(t, true, 1.0).to_vec();
            if let Some(w) = ws.iter().find(|w| w.id == a.0 as isize) { max_vy = max_vy.max(w.vy); }
        }
        // 8 px per ~16 ms ≈ 500 px/s (sleep granularity makes it lower; just require clearly moving down).
        if max_vy < 150.0 { fails.push(format!("moving window's speed {max_vy:.0}/s, expected clearly downward")); }
        let _ = ShowWindow(b, SW_MINIMIZE);
        pump();
        std::thread::sleep(std::time::Duration::from_millis(50));
        let ws = tracker.poll(start.elapsed().as_secs_f64() + 1.0, false, 1.0).to_vec();
        if ws.iter().any(|w| w.id == b.0 as isize) { fails.push("minimized window still tracked".into()); }
        println!("tracked {n0} windows; moving window peaked at {max_vy:.0}/s down; after minimizing: {} tracked", ws.len());
        let _ = DestroyWindow(a); let _ = DestroyWindow(b);
        if fails.is_empty() { println!("track-test: OK"); Ok(()) } else { println!("track-test FAILED:\n{}", fails.join("\n")); std::process::exit(1) }
    }
}

fn main() -> Result<()> {
    // A GUI app (no console window); when started from a console, print there.
    unsafe { let _ = windows::Win32::System::Console::AttachConsole(windows::Win32::System::Console::ATTACH_PARENT_PROCESS); }
    let opts = Options::parse();
    unsafe { let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2); }
    if let Some(path) = &opts.render_test { return render_test(path); }
    if opts.track_test { return track_test(); }
    if let Some(s) = opts.bench { return bench(s, opts.fps, &opts); }
    if opts.selftest {
        let failures = selftest::run();
        if failures.is_empty() { println!("selftest: OK"); } else { println!("selftest FAILED:\n{}", failures.join("\n")); }
        std::process::exit(if failures.is_empty() { 0 } else { 1 });
    }

    run(&opts)
}

/// The live app: an overlay per monitor, the snow model, window tracking, the tray and pausing.
struct App {
    gpu: Option<Gpu>, overlays: Vec<Overlay>, layout: Vec<(RECT, f32)>, scale: f32,
    snowpack: Snowpack, settings: Settings, snow_on: bool, last_error: String,
    visit: visit::Visit, items: Vec<visit::Item>, gifts: giftwin::GiftWindows, now: f64,
}

impl App {
    /// (Re)creates the overlays for the current monitors. Called at start, when monitors, resolution
    /// or scaling change, when the snowfall changes and after the graphics device was lost.
    fn rebuild(&mut self) {
        self.overlays.clear();
        let monitors = desktop::monitors();
        self.layout = monitors.iter().map(|m| (m.rect, m.scale)).collect();
        // ponytail: one global scale (the primary monitor's); on mixed-DPI setups the other monitors'
        // snow sits slightly off. Per-monitor coordinate spaces if that's ever needed.
        self.scale = monitors.first().map(|m| m.scale).unwrap_or(1.0);
        let mut screens = Vec::new();
        if let Err(e) = self.make_overlays(&monitors, &mut screens) {
            let msg = e.to_string();
            if msg != self.last_error { eprintln!("snowdrift: can't draw yet ({msg}); retrying every second"); self.last_error = msg; }
            self.overlays.clear(); screens.clear();
            self.gpu = None;
        }
        // Same screens (only the snowfall changed): keep the ground snow, update the landing rates.
        let same = screens.len() == self.snowpack.screens.len() && screens.iter().zip(&self.snowpack.screens).all(|(a, b)| a.frame == b.frame);
        if same { for (dst, src) in self.snowpack.screens.iter_mut().zip(&screens) { dst.landing_rate = src.landing_rate; } }
        else { self.snowpack.reset_screens(screens); }
        for o in &self.overlays { o.set_visible(self.snow_on); }
        trim_memory();
    }

    fn make_overlays(&mut self, monitors: &[desktop::Monitor], screens: &mut Vec<ScreenInfo>) -> Result<()> {
        if monitors.is_empty() { return Ok(()); }
        if self.gpu.is_none() { self.gpu = Some(Gpu::new()?); }
        let gpu = self.gpu.as_ref().unwrap();
        let (density, wind) = (SNOWFALL[self.settings.snowfall].1, WIND[self.settings.wind].1);
        for (i, m) in monitors.iter().enumerate() {
            let o = Overlay::new(gpu, m.rect, self.scale, density, wind, 1000 + i as u64, self.settings.hide_from_sharing)?;
            screens.push(ScreenInfo { frame: desktop::to_dip(m.rect, self.scale), landing_rate: o.renderer.landing_rate });
            self.overlays.push(o);
        }
        Ok(())
    }

    /// A menu choice. False = quit.
    fn apply(&mut self, pick: tray::Pick) -> bool {
        use tray::Pick::*;
        match pick {
            Snow => { self.snow_on = !self.snow_on; for o in &self.overlays { o.set_visible(self.snow_on); } }
            Snowfall(i) => { self.settings.snowfall = i; self.rebuild(); }
            Wind(i) => { self.settings.wind = i; for o in &mut self.overlays { o.renderer.wind = WIND[i].1; } }
            Clear => self.snowpack.clear_all(),
            Santa => { self.settings.santa ^= true; self.visit.enabled = self.settings.santa; }
            SendSanta => self.visit.send_now(Some(self.now + 1.0)),
            Hide => { self.settings.hide_from_sharing ^= true; for o in &self.overlays { o.set_hidden_from_capture(self.settings.hide_from_sharing); } }
            Login => settings::set_launch_at_login(!settings::launch_at_login()),
            WarnBusy => self.settings.warn_busy ^= true,
            Quit => return false,
        }
        self.settings.save();
        true
    }
}

fn run(opts: &Options) -> Result<()> {
    // One instance per session: two would draw two snowfalls.
    let _single = unsafe { CreateMutexW(None, true, w!("Local\\SnowdriftSingleInstance"))? };
    if unsafe { GetLastError() } == ERROR_ALREADY_EXISTS { eprintln!("Snowdrift is already running"); return Ok(()); }

    let monitors = desktop::monitors();
    let per_cm = monitors.first().map(desktop::dips_per_cm).unwrap_or(38.0);
    let mut snowpack = Snowpack::new(Vec::new(), opts.lead / opts.fps as f32, opts.snow_rate, per_cm);
    snowpack.debug_log = opts.log;
    snowpack.window_exists = desktop::window_exists;
    let seed = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(1);
    let mut app = App { gpu: None, overlays: Vec::new(), layout: Vec::new(), scale: 1.0, snowpack, settings: Settings::load(), snow_on: true,
                        last_error: String::new(), visit: visit::Visit::new(seed), items: Vec::new(), gifts: Default::default(), now: 0.0 };
    app.visit.enabled = app.settings.santa;
    if let Some(s) = opts.santa { app.visit.send_now(Some(s)); }
    if let Some(s) = opts.santa_every { app.visit.test_interval = Some(s); app.visit.send_now(Some(s)); }
    (app.visit.forced_surprise, app.visit.cycle_surprises, app.visit.auto_open) = (opts.surprise, opts.surprise_cycle, opts.auto_open);
    if opts.log { println!("shell state before our overlays exist: {}", desktop::full_screen().1); }
    app.rebuild();
    if opts.log { println!("shell state with our overlays shown: {}", desktop::full_screen().1); }
    let tray = tray::Tray::new()?;
    let mut tracker = desktop::Tracker::new();
    tracker.log = opts.log;
    let mut cursor = desktop::CursorHider::new();
    if opts.log { desktop::dump_windows(app.scale); }
    if let Some(g) = &app.gpu { println!("{} screen(s) at {:.2}x, device: {}", app.overlays.len(), app.scale, if g.software { "software (WARP)" } else { "graphics card" }); }

    // Frame pacing: a high-resolution waitable timer (no global timer-resolution change); between
    // frames the thread sleeps in MsgWaitForMultipleObjects. Paused: no timer, a 1 s check only.
    let timer = unsafe { CreateWaitableTimerExW(None, None, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS.0)? };
    let start = Instant::now();
    let mut last = start;
    let (mut taskbar, mut full_screen, mut screensaver, mut saver, mut last_check) = (None, false, false, false, -10.0f64);
    let mut load = load::LoadWatch::default();
    let mut scene = Scene::default();
    let mut paused = false;
    loop {
        if paused {
            unsafe { MsgWaitForMultipleObjectsEx(None, 1000, QS_ALLINPUT, MWMO_INPUTAVAILABLE); }
            if !pump() { return Ok(()); }
        } else {
            // Energy saver: 30 fps at most.
            let fps = if saver { opts.fps.min(30) } else { opts.fps };
            unsafe { SetWaitableTimer(timer, &-(10_000_000i64 / fps as i64), 0, None, None, false)?; }
            loop {
                let r = unsafe { MsgWaitForMultipleObjectsEx(Some(&[timer]), INFINITE, QS_ALLINPUT, MWMO_INPUTAVAILABLE) };
                if !pump() { return Ok(()); }
                if r == WAIT_OBJECT_0 { break; }
            }
        }
        let now = Instant::now();
        let t = (now - start).as_secs_f64();
        if let Some(limit) = opts.seconds { if t >= limit { return Ok(()); } }
        if tray::Tray::notice_clicked() { return Ok(()); }                // "click here to quit Snowdrift"
        let dt = (now - last).as_secs_f32().min(0.1);
        last = now;

        if t - last_check >= 1.0 {
            let first = last_check < 0.0;
            last_check = t;
            let (bar, (fs, state)) = (desktop::taskbar(app.scale), desktop::full_screen());
            if opts.log && (first || bar != taskbar || fs != full_screen) { println!("[{t:.2}] taskbar {bar:?}, full screen {fs} (shell state {state})"); }
            (taskbar, full_screen) = (bar, fs);
            screensaver = desktop::screensaver_running(); saver = desktop::energy_saver();
            let layout: Vec<(RECT, f32)> = desktop::monitors().iter().map(|m| (m.rect, m.scale)).collect();
            if layout != app.layout || (app.overlays.is_empty() && !layout.is_empty()) {
                cursor.set(false);
                app.gifts.update(&[], app.scale);
                app.rebuild();
            }
        }
        if tray::Tray::menu_pending() { app.visit.end_cane(); cursor.set(false); }   // the menu's loop stops the frames
        if let Some(pick) = tray.poll(&app.settings, app.snow_on) { if !app.apply(pick) { return Ok(()); } }

        paused = !app.snow_on || app.overlays.is_empty() || screensaver
            || tray::LOCKED.load(Ordering::Relaxed) || tray::DISPLAY_OFF.load(Ordering::Relaxed);
        if paused || !app.settings.warn_busy {
            load.pause();
        } else if let Some(load::Sample { system, own, mb, notify }) = load.poll(t, opts.busy_at, load::read) {
            if opts.log { println!("load: CPU {system:.0}%; Snowdrift {own:.2}% of a core, {mb:.0} MB"); }
            if notify {
                tray.notify("Your PC is working hard", &format!(
                    "CPU {system:.0}% for the last 10 seconds. Snowdrift itself uses about {own:.1}% of one CPU core and {mb:.0} MB. Click here to quit it."));
            }
        }
        if paused {                                                        // no click targets while nothing shows
            app.gifts.update(&[], app.scale);
            app.visit.end_cane();                                          // and the real pointer back
            cursor.set(false);
            continue;
        }

        let Some((mouse, down)) = desktop::mouse(app.scale) else {
            cursor.set(false);
            app.gifts.update(&[], app.scale);
            continue;
        };
        let windows = tracker.poll(t, down, app.scale);
        app.snowpack.frame(t, &FrameInput { windows, taskbar, full_screen_hint: full_screen, mouse, mouse_down: down });
        app.now = t;
        app.visit.mouse_down = down;
        app.visit.frame(t, &mut app.snowpack, WIND[app.settings.wind].1);
        let cane_ready = app.visit.cane_ready(&app.snowpack.screens);
        if !cane_ready { cursor.set(false); }                             // before drawing the fade-out
        if !app.visit.found.is_empty() {                                   // the collection
            for s in app.visit.found.drain(..) {
                let count = &mut app.settings.found[s as usize];
                *count = count.saturating_add(1);
            }
            app.settings.save();
        }
        let blizzard = app.visit.blizzard();
        app.snowpack.growth_boost = 1.0 + 49.0 * blizzard;
        for e in giftwin::events() {
            match e { giftwin::Event::Click(id) => app.visit.open(id), giftwin::Event::Hover(id, on) => app.visit.set_hover(id, on) }
        }
        app.visit.items(&mut app.items);
        let time = (t % 3600.0) as f32;          // wraps hourly: f32 keeps sub-ms precision
        let gpu = app.gpu.as_mut().unwrap();
        if gpu.want_atlas(app.visit.is_active()) { trim_memory(); }      // the visit is over: back to idle memory
        for o in &mut app.overlays { o.renderer.set_blizzard(gpu, blizzard); }
        let mut lost = None;
        let mut visible = gpu.has_atlas();
        for (i, o) in app.overlays.iter().enumerate() {
            build_scene(&app.snowpack, i, &app.items, &mut scene);
            match o.present(gpu, time, dt, &scene) {
                Ok(shown) => visible &= shown,
                Err(e) => { visible = false; lost = Some(e); break; }
            }
        }
        // Never replace the cursor or install invisible click targets on a failed frame.
        cursor.set(visible && cane_ready);
        if visible {
            app.gifts.update(&app.visit.clickable(&app.snowpack), app.scale);
        } else {
            app.gifts.update(&[], app.scale);
        }
        // Device lost (driver update, GPU reset): start over with a new device at the next check.
        if let Some(e) = lost { eprintln!("snowdrift: drawing failed ({e}); restarting graphics"); app.overlays.clear(); app.gpu = None; }
    }
}
