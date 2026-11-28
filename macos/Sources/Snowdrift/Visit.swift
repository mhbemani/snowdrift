import Foundation
import simd

/// Santa's visit: when it happens, the flying team, the gift's parachute ride, landing, riding a
/// window and the attract animation. A pure model in global points (y down); `VisitView` draws the
/// items it lists. Windows ports this line for line (visit.rs).
///
/// Cost: nothing between visits but one time comparison per frame. During a visit, a few dozen
/// float operations per frame for ~10 sprites and 4 ropes.
@MainActor
final class Visit {
    /// Atlas order (VisitAtlas.rects); the gifts follow, shape × wrapping (`giftArt`).
    enum Art: Int { case sleigh, deer0, deer1, deer2, parachute, sparkle, gift }
    static let wrappings = 6                            // ruby, frost, candy cane, starry night, kraft, pine (make.py)
    static func giftArt(_ shape: Int, _ wrap: Int) -> Int { Art.gift.rawValue + shape * wrappings + wrap }

    struct Sprite: Equatable {
        var art: Int                         // atlas index
        var x: Float, y: Float               // centre, global points
        var w: Float, h: Float               // negative w = mirrored (flying left)
        var angle: Float = 0                 // radians, clockwise (y down)
        var alpha: Float = 1
        var shade: Float = 1                 // < 1 darkens (the far reindeer of a pair)
        var depth: Float = 0                 // Windows draws by depth; 0 = in front of everything
        var gift = 0                         // a resting gift's id: drawn in that gift's own small window
    }
    /// A rope as a quadratic curve a → b, bent toward c.
    struct Rope: Equatable { var a, c, b: SIMD2<Float>; var far: Bool }
    enum Item: Equatable { case sprite(Sprite), rope(Rope) }

    // MARK: Tunables

    static let unit: Float = 0.4                        // points per SVG unit for the team (the art's scale on screen)
    static let giftUnit: Float = 0.5                    // and for the gift, its parachute and glints
    private static let k = unit / 0.6                   // the approved team layout was drawn at 0.6
    static let windowChance: Float = 0.4                // how often a window top gets the gift (else the bottom)
    private static let clearance: Float = 160           // a target window's top is at least this far below the team
    static let speed: Float = 230                       // team, pt/s
    static let firstVisit = 8.0...20.0                  // minutes after start
    static let between = 20.0...45.0                    // minutes between visits
    static let giftLife = 600.0                         // s on a window before it fades away
    static let floatSpeed: Float = 55                   // pt/s under the parachute
    private static let carry: Float = 0.45              // share of the sleigh's speed a gift leaves with
    private static let carryDecay: Float = 1.5          // how fast that dies out (per second)
    private static let windPush: Float = 0.4            // share of the wind a parachute drifts with
    static let maxGifts = 3

    // Team layout in team space (points; x forward from the sleigh's back, y down), from the
    // approved design: the sleigh, then two pairs of reindeer, far ones a little ahead and higher.
    private static let sleighTL = SIMD2<Float>(0, 8) * k
    private static let sleighSize = SIMD2<Float>(184, 124) * unit
    private static let deerSize = SIMD2<Float>(130, 110) * unit
    private struct Deer { let tl: SIMD2<Float>; let far: Bool; let phase: Float; let rate: Float; let offset: Float }
    private static let deer = [
        Deer(tl: SIMD2(151.3, 2.7) * k, far: true, phase: 1.3, rate: 2.2, offset: 0.55),
        Deer(tl: SIMD2(212.7, -1.3) * k, far: true, phase: 0.4, rate: 2.15, offset: 0.3),
        Deer(tl: SIMD2(135.3, 10.7) * k, far: false, phase: 0.9, rate: 2.05, offset: 0.1),
        Deer(tl: SIMD2(196.7, 6.7) * k, far: false, phase: 0.0, rate: 1.95, offset: 0.8),
    ]
    private static let mitten = sleighTL + SIMD2(137, 66) * unit       // reins leave Santa's hand here
    private static let ring = SIMD2<Float>(45, 49) * unit              // each reindeer's harness ring
    private static let sack = sleighTL + SIMD2(45, 40) * unit           // where the gift leaves the sleigh
    private static let ropes: [(Int, Int)] = [(-1, 0), (0, 1), (-1, 2), (2, 3)]   // -1 = the mitten
    private static let swell: Float = 2 * .pi / 2.4                    // the slow wave through the team
    private static let swellAmp: Float = 4 * k
    private static let sleighPhase: Float = 1.8
    // Strides: a reindeer rises nose-up after the push-off and comes down nose-first; the sleigh rocks
    // with the pull of the near rear reindeer, a moment later.
    private static let bodyPitch: Float = 0.12                         // radians, ±7°
    private static let bodyBob: Float = 2.5 * k
    private static let sleighTilt: Float = 0.04                        // ±2.3°
    private static let sleighBob: Float = 1.2 * k
    private static let pullDelay: Float = 0.3                          // of a stride
    private static let gallop = [0, 1, 2, 1]                           // frames, 4 per stride
    // Gift geometry (points): bottom of the box → bow knot → canopy top.
    // Gift shapes, the image's size in SVG units: classic, big square, 2:1, 3:1 (make.py). Each has its
    // bow knot 13 units from the top and the box's bottom 4 units above the image's bottom.
    private static let giftShapes: [SIMD2<Float>] = [[48, 50], [60, 67], [72, 55], [94, 53]]
    private static func giftSize(_ shape: Int) -> SIMD2<Float> { giftShapes[shape] * giftUnit }
    private static func knotAboveBottom(_ shape: Int) -> Float { (giftShapes[shape].y - 17) * giftUnit }
    private static func centreAboveBottom(_ shape: Int) -> Float { (giftShapes[shape].y / 2 - 4) * giftUnit }
    /// Wider gifts get a bigger parachute.
    private static func chuteSize(_ shape: Int) -> SIMD2<Float> { SIMD2<Float>(72, 66) * giftUnit * max(1, giftShapes[shape].x / 72) }
    private static func canopyAboveKnot(_ shape: Int) -> Float { chuteSize(shape).y * 58 / 66 }
    private static let margin: Float = 20                // around the gift's box: room for drift, the wiggle, the glint

    // MARK: State

    struct Flight {
        var t0: Double
        var screen: Int
        var y0: Float, x0: Float, dir: Float
        var dropX: Float                     // where the gift should land
        var release: Float                   // where the sack lets go: earlier by the gift's drift
        var target: SurfaceKey?              // the window that gets the gift; nil = the bottom (Dock / screen edge)
        var dropped = false
        var sag: [SIMD2<Float>] = Array(repeating: .zero, count: 4)   // per rope: sag, its speed
    }
    struct Gift {
        enum State: Equatable { case floating, landed(SurfaceKey, dx: Float), falling, opening(Double), fading(Double) }
        var id: Int
        var state: State = .floating
        var shape: Int, wrap: Int
        var tilt: Float                      // how the box hangs under the parachute; it lands flat
        var p: SIMD2<Float>                  // bottom centre of the box
        var anchor: SIMD2<Float>             // canopy top while floating
        var v = SIMD2<Float>.zero
        var angle: Float = 0
        var born: Double, landedAt = 0.0, wiggleAt = 0.0, nextWiggle = 0.0
        var swayPhase: Float
        var target: SurfaceKey?              // where it lands; nil = the bottom, falling in front of windows
        var aim: Float = 0                   // the x it was aimed at (for --log)
        var chute: (anchor: SIMD2<Float>, angle: Float, t0: Double)?   // folding canopy after landing
        var alpha: Float = 1
        var hover = false
    }
    struct Spark { var p, v: SIMD2<Float>; var t0: Double }

    private(set) var flight: Flight?
    private(set) var gifts: [Gift] = []
    private var sparks: [Spark] = []
    var enabled = true
    /// `--santa-every S` (tests): a visit every S seconds instead of every 20–45 minutes.
    var testInterval: Double?
    private var nextAt: Double?
    private var requested = false             // Send Santa Now: comes even with visits turned off
    private var last: Double = 0
    private var nextID = 1
    private var now: Double = 0
    private let restLength: [Float]

    init() {
        restLength = Self.ropes.map { r in
            let a = Self.point(r.0, wave: nil), b = Self.point(r.1, wave: nil)
            return simd_length(b - a) * 1.05                            // a little slack
        }
    }

    /// Menu: Send Santa Now (and `--santa S` for tests).
    func sendNow(at time: Double? = nil) { nextAt = time ?? now; requested = true }

    var isActive: Bool { flight != nil || !gifts.isEmpty || !sparks.isEmpty }

    // MARK: Frame

    func frame(now: Double, snowpack sp: Snowpack, wind: Float) {
        let dt = Float(min(now - last, 0.05))
        guard now - last > 0.004 else { return }
        last = now
        self.now = now
        if nextAt == nil { nextAt = now + Double.random(in: Self.firstVisit) * 60 }
        if flight == nil, enabled || requested, let at = nextAt, now >= at {
            requested = false
            nextAt = now + (testInterval ?? Double.random(in: Self.between) * 60)
            if !start(sp, wind: wind) {                                           // all screens in full screen: try in a minute
                nextAt = now + (testInterval == nil ? 60 : 1)
                if sp.debugLog { print("Santa: every screen is in full screen; trying again later") }
            } else if sp.debugLog, let f = flight {
                print("Santa: flying \(f.dir > 0 ? "right" : "left") over screen \(f.screen) at y \(Int(f.y0)), drop at x \(Int(f.dropX)) onto \(f.target.map { "\($0)" } ?? "the bottom")")
            }
        }
        if flight != nil { stepFlight(dt, sp) }
        stepGifts(dt, sp, wind: wind)
        sparks.removeAll { now - $0.t0 > 0.8 }
        for i in sparks.indices { sparks[i].v.y += 300 * dt; sparks[i].p += sparks[i].v * dt }
    }

    /// A screen at random and a height in its top third. One visible window picked at random: if the
    /// team can fly a reasonable height above it, 40% of the time its top gets the gift. Otherwise the
    /// gift goes to the bottom of the screen (the Dock or the screen edge; in full screen, the edge).
    private func start(_ sp: Snowpack, wind: Float) -> Bool {
        guard let si = sp.screens.indices.randomElement() else { return false }
        let s = sp.screens[si].frame, menu = Float(sp.screens[si].menuBar)
        let minY = Float(s.minY) + menu + 20
        let maxY = max(minY, Float(s.minY) + Float(s.height) / 3 - Self.sleighTL.y - Self.sleighSize.y)
        var y0 = Float.random(in: minY...maxY)
        var target: Surface?
        var spans: [ClosedRange<Float>] = []
        // Windows with some of their top exposed (the same test the snow uses), in stretches wide
        // enough for the gift plus drift room on both sides, kept on this screen.
        let margin = Self.giftSize(3).x / 2 + 20                      // room for the widest gift
        let windows: [(Surface, [ClosedRange<Float>])] = sp.surfaces.compactMap { w in
            guard case .window = w.key else { return nil }
            let open = sp.exposedSpans(w.key, screen: si).compactMap { r -> ClosedRange<Float>? in
                let (a, b) = (max(r.lowerBound, Float(s.minX) + 20) + margin, min(r.upperBound, Float(s.maxX) - 20) - margin)
                return a <= b ? a...b : nil
            }
            return open.isEmpty ? nil : (w, open)
        }
        if let (w, open) = windows.randomElement(), Float(w.y) - Self.clearance >= minY, Float.random(in: 0..<1) < Self.windowChance {
            target = w
            spans = open
            y0 = Float.random(in: minY...max(minY, min(maxY, Float(w.y) - Self.clearance)))
        }
        let dir: Float = Bool.random() ? 1 : -1
        let x0 = dir > 0 ? Float(s.minX) - 320 : Float(s.maxX) + 320
        // The gift keeps the sleigh's speed as it leaves (dying out at rate 1.5/s) and the wind pushes it
        // for the whole fall: let go that much earlier so it lands on dropX.
        let landY = target.map { Float($0.y) } ?? Float(s.maxY)
        let fallTime = max(0, landY - (y0 + Self.sack.y + 18)) / Self.floatSpeed
        let (v0, w) = (dir * Self.speed * Self.carry, wind * Self.windPush)
        let drift = (v0 - w) / Self.carryDecay * (1 - exp(-Self.carryDecay * fallTime)) + w * fallTime
        // Where it lands: in an exposed stretch of the target's top (already narrowed so the whole gift
        // fits with ~20 pt of drift room), picked by width, preferring ones the sack can reach on
        // screen; with no target, anywhere along the bottom. The sack lets go on screen.
        let onScreen = { (r: ClosedRange<Float>) in (max(r.lowerBound, Float(s.minX) + 30 + drift), min(r.upperBound, Float(s.maxX) - 30 + drift)) }
        var pick: ClosedRange<Float> = Float(s.minX) + Float(s.width) * 0.1 ... Float(s.maxX) - Float(s.width) * 0.1
        if target != nil {
            let reachable = spans.filter { let (a, b) = onScreen($0); return a <= b }
            let pool = reachable.isEmpty ? spans : reachable
            var r = Float.random(in: 0..<pool.reduce(0) { $0 + $1.upperBound - $1.lowerBound + 1 })
            for span in pool {
                pick = span
                r -= span.upperBound - span.lowerBound + 1
                if r < 0 { break }
            }
        }
        let (rlo, rhi) = onScreen(pick)
        let dropX = rlo <= rhi ? Float.random(in: rlo...rhi) : (pick.lowerBound + pick.upperBound) / 2
        if sp.debugLog, let t = target {
            print("Santa: \(t.key) spans x \(Int(t.x))–\(Int(t.x + t.width)); exposed, gift-sized: \(spans.map { "\(Int($0.lowerBound))–\(Int($0.upperBound))" })")
        }
        flight = Flight(t0: now, screen: si, y0: y0, x0: x0, dir: dir, dropX: dropX, release: dropX - drift, target: target?.key)
        return true
    }

    /// Where reindeer i is in its stride, 0..1 (0 = the push-off, legs stretched: frame 0).
    static func stride(_ i: Int, _ t: Float) -> Float {
        let s = t * deer[i].rate + deer[i].offset
        return s - s.rounded(.down)
    }

    /// A body's pose in team space at time t (nil = calm): centre and tilt (radians, clockwise, so
    /// nose-up is negative facing right). i = -1 is the sleigh. A reindeer climbs fastest, nose up,
    /// just after the push-off, is highest and level mid-stride, and comes down nose-first to land;
    /// the sleigh rocks with the near rear reindeer's pull, `pullDelay` of a stride later.
    static func pose(_ i: Int, _ t: Float?) -> (center: SIMD2<Float>, angle: Float) {
        let rest = i < 0 ? sleighTL + sleighSize / 2 : deer[i].tl + deerSize / 2
        guard let t else { return (rest, 0) }
        let (phase, bob, tilt, s) = i < 0 ? (sleighPhase, sleighBob, sleighTilt, stride(2, t) - pullDelay)
                                         : (deer[i].phase, bodyBob, bodyPitch, stride(i, t))
        let a = 2 * .pi * (s - 0.125)
        return (rest + SIMD2(0, swellAmp * sin(swell * t - phase) - bob * sin(a)), -tilt * cos(a))
    }

    /// A team member's anchor point in team space: -1 = the mitten, else reindeer i's ring. They move
    /// and tilt with their body. `wave`: time, nil = calm.
    private static func point(_ i: Int, wave t: Float?) -> SIMD2<Float> {
        let calm = pose(i, nil).center, p = pose(i, t)
        return p.center + rot(((i < 0 ? mitten : deer[i].tl + ring) - calm), p.angle)
    }

    /// Reindeer i's gallop frame at flight time t: each runs on its own phase and stride rate, so the
    /// team never moves in lockstep.
    static func gallopFrame(_ i: Int, _ t: Float) -> Int {
        gallop[Int((t * deer[i].rate + deer[i].offset) * 4) % 4]
    }

    /// The sag a rope of length L hangs with when its ends are d apart (parabola: L = d + 8s²/3d).
    static func ropeSag(distance d: Float, length L: Float) -> Float {
        d < L ? (3 * d * (L - d) / 8).squareRoot() : 0
    }

    private func toGlobal(_ f: Flight, _ local: SIMD2<Float>, _ t: Float) -> SIMD2<Float> {
        let ox = f.x0 + f.dir * Self.speed * t
        return SIMD2(ox + f.dir * local.x, f.y0 + 10 * sin(0.5 * t) + local.y)
    }

    private func stepFlight(_ dt: Float, _ sp: Snowpack) {
        guard var f = flight else { return }
        let t = Float(now - f.t0)
        // Ropes: the sag a rope of its length would have is the target of a lightly damped spring,
        // so it sags when the team closes in, pulls straight when it parts, and swings as it settles.
        for (i, r) in Self.ropes.enumerated() {
            let d = simd_length(Self.point(r.1, wave: t) - Self.point(r.0, wave: t))
            let target = Self.ropeSag(distance: d, length: restLength[i])
            var k = f.sag[i]
            k.y += (140 * (target - k.x) - 7 * k.y) * dt
            k.x = max(-2, k.x + k.y * dt)
            f.sag[i] = k
        }
        let sack = toGlobal(f, Self.sack, t)
        if !f.dropped && f.dir * (sack.x - f.release) >= 0 {
            f.dropped = true
            if gifts.count < (testInterval == nil ? Self.maxGifts : 12) {       // tests: room for many drops
                // Square gifts hang nearly level; long ones at a slant (not all the same way).
                let shape = Int.random(in: 0..<Self.giftShapes.count)
                let tilt = shape >= 2 ? Float.random(in: 0.15...0.4) * (Bool.random() ? 1 : -1) : Float.random(in: -0.06...0.06)
                let p = sack + SIMD2(0, 18)
                gifts.append(Gift(id: nextID, shape: shape, wrap: Int.random(in: 0..<Self.wrappings), tilt: tilt, p: p,
                                  anchor: p - SIMD2(0, Self.knotAboveBottom(shape) + Self.canopyAboveKnot(shape)),
                                  v: SIMD2(f.dir * Self.speed * Self.carry, 0), born: now, swayPhase: Float.random(in: 0...6.28), target: f.target, aim: f.dropX))
                nextID += 1
            }
        }
        let s = sp.screens.indices.contains(f.screen) ? sp.screens[f.screen].frame : .zero
        let back = f.x0 + f.dir * Self.speed * t
        let gone = f.dir > 0 ? back > Float(s.maxX) + 10 : back < Float(s.minX) - 10
        flight = gone ? nil : f
    }

    // MARK: Gifts

    private func stepGifts(_ dt: Float, _ sp: Snowpack, wind: Float) {
        var i = 0
        while i < gifts.count {
            var g = gifts[i]
            var keep = true
            switch g.state {
            case .floating:
                let age = Float(now - g.born)
                let prevY = g.p.y
                g.v.x += (wind * Self.windPush - g.v.x) * min(1, Self.carryDecay * dt)   // the sleigh's push dies out; wind takes over
                g.anchor += SIMD2(g.v.x, Self.floatSpeed) * dt
                g.angle = 0.157 * sin(2 * .pi * age / 1.6 + g.swayPhase) * min(1, age / 0.6)   // ±9°
                let knot = g.anchor + rotate(SIMD2(0, Self.canopyAboveKnot(g.shape)), g.angle)
                g.p = knot + rotate(SIMD2(0, Self.knotAboveBottom(g.shape)), g.angle + g.tilt)
                if land(&g, sp, from: prevY) {
                    g.chute = (g.anchor, g.angle, now)
                    g.angle += g.tilt                                     // touches down at its slant, then settles flat
                    g.tilt = 0
                }
            case .falling:
                let prevY = g.p.y
                g.v.y = min(g.v.y + Physics.gravity * dt, Physics.maxFall)
                g.p += g.v * dt
                g.angle *= 1 - min(1, 3 * dt)
                _ = land(&g, sp, from: prevY)
            case .landed(let key, let dx):
                // Rides smooth motion only: a window that closes, leaves, is flicked down or jumps (zoom,
                // full screen, another Space) drops the gift where it was.
                guard let s = sp.surfaces.first(where: { $0.key == key }), let top = sp.snowTop(key, x: Float(s.x) + dx), s.vy < 700,
                      simd_length(SIMD2(Float(s.x) + dx, top) - g.p) < 150 else {
                    g.state = .falling
                    g.v = SIMD2(0, min(0, (sp.surfaces.first { $0.key == key }?.vy ?? 0) * 0.5))
                    break
                }
                g.p = SIMD2(Float(s.x) + dx, top)
                g.angle *= 1 - min(1, 10 * dt)
                if now >= g.nextWiggle { g.wiggleAt = now; g.nextWiggle = now + Double.random(in: 4.5...6) }
                let target: Float = covered(g.p - SIMD2(0, 12), by: sp.surfaces, nearerThan: s.depth) ? 0 : 1
                g.alpha += (target - g.alpha) * min(1, 12 * dt)
                if now - g.landedAt > Self.giftLife { g.state = .fading(now) }
            case .opening(let t0):
                keep = now - t0 < 0.35
            case .fading(let t0):
                g.alpha = max(0, 1 - Float(now - t0))
                keep = g.alpha > 0
            }
            if let c = g.chute, now - c.t0 > 0.45 { g.chute = nil }
            if g.p.y > (sp.screens.map { Float($0.frame.maxY) }.max() ?? 0) + 60 { keep = false }
            if keep { gifts[i] = g; i += 1 } else { gifts.remove(at: i) }
        }
    }

    /// Lands a falling gift on its target's snow top when it crosses it this frame (from `prevY` down):
    /// the chosen window, or with no target the Dock or the screen edge, falling in front of any
    /// windows on the way. A target window that's gone, or whose top it passed (hidden, or moved
    /// up), stops being the target.
    private func land(_ g: inout Gift, _ sp: Snowpack, from prevY: Float) -> Bool {
        if let t = g.target, sp.snowTop(t, x: g.p.x).map({ $0 < prevY - 4 }) ?? true { g.target = nil }
        var best: (y: Float, s: Surface)?
        for s in sp.surfaces {
            switch (g.target, s.key) {
            case (let t?, let k): guard k == t else { continue }
            case (nil, .dock), (nil, .ground): break
            default: continue
            }
            guard let top = sp.snowTop(s.key, x: g.p.x), top > prevY - 0.5, top <= g.p.y, top < best?.y ?? .infinity,
                  !covered(SIMD2(g.p.x, top - 6), by: sp.surfaces, nearerThan: s.depth) else { continue }
            best = (top, s)
        }
        guard let hit = best else { return false }
        g.p.y = hit.y
        if sp.debugLog { print("Santa's gift landed on \(hit.s.key) at x \(Int(g.p.x)) (aimed at \(Int(g.aim)), target \(g.target.map { "\($0)" } ?? "the bottom"))") }
        g.state = .landed(hit.s.key, dx: g.p.x - Float(hit.s.x))
        g.target = nil                                                 // if it falls again: to the bottom
        g.landedAt = now
        g.nextWiggle = now + 1.2
        g.v = .zero
        return true
    }

    private func covered(_ p: SIMD2<Float>, by surfaces: [Surface], nearerThan depth: Float) -> Bool {
        surfaces.contains { s in
            s.height > 0 && s.depth < depth && p.x >= Float(s.x) && p.x < Float(s.x + s.width) && p.y >= Float(s.y) && p.y < Float(s.y + s.height)
        }
    }

    private func rotate(_ v: SIMD2<Float>, _ a: Float) -> SIMD2<Float> { rot(v, a) }

    // MARK: Clicks

    /// Landed gifts that can be clicked: id and box (global points: x, y top-left, w, h).
    var clickable: [(id: Int, rect: CGRect)] {
        gifts.compactMap { g in
            guard case .landed = g.state, g.alpha > 0.5 else { return nil }
            let s = Self.giftSize(g.shape), m = Self.margin
            return (g.id, CGRect(x: CGFloat(g.p.x - s.x / 2 - m), y: CGFloat(g.p.y - s.y - m), width: CGFloat(s.x + 2 * m), height: CGFloat(s.y + m + 4)))
        }
    }

    func setHover(_ id: Int, _ on: Bool) {
        if let i = gifts.firstIndex(where: { $0.id == id }) { gifts[i].hover = on }
    }

    /// The gift pops in a burst of glints. (What comes out of it: next round.)
    func open(_ id: Int) {
        guard let i = gifts.firstIndex(where: { $0.id == id }), case .landed = gifts[i].state else { return }
        gifts[i].state = .opening(now)
        let c = gifts[i].p - SIMD2(0, Self.centreAboveBottom(gifts[i].shape))
        for k in 0..<10 {
            let a = Float(k) / 10 * 2 * .pi + Float.random(in: -0.2...0.2)
            sparks.append(Spark(p: c, v: SIMD2(cos(a), sin(a) - 0.6) * Float.random(in: 110...200), t0: now))
        }
    }

    // MARK: What to draw

    /// Everything to draw this frame, back to front.
    func items(into out: inout [Item]) {
        out.removeAll(keepingCapacity: true)
        if let f = flight {
            let t = Float(now - f.t0)
            let flip = f.dir
            let sp = Self.pose(-1, t), sleighC = toGlobal(f, sp.center, t)
            out.append(.sprite(Sprite(art: Art.sleigh.rawValue, x: sleighC.x, y: sleighC.y, w: flip * Self.sleighSize.x, h: Self.sleighSize.y,
                                      angle: flip * sp.angle)))
            for far in [true, false] {
                for (i, r) in Self.ropes.enumerated() where (r.1 == 0 || r.1 == 1) == far {
                    let a = toGlobal(f, Self.point(r.0, wave: t), t), b = toGlobal(f, Self.point(r.1, wave: t), t)
                    out.append(.rope(Rope(a: a, c: (a + b) / 2 + SIMD2(0, 2 * f.sag[i].x), b: b, far: far)))
                }
                for (i, d) in Self.deer.enumerated() where d.far == far {
                    let frame = Self.gallopFrame(i, t)
                    let p = Self.pose(i, t), c = toGlobal(f, p.center, t)
                    out.append(.sprite(Sprite(art: Art.deer0.rawValue + frame, x: c.x, y: c.y,
                                              w: flip * Self.deerSize.x, h: Self.deerSize.y, angle: flip * p.angle, shade: far ? 0.8 : 1)))
                }
            }
        }
        for g in gifts {
            let size = Self.giftSize(g.shape), chute = Self.chuteSize(g.shape), up = Self.centreAboveBottom(g.shape)
            if let c = g.chute {                                       // folding away after landing
                let k = Float(now - c.t0) / 0.45
                let center = c.anchor + rotate(SIMD2(0, chute.y / 2), c.angle)
                out.append(.sprite(Sprite(art: Art.parachute.rawValue, x: center.x, y: center.y + chute.y * 0.35 * k,
                                          w: chute.x, h: chute.y * (1 - 0.7 * k), angle: c.angle, alpha: 1 - k)))
            }
            var scale: Float = g.hover ? 1.1 : 1
            var alpha = g.alpha
            var angle = g.angle
            var depth: Float = 0
            var resting = 0
            switch g.state {
            case .floating:
                let open = min(1, Float(now - g.born) / 0.3)            // the canopy pops open
                let center = g.anchor + rotate(SIMD2(0, chute.y / 2), g.angle)
                out.append(.sprite(Sprite(art: Art.parachute.rawValue, x: center.x, y: center.y, w: chute.x * open,
                                          h: chute.y * open, angle: g.angle)))
                angle += g.tilt
            case .landed:
                resting = g.id
                let w = Float(now - g.wiggleAt)
                if w < 0.7 { angle += 0.17 * sin(w * 2 * .pi * 3.3) * exp(-w * 4) }
                depth = 0.5
            case .opening(let t0):
                let k = Float(now - t0) / 0.35
                scale *= 1 + 0.4 * k
                alpha *= 1 - k
            default: break
            }
            guard alpha > 0.01 else { continue }
            // The box pivots on its bottom centre.
            let c = g.p + rotate(SIMD2(0, -up * scale), angle)
            out.append(.sprite(Sprite(art: Self.giftArt(g.shape, g.wrap), x: c.x, y: c.y, w: size.x * scale, h: size.y * scale,
                                      angle: angle, alpha: alpha, depth: depth, gift: resting)))
            if resting > 0, now - g.wiggleAt < 0.5 {                       // a glint at the bow
                let k = Float(now - g.wiggleAt) / 0.5, glint = 24 * Self.giftUnit * sin(.pi * k)
                let at = g.p + rotate(SIMD2(6, -Self.knotAboveBottom(g.shape) - 4), angle)
                out.append(.sprite(Sprite(art: Art.sparkle.rawValue, x: at.x, y: at.y, w: glint, h: glint,
                                          angle: k * 1.6, alpha: alpha, gift: resting)))
            }
        }
        for s in sparks {
            let k = Float(now - s.t0) / 0.8, size = 24 * Self.giftUnit * (1 - k) * 0.9
            out.append(.sprite(Sprite(art: Art.sparkle.rawValue, x: s.p.x, y: s.p.y, w: size, h: size, angle: k * 4, alpha: 1 - k * k)))
        }
    }
}

/// v rotated by a radians, clockwise on screen (y down).
private func rot(_ v: SIMD2<Float>, _ a: Float) -> SIMD2<Float> {
    SIMD2(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a))
}
