//! Coordinates the snow on every surface: a port of macOS `Snowpack.swift`. It takes window
//! positions, the taskbar and the mouse as *inputs* (no OS calls here), so it runs and is tested
//! without a desktop.

use std::collections::HashMap;
use crate::model::*;
use crate::physics::*;

/// A window from the tracker, front to back.
#[derive(Clone, Copy, Debug)]
pub struct TrackedWindow { pub id: isize, pub frame: Rect, pub vx: f32, pub vy: f32, pub radius: f32 }

/// What the OS reported this frame (global DIPs).
pub struct FrameInput<'a> {
    pub windows: &'a [TrackedWindow],
    pub taskbar: Option<Rect>,          // None: auto-hidden, or not at the bottom
    pub full_screen_hint: bool,         // the shell says an app is in full screen
    pub mouse: (f32, f32),
    pub mouse_down: bool,
}

pub struct Snowpack {
    lead: f32,
    rate_scale: f32,
    pub points_per_cm: f32,
    pub screens: Vec<ScreenInfo>,
    pub surfaces: Vec<Surface>,
    pub piles: HashMap<SurfaceKey, Pile>,
    pub clumps: Vec<Clump>,
    /// An app is in full screen (no Santa visits then).
    pub full_screen: bool,
    /// Windows whose top is at the very top of a screen (maximized): no snow on them, but they hide
    /// whatever is behind them (rect, depth), so snow neither shows nor lands back there.
    pub covers: Vec<(Rect, f32)>,
    /// Per screen, screen-local: [0, MAP_SIZE) landing map, [MAP_SIZE, 2·MAP_SIZE) ground.
    pub maps: Vec<Vec<f32>>,
    owner: Vec<Vec<i32>>,
    map_surfaces: Vec<Surface>,
    last_surfaces: HashMap<SurfaceKey, Surface>,
    /// Snow of windows that left the screen but still exist (another desktop, minimized): kept as it
    /// was and put back when the window returns; dropped once the window is closed.
    parked: HashMap<isize, Pile>,
    last_park_check: f64,
    /// Whether a window still exists anywhere (main.rs sets IsWindow; tests leave "never").
    pub window_exists: fn(isize) -> bool,
    last_frame: f64,
    sim_time: f64,
    maps_dirty: bool,
    last_mouse: Option<(f32, f32)>,
    last_drag: f64,
    rng: Rng,
    next_seed: u32,
    pub debug_log: bool,
    /// The blizzard surprise makes the piles grow faster (1 = normal).
    pub growth_boost: f32,
}

impl Snowpack {
    pub fn new(screens: Vec<ScreenInfo>, lead: f32, rate_scale: f32, points_per_cm: f32) -> Snowpack {
        let mut s = Snowpack {
            lead, rate_scale, points_per_cm, screens: Vec::new(), surfaces: Vec::new(), piles: HashMap::new(),
            clumps: Vec::new(), full_screen: false, covers: Vec::new(), maps: Vec::new(), owner: Vec::new(), map_surfaces: Vec::new(),
            last_surfaces: HashMap::new(), parked: HashMap::new(), last_park_check: 0.0, window_exists: |_| false,
            last_frame: 0.0, sim_time: 0.0, maps_dirty: true, last_mouse: None, last_drag: -1.0,
            rng: Rng::new(0x5eed), next_seed: 1, debug_log: false, growth_boost: 1.0,
        };
        s.reset_screens(screens);
        s
    }

    fn log(&self, msg: impl FnOnce() -> String) { if self.debug_log { println!("{}", msg()); } }

    /// Displays changed. Window snow is kept (global coordinates); ground and taskbar snow start over.
    pub fn reset_screens(&mut self, new: Vec<ScreenInfo>) {
        let rates: Vec<f32> = self.screens.iter().map(|s| s.landing_rate).collect();
        self.screens = new;
        for (i, s) in self.screens.iter_mut().enumerate() { if let Some(r) = rates.get(i) { if s.landing_rate == 0.0 { s.landing_rate = *r; } } }
        self.maps = vec![vec![0.0; 2 * MAP_SIZE]; self.screens.len()];
        self.owner = vec![vec![-1; MAP_SIZE]; self.screens.len()];
        self.piles.retain(|k, _| matches!(k, SurfaceKey::Window(_)));
        self.last_surfaces.retain(|k, _| matches!(k, SurfaceKey::Window(_)));
        self.surfaces.clear(); self.map_surfaces.clear();
        self.maps_dirty = true;
    }

    pub fn clear_all(&mut self) {
        for p in self.piles.values_mut() { p.clear(); }
        self.parked.clear();
        self.clumps.clear();
        self.maps_dirty = true;
    }

    /// Advance to `now` (seconds).
    pub fn frame(&mut self, now: f64, input: &FrameInput) {
        let dt = now - self.last_frame;
        if dt <= 0.004 || self.screens.is_empty() { return; }
        self.last_frame = now;
        if input.mouse_down { self.last_drag = now; }
        let fdt = dt.min(0.05) as f32;
        self.build_surfaces(input);
        self.sync_piles();
        if !self.parked.is_empty() && now - self.last_park_check > 10.0 {       // drop kept snow of closed windows
            self.last_park_check = now;
            let exists = self.window_exists;
            self.parked.retain(|id, _| exists(*id));
        }
        self.move_window_snow(fdt);
        self.plow(input.mouse, fdt);
        self.sim_time += dt.min(0.25);
        while self.sim_time >= TICK {
            self.sim_time -= TICK;
            self.accumulate(TICK as f32);
            self.slump_all();
        }
        if !self.clumps.is_empty() {
            if self.maps_dirty { self.build_maps(); self.maps_dirty = false; }
            self.step_clumps(fdt);
        }
        if self.maps_dirty { self.build_maps(); self.maps_dirty = false; }
    }

    /// Global x stretches on screen `si` where `key`'s top is the first thing falling snow reaches (not
    /// under another window): read off the flakes' landing map, so snow and gifts agree on what's exposed.
    pub fn exposed_spans(&self, key: SurfaceKey, si: usize) -> Vec<(f32, f32)> {
        let Some(screen) = self.screens.get(si) else { return Vec::new() };
        let step = screen.frame.w / MAP_SIZE as f32;
        let mut spans = Vec::new();
        let mut start = None;
        for j in 0..=MAP_SIZE {
            let k = if j < MAP_SIZE { self.owner[si][j] } else { -1 };
            let mine = k >= 0 && (k as usize) < self.map_surfaces.len() && self.map_surfaces[k as usize].key == key;
            if mine && start.is_none() { start = Some(j); }
            if !mine && let Some(a) = start.take() { spans.push((screen.frame.x + a as f32 * step, screen.frame.x + j as f32 * step)); }
        }
        spans
    }

    /// The snow's top (global y) on surface `key` at global x, or None if that surface is gone or
    /// x is off its ends (Santa's gifts sit there).
    pub fn snow_top(&self, key: SurfaceKey, x: f32) -> Option<f32> {
        let s = self.surfaces.iter().find(|s| s.key == key)?;
        let p = self.piles.get(&key)?;
        let lx = x - s.x;
        if p.h.is_empty() || lx < 0.0 || lx >= s.width { return None; }
        let col = ((lx / COL_W) as usize).min(p.h.len() - 1);
        Some(s.y + s.drop_at(lx) - p.lift - p.h[col])
    }

    // MARK: Surfaces

    fn build_surfaces(&mut self, input: &FrameInput) {
        let ahead = self.lead;
        let n = input.windows.len().max(1) as f32;
        // Full screen: a window covering a whole monitor (maximized ones stop above the taskbar).
        self.full_screen = input.full_screen_hint || self.screens.iter().any(|s| input.windows.iter().any(|w| {
            w.frame.x <= s.frame.x + 1.0 && w.frame.max_x() >= s.frame.max_x() - 1.0
                && w.frame.max_y() >= s.frame.max_y() - 1.0 && w.frame.y <= s.frame.y + 1.0
        }));
        let mut next = Vec::with_capacity(input.windows.len() + self.screens.len() + 1);
        let mut covers = Vec::new();
        for (i, w) in input.windows.iter().enumerate() {
            let depth = 0.2 + 0.7 * i as f32 / n;
            let f = Rect { x: w.frame.x + w.vx * ahead, y: w.frame.y + w.vy * ahead, ..w.frame };
            // Skip tops at the very top of a screen (maximized windows).
            let mid = f.x + f.w / 2.0;
            let on = self.screens.iter().find(|s| s.frame.contains(mid, f.y)).or_else(|| {
                // A maximized frame can extend a few pixels above its monitor.
                self.screens.iter().find(|s| mid >= s.frame.x && mid < s.frame.max_x() && f.y < s.frame.y && f.max_y() > s.frame.y)
            });
            match on {
                Some(s) if f.y > s.frame.y + 1.0 => {}
                Some(_) => { covers.push((w.frame, depth)); continue; }
                None => continue,
            }
            next.push(Surface {
                key: SurfaceKey::Window(w.id), x: f.x, y: f.y, width: f.w, height: f.h,
                depth, drops_at_edges: true, max_height: WINDOW_MAX,
                radius: w.radius, vx: w.vx, vy: w.vy,
            });
        }
        if let Some(t) = input.taskbar {
            if !self.full_screen {
                next.push(Surface { key: SurfaceKey::Dock, x: t.x, y: t.y, width: t.w, height: t.h, depth: 0.1,
                                    drops_at_edges: true, max_height: DOCK_MAX, radius: 0.0, vx: 0.0, vy: 0.0 });
            }
        }
        for (i, s) in self.screens.iter().enumerate() {
            next.push(Surface { key: SurfaceKey::Ground(i), x: s.frame.x, y: s.frame.max_y(), width: s.frame.w, height: 0.0,
                                depth: 0.95, drops_at_edges: false, max_height: GROUND_MAX, radius: 0.0, vx: 0.0, vy: 0.0 });
        }
        if next.len() != self.surfaces.len() || next.iter().zip(&self.surfaces).any(|(a, b)| {
            a.key != b.key || a.x != b.x || a.y != b.y || a.width != b.width || a.height != b.height || a.radius != b.radius
        }) {
            self.maps_dirty = true;
        }
        if covers != self.covers { self.maps_dirty = true; }
        self.surfaces = next;
        self.covers = covers;
    }

    fn sync_piles(&mut self) {
        let mut seen = std::collections::HashSet::new();
        let surfaces = self.surfaces.clone();
        for s in &surfaces {
            seen.insert(s.key);
            let cols = (s.width / COL_W) as i32;
            if let Some(p) = self.piles.get_mut(&s.key) {
                let before = p.n();
                let cut = p.resize(cols);
                if let Some(prev) = self.last_surfaces.get(&s.key) {
                    if prev.radius != s.radius { p.awake = true; }
                    if prev.width != s.width || prev.height != s.height { p.reset_motion(); }
                }
                let after = p.n();
                if cut > 0.0 { self.spawn_clumps(cut, s.x + after as f32 * COL_W, (before - after) as f32 * COL_W, s.y, &[]); }
                if before != after { self.maps_dirty = true; }
            } else if let SurfaceKey::Window(id) = s.key && let Some(mut p) = self.parked.remove(&id) {
                p.reset_motion();                                         // back from another desktop: its snow returns
                p.riding = true;
                p.resize(cols);
                self.log(|| format!("{:?} is back: {} DIP² of snow put back", s.key, p.mass() as i32));
                self.piles.insert(s.key, p);
                self.maps_dirty = true;
            } else {
                self.next_seed = self.next_seed.wrapping_mul(747796405).wrapping_add(2891336453);
                self.piles.insert(s.key, Pile::new(cols, self.next_seed));
            }
            self.last_surfaces.insert(s.key, *s);
        }
        // A window left the screen. Still there (another desktop, minimized): its snow is kept for its
        // return. Closed: its snow falls.
        let gone: Vec<SurfaceKey> = self.piles.keys().filter(|k| !seen.contains(k) && matches!(k, SurfaceKey::Window(_))).copied().collect();
        for key in gone {
            let SurfaceKey::Window(id) = key else { continue };
            if (self.window_exists)(id) {
                if let Some(p) = self.piles.remove(&key) {
                    self.log(|| format!("{key:?} left the screen but still exists: {} DIP² of snow kept", p.mass() as i32));
                    self.parked.insert(id, p);
                }
                self.last_surfaces.remove(&key);
            } else if let (Some(p), Some(s)) = (self.piles.remove(&key), self.last_surfaces.remove(&key)) {
                self.log(|| format!("{:?} closed: {} DIP² of snow falls", key, p.mass() as i32));
                self.spawn_clumps(p.mass(), s.x, p.n() as f32 * COL_W, s.y - p.lift, &p.h);
            }
            self.maps_dirty = true;
        }
    }

    // MARK: Window motion

    fn move_window_snow(&mut self, dt: f32) {
        let max_throw = (2.0 * SLAB_GRAVITY * MAX_THROW_CM * self.points_per_cm).sqrt();
        let hands_off = self.last_frame - self.last_drag > 0.3; // allow for the tracker trailing a drag
        let surfaces = self.surfaces.clone();
        for s in &surfaces {
            if !matches!(s.key, SurfaceKey::Window(_)) { continue; }
            let Some(p) = self.piles.get_mut(&s.key) else { continue };
            let was_lifted = p.lift > 0.0;
            // Desktop switches can move a frame thousands of DIPs/s. Ride the whole transition,
            // including its slow end, without inheriting a throw or slide from it.
            let speed2 = s.vx * s.vx + s.vy * s.vy;
            p.riding = hands_off && (speed2 > 1500.0 * 1500.0 || (p.riding && speed2 > 1.0));
            if p.riding {
                if was_lifted { self.maps_dirty = true; }
                p.reset_motion();
                continue;
            }
            let broke = p.step_slab(s.y, s.vy, dt, max_throw).is_none();
            let lifted = p.lift > 0.0;
            if p.contact { p.slide_offset += p.step_sideways(s.vx, dt); }
            p.step_wobble(dt);
            let slid = p.apply_slide();
            if was_lifted || lifted || slid { self.maps_dirty = true; }
            if broke {
                self.log(|| format!("{:?} slab broke", s.key));
                self.break_apart(s);
            } else if slid {
                self.spill_edges(s, true);
            }
        }
    }

    fn break_apart(&mut self, s: &Surface) {
        let Some(p) = self.piles.get_mut(&s.key) else { return };
        let room = (MAX_THROW_CM * self.points_per_cm - p.lift).max(0.0);
        let min_vy = -(2.0 * GRAVITY * room).sqrt();
        let (vx, vy) = (p.us, p.slab_v);
        let budget = MAX_CLUMPS.saturating_sub(self.clumps.len()).max(1);
        let group = ((p.h.len() as f32 / budget as f32).ceil() as usize).max(3);
        let chunks = p.break_into_chunks(s, group);
        for (x, y, mass) in chunks {
            let (jx, jy, gk) = (self.rng.range(-30.0, 30.0), self.rng.range(-25.0, 5.0), self.rng.range(0.75, 1.25));
            self.add_clump(x, y, vx + jx, (vy + jy).max(min_vy), mass, gk);
        }
        self.maps_dirty = true;
    }

    /// Snow gathered past a pile's ends becomes a falling lump once there's enough of it. Snow
    /// pushed off by a slide keeps the snow's sideways speed; snow that slumped off has none.
    fn spill_edges(&mut self, s: &Surface, slid: bool) {
        let Some(p) = self.piles.get_mut(&s.key) else { return };
        let (left, right, lift) = (p.edge_loss.0, p.edge_loss.1, p.lift);
        let vx = if slid { p.us } else { 0.0 };
        if left > CLUMP_MASS { p.edge_loss.0 = 0.0; }
        if right > CLUMP_MASS { p.edge_loss.1 = 0.0; }
        if left > CLUMP_MASS { self.add_clump(s.x - 2.0, s.y - lift - 3.0, vx.min(0.0), 0.0, left, 1.0); }
        if right > CLUMP_MASS { self.add_clump(s.x + s.width + 2.0, s.y - lift - 3.0, vx.max(0.0), 0.0, right, 1.0); }
    }

    // MARK: Gift surprises

    /// A burst of snow from (x, y): lumps that fly out (scaled by `speed`) and land as a little drift.
    pub fn burst(&mut self, x: f32, y: f32, mass: f32, speed: f32) {
        let n = 14;
        for _ in 0..n {
            let (dx, vx, vy, gk) = (self.rng.range(-6.0, 6.0), self.rng.range(-90.0, 90.0) * speed,
                                    self.rng.range(-260.0, -140.0) * speed, self.rng.range(0.8, 1.2));
            self.add_clump(x + dx, y, vx, vy, mass / n as f32, gk);
        }
    }

    /// One lump of snow (the candy cane's sprinkle): falls, lands and piles up like any lump.
    pub fn sprinkle(&mut self, x: f32, y: f32, vx: f32, vy: f32, mass: f32) {
        let gk = self.rng.range(0.8, 1.2);
        self.add_clump(x, y, vx, vy, mass, gk);
    }

    /// The pointer where the mouse plow last saw it (global DIPs), for the snowman's push.
    pub fn pointer(&self) -> Option<(f32, f32)> { self.last_mouse }

    // MARK: Mouse plow

    fn plow(&mut self, m: (f32, f32), dt: f32) {
        let prev = self.last_mouse.replace(m);
        let Some(prev) = prev else { return };
        if (m.0 - prev.0).abs() <= 0.01 { return; }
        let r = PLOW_RADIUS;
        // Front to back: the taskbar, then windows, then the ground. A window or the taskbar under
        // the cursor hides any snow behind it.
        let mut order: Vec<Surface> = self.surfaces.iter().filter(|s| s.key == SurfaceKey::Dock).copied().collect();
        order.extend(self.surfaces.iter().filter(|s| s.key != SurfaceKey::Dock).copied());
        for s in order {
            if s.contains(m.0, m.1) { return; }
            if self.covers.iter().any(|(r, d)| *d < s.depth && r.contains(m.0, m.1)) { return; }
            if m.0 + r < s.x || m.0 - r >= s.x + s.width { continue; }
            let Some(p) = self.piles.get_mut(&s.key) else { continue };
            if m.1 - r > s.y - p.lift { continue; }
            let Some((spill, right_end)) = p.plow(&s, prev.0, prev.1, m.0, m.1) else { continue };
            let lift = p.lift;
            self.maps_dirty = true;
            // A fast push throws powder up ahead of the pointer (a slow one just piles it). Drawing
            // only: the puffs carry no snow, so the push still keeps every bit of it.
            let (speed, dir) = ((m.0 - prev.0).abs() / dt.max(0.001), if m.0 > prev.0 { 1.0 } else { -1.0 });
            if speed > 120.0 && let Some(top) = self.snow_top(s.key, m.0 + dir * r * 0.8) {
                for _ in 0..((speed / 250.0) as usize + 1).min(3) {
                    let (jx, jvx, jvy, gk) = (self.rng.range(-3.0, 3.0), self.rng.range(-40.0, 40.0), self.rng.range(60.0, 140.0), self.rng.range(0.8, 1.2));
                    self.add_clump(m.0 + dir * r * 0.8 + jx, top - 2.0, dir * speed * 0.35 + jvx, -jvy - speed * 0.15, 0.0, gk);
                }
            }
            if spill > 0.0 {
                let vx = ((m.0 - prev.0) / dt.max(0.001) * 0.6).clamp(-300.0, 300.0);
                let lumps = ((spill / (2.0 * CLUMP_MASS)) as usize).clamp(1, 6);
                for _ in 0..lumps {
                    let (jx, vy, gk) = (self.rng.range(-30.0, 30.0), self.rng.range(-40.0, -10.0), self.rng.range(0.75, 1.25));
                    let x = if right_end { s.x + s.width + 2.0 } else { s.x - 2.0 };
                    self.add_clump(x, s.y - lift - 3.0, vx + jx, vy, spill / lumps as f32, gk);
                }
            }
            return;
        }
    }

    // MARK: Growth and slumping (20 Hz)

    fn accumulate(&mut self, dt: f32) {
        for si in 0..self.screens.len() {
            let s = self.screens[si];
            if s.landing_rate <= 0.0 { continue; }
            let volume = (10.0 / FILL_TIME) * s.frame.w / s.landing_rate;
            let expected = s.landing_rate * dt * self.rate_scale * self.growth_boost;
            let mut count = expected as usize;
            if self.rng.next() < expected - count as f32 { count += 1; }
            for _ in 0..count {
                let j = ((self.rng.next() * MAP_SIZE as f32) as usize).min(MAP_SIZE - 1);
                let k = self.owner[si][j];
                if k < 0 || k as usize >= self.map_surfaces.len() { continue; }
                let surf = self.map_surfaces[k as usize];
                let x = s.frame.x + (j as f32 + self.rng.next()) * s.frame.w / MAP_SIZE as f32;
                let Some(pile) = self.piles.get_mut(&surf.key) else { continue };
                if pile.mean() >= FULL_AT * surf.max_height { continue; }
                pile.deposit(((x - surf.x) / COL_W) as i32, volume);
                self.maps_dirty = true;
            }
        }
    }

    fn slump_all(&mut self) {
        let surfaces = self.surfaces.clone();
        for s in &surfaces {
            let Some(p) = self.piles.get_mut(&s.key) else { continue };
            if !p.awake { continue; }
            if p.slump(s) { self.maps_dirty = true; }
            if s.drops_at_edges { self.spill_edges(s, false); }
        }
    }

    // MARK: Lumps

    /// Snow left without a surface falls as lumps. Each starts inside the snow it came from (given
    /// the pile's column heights) with its share of the mass, a little push and its own drag, so
    /// they crumble down instead of falling as one straight row.
    fn spawn_clumps(&mut self, mass: f32, x0: f32, width: f32, y: f32, heights: &[f32]) {
        if mass <= 1.0 { return; }
        let n = ((mass / CLUMP_MASS) as usize).clamp(1, 24);
        let total: f32 = heights.iter().sum();
        for i in 0..n {
            let cols = &heights[i * heights.len() / n..(i + 1) * heights.len() / n];
            let (share, top) = if total > 0.0 { (cols.iter().sum::<f32>() / total, cols.iter().copied().fold(0.0, f32::max)) } else { (1.0 / n as f32, 0.0) };
            if mass * share < 0.5 { continue; }
            let x = x0 + (i as f32 + self.rng.next()) * width / n as f32;
            let (y, vx, vy, gk) = (y - 3.0 - top * self.rng.range(0.2, 1.0), self.rng.range(-15.0, 15.0), self.rng.range(-30.0, 5.0), self.rng.range(0.8, 1.25));
            self.add_clump(x, y, vx, vy, mass * share, gk);
        }
    }

    fn add_clump(&mut self, x: f32, y: f32, vx: f32, vy: f32, mass: f32, gk: f32) {
        if self.clumps.len() >= MAX_CLUMPS || !x.is_finite() || !y.is_finite() { return; }
        let reach = self.rng.range(LUMP_REACH_CM.0, LUMP_REACH_CM.1) * self.points_per_cm;
        self.clumps.push(Clump { x, y, vx, vy, mass, size: if mass == 0.0 { 1.6 } else { (mass.sqrt() * 0.9).clamp(2.5, 8.0) }, gk, fallen: 0.0, reach });   // mass 0: powder
    }

    fn step_clumps(&mut self, dt: f32) {
        let mut i = 0;
        while i < self.clumps.len() {
            let mut c = self.clumps[i];
            c.vy = (c.vy + GRAVITY * c.gk * dt).min(MAX_FALL);
            c.vx *= 1.0 - (1.5 * dt).min(1.0);
            c.x += c.vx * dt;
            c.y += c.vy * dt;
            if c.vy > 0.0 { c.fallen += c.vy * dt; }
            self.clumps[i] = c;
            let mut done = true;
            if c.fallen < c.reach {
                if let Some(si) = self.screens.iter().position(|s| s.frame.x <= c.x && c.x < s.frame.max_x()) {
                    let s = self.screens[si];
                    let j = (((c.x - s.frame.x) / s.frame.w * MAP_SIZE as f32) as usize).min(MAP_SIZE - 1);
                    let land_y = self.maps[si][j] + s.frame.y;
                    if c.vy > 0.0 && c.y >= land_y && c.y - land_y < (c.vy * dt * 2.0).max(20.0) {
                        let k = self.owner[si][j];
                        if k >= 0 && (k as usize) < self.map_surfaces.len() {
                            let surf = self.map_surfaces[k as usize];
                            if let Some(p) = self.piles.get_mut(&surf.key) {
                                p.deposit(((c.x - surf.x) / COL_W) as i32, c.mass * c.alpha());
                                self.maps_dirty = true;
                            }
                        }
                    } else if c.y < s.frame.max_y() + 20.0 {
                        done = false;
                    }
                }
            }
            if done { self.clumps.swap_remove(i); } else { i += 1; }
        }
    }

    // MARK: Landing maps

    fn build_maps(&mut self) {
        self.map_surfaces = self.surfaces.clone();
        for (si, s) in self.screens.iter().enumerate() {
            let step = s.frame.w / MAP_SIZE as f32;
            let (left, top) = (s.frame.x, s.frame.y);
            for j in 0..MAP_SIZE { self.maps[si][j] = f32::INFINITY; self.owner[si][j] = -1; }
            for (k, surf) in self.surfaces.iter().enumerate() {
                if let SurfaceKey::Ground(g) = surf.key { if g != si { continue; } }
                let Some(p) = self.piles.get(&surf.key) else { continue };
                let j0 = ((surf.x - left) / step - 0.5).ceil().max(0.0) as usize;
                let j1f = ((surf.x + surf.width - left) / step - 0.5).floor();
                if j1f < 0.0 { continue; }
                let j1 = (j1f as usize).min(MAP_SIZE - 1);
                if j0 > j1 { continue; }
                let is_ground = matches!(surf.key, SurfaceKey::Ground(_));
                for j in j0..=j1 {
                    let x = left + (j as f32 + 0.5) * step;
                    let col = (((x - surf.x) / COL_W) as i32).clamp(0, p.n() - 1);
                    let y = surf.y + surf.drop_at(x - surf.x) - p.lift - p.h[col as usize] - top;
                    // Behind a maximized window: snow falls in front of it, past this top.
                    if self.covers.iter().any(|(r, d)| *d < surf.depth && x >= r.x && x < r.max_x() && y + top >= r.y && y + top < r.max_y()) { continue; }
                    if y < self.maps[si][j] { self.maps[si][j] = y; self.owner[si][j] = k as i32; }
                    if is_ground { self.maps[si][MAP_SIZE + j] = y; }
                }
            }
        }
    }
}
