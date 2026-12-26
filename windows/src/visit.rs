//! Santa's visit: a port of macOS `Visit.swift` (same model, same numbers). When it happens, the
//! flying team, the gift's parachute ride, landing, riding a window and the attract animation.
//! Pure: global DIPs, y down; main.rs turns `items` into sprites.
//!
//! Cost: nothing between visits but one time comparison per frame; during one, a few dozen float
//! operations per frame for ~10 sprites and 4 ropes.

use std::ops::{Add, Mul, Sub};
use crate::model::*;
use crate::physics::{GRAVITY, MAX_FALL};
use crate::snowpack::Snowpack;

/// Atlas order (atlas.rs RECTS).
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Art {
    Sleigh, Deer0, Deer1, Deer2, Parachute, Sparkle,
    SnowBottom, SnowHead, Splat0, Splat1, Smear, Snowball, Star, Streak,
    Cane, Burst, Glitter0, Glitter1, Glitter2, Glitter3,
    LooseBottom, LooseMid, Buttons, Scarf, Hat,
    Eyes, EyesRound, Carrot, CarrotStub, CarrotUp, CarrotDown, HatRed, HatTop, ScarfPine, ScarfGold,
    TwigFork, TwigCrook, TwigSprig, TwigBud, TwigSweep, Gift,
}
/// Wrappings per shape: ruby, frost, candy cane, starry night, kraft, pine (make.py).
pub const WRAPPINGS: usize = 6;
/// A gift's atlas index: after the fixed art, shape × wrapping.
pub fn gift_art(shape: usize, wrap: usize) -> usize { Art::Gift as usize + shape * WRAPPINGS + wrap }
/// "Make a wish": after the gifts (make-atlas.swift draws it).
pub const CAPTION: usize = Art::Gift as usize + 4 * WRAPPINGS;

#[derive(Clone, Copy, PartialEq, Debug, Default)]
pub struct V2 { pub x: f32, pub y: f32 }
const fn v(x: f32, y: f32) -> V2 { V2 { x, y } }
impl Add for V2 { type Output = V2; fn add(self, o: V2) -> V2 { v(self.x + o.x, self.y + o.y) } }
impl Sub for V2 { type Output = V2; fn sub(self, o: V2) -> V2 { v(self.x - o.x, self.y - o.y) } }
impl Mul<f32> for V2 { type Output = V2; fn mul(self, k: f32) -> V2 { v(self.x * k, self.y * k) } }
impl V2 { fn len(self) -> f32 { self.x.hypot(self.y) } }

#[derive(Clone, Copy, Debug)]
pub struct Sprite {
    pub art: usize,                      // atlas index
    pub x: f32, pub y: f32,              // centre, global DIPs
    pub w: f32, pub h: f32,              // negative w = mirrored (flying left)
    pub angle: f32,                      // radians, clockwise (y down)
    pub alpha: f32,
    pub shade: f32,                      // < 1 darkens (the far reindeer of a pair)
    pub depth: f32,                      // drawn with depth test; 0 = in front of everything
}
fn sprite(art: usize, c: V2, w: f32, h: f32) -> Sprite { Sprite { art, x: c.x, y: c.y, w, h, angle: 0.0, alpha: 1.0, shade: 1.0, depth: 0.0 } }

/// A rope as a quadratic curve a → b, bent toward c.
#[derive(Clone, Copy, Debug)]
pub struct Rope { pub a: V2, pub c: V2, pub b: V2, pub far: bool }
pub enum Item {
    Sprite(Sprite), Rope(Rope),
    Shade { alpha: f32, rect: Rect },                // the wishing star's darkened sky (global rect)
    Caption { alpha: f32, x: f32, y: f32, size: f32 },  // "Make a wish", centred
}

/// What opening a gift brings, rolled by weight (`--surprise-cycle`: in turn; `--surprise NAME`:
/// always that one, for tests).
#[derive(Clone, Copy, PartialEq, Eq, Debug, Hash)]
pub enum Surprise { Snowman, Blizzard, Snowball, Wish, Cane }
pub const SURPRISES: [Surprise; 5] = [Surprise::Snowman, Surprise::Blizzard, Surprise::Snowball, Surprise::Wish, Surprise::Cane];
const SURPRISE_WEIGHTS: [f32; 5] = [30.0, 25.0, 25.0, 12.0, 8.0];
impl Surprise {
    pub fn key(self) -> &'static str { ["snowman", "blizzard", "snowball", "wish", "cane"][self as usize] }
    pub fn name(self) -> &'static str { ["Round snowman", "Blizzard", "Snowball fight", "Wishing star", "Magical candy cane"][self as usize] }
    pub fn parse(s: &str) -> Option<Surprise> { SURPRISES.iter().copied().find(|x| x.key() == s) }
}

// MARK: Tunables

const UNIT: f32 = 0.4;                              // DIPs per SVG unit for the team
const GIFT_UNIT: f32 = 0.5;                         // and for the gift, its parachute and glints
const K: f32 = UNIT / 0.6;                          // the approved team layout was drawn at 0.6
const CLEARANCE: f32 = 160.0;                       // a target window's top is at least this far below the team
const CARRY: f32 = 0.45;                            // share of the sleigh's speed a gift leaves with
const CARRY_DECAY: f32 = 1.5;                       // how fast that dies out (per second)
const WIND_PUSH: f32 = 0.4;                         // share of the wind a parachute drifts with
const SPEED: f32 = 230.0;                           // team, DIP/s
const FIRST_VISIT: (f32, f32) = (8.0, 20.0);        // minutes after start
const BETWEEN: (f32, f32) = (20.0, 45.0);           // minutes between visits
const GIFT_LIFE: f64 = 600.0;                       // s on a window before it fades away
const FLOAT_SPEED: f32 = 55.0;                      // DIP/s under the parachute
const MAX_GIFTS: usize = 3;

// Team layout in team space (DIPs; x forward from the sleigh's back, y down), from the approved
// design: the sleigh, then two pairs of reindeer, far ones a little ahead and higher.
const SLEIGH_TL: V2 = v(0.0, 8.0 * K);
const SLEIGH_SIZE: V2 = v(184.0 * UNIT, 124.0 * GIFT_UNIT);
const DEER_SIZE: V2 = v(130.0 * UNIT, 110.0 * UNIT);
struct Deer { tl: V2, far: bool, phase: f32, rate: f32, offset: f32 }
const DEER: [Deer; 4] = [
    Deer { tl: v(151.3 * K, 2.7 * K), far: true, phase: 1.3, rate: 2.2, offset: 0.55 },
    Deer { tl: v(212.7 * K, -1.3 * K), far: true, phase: 0.4, rate: 2.15, offset: 0.3 },
    Deer { tl: v(135.3 * K, 10.7 * K), far: false, phase: 0.9, rate: 2.05, offset: 0.1 },
    Deer { tl: v(196.7 * K, 6.7 * K), far: false, phase: 0.0, rate: 1.95, offset: 0.8 },
];
const MITTEN: V2 = v(137.0 * UNIT, 8.0 * K + 66.0 * UNIT);        // reins leave Santa's hand here
const RING: V2 = v(45.0 * UNIT, 49.0 * UNIT);                 // each reindeer's harness ring
const SACK: V2 = v(45.0 * UNIT, 8.0 * K + 40.0 * UNIT);           // where the gift leaves the sleigh
const ROPES: [(i32, i32); 4] = [(-1, 0), (0, 1), (-1, 2), (2, 3)];   // -1 = the mitten
const SWELL: f32 = 2.0 * std::f32::consts::PI / 2.4;          // the slow wave through the team
const SWELL_AMP: f32 = 4.0 * K;
const SLEIGH_PHASE: f32 = 1.8;
// Strides: a reindeer rises nose-up after the push-off and comes down nose-first; the sleigh rocks
// with the pull of the near rear reindeer, a moment later.
const BODY_PITCH: f32 = 0.12;                                 // radians, ±7°
const BODY_BOB: f32 = 2.5 * K;
const SLEIGH_TILT: f32 = 0.04;                                // ±2.3°
const SLEIGH_BOB: f32 = 1.2 * K;
const PULL_DELAY: f32 = 0.3;                                  // of a stride
const GALLOP: [usize; 4] = [0, 1, 2, 1];                      // frames, 4 per stride
// Gift shapes, the image's size in SVG units: classic, big square, 2:1, 3:1 (make.py). Each has its bow
// knot 13 units from the top and the box's bottom 4 units above the image's bottom.
const GIFT_SHAPES: [V2; 4] = [v(48.0, 50.0), v(60.0, 67.0), v(72.0, 55.0), v(94.0, 53.0)];
fn gift_size(shape: usize) -> V2 { GIFT_SHAPES[shape] * GIFT_UNIT }
fn knot_above_bottom(shape: usize) -> f32 { (GIFT_SHAPES[shape].y - 17.0) * GIFT_UNIT }
fn centre_above_bottom(shape: usize) -> f32 { (GIFT_SHAPES[shape].y / 2.0 - 4.0) * GIFT_UNIT }
/// Wider gifts get a bigger parachute.
fn chute_size(shape: usize) -> V2 { v(72.0, 66.0) * (GIFT_UNIT * (GIFT_SHAPES[shape].x / 72.0).max(1.0)) }
fn canopy_above_knot(shape: usize) -> f32 { chute_size(shape).y * 58.0 / 66.0 }

// MARK: State

struct Flight {
    t0: f64, screen: usize, y0: f32, x0: f32, dir: f32,
    drop_x: f32,                         // where the gift should land
    release: f32,                        // where the sack lets go: earlier by the gift's drift
    target: Option<SurfaceKey>,          // the window that gets the gift; None = the bottom
    dropped: bool, sag: [V2; 4],
}

#[derive(Clone, Copy, PartialEq)]
enum Ball { Bottom, Middle, Head }
#[derive(Clone, Copy, PartialEq)]
enum Pose { Rest, Wave, WindUp, FollowThrough, Loose }

fn pick_art(rng: &mut Rng, choices: &[Art]) -> Art {
    choices[(rng.next() * choices.len() as f32) as usize]
}

#[derive(Clone, Copy)]
struct Twig { art: Art, length: f32, angle: f32 }

impl Twig {
    fn roll(rng: &mut Rng) -> Self {
        let art = pick_art(rng, &[Art::TwigFork, Art::TwigCrook, Art::TwigSprig, Art::TwigBud, Art::TwigSweep]);
        Self { art, length: rng.range(0.82, 1.12), angle: rng.range(-0.86, 0.26) }
    }
}

/// Roll once, including for the thrower. Body and head have their own DIPs per SVG unit.
#[derive(Clone, Copy)]
struct SnowLook {
    body: f32, head: f32, turn: f32, tilt: f32, eye_y: f32, spacing: f32,
    eyes: Art, nose: Art, scarf: Option<Art>, hat: Option<Art>, buttons: bool,
    back: Twig, front: Twig,
}

impl SnowLook {
    fn roll(rng: &mut Rng) -> Self {
        let body = SNOW_UNIT * rng.range(0.82, 1.15);
        Self {
            body, head: body * rng.range(0.86, 1.12), turn: rng.range(-1.0, 1.0), tilt: rng.range(-0.12, 0.12),
            eye_y: rng.range(-3.0, 1.0), spacing: rng.range(0.85, 1.13),
            eyes: pick_art(rng, &[Art::Eyes, Art::EyesRound]),
            nose: pick_art(rng, &[Art::Carrot, Art::CarrotStub, Art::CarrotUp, Art::CarrotDown]),
            scarf: (rng.next() < 0.20).then(|| pick_art(rng, &[Art::Scarf, Art::ScarfPine, Art::ScarfGold])),
            hat: (rng.next() < 0.12).then(|| pick_art(rng, &[Art::Hat, Art::HatRed, Art::HatTop])),
            buttons: rng.next() < 0.25, back: Twig::roll(rng), front: Twig::roll(rng),
        }
    }

    fn side(&self) -> f32 { if self.turn < 0.0 { -1.0 } else { 1.0 } }
    fn head_up(&self) -> f32 { 42.0 * self.body + 25.0 * self.head }

    // The throwing twig pivots at the shoulder. Release from the same spot as the held ball.
    const SHOULDER: V2 = v(25.0, 8.0);   // relative to the middle ball
    const WIND_UP_ANGLE: f32 = -1.15;
    const BALL_SIZE: f32 = 19.0;
    fn grip(&self) -> V2 { Self::SHOULDER + rotate(v(25.0 * self.front.length + 5.0, 0.0), Self::WIND_UP_ANGLE) }
    fn hand(&self) -> V2 {
        let grip = self.grip();
        v(grip.x * self.side(), grip.y - 36.0) * self.body
    }

    fn hit(&self, local: V2) -> bool {
        let belly = (local + v(0.0, 23.0 * self.body)).len() < 36.0 * self.body;
        let face = (local - v(2.0 * self.side() * self.head, -self.head_up())).len() < 29.0 * self.head;
        local.y <= 4.0 * self.body && (belly || face)
    }

    fn part(&self, ball: Ball, p: V2, pose: Pose, squash: f32, angle: f32, alpha: f32, depth: f32, out: &mut Vec<Item>) {
        let side = self.side();
        let scale = (if ball == Ball::Head { self.head } else { self.body }) * squash;
        let rotation = if ball == Ball::Head { angle + self.tilt } else { angle };
        let zero = V2::default();
        let mut layer = |a: Art, size: V2, offset: V2, turn_by: f32| {
            let c = if offset == zero { p } else { p + rotate(v(offset.x * side, offset.y) * scale, rotation) };
            out.push(Item::Sprite(Sprite { angle: rotation + side * turn_by, alpha, depth,
                ..sprite(a as usize, c, size.x * scale * side, size.y * scale) }));
        };
        match ball {
            Ball::Bottom => {
                if pose == Pose::Loose { layer(Art::LooseBottom, v(46.0, 46.0), zero, 0.0); }
                else { layer(Art::SnowBottom, v(76.0, 68.0), zero, 0.0); }
            }
            Ball::Middle => {
                let loose = pose == Pose::Loose;
                if loose { layer(Art::LooseMid, v(48.0, 48.0), zero, 0.0); }
                let lift = match pose {
                    Pose::Wave => -1.15 + 0.15 * self.front.angle,
                    Pose::WindUp => Self::WIND_UP_ANGLE,
                    Pose::FollowThrough => 0.42,
                    _ => self.front.angle,
                };
                // Move the roots inwards on the smaller, detached ball. Both twigs spin with it.
                layer(self.back.art, v(-64.0 * self.back.length, 24.0), v(if loose { -18.0 } else { -24.0 }, 9.0), -self.back.angle);
                layer(self.front.art, v(64.0 * self.front.length, 24.0), if loose { v(18.0, 8.0) } else { Self::SHOULDER }, lift);
                if pose == Pose::WindUp { layer(Art::Snowball, v(Self::BALL_SIZE, Self::BALL_SIZE), self.grip(), 0.0); }
                if self.buttons { layer(Art::Buttons, v(104.0, 80.0), zero, 0.0); }
                if let Some(scarf) = self.scarf { layer(scarf, v(104.0, 80.0), zero, 0.0); }
            }
            Ball::Head => {
                layer(Art::SnowHead, v(60.0, 88.0), zero, 0.0);
                let yaw = self.turn.abs();
                let length = 0.48 + 0.52 * yaw;
                layer(self.eyes, v(28.0 * self.spacing, 14.0), v(2.0 + 7.5 * yaw, self.eye_y), 0.0);
                layer(self.nose, v(32.0 * length, 20.0), v(2.0 + 2.0 * yaw + 12.0 * length, self.eye_y + 8.8), 0.0);
                if let Some(hat) = self.hat { layer(hat, v(60.0, 88.0), zero, 0.0); }
            }
        }
    }

    fn draw(&self, base: V2, pose: Pose, squash: f32, alpha: f32, depth: f32, out: &mut Vec<Item>) {
        for (ball, up) in [(Ball::Bottom, 30.0 * self.body), (Ball::Middle, 36.0 * self.body), (Ball::Head, self.head_up())] {
            self.part(ball, base - v(0.0, up * squash), pose, squash, 0.0, alpha, depth, out);
        }
    }
}

/// One soft body while standing; a push separates it into two balls plus the head.
#[derive(Clone, Copy, PartialEq, Debug)]
enum SnowmanState { Standing { key: SurfaceKey, dx: f32 }, Falling, Melting(f64) }
struct Snowman { state: SnowmanState, p: V2, vel: V2, born: f64, wave_at: f64, next_wave: f64, depth: f32, look: SnowLook }
/// A snowball knocked off a snowman: tumbles, then shatters into snow where it lands.
struct Piece { ball: Ball, look: SnowLook, p: V2, vel: V2, angle: f32, spin: f32, radius: f32, snow: f32, key: Option<SurfaceKey> }
/// Snowball fight: a snowman pops up at the bottom, winds up and throws; the snowball grows as it
/// comes, splats on the glass, clings, slides down leaving a smear and drops into the snow. The
/// thrower then stays as a regular snowman.
struct Throw { t0: f64, rect: Rect, base: V2, stand: (SurfaceKey, f32), hit: V2, splat: usize, spin: f32, landed: bool, stays: bool, look: SnowLook }
/// Wishing star: the sky darkens, a star streaks across shedding glitter while "Make a wish" fades in.
struct Glitter { p: V2, vel: V2, born: f64, life: f64, size: f32, phase: f32 }
struct Wish { t0: f64, rect: Rect, from: V2, to: V2, glitter: Vec<Glitter>, last_shed: f64 }

/// Magical candy cane: stands in for the pointer for 45 s (main.rs hides the real one). Its click point
/// is on the stick, so where you click never moves. It leans with the pointer's speed, sheds glitter
/// and real snow (which lands and piles up) as it moves, twinkles at rest, and taps on a click.
struct Cane {
    t0: f64, p: Option<V2>, v: V2,                 // the pointer and its smoothed speed (DIP/s)
    lean: f32, lean_v: f32,
    tap_at: f64, burst: Option<V2>,                // the last tap, where its hook hit
    was_down: bool,                                // the click that opened the gift isn't a tap
    shed: f32, snow_shed: f32, last_twinkle: f64,  // distance moved since the last glitter / snow
}
/// A piece of glitter the cane shed.
struct Dust { p: V2, vel: V2, born: f64, life: f32, size: f32, spin: f32, art: usize }
const CANE_TIME: f64 = 45.0;
const CANE_UNIT: f32 = 0.48;                       // DIPs per SVG unit: 17 × 47 on screen
const CANE_REST: f32 = -0.26;                      // radians: leaning left like a pointer (-15°)
const CANE_HOT: V2 = v(30.0, 48.0);                // the click point in candy-cane.svg
const CANE_CENTRE: V2 = v(20.0, 57.0);             // the image's centre (viewBox 2 8 36 98)
const CANE_HEAD: V2 = v(20.0, 15.0);               // the top of the hook
/// The tap: added to the cane's angle over 0.38 s (lift back, strike, bounce, back); the hook hits at 0.16 s.
const TAP_KEYS: [(f32, f32); 6] = [(0.0, 0.0), (0.09, 0.47), (0.16, -0.82), (0.22, -0.61), (0.26, -0.70), (0.38, 0.0)];
fn tap_angle(t: f32) -> f32 {
    if t <= 0.0 || t >= TAP_KEYS[5].0 { return 0.0; }
    let i = TAP_KEYS.iter().rposition(|k| k.0 <= t).unwrap_or(0);
    let (a, b) = (TAP_KEYS[i], TAP_KEYS[i + 1]);
    let k = (t - a.0) / (b.0 - a.0);
    a.1 + (b.1 - a.1) * k * k * (3.0 - 2.0 * k)                  // smoothstep between keys
}

const SNOW_UNIT: f32 = 0.8;
const SNOWMAN_LIFE: f64 = 240.0;
const PUSH_GUARD: f64 = 2.0;                        // a new snowman can't be knocked over (the opening click)
pub const BLIZZARD_TIME: f64 = 37.5;
const WISH_TIME: f64 = 10.0;
// Snowball fight beats (s from the gift opening).
const POP_IN: f32 = 0.5;
const WIND_UP: f32 = 1.3;
const IMPACT: f32 = 2.0;
const STAY: f64 = 2.8;
const SLIDE: f32 = 5.0;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum GiftState { Floating, Landed { key: SurfaceKey, dx: f32 }, Falling, Opening(f64), Fading(f64) }

#[derive(Clone, Copy, Debug)]
pub struct Gift {
    pub id: i32,
    pub state: GiftState,
    shape: usize, wrap: usize,
    tilt: f32,                           // how the box hangs under the parachute; it lands flat
    pub p: V2,                           // bottom centre of the box
    anchor: V2,                          // canopy top while floating
    vel: V2,
    angle: f32,
    born: f64, landed_at: f64, wiggle_at: f64, next_wiggle: f64,
    sway_phase: f32,
    chute: Option<(V2, f32, f64)>,       // folding canopy after landing: anchor, angle, start
    alpha: f32,
    depth: f32,                          // its surface's depth, so nearer windows hide it
    hover: bool,
    target: Option<SurfaceKey>,          // where it lands; None = the bottom, falling in front of windows
    aim: f32,                            // the x it was aimed at (for --log)
}
struct Spark { p: V2, vel: V2, t0: f64 }

pub struct Visit {
    flight: Option<Flight>,
    pub gifts: Vec<Gift>,
    sparks: Vec<Spark>,
    pub enabled: bool,
    /// `--santa-every S` (tests): a visit every S seconds instead of every 20–45 minutes.
    pub test_interval: Option<f64>,
    /// How often a window top gets the gift (else the bottom); tests set 1.
    pub window_chance: f32,
    next_at: Option<f64>,
    requested: bool,                     // Send Santa Now: comes even with visits turned off
    last: f64,
    next_id: i32,
    now: f64,
    rest: [f32; 4],
    rng: Rng,
    snowmen: Vec<Snowman>,
    pieces: Vec<Piece>,
    pitches: Vec<Throw>,
    wish: Option<Wish>,
    blizzard_at: Option<f64>,
    cane: Option<Cane>,
    dust: Vec<Dust>,
    /// Set by main.rs each frame: the left mouse button is down (the cane's tap).
    pub mouse_down: bool,
    opened: Vec<(Surprise, V2, SurfaceKey)>,   // waiting for the next frame (needs the snowpack)
    last_pointer: Option<V2>,
    turn: usize,
    pub cycle_surprises: bool,
    pub forced_surprise: Option<Surprise>,
    /// `--auto-open S` (tests): landed gifts open themselves after S s; snowmen get pushed 3 s later.
    pub auto_open: Option<f64>,
    /// Surprises that came out of gifts since main.rs last looked (the menu's collection).
    pub found: Vec<Surprise>,
}

/// Where reindeer i is in its stride, 0..1 (0 = the push-off, legs stretched: frame 0).
pub fn stride(i: usize, t: f32) -> f32 { (t * DEER[i].rate + DEER[i].offset).fract() }

/// A body's pose in team space at time t (None = calm): centre and tilt (radians, clockwise, so
/// nose-up is negative facing right). i = -1 is the sleigh. A reindeer climbs fastest, nose up, just
/// after the push-off, is highest and level mid-stride, and comes down nose-first to land; the sleigh
/// rocks with the near rear reindeer's pull, PULL_DELAY of a stride later.
pub fn pose(i: i32, t: Option<f32>) -> (V2, f32) {
    let rest = if i < 0 { SLEIGH_TL + SLEIGH_SIZE * 0.5 } else { DEER[i as usize].tl + DEER_SIZE * 0.5 };
    let Some(t) = t else { return (rest, 0.0) };
    let (phase, bob, tilt, st) = if i < 0 { (SLEIGH_PHASE, SLEIGH_BOB, SLEIGH_TILT, stride(2, t) - PULL_DELAY) }
                                 else { let d = &DEER[i as usize]; (d.phase, BODY_BOB, BODY_PITCH, stride(i as usize, t)) };
    let a = std::f32::consts::TAU * (st - 0.125);
    (rest + v(0.0, SWELL_AMP * (SWELL * t - phase).sin() - bob * a.sin()), -tilt * a.cos())
}

/// A team member's anchor in team space: -1 = the mitten, else reindeer i's ring. They move and tilt
/// with their body. `wave`: time, None = calm.
fn point(i: i32, wave: Option<f32>) -> V2 {
    let (calm, _) = pose(i, None);
    let (c, angle) = pose(i, wave);
    let anchor = if i < 0 { MITTEN } else { DEER[i as usize].tl + RING };
    c + rotate(anchor - calm, angle)
}

/// The sag a rope of length L hangs with when its ends are d apart (parabola: L = d + 8s²/3d).
pub fn rope_sag(d: f32, l: f32) -> f32 { if d < l { (3.0 * d * (l - d) / 8.0).sqrt() } else { 0.0 } }

/// Reindeer i's gallop frame at flight time t: each runs on its own phase and stride rate.
pub fn gallop_frame(i: usize, t: f32) -> usize { GALLOP[((t * DEER[i].rate + DEER[i].offset) * 4.0) as usize % 4] }

fn rotate(p: V2, a: f32) -> V2 { v(p.x * a.cos() - p.y * a.sin(), p.x * a.sin() + p.y * a.cos()) }

fn covered(p: V2, sp: &Snowpack, nearer_than: f32) -> bool {
    sp.covers.iter().any(|(r, depth)| *depth < nearer_than && r.contains(p.x, p.y)) ||
        sp.surfaces.iter().any(|s| s.depth < nearer_than && s.contains(p.x, p.y))
}

impl Visit {
    pub fn new(seed: u64) -> Visit {
        let rest = std::array::from_fn(|i| (point(ROPES[i].1, None) - point(ROPES[i].0, None)).len() * 1.05);
        Visit { flight: None, gifts: Vec::new(), sparks: Vec::new(), enabled: true, test_interval: None, window_chance: 0.4, next_at: None,
                requested: false, last: 0.0, next_id: 1, now: 0.0, rest, rng: Rng::new(seed), snowmen: Vec::new(), pieces: Vec::new(),
                pitches: Vec::new(), wish: None, blizzard_at: None, cane: None, dust: Vec::new(), mouse_down: false, opened: Vec::new(), last_pointer: None, turn: 0,
                cycle_surprises: false, forced_surprise: None, auto_open: None, found: Vec::new() }
    }

    /// Menu: Send Santa Now (and `--santa S` for tests).
    pub fn send_now(&mut self, at: Option<f64>) { self.next_at = Some(at.unwrap_or(self.now)); self.requested = true; }

    pub fn is_active(&self) -> bool {
        self.flight.is_some() || !self.gifts.is_empty() || !self.sparks.is_empty() || !self.snowmen.is_empty() || !self.pieces.is_empty()
            || !self.pitches.is_empty() || self.wish.is_some() || self.blizzard_at.is_some() || self.cane.is_some() || !self.dust.is_empty()
    }

    /// The blizzard surprise, 0...1: fades in over 2 s, out over the last 4. The renderer adds heavy,
    /// windy flakes by this much and the piles grow faster.
    pub fn blizzard(&self) -> f32 {
        let Some(t0) = self.blizzard_at else { return 0.0 };
        let (t, total) = ((self.now - t0) as f32, BLIZZARD_TIME as f32);
        (t / 2.0).min((total - t) / 4.0).clamp(0.0, 1.0)
    }

    pub fn frame(&mut self, now: f64, sp: &mut Snowpack, wind: f32) {
        if now - self.last <= 0.004 { return; }
        let dt = (now - self.last).min(0.05) as f32;
        self.last = now;
        self.now = now;
        if self.next_at.is_none() { self.next_at = Some(now + self.rng.range(FIRST_VISIT.0, FIRST_VISIT.1) as f64 * 60.0); }
        if self.flight.is_none() && (self.enabled || self.requested) && self.next_at.is_some_and(|at| now >= at) {
            self.requested = false;
            self.next_at = Some(now + self.test_interval.unwrap_or(self.rng.range(BETWEEN.0, BETWEEN.1) as f64 * 60.0));
            if !self.start(sp, wind) {
                self.next_at = Some(now + 60.0);
            } else if sp.debug_log && let Some(f) = &self.flight {
                println!("Santa: flying {} over screen {} at y {}, drop at x {} onto {}", if f.dir > 0.0 { "right" } else { "left" },
                         f.screen, f.y0 as i32, f.drop_x as i32, f.target.map(|t| format!("{t:?}")).unwrap_or("the bottom".into()));
            }
        }
        if self.flight.is_some() { self.step_flight(dt, sp); }
        self.step_gifts(dt, sp, wind);
        for (surprise, p, key) in std::mem::take(&mut self.opened) { self.begin(surprise, p, key, sp); }
        self.step_snowmen(dt, sp);
        self.step_pieces(dt, sp);
        self.step_throws(sp);
        self.step_wish(dt);
        self.step_cane(dt, sp);
        if self.blizzard_at.is_some_and(|t0| now - t0 > BLIZZARD_TIME) { self.blizzard_at = None; }
        self.sparks.retain(|s| now - s.t0 <= 0.8);
        for s in &mut self.sparks { s.vel.y += 300.0 * dt; s.p = s.p + s.vel * dt; }
    }

    /// A screen at random and a height in its top third. One visible window picked at random: if the
    /// team can fly a reasonable height above it, 40% of the time its top gets the gift. Otherwise the
    /// gift goes to the bottom of the screen (the taskbar or the screen edge; in full screen, the edge).
    fn start(&mut self, sp: &Snowpack, wind: f32) -> bool {
        if sp.screens.is_empty() { return false; }
        let si = ((self.rng.next() * sp.screens.len() as f32) as usize).min(sp.screens.len() - 1);
        let s = sp.screens[si].frame;
        let min_y = s.y + 20.0;
        let max_y = (s.y + s.h / 3.0 - SLEIGH_TL.y - SLEIGH_SIZE.y).max(min_y);
        let mut y0 = self.rng.range(min_y, max_y);
        // Windows with some of their top exposed (the same test the snow uses), in stretches wide enough
        // for the gift plus drift room on both sides, kept on this screen.
        let margin = gift_size(3).x / 2.0 + 20.0;                     // room for the widest gift
        let windows: Vec<(&Surface, Vec<(f32, f32)>)> = sp.surfaces.iter().filter(|w| matches!(w.key, SurfaceKey::Window(_))).filter_map(|w| {
            let open: Vec<(f32, f32)> = sp.exposed_spans(w.key, si).into_iter()
                .map(|(a, b)| (a.max(s.x + 20.0) + margin, b.min(s.max_x() - 20.0) - margin)).filter(|(a, b)| a <= b).collect();
            (!open.is_empty()).then_some((w, open))
        }).collect();
        let (mut target, mut spans) = (None, Vec::new());
        if !windows.is_empty() {
            let (w, open) = &windows[((self.rng.next() * windows.len() as f32) as usize).min(windows.len() - 1)];
            if w.y - CLEARANCE >= min_y && self.rng.next() < self.window_chance {
                y0 = self.rng.range(min_y, max_y.min(w.y - CLEARANCE).max(min_y));
                target = Some(*w);
                spans = open.clone();
            }
        }
        let dir = if self.rng.next() < 0.5 { 1.0 } else { -1.0 };
        let x0 = if dir > 0.0 { s.x - 320.0 } else { s.max_x() + 320.0 };
        // The gift keeps the sleigh's speed as it leaves (dying out at CARRY_DECAY/s) and the wind pushes
        // it for the whole fall: let go that much earlier so it lands on drop_x.
        let land_y = target.map(|t| t.y).unwrap_or(s.max_y());
        let fall_time = (land_y - (y0 + SACK.y + 18.0)).max(0.0) / FLOAT_SPEED;
        let (v0, w) = (dir * SPEED * CARRY, wind * WIND_PUSH);
        let drift = (v0 - w) / CARRY_DECAY * (1.0 - (-CARRY_DECAY * fall_time).exp()) + w * fall_time;
        // Where it lands: in an exposed stretch of the target's top (already narrowed so the whole gift
        // fits with ~20 DIP of drift room), picked by width, preferring ones the sack can reach on
        // screen; with no target, anywhere along the bottom. The sack lets go on screen.
        let on_screen = |(a, b): (f32, f32)| (a.max(s.x + 30.0 + drift), b.min(s.max_x() - 30.0 + drift));
        let mut pick = (s.x + s.w * 0.1, s.max_x() - s.w * 0.1);
        if target.is_some() {
            let reachable: Vec<(f32, f32)> = spans.iter().copied().filter(|r| { let (a, b) = on_screen(*r); a <= b }).collect();
            let pool = if reachable.is_empty() { &spans } else { &reachable };
            let mut r = self.rng.range(0.0, pool.iter().map(|(a, b)| b - a + 1.0).sum());
            for span in pool {
                pick = *span;
                r -= span.1 - span.0 + 1.0;
                if r < 0.0 { break; }
            }
        }
        let (rlo, rhi) = on_screen(pick);
        let drop_x = if rlo <= rhi { self.rng.range(rlo, rhi) } else { (pick.0 + pick.1) / 2.0 };
        if sp.debug_log && let Some(t) = target {
            println!("Santa: {:?} spans x {}–{}; exposed, gift-sized: {:?}", t.key, t.x as i32, (t.x + t.width) as i32,
                     spans.iter().map(|(a, b)| format!("{}–{}", *a as i32, *b as i32)).collect::<Vec<_>>());
        }
        self.flight = Some(Flight { t0: self.now, screen: si, y0, x0, dir, drop_x, release: drop_x - drift,
                                    target: target.map(|t| t.key), dropped: false, sag: [V2::default(); 4] });
        true
    }

    fn to_global(f: &Flight, local: V2, t: f32) -> V2 {
        let ox = f.x0 + f.dir * SPEED * t;
        v(ox + f.dir * local.x, f.y0 + 10.0 * (0.5 * t).sin() + local.y)
    }

    fn step_flight(&mut self, dt: f32, sp: &Snowpack) {
        let Some(mut f) = self.flight.take() else { return };
        let t = (self.now - f.t0) as f32;
        // Ropes: the sag a rope of its length would have is the target of a lightly damped spring,
        // so it sags when the team closes in, pulls straight when it parts, swings as it settles.
        for (i, r) in ROPES.iter().enumerate() {
            let d = (point(r.1, Some(t)) - point(r.0, Some(t))).len();
            let target = rope_sag(d, self.rest[i]);
            let k = &mut f.sag[i];
            k.y += (140.0 * (target - k.x) - 7.0 * k.y) * dt;
            k.x = (k.x + k.y * dt).max(-2.0);
        }
        let sack = Self::to_global(&f, SACK, t);
        if !f.dropped && f.dir * (sack.x - f.release) >= 0.0 {
            f.dropped = true;
            if self.gifts.len() < if self.test_interval.is_none() { MAX_GIFTS } else { 12 } {     // tests: room for many drops
                // Square gifts hang nearly level; long ones at a slant (not all the same way).
                let shape = ((self.rng.next() * GIFT_SHAPES.len() as f32) as usize).min(GIFT_SHAPES.len() - 1);
                let tilt = if shape >= 2 { self.rng.range(0.15, 0.4) * if self.rng.next() < 0.5 { 1.0 } else { -1.0 } } else { self.rng.range(-0.06, 0.06) };
                let wrap = ((self.rng.next() * WRAPPINGS as f32) as usize).min(WRAPPINGS - 1);
                let p = sack + v(0.0, 18.0);
                self.gifts.push(Gift {
                    id: self.next_id, state: GiftState::Floating, shape, wrap, tilt, p,
                    anchor: p - v(0.0, knot_above_bottom(shape) + canopy_above_knot(shape)), vel: v(f.dir * SPEED * CARRY, 0.0), angle: 0.0,
                    born: self.now, landed_at: 0.0, wiggle_at: 0.0, next_wiggle: 0.0, sway_phase: self.rng.range(0.0, 6.28),
                    chute: None, alpha: 1.0, depth: 0.0, hover: false, target: f.target, aim: f.drop_x,
                });
                self.next_id += 1;
            }
        }
        let s = sp.screens.get(f.screen).map(|s| s.frame).unwrap_or_default();
        let back = f.x0 + f.dir * SPEED * t;
        let gone = if f.dir > 0.0 { back > s.max_x() + 10.0 } else { back < s.x - 10.0 };
        if !gone { self.flight = Some(f); }
    }

    // MARK: Gifts

    fn step_gifts(&mut self, dt: f32, sp: &Snowpack, wind: f32) {
        let now = self.now;
        let bottom = sp.screens.iter().map(|s| s.frame.max_y()).fold(0.0, f32::max) + 60.0;
        let mut gifts = std::mem::take(&mut self.gifts);
        let mut auto = Vec::new();
        gifts.retain_mut(|g| {
            let mut keep = true;
            match g.state {
                GiftState::Floating => {
                    let prev_y = g.p.y;
                    let age = (now - g.born) as f32;
                    g.vel.x += (wind * WIND_PUSH - g.vel.x) * (CARRY_DECAY * dt).min(1.0);   // the sleigh's push dies out; wind takes over
                    g.anchor = g.anchor + v(g.vel.x, FLOAT_SPEED) * dt;
                    g.angle = 0.157 * (2.0 * std::f32::consts::PI * age / 1.6 + g.sway_phase).sin() * (age / 0.6).min(1.0);   // ±9°
                    let knot = g.anchor + rotate(v(0.0, canopy_above_knot(g.shape)), g.angle);
                    g.p = knot + rotate(v(0.0, knot_above_bottom(g.shape)), g.angle + g.tilt);
                    if land(g, sp, prev_y, now) {
                        g.chute = Some((g.anchor, g.angle, now));
                        g.angle += g.tilt;                                     // touches down at its slant, then settles flat
                        g.tilt = 0.0;
                    }
                }
                GiftState::Falling => {
                    let prev_y = g.p.y;
                    g.vel.y = (g.vel.y + GRAVITY * dt).min(MAX_FALL);
                    g.p = g.p + g.vel * dt;
                    g.angle *= 1.0 - (3.0 * dt).min(1.0);
                    land(g, sp, prev_y, now);
                }
                GiftState::Landed { key, dx } => {
                    // Rides smooth motion only: a window that closes, leaves, is flicked down or jumps
                    // (maximize, full screen, another desktop) drops the gift where it was.
                    match ride(key, dx, g.p, sp) {
                        Some((at, depth)) => {
                            g.p = at;
                            g.depth = depth;
                            g.angle *= 1.0 - (10.0 * dt).min(1.0);
                            if now >= g.next_wiggle { g.wiggle_at = now; g.next_wiggle = now + 4.5 + 1.5 * ((g.id as f64 * 0.618 + now) % 1.0); }
                            let target = if covered(g.p - v(0.0, 12.0), sp, depth + 0.002) { 0.0 } else { 1.0 };
                            g.alpha += (target - g.alpha) * (12.0 * dt).min(1.0);
                            if now - g.landed_at > GIFT_LIFE { g.state = GiftState::Fading(now); }
                            if self.auto_open.is_some_and(|a| now - g.landed_at > a) { auto.push(g.id); }
                        }
                        None => {
                            g.state = GiftState::Falling;
                            g.vel = v(0.0, (sp.surfaces.iter().find(|s| s.key == key).map(|s| s.vy).unwrap_or(0.0) * 0.5).min(0.0));
                        }
                    }
                }
                GiftState::Opening(t0) => keep = now - t0 < 0.35,
                GiftState::Fading(t0) => { g.alpha = (1.0 - (now - t0) as f32).max(0.0); keep = g.alpha > 0.0; }
            }
            if g.chute.is_some_and(|c| now - c.2 > 0.45) { g.chute = None; }
            keep && g.p.y <= bottom
        });
        self.gifts = gifts;
        for id in auto { self.open(id); }
    }

    // MARK: Clicks

    /// Landed gifts that can be clicked: id and box (global DIPs).
    pub fn clickable(&self, sp: &Snowpack) -> Vec<(i32, Rect)> {
        self.gifts.iter().filter(|g| matches!(g.state, GiftState::Landed { .. }) && g.alpha > 0.5)
            .filter(|g| !covered(g.p - v(0.0, 12.0), sp, g.depth))
            .map(|g| { let s = gift_size(g.shape); (g.id, Rect { x: g.p.x - s.x / 2.0 - 3.0, y: g.p.y - s.y - 3.0, w: s.x + 6.0, h: s.y + 5.0 }) })
            .collect()
    }

    pub fn set_hover(&mut self, id: i32, on: bool) {
        if let Some(g) = self.gifts.iter_mut().find(|g| g.id == id) { g.hover = on; }
    }

    /// A click on a gift: it pops in a burst of glints and brings a surprise.
    pub fn open(&mut self, id: i32) {
        let now = self.now;
        let Some(i) = self.gifts.iter().position(|g| g.id == id && matches!(g.state, GiftState::Landed { .. })) else { return };
        let GiftState::Landed { key, .. } = self.gifts[i].state else { return };
        let surprise = self.roll();
        let g = &mut self.gifts[i];
        self.opened.push((surprise, g.p, key));
        g.state = GiftState::Opening(now);
        let c = g.p - v(0.0, centre_above_bottom(g.shape));
        for k in 0..10 {
            let a = k as f32 / 10.0 * std::f32::consts::TAU + self.rng.range(-0.2, 0.2);
            let speed = self.rng.range(110.0, 200.0);
            self.sparks.push(Spark { p: c, vel: v(a.cos(), a.sin() - 0.6) * speed, t0: now });
        }
    }

    fn roll(&mut self) -> Surprise {
        if let Some(s) = self.forced_surprise { return s; }
        if self.cycle_surprises { self.turn += 1; return SURPRISES[(self.turn - 1) % SURPRISES.len()]; }
        let mut r = self.rng.range(0.0, SURPRISE_WEIGHTS.iter().sum());
        for (s, w) in SURPRISES.iter().zip(SURPRISE_WEIGHTS) { r -= w; if r < 0.0 { return *s; } }
        Surprise::Snowman
    }

    // MARK: Surprises

    fn screen_at(sp: &Snowpack, x: f32) -> Option<usize> {
        sp.screens.iter().position(|s| s.frame.x <= x && x < s.frame.max_x()).or((!sp.screens.is_empty()).then_some(0))
    }

    fn begin(&mut self, surprise: Surprise, p: V2, key: SurfaceKey, sp: &Snowpack) {
        if sp.debug_log { println!("[{:.1}] Santa's gift opened: {} at x {} on {key:?}", self.now, surprise.key(), p.x as i32); }
        self.found.push(surprise);
        let now = self.now;
        match surprise {
            Surprise::Snowman => {
                let state = sp.surfaces.iter().find(|s| s.key == key).map(|s| SnowmanState::Standing { key, dx: p.x - s.x }).unwrap_or(SnowmanState::Falling);
                self.snowmen.push(Snowman { state, p, vel: V2::default(), born: now, wave_at: -10.0, next_wave: now + 1.5, depth: 0.0,
                                            look: SnowLook::roll(&mut self.rng) });
            }
            Surprise::Blizzard => self.blizzard_at = Some(now),
            Surprise::Snowball => self.start_throw(p, sp),
            Surprise::Wish => if let Some(si) = Self::screen_at(sp, p.x) {
                let r = sp.screens[si].frame;
                let dir = if self.rng.next() < 0.5 { 1.0 } else { -1.0 };
                let y0 = r.y + r.h * self.rng.range(0.12, 0.22);
                let from = v(if dir > 0.0 { r.x } else { r.max_x() } - dir * 60.0, y0);
                let to = v(r.x + r.w / 2.0 + dir * r.w * 0.32, y0 + r.h * 0.22);
                self.wish = Some(Wish { t0: now, rect: r, from, to, glitter: Vec::new(), last_shed: 0.0 });
            },
            Surprise::Cane => self.cane = Some(Cane { t0: now, p: None, v: V2::default(), lean: CANE_REST, lean_v: 0.0, tap_at: -10.0, burst: None,
                                                      was_down: true, shed: 0.0, snow_shed: 0.0, last_twinkle: 0.0 }),
        }
    }

    // MARK: Snowball fight

    /// The thrower stands on the taskbar if there is one on this screen, else at the very bottom.
    fn start_throw(&mut self, p: V2, sp: &Snowpack) {
        let Some(si) = Self::screen_at(sp, p.x) else { return };
        let r = sp.screens[si].frame;
        let bar = sp.surfaces.iter().find(|s| s.key == SurfaceKey::Dock && s.x < r.max_x() && s.x + s.width > r.x).copied();
        let (x, y, stand) = match bar.filter(|d| sp.snow_top(SurfaceKey::Dock, d.x + d.width / 2.0).is_some()) {
            Some(d) => {
                let x = d.x + d.width * self.rng.range(0.2, 0.8);
                (x, sp.snow_top(SurfaceKey::Dock, x).unwrap_or(d.y), (SurfaceKey::Dock, x - d.x))
            }
            None => {
                let x = r.x + r.w * self.rng.range(0.2, 0.8);
                (x, sp.snow_top(SurfaceKey::Ground(si), x).unwrap_or(r.max_y()), (SurfaceKey::Ground(si), x - r.x))
            }
        };
        let hit = v(r.x + r.w * self.rng.range(0.25, 0.75), r.y + r.h * self.rng.range(0.25, 0.42));
        let splat = (if self.rng.next() < 0.5 { Art::Splat0 } else { Art::Splat1 }) as usize;
        let spin = self.rng.range(-0.25, 0.25);
        self.pitches.push(Throw { t0: self.now, rect: r, base: v(x, y), stand, hit, splat, spin, landed: false, stays: false,
                                  look: SnowLook::roll(&mut self.rng) });
    }

    /// How far a splat has slid down the glass t s after it lets go: slowly at first, then faster.
    fn slide(t: f32) -> f32 { if t < 0.0 { 0.0 } else { 0.5 * 34.0 * t * t } }

    fn step_throws(&mut self, sp: &mut Snowpack) {
        let now = self.now;
        let mut pitches = std::mem::take(&mut self.pitches);
        pitches.retain_mut(|th| {
            if !th.stays && now - th.t0 >= STAY {                            // he stays, like the other snowmen
                th.stays = true;
                self.snowmen.push(Snowman { state: SnowmanState::Standing { key: th.stand.0, dx: th.stand.1 }, p: th.base, vel: V2::default(),
                                            born: now, wave_at: -10.0, next_wave: now + 3.0, depth: 0.0, look: th.look });
            }
            let size = th.rect.h * 0.36;
            let y = th.hit.y + Self::slide((now - th.t0) as f32 - SLIDE);
            if !th.landed && y + size * 0.3 > th.rect.max_y() {             // reaches the bottom: its snow piles up there
                th.landed = true;
                for k in 0..3 { sp.burst(th.hit.x + (k - 1) as f32 * size * 0.18, th.rect.max_y() - 4.0, 260.0, 0.35); }
            }
            y - size / 2.0 <= th.rect.max_y() + 20.0
        });
        self.pitches = pitches;
    }

    fn throw_items(&self, out: &mut Vec<Item>) {
        for th in &self.pitches {
            let t = (self.now - th.t0) as f32;
            let size = th.rect.h * 0.36;
            if t >= IMPACT {                                                  // the splat and its smear, under everything
                let k = t - IMPACT;
                let pop = if k < 0.1 { 0.6 + 4.8 * k } else if k < 0.22 { 1.08 - (k - 0.1) * 0.66 } else { 1.0 };
                let d = Self::slide(t - SLIDE);
                let y = th.hit.y + d;
                let fade = ((th.rect.max_y() + size * 0.2 - y) / (size * 0.5)).clamp(0.0, 1.0);
                if d > 4.0 {
                    let smear = 0.7 * (1.0 - (t - SLIDE) / 9.0).max(0.0);
                    out.push(Item::Sprite(Sprite { alpha: smear * fade, ..sprite(Art::Smear as usize, v(th.hit.x, th.hit.y + d / 2.0), size * 0.5, d + size * 0.25) }));
                }
                let stretch = 1.0 + (d / 900.0).min(0.16);
                out.push(Item::Sprite(Sprite { angle: th.spin, alpha: fade,
                    ..sprite(th.splat, v(th.hit.x + 2.5 * (d / 40.0).sin(), y), size * pop, size * pop * stretch) }));
            }
            if !th.stays {                                                    // the thrower: pops up, winds up, throws
                let squash = (t / POP_IN).min(1.0);
                let pose = if t < POP_IN { Pose::Rest } else if t < WIND_UP { Pose::WindUp } else { Pose::FollowThrough };
                th.look.draw(th.base, pose, squash, 1.0, 0.0, out);
            }
            if (WIND_UP..IMPACT).contains(&t) {                               // the snowball, growing as it comes
                let k = (t - WIND_UP) / (IMPACT - WIND_UP);
                let hand = th.base + th.look.hand();
                let p = hand + (th.hit - hand) * k - v(0.0, 90.0 * (std::f32::consts::PI * k).sin());
                let s = SnowLook::BALL_SIZE * th.look.body / (1.0 - 0.82 * k);
                out.push(Item::Sprite(Sprite { angle: k * 6.0, ..sprite(Art::Snowball as usize, p, s * th.look.side(), s) }));
            }
        }
    }

    // MARK: Wishing star

    fn step_wish(&mut self, dt: f32) {
        let now = self.now;
        let Some(w) = &mut self.wish else { return };
        let t = now - w.t0;
        if t > WISH_TIME { self.wish = None; return; }
        // The star crosses from 1 s to 3.4 s, shedding glitter that drifts down and twinkles.
        if t > 1.0 && t < 3.4 && now - w.last_shed > 0.018 {
            w.last_shed = now;
            let head = w.from + (w.to - w.from) * ((t - 1.0) / 2.4) as f32;
            let r = &mut self.rng;
            w.glitter.push(Glitter { p: head + v(r.range(-8.0, 8.0), r.range(-8.0, 8.0)), vel: v(r.range(-10.0, 10.0), r.range(6.0, 18.0)),
                                     born: now, life: r.range(4.0, 7.0) as f64, size: r.range(7.0, 15.0), phase: r.range(0.0, 6.28) });
        }
        for g in &mut w.glitter { g.vel.y += 3.0 * dt; g.p = g.p + g.vel * dt; }
        w.glitter.retain(|g| now - g.born <= g.life);
    }

    fn wish_items(&self, out: &mut Vec<Item>) {
        let Some(w) = &self.wish else { return };
        let (t, total) = ((self.now - w.t0) as f32, WISH_TIME as f32);
        out.push(Item::Shade { alpha: 0.55 * (t / 1.2).min((total - t) / 2.0).clamp(0.0, 1.0), rect: w.rect });
        for g in &w.glitter {                                                 // twinkling dust
            let (age, life) = ((self.now - g.born) as f32, g.life as f32);
            let a = (age / 0.3).min((life - age) / 1.5).clamp(0.0, 1.0) * (0.55 + 0.45 * (age * 7.0 + g.phase).sin());
            out.push(Item::Sprite(Sprite { angle: age * 0.8, alpha: a, ..sprite(Art::Sparkle as usize, g.p, g.size, g.size) }));
        }
        if t > 1.0 && t < 3.4 {                                               // the star and its trail
            let k = (t - 1.0) / 2.4;
            let head = w.from + (w.to - w.from) * k;
            let d = w.to - w.from;
            let dir = d * (1.0 / d.len());
            let fade = (k * 5.0).min((1.0 - k) * 5.0).min(1.0);
            out.push(Item::Sprite(Sprite { angle: dir.y.atan2(dir.x), alpha: fade, ..sprite(Art::Streak as usize, head - dir * 200.0, 400.0, 28.0) }));
            out.push(Item::Sprite(Sprite { angle: t * 2.0, alpha: fade, ..sprite(Art::Star as usize, head, 76.0, 76.0) }));
        }
        let text = ((t - 2.6) / 1.4).min((total - 0.8 - t) / 1.6).clamp(0.0, 1.0);
        if text > 0.0 {
            out.push(Item::Caption { alpha: text, x: w.rect.x + w.rect.w / 2.0, y: w.rect.y + w.rect.h * 0.45, size: 52.0 });
        }
    }

    // MARK: Snowmen

    fn step_snowmen(&mut self, dt: f32, sp: &Snowpack) {
        let now = self.now;
        let bottom = sp.screens.iter().map(|s| s.frame.max_y()).fold(0.0, f32::max) + 60.0;
        let pointer = sp.pointer().map(|(x, y)| v(x, y));
        let pointer_v = match (pointer, self.last_pointer) { (Some(m), Some(l)) => (m - l) * (1.0 / dt.max(0.001)), _ => V2::default() };
        self.last_pointer = pointer;
        let mut snowmen = std::mem::take(&mut self.snowmen);
        let mut i = 0;
        while i < snowmen.len() {
            let f = &mut snowmen[i];
            let mut keep = true;
            match f.state {
                SnowmanState::Standing { key, dx } => match ride(key, dx, f.p, sp) {
                    None => { f.state = SnowmanState::Falling; f.vel = V2::default(); }
                    Some((at, depth)) => {
                        f.p = at;
                        f.depth = depth;
                        if now >= f.next_wave { f.wave_at = now; f.next_wave = now + self.rng.range(6.0, 9.0) as f64; }
                        if now - f.born > SNOWMAN_LIFE { f.state = SnowmanState::Melting(now); }
                        // Hit the visible body and head, not the smaller loose balls or the twig tips.
                        let pushed = now - f.born > PUSH_GUARD && pointer_v.len() > 40.0 && pointer.is_some_and(|m| f.look.hit(m - f.p));
                        let tested = self.auto_open.is_some_and(|a| now - f.born > a + 3.0);
                        if pushed || tested {
                            let (p, push) = (f.p, if tested { v(400.0, -60.0) } else { pointer_v });
                            self.topple(p, push, key, f.look);
                            keep = false;
                        }
                    }
                },
                SnowmanState::Falling => {
                    let prev_y = f.p.y;
                    f.vel.y = (f.vel.y + GRAVITY * dt).min(MAX_FALL);
                    f.p = f.p + f.vel * dt;
                    f.depth = 0.0;
                    if let Some((top, s)) = landing(f.p.x, prev_y, f.p.y, None, sp) {
                        f.p.y = top;
                        f.vel = V2::default();
                        f.state = SnowmanState::Standing { key: s.key, dx: f.p.x - s.x };
                    }
                }
                SnowmanState::Melting(t0) => keep = now - t0 < 2.5,
            }
            if snowmen[i].p.y > bottom { keep = false; }
            if keep { i += 1; } else { snowmen.remove(i); }
        }
        self.snowmen = snowmen;
    }

    /// The snowman's balls fly off with the push, tumbling; each shatters into snow where it lands.
    fn topple(&mut self, p: V2, push: V2, key: SurfaceKey, look: SnowLook) {
        let base = v((push.x * 0.35).clamp(-400.0, 400.0), (push.y * 0.35).clamp(-300.0, 0.0));
        let turn = if push.x >= 0.0 { 1.0 } else { -1.0 };
        let balls = [(Ball::Bottom, 20.0 * look.body, 20.0 * look.body, 420.0),
                     (Ball::Middle, 36.0 * look.body, 22.0 * look.body, 260.0),
                     (Ball::Head, look.head_up(), 25.0 * look.head, 200.0)];
        for (k, (ball, up, radius, snow)) in balls.into_iter().enumerate() {
            let fk = k as f32;
            let ratio = (if ball == Ball::Head { look.head } else { look.body }) / SNOW_UNIT;
            let vel = base * (0.6 + 0.25 * fk) + v(self.rng.range(-40.0, 40.0), -(60.0 + 50.0 * fk) + self.rng.range(-20.0, 20.0));
            self.pieces.push(Piece { ball, look, p: p - v(0.0, up), vel, angle: 0.0, spin: turn * self.rng.range(2.0, 6.0),
                                     radius, snow: snow * ratio * ratio, key: Some(key) });
        }
    }

    fn step_pieces(&mut self, dt: f32, sp: &mut Snowpack) {
        let bottom = sp.screens.iter().map(|s| s.frame.max_y()).fold(0.0, f32::max) + 60.0;
        let mut pieces = std::mem::take(&mut self.pieces);
        pieces.retain_mut(|p| {
            let prev = p.p.y + p.radius;
            p.vel.y = (p.vel.y + GRAVITY * dt).min(MAX_FALL);
            p.p = p.p + p.vel * dt;
            p.angle += p.spin * dt;
            let b = p.p.y + p.radius;                                         // shatters where it lands
            let mut hit = None;
            if p.key.is_some() { hit = landing(p.p.x, prev, b, p.key, sp); }
            if hit.is_none() { hit = landing(p.p.x, prev, b, None, sp); }
            if let Some((top, _)) = hit { sp.burst(p.p.x, top - 2.0, p.snow, 0.45); return false; }
            p.p.y <= bottom
        });
        self.pieces = pieces;
    }

    // MARK: Magical candy cane

    fn cane_alpha(&self, c: &Cane) -> f32 {
        let t = (self.now - c.t0) as f32;
        (t / 0.3).min((CANE_TIME as f32 - t) / 0.5).clamp(0.0, 1.0)
    }

    /// Keep the real pointer through both fades, and while no screen contains the hot spot.
    pub fn cane_ready(&self, screens: &[ScreenInfo]) -> bool {
        let Some(c) = &self.cane else { return false };
        self.cane_alpha(c) >= 1.0 && c.p.is_some_and(|p| screens.iter().any(|s| s.frame.contains(p.x, p.y)))
    }
    /// Ends the cane early (the snow paused, or the tray menu opens): the real pointer comes back.
    pub fn end_cane(&mut self) { self.cane = None; }

    fn cane_angle(&self, c: &Cane) -> f32 { c.lean + tap_angle((self.now - c.tap_at) as f32) }
    fn cane_point(&self, c: &Cane, p: V2, art: V2) -> V2 { p + rotate((art - CANE_HOT) * CANE_UNIT, self.cane_angle(c)) }

    fn shed_dust(&mut self, p: V2, vel: V2, life: (f32, f32)) {
        if self.dust.len() >= 150 { return; }
        let r = &mut self.rng;
        let art = [Art::Glitter0, Art::Glitter1, Art::Glitter2, Art::Glitter3][(r.next() * 4.0) as usize] as usize;
        self.dust.push(Dust { p, vel, born: self.now, life: r.range(life.0, life.1), size: r.range(4.0, 8.0), spin: r.range(-4.0, 4.0), art });
    }

    fn step_cane(&mut self, dt: f32, sp: &mut Snowpack) {
        let now = self.now;
        self.dust.retain(|d| ((now - d.born) as f32) <= d.life);
        for d in &mut self.dust { d.vel.y += 40.0 * dt; d.vel = d.vel * (1.0 - (1.5 * dt).min(1.0)); d.p = d.p + d.vel * dt; }
        let Some(mut c) = self.cane.take() else { return };
        if now - c.t0 > CANE_TIME { return; }
        if let Some((x, y)) = sp.pointer() {
            let m = v(x, y);
            let (moved, raw) = match c.p { Some(p) => ((m - p).len(), (m - p) * (1.0 / dt.max(0.001))), None => (0.0, V2::default()) };
            c.v = c.v + (raw - c.v) * (12.0 * dt).min(1.0);
            c.p = Some(m);
            // Leans back from the way it moves, on a spring, so it swings a little and settles.
            let target = CANE_REST - (c.v.x * 0.0005).clamp(-0.35, 0.35);
            c.lean_v += (120.0 * (target - c.lean) - 12.0 * c.lean_v) * dt;
            c.lean += c.lean_v * dt;
            // Moving: glitter from the hook every 9 DIPs, a pinch of real snow every 40.
            let head = self.cane_point(&c, m, CANE_HEAD);
            c.shed += moved;
            c.snow_shed += moved;
            while c.shed > 9.0 {
                c.shed -= 9.0;
                let (jx, jy, vx, vy) = (self.rng.range(-3.0, 3.0), self.rng.range(-3.0, 3.0), self.rng.range(-25.0, 25.0), self.rng.range(-20.0, 20.0));
                self.shed_dust(head + v(jx, jy), c.v * -0.08 + v(vx, vy), (0.5, 1.1));
            }
            if c.snow_shed > 40.0 {
                c.snow_shed = 0.0;
                sp.sprinkle(head.x, head.y, -c.v.x * 0.05, -20.0, 5.0);
            }
            // At rest: now and then a twinkle by the hook.
            if c.v.len() < 20.0 && now - c.last_twinkle > 0.7 {
                c.last_twinkle = now;
                let (jx, jy) = (self.rng.range(-7.0, 7.0), self.rng.range(-7.0, 7.0));
                self.shed_dust(head + v(jx, jy), V2::default(), (0.6, 0.9));
            }
        }
        // A click: tap. The hook hits at 0.16 s: a burst, glitter and a puff of snow there.
        if self.mouse_down && !c.was_down { c.tap_at = now; c.burst = None; }
        c.was_down = self.mouse_down;
        if let Some(p) = c.p && c.burst.is_none() && now - c.tap_at >= 0.16 && now - c.tap_at < 1.0 {
            let head = self.cane_point(&c, p, CANE_HEAD);
            c.burst = Some(head);
            for k in 0..10 {
                let a = k as f32 / 10.0 * std::f32::consts::TAU;
                let speed = self.rng.range(60.0, 120.0);
                self.shed_dust(head, v(a.cos(), a.sin()) * speed, (0.5, 1.1));
            }
            sp.burst(head.x, head.y, 40.0, 0.3);
        }
        self.cane = Some(c);
    }

    fn cane_items(&self, out: &mut Vec<Item>) {
        for d in &self.dust {
            let age = (self.now - d.born) as f32;
            let k = age / d.life;
            out.push(Item::Sprite(Sprite { angle: d.spin * age, alpha: (k * 8.0).min((1.0 - k) * 2.0).clamp(0.0, 1.0), ..sprite(d.art, d.p, d.size, d.size) }));
        }
        let Some(c) = &self.cane else { return };
        let Some(p) = c.p else { return };
        let alpha = self.cane_alpha(c);
        let centre = self.cane_point(c, p, CANE_CENTRE);
        out.push(Item::Sprite(Sprite { angle: self.cane_angle(c), alpha, ..sprite(Art::Cane as usize, centre, 36.0 * CANE_UNIT, 98.0 * CANE_UNIT) }));
        if let Some(b) = c.burst {
            let k = (self.now - c.tap_at - 0.16) as f32 / 0.3;
            if k < 1.0 {
                let size = 24.0 * (0.6 + 0.6 * k);
                out.push(Item::Sprite(Sprite { alpha: 1.0 - k * k, ..sprite(Art::Burst as usize, b, size, size) }));
            }
        }
    }

    // MARK: What to draw

    /// Everything to draw this frame, back to front.
    pub fn items(&self, out: &mut Vec<Item>) {
        out.clear();
        let now = self.now;
        self.throw_items(out);
        if let Some(f) = &self.flight {
            let t = (now - f.t0) as f32;
            let (sc, sa) = pose(-1, Some(t));
            let sleigh = Self::to_global(f, sc, t);
            out.push(Item::Sprite(Sprite { angle: f.dir * sa, ..sprite(Art::Sleigh as usize, sleigh, f.dir * SLEIGH_SIZE.x, SLEIGH_SIZE.y) }));
            for far in [true, false] {
                for (i, r) in ROPES.iter().enumerate() {
                    if (r.1 == 0 || r.1 == 1) != far { continue; }
                    let a = Self::to_global(f, point(r.0, Some(t)), t);
                    let b = Self::to_global(f, point(r.1, Some(t)), t);
                    out.push(Item::Rope(Rope { a, c: (a + b) * 0.5 + v(0.0, 2.0 * f.sag[i].x), b, far }));
                }
                for (i, d) in DEER.iter().enumerate() {
                    if d.far != far { continue; }
                    let art = [Art::Deer0, Art::Deer1, Art::Deer2][gallop_frame(i, t)] as usize;
                    let (pc, pa) = pose(i as i32, Some(t));
                    let c = Self::to_global(f, pc, t);
                    out.push(Item::Sprite(Sprite { angle: f.dir * pa, shade: if far { 0.8 } else { 1.0 }, ..sprite(art, c, f.dir * DEER_SIZE.x, DEER_SIZE.y) }));
                }
            }
        }
        for g in &self.gifts {
            let (size, chute, up) = (gift_size(g.shape), chute_size(g.shape), centre_above_bottom(g.shape));
            if let Some((anchor, angle, t0)) = g.chute {                   // folding away after landing
                let k = ((now - t0) / 0.45) as f32;
                let c = anchor + rotate(v(0.0, chute.y / 2.0), angle);
                out.push(Item::Sprite(Sprite { angle, alpha: 1.0 - k, depth: g.depth,
                    ..sprite(Art::Parachute as usize, c + v(0.0, chute.y * 0.35 * k), chute.x, chute.y * (1.0 - 0.7 * k)) }));
            }
            let mut scale = if g.hover { 1.1 } else { 1.0 };
            let mut alpha = g.alpha;
            let mut angle = g.angle;
            let mut depth = 0.0;
            match g.state {
                GiftState::Floating => {
                    let open = ((now - g.born) as f32 / 0.3).min(1.0);         // the canopy pops open
                    let c = g.anchor + rotate(v(0.0, chute.y / 2.0), g.angle);
                    out.push(Item::Sprite(Sprite { angle: g.angle, ..sprite(Art::Parachute as usize, c, chute.x * open, chute.y * open) }));
                    angle += g.tilt;
                }
                GiftState::Landed { .. } => {
                    let w = (now - g.wiggle_at) as f32;
                    if w < 0.7 { angle += 0.17 * (w * std::f32::consts::TAU * 3.3).sin() * (-w * 4.0).exp(); }
                    depth = g.depth;
                }
                GiftState::Opening(t0) => {
                    let k = ((now - t0) / 0.35) as f32;
                    scale *= 1.0 + 0.4 * k;
                    alpha *= 1.0 - k;
                }
                _ => {}
            }
            if alpha <= 0.01 { continue; }
            let c = g.p + rotate(v(0.0, -up * scale), angle);                   // pivots on its bottom centre
            out.push(Item::Sprite(Sprite { angle, alpha, depth, ..sprite(gift_art(g.shape, g.wrap), c, size.x * scale, size.y * scale) }));
            if matches!(g.state, GiftState::Landed { .. }) && now - g.wiggle_at < 0.5 {   // a glint at the bow
                let k = ((now - g.wiggle_at) / 0.5) as f32;
                let glint = 24.0 * GIFT_UNIT * (std::f32::consts::PI * k).sin();
                out.push(Item::Sprite(Sprite { angle: k * 1.6, alpha, depth, ..sprite(Art::Sparkle as usize, g.p + rotate(v(6.0, -knot_above_bottom(g.shape) - 4.0), angle), glint, glint) }));
            }
        }
        for f in &self.snowmen {
            let (mut squash, mut alpha) = (1.0, 1.0);
            if let SnowmanState::Melting(t0) = f.state { let k = ((now - t0) / 2.5) as f32; squash = 1.0 - 0.6 * k; alpha = 1.0 - k; }
            let w = now - f.wave_at;
            let waving = w < 1.2 && (w * 6.0) as i32 % 2 == 0;
            let pose = if waving { Pose::Wave } else { Pose::Rest };
            f.look.draw(f.p, pose, squash, alpha.max(0.0), f.depth, out);
        }
        for p in &self.pieces {
            p.look.part(p.ball, p.p, Pose::Loose, 1.0, p.angle, 1.0, 0.0, out);
        }
        self.wish_items(out);
        self.cane_items(out);
        for s in &self.sparks {
            let k = ((now - s.t0) / 0.8) as f32;
            let size = 24.0 * GIFT_UNIT * (1.0 - k) * 0.9;
            out.push(Item::Sprite(Sprite { angle: k * 4.0, alpha: 1.0 - k * k, ..sprite(Art::Sparkle as usize, s.p, size, size) }));
        }
    }
}

/// Lands a falling gift on its target's snow top when it crosses it this frame (from `prev_y` down):
/// the chosen window, or with no target the taskbar or the screen edge, falling in front of any
/// windows on the way. A target window that's gone, or whose top it passed, stops being the target.
fn land(g: &mut Gift, sp: &Snowpack, prev_y: f32, now: f64) -> bool {
    if let Some(t) = g.target && sp.snow_top(t, g.p.x).is_none_or(|top| top < prev_y - 4.0) { g.target = None; }
    let Some((top, s)) = landing(g.p.x, prev_y, g.p.y, g.target, sp) else { return false };
    if sp.debug_log {
        println!("Santa's gift landed on {:?} at x {} (aimed at {}, target {})", s.key, g.p.x as i32, g.aim as i32,
                 g.target.map(|t| format!("{t:?}")).unwrap_or("the bottom".into()));
    }
    g.p.y = top;
    g.state = GiftState::Landed { key: s.key, dx: g.p.x - s.x };
    g.target = None;                                                   // if it falls again: to the bottom
    g.depth = s.depth - 0.002;
    g.landed_at = now;
    g.next_wiggle = now + 1.2;
    g.vel = V2::default();
    true
}

/// The snow top something falling at x crosses between prev_y and y: on `target` if given, else the
/// taskbar or the screen edge (falling in front of windows), skipping tops hidden by nearer windows.
fn landing(x: f32, prev_y: f32, y: f32, target: Option<SurfaceKey>, sp: &Snowpack) -> Option<(f32, Surface)> {
    let mut best: Option<(f32, Surface)> = None;
    for s in &sp.surfaces {
        let wanted = match target { Some(t) => s.key == t, None => matches!(s.key, SurfaceKey::Dock | SurfaceKey::Ground(_)) };
        if !wanted { continue; }
        let Some(top) = sp.snow_top(s.key, x) else { continue };
        if top > prev_y - 0.5 && top <= y && best.is_none_or(|b| top < b.0) && !covered(v(x, top - 6.0), sp, s.depth) {
            best = Some((top, *s));
        }
    }
    best
}

/// Where something resting on `key` at dx sits now (and its depth), or None if it should fall: the
/// surface closed, left, was flicked down, or jumped (maximize, full screen, another desktop).
fn ride(key: SurfaceKey, dx: f32, p: V2, sp: &Snowpack) -> Option<(V2, f32)> {
    let s = sp.surfaces.iter().find(|s| s.key == key)?;
    if s.vy >= 700.0 { return None; }
    let at = v(s.x + dx, sp.snow_top(key, s.x + dx)?);
    ((at - p).len() < 150.0).then_some((at, s.depth - 0.002))
}
