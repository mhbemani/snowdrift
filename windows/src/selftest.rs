//! `snowdrift.exe --selftest`: the same physics checks as the macOS version, scenario for scenario
//! (including window motion recorded on a real Mac). Returns the failures (empty = all good).

use crate::model::*;
use crate::physics::*;
use crate::snowpack::{FrameInput, Snowpack, TrackedWindow};
use crate::visit::{self, GiftState, Visit};

fn surface(key: SurfaceKey, x: f32, y: f32, width: f32, height: f32, drops: bool, max: f32) -> Surface {
    Surface { key, x, y, width, height, depth: 0.5, drops_at_edges: drops, max_height: max, radius: 0.0, vx: 0.0, vy: 0.0 }
}

fn filled(columns: i32, height: f32) -> Pile {
    let mut p = Pile::new(columns, 7);
    p.h.iter_mut().for_each(|v| *v = height);
    p
}

pub fn run() -> Vec<String> {
    let screen = ScreenInfo { frame: Rect { x: 0.0, y: 0.0, w: 1920.0, h: 1080.0 }, landing_rate: 9.0 };
    let mut snowpack = Snowpack::new(vec![screen], 1.0 / 60.0, 1.0, 38.0);
    let mut fail = Vec::new();
    let win = surface(SurfaceKey::Window(999_999), 100.0, 500.0, 200.0, 300.0, true, WINDOW_MAX);
    let ground = surface(SurfaceKey::Ground(99), 0.0, 900.0, 100.0, 0.0, false, GROUND_MAX);

    // 1. Plow through a window's snow (8 deep): nothing lost; a rounded hill, at most
    //    HILL_HEIGHT·max above the snow, with a peak (not a flat top).
    let max_hill = HILL_HEIGHT * WINDOW_MAX;
    let mut p = filled(100, 8.0);
    let before = p.mass();
    let r1 = p.plow(&win, 140.0, 497.0, 200.0, 497.0);
    let spill1 = r1.map(|r| r.0).unwrap_or(0.0);
    if (p.mass() + spill1 - before).abs() > 0.01 { fail.push(format!("plow: mass {before} -> {} + {spill1}", p.mass())); }
    let top = p.h.iter().cloned().fold(0.0, f32::max);
    if top <= 8.5 { fail.push(format!("plow: no hill formed (max {top})")); }
    if top > 8.0 + max_hill + 0.01 { fail.push(format!("plow: hill {} above the snow, limit {max_hill}", top - 8.0)); }
    if p.h.iter().filter(|v| **v > top - 0.01).count() > 3 { fail.push("plow: hill has a flat top".into()); }

    // 2. Local: snow away from the path and the hill is untouched; a pointer coming in from high
    //    above cuts nothing where it was above the snow.
    let hill_end = p.hill().map(|h| h.1).unwrap_or(99) as usize;
    if p.h[0..14].iter().any(|v| *v != 8.0) { fail.push("plow: changed snow behind the circle's path".into()); }
    if hill_end < 99 && p.h[hill_end + 1..].iter().any(|v| *v != 8.0) { fail.push("plow: changed snow beyond the hill".into()); }
    let mut diag = filled(100, 8.0);
    let _ = diag.plow(&win, 110.0, 300.0, 200.0, 497.0);
    if diag.h[0..30].iter().any(|v| *v != 8.0) { fail.push("plow: cut snow where the pointer was above it".into()); }
    // 2b. A pointer that rises out of the snow while still moving sideways leaves the hill behind.
    let mut rise = filled(100, 8.0);
    let mut rx = 130.0;
    for _ in 0..8 { let _ = rise.plow(&win, rx, 497.0, rx + 4.0, 497.0); rx += 4.0; }
    let laid = rise.h.clone();
    let _ = rise.plow(&win, rx, 474.0, rx + 4.0, 470.0);
    if rise.h != laid { fail.push("plow: moved snow the pointer no longer touched".into()); }

    // 3. Keep pushing: the hill never grows past its limit, snow is kept.
    let mut long = filled(100, 8.0);
    let long_before = long.mass();
    let (mut spilled, mut tallest) = (0.0f32, 0.0f32);
    for step in 0..60 {
        let x0 = 110.0 + step as f32 * 2.0;
        spilled += long.plow(&win, x0, 497.0, x0 + 2.0, 497.0).map(|r| r.0).unwrap_or(0.0);
        tallest = tallest.max(long.h.iter().cloned().fold(0.0, f32::max));
    }
    if tallest > 8.0 + max_hill + 0.01 { fail.push(format!("plow: long push grew the hill to {}", tallest - 8.0)); }
    if (long.mass() + spilled - long_before).abs() > 0.05 { fail.push(format!("plow: long push mass {long_before} -> {} + {spilled}", long.mass())); }

    // 3b. Into a window's end: the part past the end spills, nothing is lost.
    let mut q = filled(100, 8.0);
    let q_before = q.mass();
    let spill2 = q.plow(&win, 240.0, 497.0, 299.0, 497.0).map(|r| r.0).unwrap_or(0.0);
    if spill2 <= 0.0 { fail.push("plow: nothing fell off the end".into()); }
    if (q.mass() + spill2 - q_before).abs() > 0.01 { fail.push(format!("plow: end mass {q_before} -> {} + {spill2}", q.mass())); }

    // 3c. Into the screen edge (ground): the hill stops against it, no spike, nothing lost.
    let mut g = filled(50, 20.0);
    let g_before = g.mass();
    let mut g_spill = 0.0;
    for step in 0..40 { let x0 = 20.0 + step as f32 * 2.0; g_spill += g.plow(&ground, x0, 895.0, x0 + 2.0, 895.0).map(|r| r.0).unwrap_or(0.0); }
    if (g.mass() - g_before).abs() > 0.05 || g_spill > 0.0 { fail.push(format!("ground: mass {g_before} -> {}", g.mass())); }
    if g.h.iter().cloned().fold(0.0, f32::max) > 20.0 + HILL_HEIGHT * GROUND_MAX + 0.01 { fail.push("ground: spike at the screen edge".into()); }

    // 4. Slab fed the positions measured from a steady 400 pt/s move up (3–11 per 60 Hz sample):
    //    never lifts. Window stops: a small hop that lands back. Fast downward flick: it breaks.
    let throw_cap = 1700.0;
    let mut slab = Pile::new(10, 3);
    let steps = [-4.0, -10.0, -6.0, -7.0, -3.0, -11.0, -6.0, -7.0, -3.0, -10.0, -7.0, -7.0, -3.0, -10.0, -6.0, -7.0, -3.0, -11.0, -6.0, -7.0];
    let (mut y, mut v, mut max_lift) = (600.0f32, 0.0f32, 0.0f32);
    for _ in 0..3 { for d in steps { y += d; v = v * 0.5 + d * 60.0 * 0.5; max_lift = max_lift.max(slab.step_slab(y, v, 1.0 / 60.0, throw_cap).unwrap_or(999.0)); } }
    if max_lift > 0.0 { fail.push(format!("slab: lifted {max_lift} during a steady upward move")); }
    let (mut hop, mut landed) = (0.0f32, false);
    for i in 0..90 {
        v *= 0.5;
        match slab.step_slab(y, v, 1.0 / 60.0, throw_cap) {
            None => { fail.push("slab: broke on a stop".into()); break; }
            Some(l) => { hop = hop.max(l); if i > 5 && slab.contact { landed = true; break; } }
        }
    }
    if hop < 5.0 || hop > BREAK_LIFT { fail.push(format!("slab: hop after stopping was {hop}")); }
    if !landed { fail.push("slab: didn't land back after the hop".into()); }
    let mut broke = false;
    for _ in 0..30 { y += 20.0; if slab.step_slab(y, 1200.0, 1.0 / 60.0, throw_cap).is_none() { broke = true; break; } }
    if !broke { fail.push("slab: a 1200/s downward flick didn't break it".into()); }

    // 5. Sideways friction: measured jitter doesn't slide; a sudden stop from 500/s slides on.
    let mut side = Pile::new(10, 5);
    let jitter = [315.0, 453.0, 405.0, 419.0, 298.0, 479.0, 428.0, 420.0, 299.0, 445.0, 441.0, 426.0, 305.0, 442.0, 406.0, 411.0, 293.0, 478.0, 421.0, 414.0];
    let mut drift = 0.0;
    for _ in 0..3 { for v in jitter { drift += side.step_sideways(v, 1.0 / 60.0); } }
    if drift.abs() > 0.5 { fail.push(format!("sideways: jitter made the snow slide {drift}")); }
    let mut stop = Pile::new(10, 6);
    for _ in 0..20 { stop.step_sideways(500.0, 1.0 / 60.0); }
    let mut slid = 0.0;
    for _ in 0..80 { slid += stop.step_sideways(0.0, 1.0 / 60.0); }
    if !(20.0..=120.0).contains(&slid) { fail.push(format!("sideways: sudden stop at 500/s slid {slid}")); }

    // 5b. Wobble on measured jitter (same as macOS): a start at ~400/s leans the snow back 1.5–4,
    //     steady jitter sways it < 0.6, a stop sloshes it forward, and it sleeps within 1.5 s.
    let mut wob = Pile::new(10, 7);
    for _ in 0..30 { wob.step_sideways(0.0, 1.0 / 60.0); wob.step_wobble(1.0 / 60.0); }
    let (mut back, mut sway, mut forward, mut settled) = (0.0f32, 0.0f32, 0.0f32, -1i32);
    for k in 0..120 {
        wob.step_sideways(jitter[k % jitter.len()], 1.0 / 60.0); wob.step_wobble(1.0 / 60.0);
        back = back.min(wob.lean);
        if k >= 60 { sway = sway.max(wob.lean.abs()); }
    }
    for k in 0..120 {
        wob.step_sideways(0.0, 1.0 / 60.0);
        forward = forward.max(wob.lean);
        if !wob.step_wobble(1.0 / 60.0) && settled < 0 { settled = k; }
    }
    if back > -1.5 || back < -LEAN_MAX - 0.01 { fail.push(format!("wobble: start leaned {back} (want -1.5..-{LEAN_MAX})")); }
    if sway > 0.6 { fail.push(format!("wobble: jitter swayed the snow {sway}")); }
    if forward < 1.0 { fail.push(format!("wobble: a stop didn't slosh it forward ({forward})")); }
    if !(0..=90).contains(&settled) { fail.push(format!("wobble: still moving ({settled})")); }

    // 6. Slumping and sliding keep the snow; slumping stops by itself, keeps steeper (sticky)
    //    spots, and never leaves a step steeper than the stickiest allows.
    let mut s6 = filled(100, 0.0);
    for i in 40..60 { s6.h[i] = 9.0; }
    let s6_before = s6.mass();
    for _ in 0..200 { s6.slump(&win); }
    s6.slide_offset = 30.0;
    s6.apply_slide();
    if (s6.mass() + s6.edge_loss.0 + s6.edge_loss.1 - s6_before).abs() > 0.01 { fail.push("slump/slide: snow not conserved".into()); }
    let mut rough = Pile::new(120, 11);
    for i in 0..120 { rough.h[i] = ((i * 37) % 11) as f32; }
    let rough_before = rough.mass();
    let mut ticks = 0;
    while rough.awake && ticks < 600 { rough.slump(&ground); ticks += 1; }
    if rough.awake { fail.push("slump: still moving after 30 s".into()); }
    let (mut steepest, mut steep_spots) = (0.0f32, 0);
    for i in 0..rough.h.len() - 1 {
        let step = (rough.h[i] - rough.h[i + 1]).abs();
        steepest = steepest.max(step);
        if step > MAX_SLOPE * 1.05 { steep_spots += 1; }
    }
    if steepest > MAX_SLOPE * COHESION.1 + 0.01 { fail.push(format!("slump: left a {steepest} step")); }
    if steep_spots < 10 { fail.push(format!("slump: smoothed out ({steep_spots} steep spots left)")); }
    if (rough.mass() - rough_before).abs() > 0.05 { fail.push("slump: snow not conserved".into()); }

    // 7. Displays change, and no displays at all: no crash, maps follow.
    let original = snowpack.screens.clone();
    let input = FrameInput { windows: &[], taskbar: None, full_screen_hint: false, mouse: (0.0, 0.0), mouse_down: false };
    if let Some(first) = original.first() {
        let mut second = *first;
        second.frame.x += first.frame.w;
        let mut two = original.clone(); two.push(second);
        snowpack.reset_screens(two);
        snowpack.frame(1.0, &input);
        if snowpack.maps.len() != original.len() + 1 { fail.push("displays: maps not resized".into()); }
        snowpack.reset_screens(original.clone());
        snowpack.frame(2.0, &input);
        if snowpack.maps.len() != original.len() { fail.push("displays: maps not restored".into()); }
        if snowpack.piles.keys().any(|k| matches!(k, SurfaceKey::Ground(i) if *i >= original.len())) { fail.push("displays: ground pile left for a removed screen".into()); }
    }
    snowpack.reset_screens(Vec::new());
    snowpack.frame(3.0, &input);
    snowpack.reset_screens(original);

    // 8. Lumps fade: full at the start, gone at their reach.
    let mut lump = Clump { x: 0.0, y: 0.0, vx: 0.0, vy: 0.0, mass: 1.0, size: 3.0, gk: 1.0, fallen: 0.0, reach: 300.0 };
    if lump.alpha() < 0.999 { fail.push("lump: not fully visible at start".into()); }
    lump.fallen = 300.0;
    if lump.alpha() > 0.001 { fail.push("lump: still visible at its reach".into()); }

    // 9. Settings file: round trip; bad or unknown values fall back to the defaults.
    use crate::settings::Settings;
    let s = Settings { snowfall: 2, wind: 0, hide_from_sharing: false, santa: false, found: [3, 0, 1, 0, 7], encores: 0, warn_busy: false };
    if Settings::parse(&s.to_text()) != s { fail.push("settings: round trip changed them".into()); }
    if Settings::parse("snowfall=9\nwind=-1\njunk\n") != Settings::default() { fail.push("settings: bad values not ignored".into()); }

    // 9b. Upgrading a 1.1 collection keeps retired gifts without unlocking the new surprise.
    let mut old = Settings::parse("snowfall=2\nwind=0\nhide_from_sharing=0\nsanta_visits=0\nfound_wish=3\nfound_encore=2\n");
    let cane = visit::Surprise::Cane as usize;
    if old.gifts_opened() != 5 || old.found[cane] != 0 || !old.warn_busy { fail.push("upgrade: encore lost or counted as a cane".into()); }
    old.found[cane] += 1;
    let saved = Settings::parse(&Settings::parse(&old.to_text()).to_text());
    if saved.gifts_opened() != 6 || saved.found[cane] != 1 || saved.encores != 2 || saved.snowfall != 2 || saved.wind != 0 || saved.hide_from_sharing || saved.santa {
        fail.push(format!("upgrade: changed collection or settings after two saves: {saved:?}"));
    }

    // 10. Santa's ropes: taut (no sag) at or past their length, sagging more as the ends close in.
    if visit::rope_sag(100.0, 100.0) != 0.0 || visit::rope_sag(120.0, 100.0) != 0.0 { fail.push("rope: sags while taut".into()); }
    let (s95, s80) = (visit::rope_sag(95.0, 100.0), visit::rope_sag(80.0, 100.0));
    if !(s95 > 0.0 && s80 > s95) { fail.push(format!("rope: sag {s95} at 95%, {s80} at 80% of its length")); }

    // 11. The reindeer don't gallop in lockstep: over 20 s all four show the same frame < 40% of the time.
    let same = (0..1200).filter(|k| { let t = *k as f32 / 60.0; (1..4).all(|i| visit::gallop_frame(i, t) == visit::gallop_frame(0, t)) }).count();
    if same > 480 { fail.push(format!("gallop: all four reindeer in step {}% of the time", same * 100 / 1200)); }

    // 11b. Reindeer bodies follow their stride: nose up while climbing after the push-off, nose down
    //      coming in to land (tilt is clockwise, so nose up is negative facing right).
    let (mut climbs, mut lands, mut wrong) = (0, 0, 0);
    for k in 0..600 {
        let t = k as f32 / 60.0;
        let (st, angle) = (visit::stride(0, t), visit::pose(0, Some(t)).1);
        if (0.05..=0.2).contains(&st) { climbs += 1; if angle >= 0.0 { wrong += 1; } }
        if (0.55..=0.7).contains(&st) { lands += 1; if angle <= 0.0 { wrong += 1; } }
    }
    if climbs == 0 || lands == 0 || wrong > 0 { fail.push(format!("stride: body tilt wrong in {wrong} of {} samples", climbs + lands)); }

    // 12. A gift dropped over a window lands on it, rides along when the window moves, and falls to the
    //     ground when the window closes.
    fail.extend(gift_rides_window());
    fail.extend(gift_brings_snowman());
    fail.extend(maximized_hides_behind());
    fail.extend(parked_snow());
    fail.extend(window_corners());
    fail.extend(cane_gift());
    fail.extend(busy_notice());
    fail
}

fn gift_rides_window() -> Vec<String> {
    let screen = ScreenInfo { frame: Rect { x: 0.0, y: 0.0, w: 1920.0, h: 1080.0 }, landing_rate: 0.0 };
    let mut sp = Snowpack::new(vec![screen], 0.0, 1.0, 38.0);
    let mut visit = Visit::new(11);
    visit.window_chance = 1.0;                       // aim at the window (normally 40%)
    visit.send_now(Some(0.0));
    let mut win = TrackedWindow { id: 5, frame: Rect { x: 600.0, y: 600.0, w: 700.0, h: 400.0 }, vx: 0.0, vy: 0.0, radius: CORNER_RADIUS };
    let mut t = 0.0;
    let mut step = |sp: &mut Snowpack, visit: &mut Visit, wins: &[TrackedWindow], frames: usize| {
        for _ in 0..frames {
            t += 1.0 / 60.0;
            sp.frame(t, &FrameInput { windows: wins, taskbar: None, full_screen_hint: false, mouse: (-100.0, -100.0), mouse_down: false });
            visit.frame(t, sp, 0.0);
        }
    };
    let landed = |v: &Visit| v.gifts.first().map(|g| (g.state, g.p));
    for _ in 0..30 * 60 {
        step(&mut sp, &mut visit, &[win], 1);
        if matches!(landed(&visit), Some((GiftState::Landed { .. }, _))) { break; }
    }
    let Some((GiftState::Landed { key: SurfaceKey::Window(5), .. }, p0)) = landed(&visit) else {
        return vec![format!("gift: didn't land on the window ({:?})", landed(&visit))];
    };
    let mut fail = Vec::new();
    if visit.clickable(&sp).len() != 1 { fail.push("gift: visible gift has no target".into()); }
    let cover = TrackedWindow { id: 6, frame: Rect { x: 0.0, y: 0.0, w: 1920.0, h: 1032.0 }, radius: 0.0, ..win };
    step(&mut sp, &mut visit, &[cover, win], 1);
    if !visit.clickable(&sp).is_empty() { fail.push("gift: maximized window leaves a hidden click target".into()); }
    win.frame.x += 100.0;
    step(&mut sp, &mut visit, &[win], 30);
    match landed(&visit) {
        Some((GiftState::Landed { .. }, p)) if (p.x - p0.x - 100.0).abs() < 1.0 => {}
        other => fail.push(format!("gift: didn't ride the window 100 to the right ({p0:?} -> {other:?})")),
    }
    step(&mut sp, &mut visit, &[], 5 * 60);
    match landed(&visit) {
        Some((GiftState::Landed { key: SurfaceKey::Ground(0), .. }, p)) if p.y > 1000.0 => {}
        other => fail.push(format!("gift: didn't fall to the ground when the window closed ({other:?})")),
    }
    fail
}

/// A gift on the ground opens itself (`--auto-open`), a snowman stands where it was, gets pushed
/// 3 s later and his balls shatter into snow.
fn gift_brings_snowman() -> Vec<String> {
    let screen = ScreenInfo { frame: Rect { x: 0.0, y: 0.0, w: 1920.0, h: 1080.0 }, landing_rate: 0.0 };
    let mut sp = Snowpack::new(vec![screen], 0.0, 1.0, 38.0);
    let mut visit = Visit::new(5);
    visit.window_chance = 0.0;
    visit.forced_surprise = Some(visit::Surprise::Snowman);
    visit.auto_open = Some(1.0);
    visit.send_now(Some(0.0));
    let (mut items, mut stood, mut burst, mut separated) = (Vec::new(), false, false, false);
    let snowman = |items: &[visit::Item]| items.iter().any(|i| matches!(i, visit::Item::Sprite(s) if s.art == visit::Art::SnowBottom as usize));
    for f in 0..60 * 60 {
        let t = f as f64 / 60.0;
        sp.frame(t, &FrameInput { windows: &[], taskbar: None, full_screen_hint: false, mouse: (-100.0, -100.0), mouse_down: false });
        visit.frame(t, &mut sp, 0.0);
        visit.items(&mut items);
        stood |= snowman(&items);
        separated |= [visit::Art::LooseBottom, visit::Art::LooseMid, visit::Art::SnowHead].iter().all(|art|
            items.iter().any(|i| matches!(i, visit::Item::Sprite(s) if s.art == *art as usize)));
        burst |= stood && !sp.clumps.is_empty();
    }
    let mut fail = Vec::new();
    if visit.found != [visit::Surprise::Snowman] { fail.push(format!("surprise: gift brought {:?}, not one snowman", visit.found)); }
    if !stood { fail.push("surprise: no snowman stood up".into()); }
    if snowman(&items) { fail.push("surprise: the snowman wasn't knocked over".into()); }
    if !separated { fail.push("surprise: the snowman didn't separate into three balls".into()); }
    if !burst { fail.push("surprise: his snowballs didn't shatter into snow".into()); }
    fail
}

/// A maximized window (top at the screen's top) carries no snow but hides the windows behind it:
/// snow must not land on them while it's in front, and does again once it's gone.
fn maximized_hides_behind() -> Vec<String> {
    let screen = ScreenInfo { frame: Rect { x: 0.0, y: 0.0, w: 1920.0, h: 1080.0 }, landing_rate: 0.0 };
    let mut sp = Snowpack::new(vec![screen], 0.0, 1.0, 38.0);
    let max = TrackedWindow { id: 1, frame: Rect { x: 0.0, y: 0.0, w: 1920.0, h: 1032.0 }, vx: 0.0, vy: 0.0, radius: 0.0 };
    let back = TrackedWindow { id: 2, frame: Rect { x: 300.0, y: 500.0, w: 600.0, h: 300.0 }, vx: 0.0, vy: 0.0, radius: CORNER_RADIUS };
    let mut fail = Vec::new();
    for (k, wins) in [vec![max, back], vec![back]].iter().enumerate() {
        for f in 1..=3 { sp.frame(k as f64 + f as f64 / 60.0, &FrameInput { windows: wins, taskbar: None, full_screen_hint: false, mouse: (-100.0, -100.0), mouse_down: false }); }
        let open = !sp.exposed_spans(SurfaceKey::Window(2), 0).is_empty();
        if k == 0 && (open || sp.covers.len() != 1) { fail.push(format!("maximized: window behind still takes snow ({} covers)", sp.covers.len())); }
        if k == 1 && !open { fail.push("maximized: window behind takes no snow after it's gone".into()); }
    }
    fail
}

/// The same window vanishes and returns, first while moving, then after a clear or a close.
fn parked_snow() -> Vec<String> {
    let mut fail = Vec::new();
    let screen = ScreenInfo { frame: Rect { x: 0.0, y: 0.0, w: 1024.0, h: 768.0 }, landing_rate: 0.0 };
    let mut sp = Snowpack::new(vec![screen], 0.0, 1.0, 38.0);
    sp.window_exists = |id| id == 7;
    let key = SurfaceKey::Window(7);
    let win = TrackedWindow { id: 7, frame: Rect { x: 120.0, y: 360.0, w: 400.0, h: 200.0 }, vx: 0.0, vy: 0.0, radius: CORNER_RADIUS };
    let step = |sp: &mut Snowpack, t, windows: &[TrackedWindow]| {
        sp.frame(t, &FrameInput { windows, taskbar: None, full_screen_hint: false, mouse: (0.0, 0.0), mouse_down: false });
    };
    step(&mut sp, 0.01, &[win]);
    let pile = sp.piles.get_mut(&key).unwrap();
    pile.h[30..90].fill(4.0);
    pile.awake = false;
    step(&mut sp, 0.02, &[TrackedWindow { vx: 500.0, ..win }]);
    let before = sp.piles[&key].h.clone();
    step(&mut sp, 0.03, &[]);
    if sp.piles.contains_key(&key) || !sp.clumps.is_empty() { fail.push("park: hidden window stayed visible or shed snow".into()); }
    for (i, vx) in [5000.0, 800.0, 50.0, 0.0].into_iter().enumerate() {
        step(&mut sp, 1.0 + i as f64 / 60.0, &[TrackedWindow { vx, ..win }]);
    }
    let p = &sp.piles[&key];
    if p.h != before || p.lift != 0.0 || p.slide_offset != 0.0 || p.lean != 0.0 || !sp.clumps.is_empty() {
        fail.push("park: restore lost snow or kept stale motion".into());
    }
    let max = TrackedWindow { frame: screen.frame, radius: 0.0, ..win };
    step(&mut sp, 2.0, &[max]);
    step(&mut sp, 3.0, &[win]);
    if sp.piles[&key].h != before { fail.push("park: maximize/restore changed the pile".into()); }
    sp.frame(3.02, &FrameInput { windows: &[TrackedWindow { vx: 2000.0, ..win }], taskbar: None,
        full_screen_hint: false, mouse: (0.0, 0.0), mouse_down: true });
    if sp.piles[&key].lean >= 0.0 { fail.push("park: a real drag was mistaken for a desktop switch".into()); }
    step(&mut sp, 4.0, &[]);
    sp.clear_all();
    step(&mut sp, 5.0, &[win]);
    if sp.piles[&key].mass() > 0.0 { fail.push("park: Clear All Snow missed a hidden pile".into()); }
    sp.piles.get_mut(&key).unwrap().h.fill(3.0);
    step(&mut sp, 6.0, &[]);
    sp.window_exists = |_| false;
    step(&mut sp, 17.0, &[]);
    step(&mut sp, 18.0, &[win]);
    if sp.piles[&key].mass() > 0.0 { fail.push("park: kept a closed window's pile after pruning".into()); }
    sp.piles.get_mut(&key).unwrap().h.fill(3.0);
    step(&mut sp, 18.01, &[]);
    if sp.clumps.is_empty() { fail.push("park: a visible window closed without shedding snow".into()); }
    fail
}

/// Change only the corner. Flakes and gifts must see the same new height without a window move.
fn window_corners() -> Vec<String> {
    let mut fail = Vec::new();
    let screen = ScreenInfo { frame: Rect { x: 0.0, y: 0.0, w: 1024.0, h: 768.0 }, landing_rate: 0.0 };
    let mut sp = Snowpack::new(vec![screen], 0.0, 1.0, 38.0);
    let bar = Rect { x: 0.0, y: 720.0, w: 1024.0, h: 48.0 };
    for (i, radius) in [8.0, 4.0, 0.0].into_iter().enumerate() {
        let win = TrackedWindow { id: 1, frame: Rect { x: 200.0, y: 300.0, w: 400.0, h: 200.0 }, vx: 0.0, vy: 0.0, radius };
        sp.frame(0.01 * (i + 1) as f64, &FrameInput { windows: &[win], taskbar: Some(bar), full_screen_hint: false, mouse: (0.0, 0.0), mouse_down: false });
        let expected = [304.12702, 301.35425, 300.0][i]; // one DIP in from either edge
        for (x, j) in [(201.0, 100), (599.0, 299)] {
            let top = sp.snow_top(SurfaceKey::Window(1), x).unwrap_or_default();
            if (top - expected).abs() > 0.001 || (top - sp.maps[0][j]).abs() > 0.001 {
                fail.push(format!("corner {radius}: gift {top}, flakes {}, expected {expected}", sp.maps[0][j]));
            }
        }
        if sp.snow_top(SurfaceKey::Dock, 1.0) != Some(720.0) { fail.push("corner: taskbar edge rounded".into()); }
    }
    fail
}

/// Open a real gift in the simulation. The cursor handoff must be inside the visible interval.
fn cane_gift() -> Vec<String> {
    // The generated sheet and the visit's art order must agree before replacing the pointer.
    use crate::atlas::{PX_PER_UNIT, RECTS};
    let [_, _, w, h] = RECTS[visit::Art::Cane as usize];
    if RECTS.len() != visit::CAPTION + 1 || w != (36.0 * PX_PER_UNIT).ceil() || h != (98.0 * PX_PER_UNIT).ceil() {
        return vec!["cane: stale sprite sheet or incorrect art order".into()];
    }
    let screen = ScreenInfo { frame: Rect { x: 0.0, y: 0.0, w: 1920.0, h: 1080.0 }, landing_rate: 0.0 };
    let mut sp = Snowpack::new(vec![screen], 0.0, 1.0, 38.0);
    let mut visit = Visit::new(5);
    visit.forced_surprise = Some(visit::Surprise::Cane);
    visit.auto_open = Some(1.0);
    visit.send_now(Some(0.0));
    let (mut first, mut last, mut items) = (None, 0, Vec::new());
    let (mut glitter, mut snow, mut tap, mut ready) = (false, false, false, false);
    for f in 1..=75 * 60 {
        let now = f as f64 / 60.0;
        let age = f - first.unwrap_or(f);
        let mouse = (100.0 + (f % 500) as f32, 300.0);
        sp.frame(now, &FrameInput { windows: &[], taskbar: None, full_screen_hint: false, mouse, mouse_down: visit.mouse_down });
        visit.mouse_down = age == 60;
        visit.frame(now, &mut sp, 0.0);
        visit.items(&mut items);
        let mut opaque = false;
        for item in &items {
            let visit::Item::Sprite(s) = item else { continue };
            if s.art == visit::Art::Cane as usize { first.get_or_insert(f); last = f; opaque = s.alpha >= 1.0; }
            glitter |= (visit::Art::Glitter0 as usize..=visit::Art::Glitter3 as usize).contains(&s.art);
            tap |= s.art == visit::Art::Burst as usize && age >= 60;
        }
        if visit.cane_ready(&sp.screens) != opaque || visit.cane_ready(&[]) { return vec![format!("cane: unsafe pointer handoff at frame {f}")]; }
        ready |= opaque;
        snow |= age < 60 && sp.clumps.iter().any(|c| c.mass > 0.0);
    }
    if visit.found != [visit::Surprise::Cane] || !ready || !glitter || !snow || !tap || !(2699..=2700).contains(&(last - first.unwrap_or(0))) {
        return vec![format!("cane: frames {first:?}..{last}, ready {ready}, glitter {glitter}, snow {snow}, tap {tap}")];
    }
    Vec::new()
}

fn busy_notice() -> Vec<String> {
    use crate::load::{Counters, LoadWatch};
    let mut watch = LoadWatch::default();
    let mut idle = 0;
    let mut notices = Vec::new();
    for t in 0..=1840 {
        if t == 18 { watch.pause(); }
        let sample = watch.poll(t as f64, 85.0, || {
            idle += if t == 10 { 16 } else { 15 }; // 84% breaks the first streak, then exactly 85%
            Some(Counters { idle, total: t * 50, own: t * 100_000, mb: 17.0 })
        });
        if let Some(s) = sample {
            if (s.own - 1.0).abs() > 0.001 || s.mb != 17.0 || (t != 10 && s.system != 85.0) { return vec!["busy: incorrect CPU or memory reading".into()]; }
            if s.notify { notices.push(t); }
        }
    }
    if notices != [28, 1828] { return vec![format!("busy: notices at {notices:?}, expected 28 and 1828")]; }
    Vec::new()
}
