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
    if automatic.needsFrame(at: 1) { automatic.frame(now: 1, snowpack: sp, wind: 0) }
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
            if visit.needsFrame(at: t) { visit.frame(now: t, snowpack: sp, wind: 24) }
        }
        guard let gift = visit.clickable.first else { fail.append("gifts: \(surprise) never landed"); continue }
        visit.open(gift.id)
        visit.open(gift.id)
        let start = t + 0.05
        var items: [Visit.Item] = []
        func sample(_ age: Double) {
            guard visit.needsFrame(at: start + age) else { fail.append("visits: slept during \(surprise)"); return }
            visit.frame(now: start + age, snowpack: sp, wind: 24)
            visit.items(into: &items)
        }
        sample(0)
        if opened != [surprise] || !visit.clickable.isEmpty { fail.append("gifts: \(surprise) didn't open exactly once") }
        switch surprise {
        case .snowman, .snowball:
            sample(3)
            sample(3.1)
            if visit.resting.count != 1 || visit.snowmen.first?.p.y != 480 { fail.append("gifts: \(surprise) lost its footing") }
        case .blizzard:
            sample(3)
            if visit.blizzard != 1 { fail.append("gifts: no blizzard") }
            sample(Visit.blizzardTime + 1)
            if visit.blizzard != 0 { fail.append("gifts: blizzard didn't end") }
        case .wish:
            sample(5)
            if !items.contains(where: { if case .caption = $0 { return true }; return false }) { fail.append("gifts: no wish caption") }
        case .cane:
            for age in [0, 0.15, 1, Visit.caneTime - 0.25, Visit.caneTime + 1] {
                if age > 0 { sample(age) }
                let hides = items.contains { if case .sprite(let s) = $0 { return s.replacesPointer }; return false }
                if hides != (age == 1 && visit.caneHotspot != .zero) { fail.append("cane: wrong cursor at \(age) s") }
            }
        }
    }
    return fail
}

/// Simulate display callbacks, including a fractional refresh clock, without requiring the panels.
private func checkFramePacing() -> [String] {
    var fail: [String] = []
    for (hz, requested, expected) in [(30, 60, 30), (60, 120, 60), (60, 24, 24), (75, 60, 60), (75, 30, 30),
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
    if FramePacer(requested: 60, display: 120, boosted: true).target != 120 ||
        FramePacer(requested: 60, display: 120, lowPower: true, boosted: true).target != 30 ||
        FramePacer(requested: 24, display: 75, lowPower: true).target != 24 ||
        FramePacer(requested: 60, display: 0).target != 60 {
        fail.append("fps: power, system motion or unknown refresh rate handled incorrectly")
    }
    return fail
}
