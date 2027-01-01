import QuartzCore

/// `Snowdrift --selftest`: checks the physics invariants on synthetic data, including window
/// motion recorded on a real Mac. Returns the failures (empty = all good).
@MainActor
func selfTest(_ snowpack: Snowpack) -> [String] {
    var fail = checkFramePacing()
    let win = Surface(key: .window(999_999), x: 100, y: 500, width: 200, height: 300, depth: 0.5,
                      dropsAtEdges: true, maxHeight: Physics.windowMax)
    let ground = Surface(key: .ground(99), x: 0, y: 900, width: 100, height: 0, depth: 0.95,
                         dropsAtEdges: false, maxHeight: Physics.groundMax)
    func filled(_ columns: Int, _ height: Float) -> Pile {
        let p = Pile(columns: columns)
        for i in p.h.indices { p.h[i] = height }
        return p
    }

    // 1. Plow through a window's snow (8 pt deep): nothing created or lost; a rounded hill forms,
    //    at most hillHeight·maxHeight above the snow, with a peak (not a flat top).
    let maxHill = Physics.hillHeight * Physics.windowMax
    let p = filled(100, 8)
    let before = p.mass
    let r1 = p.plow(on: win, fromX: 140, fromY: 497, toX: 200, toY: 497)    // cursor 3 pt above the base
    if abs(p.mass + (r1?.spill ?? 0) - before) > 0.01 { fail.append("plow: mass \(before) -> \(p.mass) + \(r1?.spill ?? 0) spilled") }
    let top = p.h.max() ?? 0
    if top <= 8.5 { fail.append("plow: no hill formed (max \(top))") }
    if top > 8 + maxHill + 0.01 { fail.append("plow: hill \(top - 8) pt above the snow, limit \(maxHill)") }
    if p.h.filter({ $0 > top - 0.01 }).count > 3 { fail.append("plow: hill has a flat top") }

    // 2. Local: snow away from the circle's path and the hill is untouched.
    let hillEnd = p.hill?.upperBound ?? 99
    if p.h[0..<14].contains(where: { $0 != 8 }) { fail.append("plow: changed snow behind the circle's path") }
    if hillEnd < 99, p.h[(hillEnd + 1)...].contains(where: { $0 != 8 }) { fail.append("plow: changed snow beyond the hill") }
    let diag = filled(100, 8)
    _ = diag.plow(on: win, fromX: 110, fromY: 300, toX: 200, toY: 497)      // came in from high above
    if diag.h[0..<30].contains(where: { $0 != 8 }) { fail.append("plow: cut snow where the pointer was above it") }

    // 2b. A pointer that rises out of the snow while still moving sideways leaves the hill behind:
    //     snow it no longer touches doesn't move.
    let rise = filled(100, 8)
    var rx: Float = 130
    for _ in 0..<8 { _ = rise.plow(on: win, fromX: rx, fromY: 497, toX: rx + 4, toY: 497); rx += 4 }
    let laid = rise.h
    _ = rise.plow(on: win, fromX: rx, fromY: 474, toX: rx + 4, toY: 470)      // moving on, above the snow and the hill
    if rise.h != laid { fail.append("plow: moved snow the pointer no longer touched") }
    // … and a push to the left keeps carrying its hill while it's in the snow (like one to the right).
    let leftward = filled(100, 8)
    var lx: Float = 270
    for _ in 0..<10 { _ = leftward.plow(on: win, fromX: lx, fromY: 497, toX: lx - 4, toY: 497); lx -= 4 }
    let leftCentre = leftward.h.indices.reduce(Float(0)) { $0 + Float($1) * leftward.h[$1] } / leftward.h.reduce(0, +)
    if leftCentre > 49 { fail.append("plow: a push to the left didn't carry its hill (centre col \(leftCentre))") }

    if ProcessInfo.processInfo.environment["PLOWDBG"] != nil {      // probe: push right, then curve up with hand jitter
        let d = filled(100, 8)
        var x: Float = 130, y: Float = 497
        var g = SystemRandomNumberGenerator()
        for f in 0..<80 {
            let rise: Float = f < 10 ? 0 : (f < 50 ? min(3, Float(f - 10) * 0.3) : 0)
            let dx: Float = (f < 10 ? 4 : max(0.8, 4 - Float(f - 10) * 0.25)) + Float.random(in: -1.2...1.2, using: &g)
            let before = d.h, hb = d.hill
            _ = d.plow(on: win, fromX: x, fromY: y, toX: x + dx, toY: y - rise)
            if f % 3 == 0 { _ = d.slump(on: win) }                  // slumping runs at 20 Hz, frames at 60
            x += dx; y -= rise
            let changed = d.h.indices.filter { abs(d.h[$0] - before[$0]) > 0.001 }
            let moved = (d.hill?.lowerBound ?? -1) - (hb?.lowerBound ?? -1)
            let behind = d.h.indices.filter { $0 < Int((x - 100) / 2) - 5 }.reduce(Float(0)) { $0 + d.h[$1] } * 2
            print("f\(f) behindMass \(Int(behind)) dx \(String(format: "%+.1f", dx)) circleBottom \(Int(y + 10)) cursorCol \(Int((x - 100) / 2)) changed \(changed.first ?? -1)...\(changed.last ?? -1) hill \(d.hill.map { "\($0)" } ?? "-") hillMoved \(hb == nil || d.hill == nil ? 0 : moved)")
        }
    }

    // 3. Keep pushing across: the hill never grows past its limit, snow is kept.
    let long = filled(100, 8)
    let longBefore = long.mass
    var spilled: Float = 0, tallest: Float = 0
    for step in 0..<60 {
        let x0 = 110 + Float(step) * 2
        spilled += long.plow(on: win, fromX: x0, fromY: 497, toX: x0 + 2, toY: 497)?.spill ?? 0
        tallest = max(tallest, long.h.max() ?? 0)
    }
    if tallest > 8 + maxHill + 0.01 { fail.append("plow: long push grew the hill to \(tallest - 8) pt") }
    if abs(long.mass + spilled - longBefore) > 0.05 { fail.append("plow: long push mass \(longBefore) -> \(long.mass) + \(spilled)") }

    // 3b. Into a window's end: the part past the end falls (spill), nothing is lost.
    let q = filled(100, 8)
    let qBefore = q.mass
    let r2 = q.plow(on: win, fromX: 240, fromY: 497, toX: 299, toY: 497)
    if (r2?.spill ?? 0) <= 0 { fail.append("plow: nothing fell off the end") }
    if abs(q.mass + (r2?.spill ?? 0) - qBefore) > 0.01 { fail.append("plow: end mass \(qBefore) -> \(q.mass) + \(r2?.spill ?? 0)") }

    // 3c. Into the screen edge (ground): the hill stops against it, no spike, nothing lost.
    let g = filled(50, 20)
    let gBefore = g.mass
    var gSpill: Float = 0
    for step in 0..<40 { let x0 = 20 + Float(step) * 2; gSpill += g.plow(on: ground, fromX: x0, fromY: 895, toX: x0 + 2, toY: 895)?.spill ?? 0 }
    if abs(g.mass - gBefore) > 0.05 || gSpill > 0 { fail.append("ground: mass \(gBefore) -> \(g.mass)") }
    if (g.h.max() ?? 0) > 20 + Physics.hillHeight * Physics.groundMax + 0.01 { fail.append("ground: spike at the screen edge (\(g.h.max() ?? 0))") }

    // 4. Slab, fed the jittery positions measured from a steady 400 pt/s move up (3–11 pt per
    //    60 Hz sample): it must never lift. Then the window stops: a small hop that lands back
    //    without breaking. Then a fast downward flick: it breaks.
    let throwCap: Float = 1700
    let slab = Pile(columns: 10)
    let steps: [Float] = [-4, -10, -6, -7, -3, -11, -6, -7, -3, -10, -7, -7, -3, -10, -6, -7, -3, -11, -6, -7]
    var y: Float = 600, v: Float = 0, maxLift: Float = 0
    for _ in 0..<3 {
        for d in steps {
            y += d; v = v * 0.5 + d * 60 * 0.5
            maxLift = max(maxLift, slab.stepSlab(yw: y, vw: v, dt: 1.0 / 60, maxThrowSpeed: throwCap) ?? 999)
        }
    }
    if maxLift > 0 { fail.append("slab: lifted \(maxLift) pt during a steady upward move") }
    var hop: Float = 0, landed = false
    for i in 0..<90 {
        v *= 0.5                                                           // stopped (smoothed speed decays)
        guard let l = slab.stepSlab(yw: y, vw: v, dt: 1.0 / 60, maxThrowSpeed: throwCap) else { fail.append("slab: broke on a stop"); break }
        hop = max(hop, l)
        if i > 5 && slab.contact { landed = true; break }
    }
    if hop < 5 || hop > Physics.breakLift { fail.append("slab: hop after stopping was \(hop) pt") }
    if !landed { fail.append("slab: didn't land back after the hop") }
    var broke = false
    for _ in 0..<30 { y += 20; if slab.stepSlab(yw: y, vw: 1200, dt: 1.0 / 60, maxThrowSpeed: throwCap) == nil { broke = true; break } }
    if !broke { fail.append("slab: a 1200 pt/s downward flick didn't break it") }

    // 5. Sideways friction: measured jittery speeds must not make the snow slide; a sudden stop
    //    from 500 pt/s must slide it onward.
    let side = Pile(columns: 10)
    let jitter: [Float] = [315, 453, 405, 419, 298, 479, 428, 420, 299, 445, 441, 426, 305, 442, 406, 411, 293, 478, 421, 414]
    var drift: Float = 0
    for _ in 0..<3 { for v in jitter { drift += side.stepSideways(vx: v, dt: 1.0 / 60) } }
    if abs(drift) > 0.5 { fail.append("sideways: jitter made the snow slide \(drift) pt") }
    let stop = Pile(columns: 10)
    for _ in 0..<20 { _ = stop.stepSideways(vx: 500, dt: 1.0 / 60) }
    var slid: Float = 0
    for _ in 0..<80 { slid += stop.stepSideways(vx: 0, dt: 1.0 / 60) }
    if slid < 20 || slid > 120 { fail.append("sideways: sudden stop at 500 pt/s slid \(slid) pt") }

    // 5b. Wobble on measured jitter: a window starting to move at ~400 pt/s leans its snow back
    //     1.5–4 pt (the top trails), the measured jitter of a steady drag then sways it < 0.6 pt, a
    //     stop sloshes it forward, and it settles and sleeps within 1.5 s.
    let wob = Pile(columns: 10)
    for _ in 0..<30 { _ = wob.stepSideways(vx: 0, dt: 1.0 / 60); _ = wob.stepWobble(dt: 1.0 / 60) }
    var back: Float = 0, sway: Float = 0, forward: Float = 0
    for k in 0..<120 {
        _ = wob.stepSideways(vx: jitter[k % jitter.count], dt: 1.0 / 60); _ = wob.stepWobble(dt: 1.0 / 60)
        back = min(back, wob.lean)
        if k >= 60 { sway = max(sway, abs(wob.lean)) }
    }
    var settled = -1
    for k in 0..<120 {
        _ = wob.stepSideways(vx: 0, dt: 1.0 / 60)
        forward = max(forward, wob.lean)
        if !wob.stepWobble(dt: 1.0 / 60) && settled < 0 { settled = k }
    }
    if ProcessInfo.processInfo.environment["WOBBLE"] != nil { print("wobble: back \(back) sway \(sway) forward \(forward) settled \(settled)") }
    if back > -1.5 || back < -Physics.leanMax - 0.01 { fail.append("wobble: start leaned \(back) pt (want -1.5…-\(Physics.leanMax))") }
    if sway > 0.6 { fail.append("wobble: jitter swayed the snow \(sway) pt") }
    if forward < 1 { fail.append("wobble: a stop didn't slosh the snow forward (\(forward) pt)") }
    if settled < 0 || settled > 90 { fail.append("wobble: still moving \(settled < 0 ? "after 2 s" : "at \(settled) frames")") }

    // 5c. A window's measured corner (Precise Corners): its drop is read straight from the profile,
    //     interpolated between points, the same at both ends, and 0 past the corner.
    var cw = win
    cw.profile = [4, 2, 1]
    let cornerOK = abs(cw.drop(0.5) - 4) < 0.01 && abs(cw.drop(1.0) - 3) < 0.01 && abs(cw.drop(2.5) - 1) < 0.01
        && cw.drop(10) == 0 && abs(cw.drop(Float(cw.width) - 0.5) - 4) < 0.01
    if !cornerOK { fail.append("corner: measured profile read wrong (\(cw.drop(0.5)), \(cw.drop(1.0)), \(cw.drop(2.5)), \(cw.drop(10)))") }

    // 5d. Halfway along a corner's curve: for a circular corner of radius 20 it's at 45°, i.e. 20·(1 − sin 45°)
    //     ≈ 5.86 pt from the side.
    let circle = (0..<20).map { i -> Float in let e = 20 - (Float(i) + 0.5); return 20 - (400 - e * e).squareRoot() }
    let half = Snowpack.along(circle, share: 0.5)
    if abs(half - 5.86) > 0.6 { fail.append("corner: halfway along a 20 pt circle at \(half) pt, want ~5.86") }

    // 6. Slumping and sliding keep the snow (edges only move it to edgeLoss).
    let s6 = filled(100, 0)
    for i in 40..<60 { s6.h[i] = 9 }
    let s6Before = s6.mass
    for _ in 0..<200 { _ = s6.slump(on: win) }
    s6.slideOffset = 30
    _ = s6.applySlide()
    if abs(s6.mass + s6.edgeLoss.left + s6.edgeLoss.right - s6Before) > 0.01 { fail.append("slump/slide: snow not conserved") }

    // 6b. Slumping on a rough pile stops by itself (every spot under its own cohesion), never ends
    //     steeper than the stickiest spot allows, and keeps bumps (not a smooth ramp).
    let rough = Pile(columns: 120)
    for i in rough.h.indices { rough.h[i] = Float((i * 37) % 11) }           // jagged 0–10 pt
    let roughBefore = rough.mass
    var ticks = 0
    while rough.awake && ticks < 600 { _ = rough.slump(on: ground); ticks += 1 }   // ground: no edge loss
    if rough.awake { fail.append("slump: still moving after 30 s") }
    var steepest: Float = 0, steepSpots = 0
    for i in 0..<(rough.h.count - 1) {
        let step = abs(rough.h[i] - rough.h[i + 1])
        steepest = max(steepest, step)
        if step > Physics.maxSlope * 1.05 { steepSpots += 1 }       // steeper than one uniform limit allows
    }
    if steepest > Physics.maxSlope * Physics.cohesion.upperBound + 0.01 { fail.append("slump: left a \(steepest) pt step") }
    // Uniform slumping flattens every step to ≤ maxSlope; sticky spots must keep some steeper ones.
    if steepSpots < 10 { fail.append("slump: smoothed out (\(steepSpots) steep spots left)") }
    if abs(rough.mass - roughBefore) > 0.05 { fail.append("slump: snow \(roughBefore) -> \(rough.mass)") }

    // 7. Displays change: two screens, then back to the original one. No crash, maps follow.
    let original = snowpack.screens
    if let first = original.first {
        var second = first
        second.frame = first.frame.offsetBy(dx: first.frame.width, dy: 0)
        snowpack.resetScreens(original + [second])
        snowpack.frame(now: CACurrentMediaTime() + 1)
        if snowpack.maps.count != original.count + 1 { fail.append("displays: maps not resized") }
        snowpack.resetScreens(original)
        snowpack.frame(now: CACurrentMediaTime() + 2)
        if snowpack.maps.count != original.count { fail.append("displays: maps not restored") }
        if snowpack.piles.keys.contains(where: { if case .ground(let i) = $0 { return i >= original.count } else { return false } }) {
            fail.append("displays: ground pile left for a removed screen")
        }
    }
    snowpack.resetScreens([])                                               // no displays at all: no crash
    snowpack.frame(now: CACurrentMediaTime() + 3)
    snowpack.resetScreens(original)

    // 7b. Where snow settles (the window's switches): the screen bottom turned off has no surface or
    //     pile; back on, it returns. How deep it piles scales the surfaces' limits.
    func hasGround() -> (surface: Bool, pile: Bool) {
        (snowpack.surfaces.contains { if case .ground = $0.key { return true } else { return false } },
         snowpack.piles.keys.contains { if case .ground = $0 { return true } else { return false } })
    }
    if !original.isEmpty {
        snowpack.frame(now: CACurrentMediaTime() + 4)
        if hasGround() != (true, true) { fail.append("settle: no ground to start with") }
        let pile = snowpack.piles[.ground(0)]
        var changed = original
        changed[0].maxFPS = original[0].maxFPS == 75 ? 60 : 75
        snowpack.updateScreenMetrics(changed)
        snowpack.frame(now: CACurrentMediaTime() + 4.5)
        if snowpack.screens[0].maxFPS != changed[0].maxFPS || snowpack.piles[.ground(0)] !== pile {
            fail.append("displays: changing only the refresh rate lost snow or left a stale rate")
        }
        snowpack.updateScreenMetrics(original)
        snowpack.setSettle(windows: true, dock: true, ground: false)
        snowpack.frame(now: CACurrentMediaTime() + 5)
        if hasGround() != (false, false) { fail.append("settle: ground still there when turned off \(hasGround())") }
        snowpack.setSettle(windows: true, dock: true, ground: true)
        snowpack.depthScale = 0.5
        snowpack.frame(now: CACurrentMediaTime() + 6)
        if hasGround() != (true, true) { fail.append("settle: ground didn't come back") }
        if let g = snowpack.surfaces.first(where: { if case .ground = $0.key { return true } else { return false } }),
           abs(g.maxHeight - Physics.groundMax * 0.5) > 0.001 { fail.append("depth: ground limit \(g.maxHeight), wanted \(Physics.groundMax * 0.5)") }
        snowpack.depthScale = 1
    }

    // 7c. Check for Updates picks the newest Mac release (vX.Y.Z; Windows tags skipped), numerically.
    let site = URL(string: "https://example.invalid")!
    let tags = ["windows-v9.0.0", "v1.2.2", "v1.10.0", "v1.9.3"].map { (tag: $0, url: site) }
    if Updates.newer(than: "1.2.2", in: tags)?.0 != "1.10.0" { fail.append("updates: 1.10.0 not seen as newest") }
    if Updates.newer(than: "1.10.0", in: tags) != nil { fail.append("updates: offered an update to the newest version") }
    if Updates.newer(than: "1.2.2", in: [(tag: "windows-v2.0.0", url: site)]) != nil { fail.append("updates: offered a Windows release") }
    let candidates = ["v1.2.3", "v1.4.0-beta.1", "v1.4.x", "v1.4.0.0", "v1..5", "v2.0"].map { (tag: $0, url: site) }
    if Updates.newer(than: "1.3.0-preview.5", in: candidates) != nil { fail.append("updates: offered a downgrade or an invalid tag") }
    let stable = candidates + [(tag: "v1.3.0", url: site)]
    if Updates.newer(than: "1.3.0-preview.5", in: stable)?.0 != "1.3.0" { fail.append("updates: missed the stable release after a preview") }
    if Updates.newer(than: "1.3.0", in: stable) != nil { fail.append("updates: offered the installed stable release again") }

    // 8. Lumps fade: full at the start, gone at their reach.
    var lump = Clump(x: 0, y: 0, vx: 0, vy: 0, mass: 1, size: 3, gk: 1, reach: 300)
    if lump.alpha < 0.999 { fail.append("lump: not fully visible at start") }
    lump.fallen = 300
    if lump.alpha > 0.001 { fail.append("lump: still visible at its reach") }

    // 9. Santa's ropes: taut (no sag) at or past their length, sagging more as the ends close in.
    if Visit.ropeSag(distance: 100, length: 100) != 0 || Visit.ropeSag(distance: 120, length: 100) != 0 { fail.append("rope: sags while taut") }
    let (s95, s80) = (Visit.ropeSag(distance: 95, length: 100), Visit.ropeSag(distance: 80, length: 100))
    if !(s95 > 0 && s80 > s95) { fail.append("rope: sag \(s95) at 95%, \(s80) at 80% of its length") }

    // 10. The reindeer don't gallop in lockstep: over 20 s, all four show the same frame less than
    //     40% of the time (in lockstep it would be 100%).
    var same = 0
    for k in 0..<1200 {
        let t = Float(k) / 60
        if Set((0..<4).map { Visit.gallopFrame($0, t) }).count == 1 { same += 1 }
    }
    if same > 480 { fail.append("gallop: all four reindeer in step \(same * 100 / 1200)% of the time") }

    // 11. Reindeer bodies follow their stride: nose up while climbing after the push-off, nose down
    //     coming in to land (tilt is clockwise, so nose up is negative facing right).
    var (climbs, lands, wrong) = (0, 0, 0)
    for k in 0..<600 {
        let t = Float(k) / 60, st = Visit.stride(0, t), angle = Visit.pose(0, t).angle
        if (0.05...0.2).contains(st) { climbs += 1; if angle >= 0 { wrong += 1 } }
        if (0.55...0.7).contains(st) { lands += 1; if angle <= 0 { wrong += 1 } }
    }
    if climbs == 0 || lands == 0 || wrong > 0 { fail.append("stride: body tilt wrong in \(wrong) of \(climbs + lands) samples") }
    fail += checkGifts(snowpack)
    fail += checkSnowmen(snowpack)
    fail += checkWeather(snowpack)
    fail += checkNaturalSnowfall(snowpack)
    fail += checkWindowOcclusion(snowpack)
    fail += checkStackedDisplays(snowpack)
    return fail
}

/// Two displays share an x range, but only one has a ledge. A falling lump can
/// overshoot the seam by several points in a single low-battery frame.
@MainActor private func checkStackedDisplays(_ sp: Snowpack) -> [String] {
    let upper = ScreenInfo(frame: CGRect(x: 0, y: -480, width: 800, height: 480), menuBar: 24, dockThickness: 0, maxFPS: 75)
    let lower = ScreenInfo(frame: CGRect(x: -160, y: 0, width: 960, height: 600), menuBar: 24, dockThickness: 0)
    let ledge = TrackedWindow(id: 900003, frame: CGRect(x: 100, y: -280, width: 400, height: 150), velocity: .zero)
    let key = SurfaceKey.window(ledge.id)
    var failures: [String] = []
    for top in 0...1 {
        let bottom = 1 - top
        sp.resetScreens(top == 0 ? [upper, lower] : [lower, upper])
        sp.setSettle(windows: true, dock: false, ground: true)
        for i in sp.screens.indices { sp.setLandingRate(0, screen: i) }
        func step(_ t: Double) { sp.frame(now: t, snapshot: ([ledge], t), pointer: .zero) }
        step(1)
        if sp.exposedSpans(key, screen: top).isEmpty || !sp.exposedSpans(key, screen: bottom).isEmpty ||
           sp.maps[bottom].prefix(Physics.mapSize).contains(where: { $0 != 600 }) {
            failures.append("displays: upper ledge took landings from the lower display (top \(top))")
        }
        sp.sprinkle(x: 650, y: -2, vx: 0, vy: 100, mass: 2)
        sp.sprinkle(x: 300, y: 598, vx: 0, vy: 100, mass: 2)
        step(1.05)
        for i in sp.screens.indices where abs((sp.piles[.ground(i)]?.mass ?? 0) - 2) > 0.01 {
            failures.append("displays: missed ground \(i) on stacked displays (top \(top))")
        }
        sp.clearAll()
    }
    return failures
}

/// Exercise several real weather fronts, including the time that the last few flakes need
/// to reach the ground. No real-time waits, display access or preference changes.
@MainActor private func checkNaturalSnowfall(_ sp: Snowpack) -> [String] {
    var sky = NaturalSnowfall()
    sky.setDisplayHeight(1080)
    sky.setMode(.natural)
    var heavy = false, sparse = false, clears = 0, restarts = 0
    var lastChange = 0, changing = false, clearedAt = 0
    for second in 1...(8 * 3600) {
        let before = sky.strength
        sky.advance(by: 1)
        let level = sky.strength
        if !(0...NaturalSnowfall.peak).contains(level) || abs(level - before) > 0.021 {
            return ["natural: abrupt change from \(before) to \(level)"]
        }
        if level != before && !changing {
            if second - lastChange < 240 { return ["natural: weather changed too often"] }
            lastChange = second
        }
        changing = level != before
        heavy = heavy || level > 1.1
        sparse = sparse || (0.01...0.1).contains(level)
        if before > 0 && level == 0 {
            if sky.maximum == 0 || sky.strength(age: 10) == 0 { return ["natural: lost flakes in flight"] }
            clears += 1
            clearedAt = second
        }
        if level == 0 && second - clearedAt > 38 && sky.maximum != 0 { return ["natural: sky never cleared"] }
        if before == 0 && level > 0 {
            if second - clearedAt < 240 || sky.strength(age: 10) != 0 { return ["natural: abrupt restart"] }
            restarts += 1
        }
    }
    guard heavy, sparse, clears >= 3, restarts >= 3 else { return ["natural: missing variation or clear spells"] }

    // Drive a full clear spell against a synthetic ground, out of the cursor's reach.
    let screen = ScreenInfo(frame: CGRect(x: -80000, y: 0, width: 800, height: 480), menuBar: 0, dockThickness: 0)
    sp.resetScreens([screen])
    sp.setSettle(windows: false, dock: false, ground: true)
    sp.setLandingRate(40, screen: 0)
    let now = CACurrentMediaTime() + 40
    sp.frame(now: now)
    sp.snowfall.setMode(.demo)
    for _ in 0..<50 { sp.snowfall.advance(by: 1) }
    guard sp.snowfall.maximum == 0, let pile = sp.piles[.ground(0)] else { return ["natural: missing clear spell or ground"] }
    sp.clearAll()
    sp.frame(now: now + 0.1, snapshot: ([], now))
    if pile.mass != 0 { return ["natural: snow accumulated under a clear sky"] }
    guard let still = sp.stillFrame else { return ["natural: clear sky still animating"] }
    sp.frame(now: now + 0.2, snapshot: ([], now + 0.2))
    if sp.stillFrame != still { return ["natural: unchanged clear sky redrew"] }

    // Crossing a pile while asleep shouldn't draw a trench. The first real push
    // after wake must still move snow and invalidate the clear-sky frame.
    for i in pile.h.indices { pile.h[i] = 8 }
    sp.resetInput()
    sp.frame(now: now + 0.3, snapshot: ([], now), pointer: [-79900, 477])
    let before = pile.h, weatherTime = sp.snowfall.time
    sp.resetInput()
    let wake = now + 3600
    sp.frame(now: wake, snapshot: ([], wake), pointer: [-79700, 477])
    if pile.h != before { return ["pause: plowed between the old and new pointer positions"] }
    if sp.snowfall.time - weatherTime > Physics.maxFrameStep { return ["pause: skipped ahead in the weather on wake"] }
    let resumed = sp.stillFrame
    sp.frame(now: wake + 0.02, snapshot: ([], wake), pointer: [-79696, 477])
    if pile.h == before || sp.stillFrame == resumed { return ["pause: first push didn't disturb the clear sky"] }
    sp.clearAll()
    sp.frame(now: wake + 0.1, snapshot: ([], wake))
    guard let cleared = sp.stillFrame, cleared != still else { return ["natural: clear kept a stale pile frame"] }
    sp.burst(x: -79600, y: 300, mass: 50)
    if sp.stillFrame != nil { return ["natural: hidden snow burst"] }
    sp.clearAll()
    sp.frame(now: wake + 0.2, snapshot: ([], wake))
    sp.blizzard = 1
    sp.frame(now: wake + 0.3, snapshot: ([], wake))
    if pile.mass == 0 || sp.stillFrame != nil { return ["natural: clear spell suppressed the blizzard"] }
    sp.blizzard = 0
    sp.snowfall.setMode(.steady)
    sp.snowfall.advance(by: 1)
    if sp.snowfall.strength >= 1 || sp.snowfall.strength(age: 5) != 0 { return ["natural: disabling filled the screen instantly"] }
    for _ in 0..<25 { sp.snowfall.advance(by: 1) }
    if sp.snowfall.varying || sp.snowfall.maximum != 1 { return ["natural: didn't return to steady snowfall"] }
    return []
}

/// Start with a pre-preset setup and round-trip through a disposable preferences domain.
@MainActor private func checkWeather(_ sp: Snowpack) -> [String] {
    let suite = "Snowdrift.weather-test.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { return ["weather: no test preferences"] }
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.setPersistentDomain(["snowfall": 0, "wind": 2, "snowColor": 3, "flakeSize": 2, "pileDepth": 0,
                                  "onWindows": false, "wobble": false, "santaVisits": false], forName: suite)
    var weather = Weather(defaults: defaults)
    let original = Weather.Conditions(snowfall: .light, wind: .windy, snowColor: 3, flakeSize: 2, pileDepth: 0)
    guard weather.preset == .custom, weather.current == original else { return ["weather: old preferences lost"] }
    for preset in [Weather.Preset.evening, .storm, .gentle, .custom] {
        weather.preset = preset
        weather.save(to: defaults)
        let restored = Weather(defaults: defaults)
        guard restored == weather else { return ["weather: \(preset.title) or Custom changed on reload"] }
        weather = restored
    }
    guard weather.current == original, defaults.object(forKey: "onWindows") as? Bool == false,
          defaults.object(forKey: "wobble") as? Bool == false, defaults.object(forKey: "santaVisits") as? Bool == false else {
        return ["weather: preset overwrote manual settings"]
    }
    weather.preset = .storm
    weather.current.wind = .windy
    guard weather.preset == .storm else { return ["weather: unchanged control deselected preset"] }
    weather.current.wind = .calm
    weather.save(to: defaults)
    let edited = Weather(defaults: defaults)
    guard edited.preset == .custom, edited.current.snowfall == .heavy, edited.current.wind == .calm,
          edited.current.flakeScale == 1.5, edited.current.depthScale == 1.6, edited.current.snowColor == 0 else {
        return ["weather: adjusting the wind lost the other Snowstorm settings"]
    }
    defaults.setPersistentDomain(["weatherPreset": "unknown", "snowColor": -1, "flakeSize": 20, "pileDepth": 3], forName: suite)
    let fallback = Weather(defaults: defaults)
    guard fallback.preset == .custom, fallback.current == Weather.Conditions(snowfall: .medium, wind: .breeze, snowColor: 0, flakeSize: 1, pileDepth: 1) else {
        return ["weather: invalid preferences didn't fall back to default snow"]
    }

    // A pile full under Gentle Snowfall should start growing again without a window moving
    // or the user clearing the pile. Keep the synthetic ground away from the real cursor.
    let time = CACurrentMediaTime() + 20
    let screen = ScreenInfo(frame: CGRect(x: -80000, y: 0, width: 800, height: 480), menuBar: 0, dockThickness: 0)
    sp.clearAll()
    sp.resetScreens([screen])
    sp.setSettle(windows: false, dock: false, ground: true)
    sp.setLandingRate(40, screen: 0)
    weather.preset = .gentle
    sp.depthScale = weather.current.depthScale
    sp.frame(now: time)
    guard let pile = sp.piles[.ground(0)] else { return ["weather: missing ground pile"] }
    for i in pile.h.indices { pile.h[i] = 8 }
    let full = pile.mass
    sp.frame(now: time + 0.1)
    if pile.mass != full { return ["weather: thin pile kept growing past its limit"] }
    weather.preset = .storm
    sp.depthScale = weather.current.depthScale
    sp.frame(now: time + 0.2)
    sp.frame(now: time + 0.3)
    if sp.piles[.ground(0)] !== pile || pile.mass <= full { return ["weather: deeper pile didn't resume growing"] }
    return []
}

/// Exercise the rendered face in both directions, including a left-facing snowman on a
/// secondary screen. No cursor warp or real mouse movement is needed.
@MainActor private func checkSnowmen(_ sp: Snowpack) -> [String] {
    var fail: [String] = []
    for hz in [20, 30, 60, 120] {
        let dt = 1 / Float(hz)
        let look = Visit.SnowLook(body: 0.8, head: 0.9, turn: hz == 60 ? 0.7 : -0.7, tilt: 0, eyeY: -1, spacing: 1,
                                  eyes: .eyesRound, nose: .carrot, scarf: .scarf, hat: .hatTop, buttons: false,
                                  back: .init(art: .twigFork, length: 1, angle: 0), front: .init(art: .twigBud, length: 1, angle: -0.4))
        var f = Visit.Snowman(id: 1, state: .standing(.ground(0), dx: 400), p: [-400, 480], born: 0, nextWave: 20, look: look)
        f.blinkAge = 5
        let head = f.p - SIMD2(0, look.headUp)
        func sprites() -> [Visit.Sprite] {
            var items: [Visit.Item] = []
            look.draw(at: f.p, pose: .rest, face: f.face, squash: 1, resting: f.id, into: &items)
            return items.compactMap { if case .sprite(let s) = $0 { return s }; return nil }
        }
        let resting = sprites()
        for sign: Float in [-1, 1] {
            let start = sign < 0 ? 1.0 : 2.5
            for tick in 0..<(hz * 3 / 2) {
                f.react(now: start + Double(tick) / Double(hz), dt: dt, pointer: head + SIMD2(70 * sign, -35),
                        moving: tick == 0, reduceMotion: false)
            }
            let turned = sprites()
            guard let eyes = turned.first(where: { $0.art == Visit.Art.eyesRound.rawValue }),
                  let nose = turned.first(where: { $0.art == Visit.Art.carrot.rawValue }),
                  (eyes.x - head.x) * sign > 2, eyes.y < head.y, nose.w * sign > 0,
                  turned.first == resting.first, turned.allSatisfy({ $0.gift == f.id }) else {
                fail.append("snowman: wrong gaze or body at \(hz) Hz facing \(sign)"); continue
            }
        }
        if f.waveAt != 1 || f.pose(at: 1.3) == .rest || f.pose(at: 2.3) != .rest {
            fail.append("snowman: greeting restarted or never finished at \(hz) Hz")
        }
        for tick in 0..<(2 * hz) {
            let time = 4 + Double(tick) / Double(hz)
            f.react(now: time, dt: dt, pointer: head + SIMD2(400, 0), moving: false, reduceMotion: false)
            if tick == hz + hz / 10, f.face.open > 0.25 { fail.append("snowman: missed blink at \(hz) Hz") }
        }
        if sprites() != resting || f.nearby { fail.append("snowman: didn't settle back to its original sprites at \(hz) Hz") }
        f.react(now: 6, dt: dt, pointer: head + SIMD2(80, 0), moving: true, reduceMotion: false)
        if f.waveAt != 6 { fail.append("snowman: didn't greet a returning pointer") }
        f.react(now: 6.1, dt: dt, pointer: head, moving: true, reduceMotion: true)
        if sprites() != resting || f.pose(at: 6.1) != .rest { fail.append("snowman: Reduce Motion didn't stop reactions") }
    }
    let screen = ScreenInfo(frame: CGRect(x: -800, y: 0, width: 800, height: 480), menuBar: 24, dockThickness: 0)
    sp.resetScreens([screen])
    sp.setSettle(windows: false, dock: false, ground: false)
    let demo = Visit()
    demo.demoSnowman(in: sp, now: 1)
    demo.frame(now: 1.1, snowpack: sp, wind: 0, pointer: nil)
    if demo.resting.count != 1 || demo.resting.first?.clicks != false || !demo.gifts.isEmpty {
        fail.append("snowman: demo should be click-through and gift-free")
    }
    demo.frame(now: 2 + Visit.snowmanLife, snowpack: sp, wind: 0, pointer: nil)
    demo.frame(now: 5 + Visit.snowmanLife, snowpack: sp, wind: 0, pointer: nil)
    if demo.needsFrame(at: 5 + Visit.snowmanLife) { fail.append("snowman: didn't sleep after melting") }

    // Run a real push through the visit loop. The opening click and the first sample after a
    // pause must be harmless; the next push should carry the current gaze and wave into the fall.
    let visit = Visit()
    visit.demoSnowman(in: sp, now: 1)
    guard let f = visit.snowmen.first else { return fail + ["snowman: missing demo"] }
    let head = f.p - SIMD2(0, f.look.headUp), outside = head + SIMD2(300, 0)
    func step(_ t: Double, _ pointer: SIMD2<Float>) {
        visit.frame(now: t, snowpack: sp, wind: 0, pointer: pointer)
    }
    step(1.1, outside)
    step(1.12, head)
    step(2.5, outside)
    visit.resetPointerTracking()
    step(3.1, head)
    for i in 1...29 { step(3.1 + Double(i) / 100, head + SIMD2(70, -30)) }
    guard visit.snowmen.count == 1 else { return fail + ["snowman: toppled on opening or resume"] }
    var items: [Visit.Item] = []
    func sprite(_ art: Visit.Art, front: Bool = false) -> Visit.Sprite? {
        for case .sprite(let s) in items where s.art == art.rawValue && (!front || s.w * f.look.side > 0) { return s }
        return nil
    }
    visit.items(into: &items)
    let nose = sprite(f.look.nose), arm = sprite(f.look.front.art, front: true)
    let clumps = sp.clumps.count
    step(3.4, head)
    visit.items(into: &items)
    guard visit.resting.isEmpty, sprite(.looseBottom) != nil, let middle = sprite(.looseMid), sprite(.snowHead) != nil,
          let nose, sprite(f.look.nose)?.w == nose.w, let arm, let twig = sprite(f.look.front.art, front: true),
          abs(twig.angle - middle.angle - arm.angle) < 0.02 else {
        return fail + ["snowman: lost a piece, gaze or raised twig on push"]
    }
    for i in 1...120 { step(3.4 + Double(i) / 60, outside) }
    if visit.isActive || sp.clumps.count <= clumps { fail.append("snowman: pieces didn't shatter into snow") }
    return fail
}

/// Manual visits still work with automatic visits and every settling switch off. Exercise the
/// actual landing, click, collection callback and surprise without creating any windows or hiding the cursor.
@MainActor private func checkGifts(_ sp: Snowpack) -> [String] {
    var fail: [String] = []
    let screen = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 800, height: 480), menuBar: 24, dockThickness: 0)
    sp.resetScreens([screen])
    sp.setSettle(windows: false, dock: false, ground: false)
    sp.frame(now: CACurrentMediaTime() + 10)
    if !sp.surfaces.isEmpty || !sp.maps[0].suffix(Physics.mapSize).allSatisfy({ $0 == 480 }) {
        fail.append("settle: flakes should fall to the screen edge with all piles off")
    }
    if Visit.Surprise.allCases.reduce(0, { $0 + $1.chance }) != 100 { fail.append("gifts: odds do not add up to 100%") }
    let automatic = Visit()
    if automatic.needsFrame(at: 1) { automatic.frame(now: 1, snowpack: sp, wind: 0, pointer: nil) }
    let due = 1 + Visit.firstVisit.upperBound * 60
    if automatic.needsFrame(at: 2) || !automatic.needsFrame(at: due) {
        fail.append("visits: the first flight didn't sleep until its scheduled time")
    }
    automatic.enabled = false
    if automatic.needsFrame(at: due) { fail.append("visits: automatic visit woke while disabled") }

    for surprise in Visit.Surprise.allCases {
        let visit = Visit()
        visit.enabled = false
        visit.forcedSurprise = surprise
        var opened: [Visit.Surprise] = []
        visit.onSurprise = { opened.append($0) }
        visit.sendNow(at: 1)
        if visit.needsFrame(at: 0.5) { fail.append("visits: manual visit started too early") }
        var t = 0.0
        while t < 20 && visit.clickable.isEmpty {
            t += 1.0 / 30
            if visit.needsFrame(at: t) { visit.frame(now: t, snowpack: sp, wind: 24, pointer: nil) }
            // Cross the low battery threshold mid-delivery. At 20 fps on a 75 Hz screen
            // some frames last four refreshes. The parachute must still fall at full speed.
            if surprise == .snowman, let gift = visit.gifts.first, gift.born == t {
                var pacer = FramePacer(requested: 60, display: 75, power: .lowBattery)
                for tick in 0...pacer.driver {
                    let time = t + Double(tick) / Double(pacer.driver)
                    if pacer.shouldDraw(at: time), tick > 0 { visit.frame(now: time, snowpack: sp, wind: 24, pointer: nil) }
                }
                t += 1
                if let y = visit.gifts.first?.anchor.y, abs(y - gift.anchor.y - Visit.floatSpeed) > 0.01 {
                    fail.append("power: parachute moved \(y - gift.anchor.y) pt in one second at 20 fps")
                }
            }
        }
        guard let gift = visit.clickable.first else { fail.append("gifts: \(surprise) never landed"); continue }
        visit.open(gift.id)
        visit.open(gift.id)
        // A display appears just below the gift between the click and the next frame. Listing
        // it first catches both x-only selection and assigning the seam to the lower display.
        let stacked = surprise == .snowball || surprise == .wish
        if stacked {
            var lower = screen
            lower.frame.origin.y = screen.frame.maxY
            sp.resetScreens([lower, screen])
        }
        defer { if stacked { sp.resetScreens([screen]) } }
        let start = t + 0.05
        var items: [Visit.Item] = []
        func sample(_ age: Double) {
            guard visit.needsFrame(at: start + age) else { fail.append("visits: slept during \(surprise)"); return }
            visit.frame(now: start + age, snowpack: sp, wind: 24, pointer: [400, 240])
            visit.items(into: &items)
        }
        sample(0)
        if opened != [surprise] || !visit.clickable.isEmpty { fail.append("gifts: \(surprise) didn't open exactly once") }
        switch surprise {
        case .snowman, .snowball:
            if surprise == .snowball {
                func sprites(_ art: Visit.Art) -> [Visit.Sprite] {
                    items.compactMap { if case .sprite(let s) = $0, s.art == art.rawValue { return s }; return nil }
                }
                let beats = Visit.throwBeats
                sample(beats.release - 0.01)
                let held = sprites(.snowball)
                sample(beats.release)
                let flying = sprites(.snowball)
                if held.count != 1 || flying.count != 1 || abs(held[0].x - flying[0].x) > 0.01 || abs(held[0].y - flying[0].y) > 0.01 {
                    fail.append("snowball: ball jumped or disappeared at release")
                }
                sample(beats.stay - 0.01)
                let arms: [Visit.Art] = [.twigFork, .twigCrook, .twigSprig, .twigBud, .twigSweep]
                let before = arms.flatMap(sprites)
                sample(beats.stay + 0.01)
                let after = arms.flatMap(sprites).map { s in var s = s; s.gift = 0; return s }
                if before.count != 2 || before != after { fail.append("snowball: twigs jumped on becoming a standing snowman") }
            }
            sample(3)
            sample(3.1)
            if visit.resting.count != 1 || visit.snowmen.first?.p.y != 480 { fail.append("gifts: \(surprise) lost its footing") }
            if surprise == .snowball {
                let glass: Set<Int> = [Visit.Art.splat0, .splat1, .smear, .slidingSnow, .meltDrop, .splashFlecks, .snowChip0, .snowChip1, .snowChip2, .snowChip3, .snowChip4].reduce(into: []) { $0.insert($1.rawValue) }
                func body() -> Visit.Sprite? {
                    items.compactMap { if case .sprite(let s) = $0, s.art == Visit.Art.splat0.rawValue || s.art == Visit.Art.splat1.rawValue { return s }; return nil }.first
                }
                func chips() -> [Visit.Sprite] {
                    items.compactMap { if case .sprite(let s) = $0, (Visit.Art.snowChip0.rawValue...Visit.Art.snowChip4.rawValue).contains(s.art) { return s }; return nil }
                }
                let clinging = chips()
                sample(4.99)
                if clinging.count != 18 || chips() != clinging {
                    fail.append("snowball: stationary splashes changed before melting")
                }
                let beforeRelease = body()
                sample(5.01)
                if let a = beforeRelease, let b = body() {
                    if a.art != b.art || b.alpha != 1 || abs(a.h - b.h) > 1 { fail.append("snowball: sudden shape change at release") }
                } else { fail.append("snowball: missing shape at release") }
                sample(5.8)
                let flecks = chips()
                let sliding = body()
                if sliding == nil || flecks.count < 2 || Set(flecks.map(\.alpha)).count < 2 || !items.contains(where: { if case .sprite(let s) = $0 { return s.art == Visit.Art.smear.rawValue }; return false }) {
                    fail.append("snowball: missing sliding payload or glass trail")
                }
                sample(6.8)
                if chips().reduce(Float(0), { $0 + abs($1.w) }) >= flecks.reduce(Float(0), { $0 + abs($1.w) }) {
                    fail.append("snowball: scattered splashes did not shrink independently")
                }
                if let first = sliding, !items.contains(where: { if case .sprite(let s) = $0 { return s.art == first.art && s.y > first.y }; return false }) {
                    fail.append("snowball: sliding snow did not fall")
                }
                sample(20)
                if items.contains(where: { if case .sprite(let s) = $0 { return glass.contains(s.art) }; return false }) {
                    fail.append("snowball: glass did not clear after the slide")
                }
            }
        case .blizzard:
            sample(3)
            if visit.blizzard != 1 { fail.append("gifts: no blizzard") }
            sample(Visit.blizzardTime + 1)
            if visit.blizzard != 0 { fail.append("gifts: blizzard didn't end") }
        case .wish:
            sample(5)
            if !items.contains(where: { if case .caption(_, _, let y, _, _) = $0 { return y < 480 }; return false }) {
                fail.append("gifts: missing wish caption on the gift's display")
            }
        case .cane:
            for age in [0, 0.15, 1, Visit.caneTime - 0.25, Visit.caneTime + 1] {
                if age > 0 { sample(age) }
                let hides = items.contains { if case .sprite(let s) = $0 { return s.replacesPointer }; return false }
                if hides != (age == 1) { fail.append("cane: wrong cursor at \(age) s") }
            }
        }
    }
    return fail
}

/// Simulate display callbacks, including a fractional refresh clock, without requiring the panels.
private func checkFramePacing() -> [String] {
    var fail: [String] = []
    for (hz, requested, expected) in [(30, 60, 30), (60, 120, 60), (60, 24, 24), (75, 60, 60), (75, 30, 30), (75, 20, 20),
                                       (90, 60, 60), (120, 60, 60), (144, 60, 60), (165, 120, 120), (240, 120, 120)] {
        var pacer = FramePacer(requested: requested, display: hz)
        let driver = pacer.driver
        if hz % driver != 0 || (hz % expected == 0 && driver != expected) {
            fail.append("fps: unsuitable \(driver) Hz driver for \(requested) fps on \(hz) Hz")
        }
        var draws = 0, previous = -1
        for tick in 0..<(driver * 10) where pacer.shouldDraw(at: 1000 + Double(tick) / Double(driver)) {
            // The gaps must be either side of the ideal interval: e.g. 2 or 3 refreshes at 144/60.
            if previous >= 0 && abs(Double(tick - previous) - Double(driver) / Double(expected)) >= 1 {
                fail.append("fps: uneven spacing on \(hz) Hz at tick \(tick)")
                break
            }
            previous = tick
            draws += 1
        }
        if draws != 10 * expected { fail.append("fps: \(hz) Hz at \(requested) fps drew \(draws) frames in 10 s") }
    }
    var variable = FramePacer(requested: 60, display: 144)
    var draws = 0, time = 0.0
    while time < 20 {
        if variable.shouldDraw(at: time) { draws += 1 }
        time += time < 10 ? 1.001 / 144 : 1.0 / 90
    }
    if abs(draws - 1200) > 1 { fail.append("fps: variable refresh drifted to \(draws) frames in 20 s") }
    if !variable.shouldDraw(at: 3600) || variable.shouldDraw(at: 3600.001) { fail.append("fps: burst after sleep") }
    if FramePacer(requested: 60, display: 0).target != 60 { fail.append("fps: unknown refresh rate handled incorrectly") }

    // Unplug, cross the threshold and reconnect. A Space switch must never lift either
    // power cap. Disabling the app's saver still respects the user's macOS setting.
    func check(_ source: PowerState.Source, saver: Bool = true, lowPower: Bool = false,
               desktop: Int, preview: Int, boosted: Int) {
        let mode = PowerState(source: source, lowPowerMode: lowPower, saverEnabled: saver).mode
        let normal = FramePacer(requested: 60, display: 120, power: mode)
        let switching = FramePacer(requested: 60, display: 120, power: mode, boosted: true)
        if normal.target != desktop || switching.target != boosted || mode.previewFPS != preview ||
            FramePacer(requested: 12, display: 75, power: mode).target != 12 ||
            FramePacer(requested: 60, display: 15, power: mode).target != 15 {
            fail.append("power: wrong pacing for \(source), saver \(saver), Low Power Mode \(lowPower)")
        }
    }
    check(.external, desktop: 60, preview: 30, boosted: 120)
    check(.battery(percent: nil), desktop: 30, preview: 15, boosted: 30)
    check(.battery(percent: 21), desktop: 30, preview: 15, boosted: 30)
    check(.battery(percent: 20), desktop: 20, preview: 0, boosted: 20)
    check(.battery(percent: 5), lowPower: true, desktop: 20, preview: 0, boosted: 20)
    check(.battery(percent: 10), saver: false, desktop: 60, preview: 30, boosted: 120)
    check(.battery(percent: 10), saver: false, lowPower: true, desktop: 30, preview: 15, boosted: 30)
    check(.external, lowPower: true, desktop: 30, preview: 15, boosted: 30)
    check(.unknown, desktop: 60, preview: 30, boosted: 120)
    return fail
}
