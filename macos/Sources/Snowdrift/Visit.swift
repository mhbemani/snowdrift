import Foundation
import simd

/// Santa's visit: when it happens, the flying team, the gift's parachute ride, landing, riding a
/// window and the attract animation. A pure model in global points (y down); `VisitView` draws the
/// items it lists. Windows ports this line for line (visit.rs).
///
/// Nothing is rendered between visits. Sprite artwork is baked into the atlas; snowball geometry
/// that does not depend on time is cached once per throw.
@MainActor
final class Visit {
    /// Atlas order (VisitAtlas.rects); the gifts follow, shape × wrapping (`giftArt`).
    enum Art: Int {
        case sleigh, deer0, deer1, deer2, parachute, sparkle
        case snowBottom, snowHead, splat0, splat1, smear, snowball, star, streak
        case cane, burst, glitter0, glitter1, glitter2, glitter3
        case looseBottom, looseMid, buttons, scarf, hat
        case eyes, eyesRound, carrot, carrotStub, carrotUp, carrotDown, hatRed, hatTop, scarfPine, scarfGold
        case twigFork, twigCrook, twigSprig, twigBud, twigSweep, gift
        case slidingSnow = 65, meltDrop   // after 24 gifts and the wishing-star caption
        case splashFlecks
        case snowChip0, snowChip1, snowChip2, snowChip3, snowChip4
    }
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
        var replacesPointer: Bool { art == Art.cane.rawValue && alpha >= 1 }
    }
    /// A rope as a quadratic curve a → b, bent toward c.
    struct Rope: Equatable { var a, c, b: SIMD2<Float>; var far: Bool }
    enum Item: Equatable {
        case sprite(Sprite), rope(Rope)
        case shade(alpha: Float, rect: CGRect)                       // the wishing star's darkened sky (global rect)
        case caption(String, x: Float, y: Float, size: Float, alpha: Float)   // centred text
    }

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

    /// What opening a gift brings, rolled by weight (`--surprise-cycle`: in turn; `--surprise NAME`:
    /// always that one, for tests).
    enum Surprise: String, CaseIterable {
        case snowman, blizzard, snowball, wish, cane

        /// The collection shows the same odds the gift actually uses.
        var chance: Int {
            switch self {
            case .snowman: 30
            case .blizzard, .snowball: 25
            case .wish: 12
            case .cane: 8
            }
        }
    }
    /// Called when a gift brings a surprise (the menu counts them).
    var onSurprise: ((Surprise) -> Void)?

    /// Snowball fight: a snowman pops up at the bottom of the screen, winds up and throws a snowball at
    /// you. It grows as it comes, hits the glass in a big irregular splat, clings, then slides down
    /// leaving a wet smear and drops off the bottom as a pile of snow. Timed by beats from `t0`.
    struct Throw {
        var t0: Double
        var base: SIMD2<Float>               // the snowman's feet
        var stand: (key: SurfaceKey, dx: Float)   // what he stands on (the Dock or the screen edge)
        let hit: SIMD2<Float>                // where the splat lands on the glass
        let splat: Int, spin: Float
        var landed = false                   // the splat has reached the bottom (its snow is down)
        var stays = false                    // after the throw he's a regular snowman (in `snowmen`)
        var look = SnowLook.roll()
        let glass: SnowballGlass

        init(t0: Double, rect: CGRect, base: SIMD2<Float>, stand: (key: SurfaceKey, dx: Float),
             hit: SIMD2<Float>, splat: Int, spin: Float) {
            self.t0 = t0; self.base = base; self.stand = stand
            self.hit = hit; self.splat = splat; self.spin = spin
            glass = SnowballGlass(rect: rect, hit: hit, splat: splat, spin: spin)
        }
    }

    /// Immutable geometry shared by all frames of one throw. No arrays are built while drawing.
    struct SnowballGlass {
        struct Chip { let sprite: Sprite; let offset: SIMD2<Float>; let delay, life, seep: Float }
        struct Patch { let sprite: Sprite; let deposit, life: Float }
        struct Powder { let direction: SIMD2<Float>; let angle, life, gain, size: Float }
        let size, bottom, exitTime, endTime: Float
        let chips: [Chip], patches: [Patch], powder: [Powder]

        init(rect: CGRect, hit: SIMD2<Float>, splat: Int, spin: Float) {
            let size = Float(rect.height) * 0.36, bottom = Float(rect.maxY)
            self.size = size; self.bottom = bottom
            let exit = sqrt(max(0, (bottom + size / 2 + 20 - hit.y) / 17))
            exitTime = exit; endTime = max(exit + 1.3, 6)
            let mirror: Float = splat == Art.splat1.rawValue ? -1 : 1
            chips = Visit.splashChips.enumerated().map { i, chip in
                let offset = rot(SIMD2(chip.x * mirror, chip.y) * size, spin)
                return Chip(sprite: Sprite(art: Art.snowChip0.rawValue + i % 5,
                                           x: hit.x + offset.x, y: hit.y + offset.y,
                                           w: size * chip.z * mirror, h: size * chip.w,
                                           angle: spin + sin(Float(i) * 2.1) * 0.7),
                            offset: offset, delay: 0.1 + Float((i * 7) % 11) * 0.19,
                            life: 1.5 + Float((i * 5) % 9) * 0.3, seep: Float(i % 3) * size * 0.012)
            }
            patches = (0..<15).compactMap { i in
                let deposit = 0.25 + Float(i) * 0.36, distance = Visit.slide(deposit)
                let y = hit.y + distance - size * 0.03
                guard y < bottom else { return nil }
                return Patch(sprite: Sprite(art: Art.smear.rawValue,
                                            x: hit.x + 3 * sin(distance / 85) + size * 0.035 * sin(Float(i) * 2.4), y: y,
                                            w: size * (0.2 + Float(i % 4) * 0.045),
                                            h: size * (0.16 + Float((i * 3) % 5) * 0.035), angle: sin(Float(i) * 1.7) * 0.22),
                             deposit: deposit, life: 1.1 + Float(i % 4) * 0.3)
            }
            powder = (0..<18).map { i in
                let angle = Float(i) * 2.399963 + spin * 3
                return Powder(direction: SIMD2(cos(angle), sin(angle)), angle: angle,
                              life: 0.42 + Float(i % 5) * 0.085, gain: 0.22 + Float(i % 4) * 0.045,
                              size: size * (0.018 + Float(i % 3) * 0.009))
            }
        }
    }
    nonisolated static let throwBeats = (popIn: 0.5, release: 1.3, impact: 2.0, stay: 2.8, slide: 5.0)

    /// Wishing star: the sky darkens, a star streaks across shedding glitter that drifts down while
    /// "Make a wish" fades in, then everything fades back. 10 s.
    struct Wish {
        var t0: Double
        var rect: CGRect
        var from: SIMD2<Float>, to: SIMD2<Float>
        var glitter: [(p: SIMD2<Float>, v: SIMD2<Float>, born: Double, life: Double, size: Float, phase: Float)] = []
        var lastShed = 0.0
    }
    static let wishTime = 10.0

    enum Ball { case bottom, middle, head }
    enum Pose: Equatable { case rest, wave(Float), throwing(angle: Float, holding: Bool) }
    struct Twig {
        let art: Art
        let length, angle: Float

        static func roll() -> Twig {
            let shapes: [Art] = [.twigFork, .twigCrook, .twigSprig, .twigBud, .twigSweep]
            return Twig(art: shapes[Int.random(in: shapes.indices)], length: .random(in: 0.82...1.12), angle: .random(in: -0.86...0.26))
        }
    }

    /// Roll once, including for the thrower. Body and head have their own points per SVG unit.
    struct SnowLook {
        let body, head: Float
        let turn, tilt, eyeY, spacing: Float  // -1 left ... 0 forward ... 1 right; tilt in radians
        let eyes, nose: Art
        let scarf, hat: Art?
        let buttons: Bool
        let back, front: Twig

        static func roll() -> SnowLook {
            let body = Visit.snowUnit * Float.random(in: 0.82...1.15)
            return SnowLook(body: body, head: body * Float.random(in: 0.86...1.12),
                            turn: .random(in: -1...1), tilt: .random(in: -0.12...0.12),
                            eyeY: .random(in: -3...1), spacing: .random(in: 0.85...1.13),
                            eyes: Bool.random() ? .eyes : .eyesRound,
                            nose: [.carrot, .carrotStub, .carrotUp, .carrotDown][Int.random(in: 0..<4)],
                            scarf: Int.random(in: 0..<100) < 20 ? [.scarf, .scarfPine, .scarfGold].randomElement() : nil,
                            hat: Int.random(in: 0..<100) < 12 ? [.hat, .hatRed, .hatTop].randomElement() : nil,
                            buttons: Int.random(in: 0..<100) < 25, back: .roll(), front: .roll())
        }

        var side: Float { turn < 0 ? -1 : 1 }
        // Keep the chin on the scarf even when the head and body have different sizes.
        var headUp: Float { 42 * body + 25 * head }

        // The throwing twig pivots at the shoulder. Release from the same spot as the held ball.
        private static let shoulder = SIMD2<Float>(25, 8)    // relative to the middle ball
        static let windUp: Float = -1.15
        static let ballSize: Float = 19
        private func grip(at angle: Float) -> SIMD2<Float> { Self.shoulder + rot([25 * front.length + 5, 0], angle) }
        var hand: SIMD2<Float> {
            let p = grip(at: Self.windUp)
            return SIMD2(p.x * side, p.y - 36) * body
        }

        func hit(_ local: SIMD2<Float>) -> Bool {
            let belly = simd_length(local + SIMD2(0, 23 * body)) < 36 * body
            let face = simd_length(local - SIMD2(2 * side * head, -headUp)) < 29 * head
            return local.y <= 4 * body && (belly || face)
        }

        func part(_ ball: Ball, at p: SIMD2<Float>, pose: Pose, face: Face = Face(), loose: Bool = false,
                  squash: Float = 1, angle: Float = 0, alpha: Float = 1, resting: Int = 0, into out: inout [Item]) {
            let scale = (ball == .head ? head : body) * squash
            let rotation = ball == .head ? angle + tilt + face.gaze.x * 0.065 : angle
            func layer(_ a: Art, size: SIMD2<Float>, offset: SIMD2<Float> = .zero, turnBy: Float = 0) {
                let c = offset == .zero ? p : p + rot(SIMD2(offset.x * side, offset.y) * scale, rotation)
                out.append(.sprite(Sprite(art: a.rawValue, x: c.x, y: c.y, w: size.x * scale * side, h: size.y * scale,
                                          angle: rotation + side * turnBy, alpha: alpha, gift: resting)))
            }
            switch ball {
            case .bottom:
                if loose { layer(.looseBottom, size: [46, 46]) }
                else { layer(.snowBottom, size: [76, 68]) }
            case .middle:
                if loose { layer(.looseMid, size: [48, 48]) }
                let lift: Float = switch pose {
                case .wave(let amount): front.angle + amount * (Self.windUp - 0.85 * front.angle)
                case .throwing(let angle, _): angle
                case .rest: front.angle
                }
                // Move the roots inwards on the smaller, detached ball. Both twigs spin with it.
                layer(back.art, size: [-64 * back.length, 24], offset: [loose ? -18 : -24, 9], turnBy: -back.angle)
                layer(front.art, size: [64 * front.length, 24], offset: loose ? [18, 8] : Self.shoulder, turnBy: lift)
                if case .throwing(_, true) = pose { layer(.snowball, size: SIMD2(repeating: Self.ballSize), offset: grip(at: lift)) }
                if buttons { layer(.buttons, size: [104, 80]) }
                if let scarf { layer(scarf, size: [104, 80]) }
            case .head:
                layer(.snowHead, size: [60, 88])
                // Only the face turns. Work in the head's mirrored coordinates so the hat,
                // lighting, twigs and throwing hand never swap sides as the pointer crosses.
                let yaw = max(-1, min(1, (turn + face.gaze.x) * side))
                let y = eyeY + 3 * face.gaze.y
                layer(eyes, size: [28 * spacing, 14 * face.open], offset: [2 + 7.5 * yaw, y])
                // The carrot art is rooted at x = -12. Near straight ahead centre the visible
                // tip instead, so even the short, off-centre carrot doesn't jump as it flips.
                let length = (0.28 + 0.72 * abs(yaw)) * (yaw < 0 ? -1 : 1)
                let centre: Float = nose == .carrotStub ? 7 : (nose == .carrotUp ? 0 : 3)
                let reach = length * (centre + (12 - centre) * min(1, abs(yaw) * 4))
                layer(nose, size: [32 * length, 20], offset: [2 + 2 * yaw + reach, y + 8.8])
                if let hat { layer(hat, size: [60, 88]) }
            }
        }

        func draw(at base: SIMD2<Float>, pose: Pose, face: Face = Face(), squash: Float, alpha: Float = 1, resting: Int = 0, into out: inout [Item]) {
            part(.bottom, at: base - SIMD2(0, 30 * body * squash), pose: pose, squash: squash, alpha: alpha, resting: resting, into: &out)
            part(.middle, at: base - SIMD2(0, 36 * body * squash), pose: pose, squash: squash, alpha: alpha, resting: resting, into: &out)
            part(.head, at: base - SIMD2(0, headUp * squash), pose: pose, face: face, squash: squash, alpha: alpha, resting: resting, into: &out)
        }
    }

    /// One soft body while standing; a push separates it into two balls plus the head.
    struct Snowman {
        enum State: Equatable { case standing(SurfaceKey, dx: Float), falling, melting(Double) }
        var id: Int, state: State
        var p: SIMD2<Float>                  // bottom centre
        var v = SIMD2<Float>.zero
        var born: Double, waveAt = -10.0, nextWave = 0.0
        var look = SnowLook.roll()
        var face = Face()
        var gazeVelocity = SIMD2<Float>.zero
        var blinkAge = Double.random(in: 1.8...4.2)
        var nearby = false
    }
    /// A snowball knocked off a snowman: tumbles, then shatters into snow where it lands.
    struct Piece {
        var ball: Ball, look: SnowLook, pose: Pose, face: Face, p: SIMD2<Float>, v: SIMD2<Float>
        var angle: Float = 0, spin: Float = 0
        var radius: Float, snow: Float       // the ball's radius; how much snow it leaves (points²)
        var key: SurfaceKey?                 // the window it stood on (it may land back on it)
    }
    nonisolated static let snowUnit: Float = 0.8
    static let snowmanLife = 240.0
    static let pushGuard = 2.0                          // a new snowman can't be knocked over (the opening click)
    static let blizzardTime = 37.5

    private(set) var flight: Flight?
    private(set) var gifts: [Gift] = []
    private var sparks: [Spark] = []
    private(set) var snowmen: [Snowman] = []
    private var pieces: [Piece] = []
    private var blizzardAt: Double?
    private var pitches: [Throw] = []
    private var wish: Wish?
    private var lastPointer: SIMD2<Float>?
    private var cane: Cane?
    private var dust: [Dust] = []
    private var opened: [(Surprise, SIMD2<Float>, SurfaceKey)] = []   // waiting for the next frame (needs the snowpack)
    var cycleSurprises = false
    var forcedSurprise: Surprise?
    private var surpriseTurn = 0
    /// `--auto-open S` (tests): landed gifts open themselves after S seconds; snowmen get pushed over
    /// 3 s after that.
    var autoOpen: Double?
    var enabled = true
    var reduceMotion = false
    /// `--santa-every S` (tests): a visit every S seconds instead of every 20–45 minutes.
    var testInterval: Double?
    /// How often Santa comes: 1 = every 20–45 minutes, 2 = half as often, 0.5 = twice as often.
    var spacing: Double = 1
    private var nextAt: Double?
    private(set) var requested = false        // Send Santa Now: comes even with visits turned off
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

    /// Positions sampled across a pause or a change of screen coordinates aren't a push.
    func resetPointerTracking() { lastPointer = nil }

    /// --snowman-demo: start with one regular snowman, without opening a gift or changing counts.
    func demoSnowman(in sp: Snowpack, now: Double) {
        guard !sp.screens.isEmpty else { return }
        let s = sp.surfaces.first { $0.key == .dock } ?? sp.screenBottom(0)
        let dx = Float(s.width) / 2, x = Float(s.x) + dx
        let p = SIMD2(x, sp.snowTop(s.key, x: x) ?? Float(s.y))
        snowmen.append(Snowman(id: nextID, state: .standing(s.key, dx: dx), p: p, born: now, nextWave: now + 1.5))
        nextID += 1
    }

    /// A repeatable art review, without a delivery or a collection write.
    func demoSnowball(in sp: Snowpack, now: Double) {
        guard let screen = sp.screens.first else { return }
        let r = screen.frame
        let s = sp.surfaces.first { $0.key == .dock } ?? sp.screenBottom(0)
        let x = Float(s.x) + Float(s.width) * 0.37
        let base = SIMD2(x, sp.snowTop(s.key, x: x) ?? Float(s.y))
        var pitch = Throw(t0: now, rect: r, base: base, stand: (s.key, x - Float(s.x)),
                          hit: SIMD2(Float(r.minX + r.width * 0.53), Float(r.minY + r.height * 0.32)),
                          splat: Art.splat0.rawValue, spin: -0.09)
        pitch.look = SnowLook(body: Self.snowUnit, head: Self.snowUnit, turn: 0.3, tilt: -0.025, eyeY: -1, spacing: 1,
                              eyes: .eyes, nose: .carrot, scarf: .scarf, hat: nil, buttons: false,
                              back: Twig(art: .twigSprig, length: 0.94, angle: -0.4),
                              front: Twig(art: .twigFork, length: 1, angle: -0.2))
        pitches.append(pitch)
    }

    var isActive: Bool { flight != nil || !gifts.isEmpty || !sparks.isEmpty || !snowmen.isEmpty || !pieces.isEmpty || blizzardAt != nil
        || !pitches.isEmpty || wish != nil || cane != nil || !dust.isEmpty }

    /// Run once to schedule the first visit, then sleep between visits. Check *before* stepping:
    /// the last active frame still has to clear the layers, blizzard and pointer replacement.
    func needsFrame(at time: Double) -> Bool {
        guard let nextAt else { return true }
        return isActive || ((enabled || requested) && time >= nextAt)
    }

    /// The blizzard surprise, 0...1: fades in over 2 s, out over the last 4 (37.5 s in all). The renderer adds heavy,
    /// windy flakes by this much and the piles grow faster.
    var blizzard: Float {
        guard let t0 = blizzardAt else { return 0 }
        let t = Float(now - t0), T = Float(Self.blizzardTime)
        return max(0, min(1, t / 2, (T - t) / 4))
    }

    // MARK: Frame

    func frame(now: Double, snowpack sp: Snowpack, wind: Float, pointer: SIMD2<Float>?) {
        let dt = Float(min(now - last, Physics.maxFrameStep))
        guard now - last > 0.004 else { return }
        last = now
        self.now = now
        if nextAt == nil { nextAt = now + Double.random(in: Self.firstVisit) * 60 }
        if flight == nil, enabled || requested, let at = nextAt, now >= at {
            requested = false
            nextAt = now + (testInterval ?? Double.random(in: Self.between) * 60 * spacing)
            if !start(sp, wind: wind) {                                           // all screens in full screen: try in a minute
                nextAt = now + (testInterval == nil ? 60 : 1)
                if sp.debugLog { print("Santa: every screen is in full screen; trying again later") }
            } else if sp.debugLog, let f = flight {
                print("Santa: flying \(f.dir > 0 ? "right" : "left") over screen \(f.screen) at y \(Int(f.y0)), drop at x \(Int(f.dropX)) onto \(f.target.map { "\($0)" } ?? "the bottom")")
            }
        }
        if flight != nil { stepFlight(dt, sp) }
        stepGifts(dt, sp, wind: wind)
        for (surprise, p, key) in opened { begin(surprise, at: p, on: key, sp) }
        opened.removeAll()
        stepSnowmen(dt, sp, pointer: pointer)
        stepPieces(dt, sp)
        stepThrows(dt, sp)
        stepWish(dt)
        stepCane(dt, sp, pointer: pointer)
        if let t0 = blizzardAt, now - t0 > Self.blizzardTime { blizzardAt = nil }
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
                guard let s = sp.visitSurface(key), let top = sp.snowTop(key, x: Float(s.x) + dx), s.vy < 700,
                      simd_length(SIMD2(Float(s.x) + dx, top) - g.p) < 150 else {
                    g.state = .falling
                    g.v = SIMD2(0, min(0, (sp.surfaces.first { $0.key == key }?.vy ?? 0) * 0.5))
                    break
                }
                g.p = SIMD2(Float(s.x) + dx, top)
                g.angle *= 1 - min(1, 10 * dt)
                if now >= g.nextWiggle { g.wiggleAt = now; g.nextWiggle = now + Double.random(in: 4.5...6) }
                let target: Float = covered(g.p - SIMD2(0, 12), on: s, sp) ? 0 : 1
                g.alpha += (target - g.alpha) * min(1, 12 * dt)
                if now - g.landedAt > Self.giftLife { g.state = .fading(now) }
                if let a = autoOpen, now - g.landedAt > a { opened.append((roll(), g.p, key)); popAt(g); g.state = .opening(now) }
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
        guard let hit = landing(x: g.p.x, from: prevY, to: g.p.y, target: g.target, sp) else { return false }
        g.p.y = hit.y
        if sp.debugLog { print("Santa's gift landed on \(hit.s.key) at x \(Int(g.p.x)) (aimed at \(Int(g.aim)), target \(g.target.map { "\($0)" } ?? "the bottom"))") }
        g.state = .landed(hit.s.key, dx: g.p.x - Float(hit.s.x))
        g.target = nil                                                 // if it falls again: to the bottom
        g.landedAt = now
        g.nextWiggle = now + 1.2
        g.v = .zero
        return true
    }

    /// The snow top something falling at x crosses between prevY and y: on `target` if given, else the
    /// Dock or the screen edge (falling in front of windows), skipping tops hidden by nearer windows.
    private func landing(x: Float, from prevY: Float, to y: Float, target: SurfaceKey?, _ sp: Snowpack) -> (y: Float, s: Surface)? {
        var best: (y: Float, s: Surface)?
        func consider(_ s: Surface) {
            guard let top = sp.snowTop(s.key, x: x), top > prevY - 0.5, top <= y, top < best?.y ?? .infinity,
                  !covered(SIMD2(x, top - 6), on: s, sp) else { return }
            best = (top, s)
        }
        if let target {
            if let s = sp.visitSurface(target) { consider(s) }
        } else {
            if let dock = sp.visitSurface(.dock) { consider(dock) }
            for i in sp.screens.indices { consider(sp.screenBottom(i)) }
        }
        return best
    }

    private func covered(_ p: SIMD2<Float>, on surface: Surface, _ sp: Snowpack) -> Bool {
        if case .window = surface.key {
            return !surface.visible(at: p.x) || sp.covered(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)), nearerThan: surface.depth)
        }
        // Edge deliveries can still land in front of a maximized app when no ledges are enabled.
        return sp.surfaces.contains { s in
            s.height > 0 && s.depth < surface.depth && p.x >= Float(s.x) && p.x < Float(s.x + s.width) && p.y >= Float(s.y) && p.y < Float(s.y + s.height)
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

    /// Everything that rests in one place for a while, each drawn in its own small window: landed gifts
    /// (which take clicks) and standing snowmen.
    var resting: [(id: Int, rect: CGRect, clicks: Bool)] {
        clickable.map { ($0.id, $0.rect, true) } + snowmen.compactMap { f in
            if case .falling = f.state { return nil }
            let b = SIMD2(104 * f.look.body, f.look.headUp + 44 * f.look.head), m: Float = 8
            return (f.id, CGRect(x: CGFloat(f.p.x - b.x / 2 - m), y: CGFloat(f.p.y - b.y - m), width: CGFloat(b.x + 2 * m), height: CGFloat(b.y + m + 4)), false)
        }
    }

    func setHover(_ id: Int, _ on: Bool) {
        if let i = gifts.firstIndex(where: { $0.id == id }) { gifts[i].hover = on }
    }

    /// A click on a gift: it pops and brings a surprise.
    func open(_ id: Int) {
        guard let i = gifts.firstIndex(where: { $0.id == id }), case .landed(let key, _) = gifts[i].state else { return }
        opened.append((roll(), gifts[i].p, key))
        popAt(gifts[i])
        gifts[i].state = .opening(now)
    }

    private func popAt(_ g: Gift) {
        let c = g.p - SIMD2(0, Self.centreAboveBottom(g.shape))
        for k in 0..<10 {
            let a = Float(k) / 10 * 2 * .pi + Float.random(in: -0.2...0.2)
            sparks.append(Spark(p: c, v: SIMD2(cos(a), sin(a) - 0.6) * Float.random(in: 110...200), t0: now))
        }
    }

    private func roll() -> Surprise {
        if let s = forcedSurprise { return s }
        if cycleSurprises { defer { surpriseTurn += 1 }; return Surprise.allCases[surpriseTurn % Surprise.allCases.count] }
        var r = Int.random(in: 0..<100)
        for s in Surprise.allCases { r -= s.chance; if r < 0 { return s } }
        return .snowman
    }

    // MARK: Surprises

    /// Look a point inside the gift: its base can sit exactly on the seam above another screen.
    private func giftScreen(at p: SIMD2<Float>, _ sp: Snowpack) -> Int? {
        let point = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y) - 1)
        return sp.screens.firstIndex { $0.frame.contains(point) } ?? sp.screens.indices.first
    }

    private func begin(_ surprise: Surprise, at p: SIMD2<Float>, on key: SurfaceKey, _ sp: Snowpack) {
        if sp.debugLog { print(String(format: "[%.1f] ", now) + "Santa's gift opened: \(surprise) at x \(Int(p.x)) on \(key)") }
        onSurprise?(surprise)
        switch surprise {
        case .snowman:
            let state: Snowman.State = sp.visitSurface(key).map { .standing(key, dx: p.x - Float($0.x)) } ?? .falling
            snowmen.append(Snowman(id: nextID, state: state, p: p, born: now, nextWave: now + 1.5))
            nextID += 1
        case .blizzard:
            blizzardAt = now
        case .snowball:
            startThrow(near: p, sp)
        case .wish:
            if let si = giftScreen(at: p, sp) {
                let r = sp.screens[si].frame, dir: Float = Bool.random() ? 1 : -1
                let y0 = Float(r.minY) + Float(r.height) * Float.random(in: 0.12...0.22)
                let a = SIMD2(Float(dir > 0 ? r.minX : r.maxX) - dir * 60, y0)
                let b = SIMD2(Float(r.midX) + dir * Float(r.width) * 0.32, y0 + Float(r.height) * 0.22)
                wish = Wish(t0: now, rect: r, from: a, to: b)
            }
        case .cane:
            cane = Cane(t0: now)
        }
    }

    // MARK: Snowball fight

    /// The thrower stands on the Dock if there is one on this screen, else at the very bottom.
    private func startThrow(near p: SIMD2<Float>, _ sp: Snowpack) {
        guard let si = giftScreen(at: p, sp) else { return }
        let r = sp.screens[si].frame
        let dock = sp.surfaces.first { $0.key == .dock && r.contains(CGPoint(x: $0.x + $0.width / 2, y: $0.y)) }
        let x: Float, y: Float, stand: (key: SurfaceKey, dx: Float)
        if let d = dock, let top = sp.snowTop(.dock, x: Float(d.x + d.width / 2)) {
            x = Float(d.x) + Float(d.width) * Float.random(in: 0.2...0.8)
            y = sp.snowTop(.dock, x: x) ?? top
            stand = (.dock, x - Float(d.x))
        } else {
            x = Float(r.minX) + Float(r.width) * Float.random(in: 0.2...0.8)
            y = sp.snowTop(.ground(si), x: x) ?? Float(r.maxY)
            stand = (.ground(si), x - Float(r.minX))
        }
        let hit = SIMD2(Float(r.minX) + Float(r.width) * Float.random(in: 0.25...0.75), Float(r.minY) + Float(r.height) * Float.random(in: 0.25...0.42))
        pitches.append(Throw(t0: now, rect: r, base: SIMD2(x, y), stand: stand, hit: hit, splat: Bool.random() ? Art.splat0.rawValue : Art.splat1.rawValue,
                            spin: Float.random(in: -0.25...0.25)))
    }

    /// How far a splat has slid down the glass at time t since impact: it clings, then slides, slowly
    /// at first (wet snow letting go) and faster as it goes.
    nonisolated private static func slide(_ t: Float) -> Float { t < 0 ? 0 : 0.5 * 34 * t * t }

    private func stepThrows(_ dt: Float, _ sp: Snowpack) {
        var i = 0
        while i < pitches.count {
            var th = pitches[i]
            if !th.stays, now - th.t0 >= Self.throwBeats.stay {               // he stays, like the other snowmen
                th.stays = true
                snowmen.append(Snowman(id: nextID, state: .standing(th.stand.key, dx: th.stand.dx), p: th.base, born: now, nextWave: now + 3, look: th.look))
                nextID += 1
            }
            let t = Float(now - th.t0) - Float(Self.throwBeats.slide)
            let size = th.glass.size
            let y = th.hit.y + Self.slide(t)
            if !th.landed, y + size * 0.3 > th.glass.bottom {               // reaches the bottom: its snow piles up there
                th.landed = true
                for k in 0..<3 { sp.burst(x: th.hit.x + Float(k - 1) * size * 0.18, y: th.glass.bottom - 4, mass: 260, speed: 0.35) }
            }
            if t > th.glass.endTime { pitches.remove(at: i); continue } // let residue and small chips melt completely
            pitches[i] = th
            i += 1
        }
    }

    // Unequal Cartesian clusters, not samples of a ring. Offsets and sizes are in splat units.
    nonisolated private static let splashChips: [SIMD4<Float>] = [
        SIMD4(-0.37, -0.15, 0.054, 0.033),
        SIMD4(-0.415, -0.19, 0.018, 0.014),
        SIMD4(-0.31, -0.07, 0.022, 0.032),
        SIMD4(-0.22, -0.34, 0.029, 0.046),
        SIMD4(-0.18, -0.37, 0.012, 0.018),
        SIMD4(-0.035, -0.41, 0.046, 0.03),
        SIMD4(0.15, -0.29, 0.015, 0.012),
        SIMD4(0.38, -0.18, 0.066, 0.028),
        SIMD4(0.43, -0.2, 0.016, 0.018),
        SIMD4(0.3, -0.11, 0.023, 0.014),
        SIMD4(0.37, 0.06, 0.033, 0.055),
        SIMD4(0.25, 0.25, 0.039, 0.021),
        SIMD4(0.11, 0.34, 0.02, 0.045),
        SIMD4(-0.16, 0.33, 0.018, 0.019),
        SIMD4(-0.23, 0.26, 0.056, 0.034),
        SIMD4(-0.36, 0.17, 0.024, 0.016),
        SIMD4(-0.39, 0.21, 0.017, 0.03),
        SIMD4(-0.22, 0.08, 0.016, 0.012),
    ]

    private func appendSplashChips(_ th: Throw, age: Float, sinceSlide since: Float, into out: inout [Item]) {
        guard since < 6 else { return }
        let expansion: Float = reduceMotion || age >= 1 ? 1 : 1 - 0.2 * exp(-22 * age)
        if expansion == 1 && since <= 0.1 {
            for chip in th.glass.chips { out.append(.sprite(chip.sprite)) }
            return
        }
        for chip in th.glass.chips {
            let elapsed = since - chip.delay
            guard elapsed < chip.life else { continue }
            var sprite = chip.sprite
            if expansion != 1 {
                sprite.x = th.hit.x + chip.offset.x * expansion
                sprite.y = th.hit.y + chip.offset.y * expansion
            }
            // The clinging fragment is a cached sprite until its own melt starts.
            if elapsed > 0 {
                let q = elapsed / chip.life
                let melt = q * q * (3 - 2 * q)
                guard melt < 1 else { continue }
                let shrink = 1 - 0.92 * melt
                sprite.w *= shrink; sprite.h *= shrink
                sprite.y += chip.seep * melt * melt
                sprite.alpha = pow(1 - melt, 1.3)
            }
            out.append(.sprite(sprite))
        }
    }

    private func throwItems(into out: inout [Item]) {
        for th in pitches {
            let t = Float(now - th.t0), b = Self.throwBeats
            let size = th.glass.size
            // Snow on glass: crush, settle, sag, then a heavy lower lip slips away.
            // Time-based geometry stays consistent at low and high refresh rates.
            if t >= Float(b.impact) {
                let k = t - Float(b.impact)
                let since = t - Float(b.slide)
                func ease(_ value: Float) -> Float {
                    let v = min(1, max(0, value))
                    return v * v * (3 - 2 * v)
                }
                // One drawing all the way down: soften and stretch before it releases.
                let slip = ease((since + 0.8) / 2.4)
                let d = Self.slide(since)
                let y = th.hit.y + d
                let room: Float = th.glass.bottom + size * 0.2 - y
                let fade: Float = max(0, min(1, room / (size * 0.5)))
                let glassFade: Float = since <= th.glass.exitTime ? 1 : 1 - ease((since - th.glass.exitTime) / 1.3)
                // Positions, sizes, rotations and lifetimes were fixed when the throw began.
                if since > 0.25 && glassFade > 0 {
                    for patch in th.glass.patches {
                        let age = since - patch.deposit
                        guard age > 0, age - 0.3 < patch.life else { continue }
                        var sprite = patch.sprite
                        sprite.alpha = ease(age / 0.3) * (1 - ease((age - 0.3) / patch.life)) * 0.7 * glassFade
                        out.append(.sprite(sprite))
                    }
                }
                // Melt beads break free before the packed snow loses its grip.
                if k > 1.2 && glassFade > 0 {
                    for i in 0..<3 {
                        let age = k - 1.2 - Float(i) * 0.36
                        guard age > 0 else { continue }
                        let dx = Float(i - 1) * size * 0.19
                        let dropY = th.hit.y + size * 0.24 + 12 * age + 13 * age * age
                        guard dropY < th.glass.bottom else { continue }
                        out.append(.sprite(Sprite(art: Art.meltDrop.rawValue, x: th.hit.x + dx, y: dropY, w: size * 0.035,
                                                  h: size * (0.065 + min(0.025, age * 0.006)), alpha: min(1, age * 5) * glassFade * 0.7)))
                    }
                }
                if fade > 0 {
                    let drift: Float = d == 0 ? 0 : 3 * sin(d / 85) * slip
                    let spread: Float = reduceMotion || k >= 2 ? 1 : 1 - 0.48 * exp(-18 * k) + 0.12 * sin(25 * k) * exp(-9 * k)
                    let sag = ease((k - 0.4) / 2.6)
                    let width = size * spread * (1 - 0.065 * slip)
                    let height = size * (0.94 + 0.06 * spread + 0.03 * sag + 0.16 * slip)
                    out.append(.sprite(Sprite(art: th.splat, x: th.hit.x + drift, y: y, w: width, h: height,
                                              angle: th.spin * (1 - slip * 0.6), alpha: fade)))
                }
                appendSplashChips(th, age: k, sinceSlide: since, into: &out)
                // The impact puff only exists for 0.76 s; its flight directions are cached.
                if !reduceMotion && k < 0.76 {
                    let expansion = 1 - exp(-5 * k), gravity = size * 0.35 * k * k
                    for powder in th.glass.powder {
                        guard k < powder.life else { continue }
                        let radius = size * (0.18 + powder.gain * expansion)
                        let p = th.hit + SIMD2(powder.direction.x * radius, powder.direction.y * radius * 0.78 + gravity)
                        let s = powder.size * (1 - 0.35 * k / powder.life)
                        out.append(.sprite(Sprite(art: Art.looseMid.rawValue, x: p.x, y: p.y, w: s, h: s * 0.8,
                                                  angle: powder.angle + k * 2, alpha: 1 - ease(k / powder.life))))
                    }
                }
            }
            // The thrower: pops up, winds up, throws; then he stays as a regular snowman (`snowmen`).
            if !th.stays {
                let squash = min(1, t / Float(b.popIn))
                let pose = th.look.throwPose(at: t, reduceMotion: reduceMotion)
                th.look.draw(at: th.base, pose: pose, squash: squash, into: &out)
            }
            // The snowball flying at you: from his hand to the glass, growing as it comes.
            if t >= Float(b.release) && t < Float(b.impact) {
                let k = (t - Float(b.release)) / Float(b.impact - b.release)
                let hand = th.base + th.look.hand
                let toward: SIMD2<Float> = (th.hit - hand) * k
                let arc = SIMD2<Float>(0, 90 * sin(Float.pi * k))
                let p = hand + toward - arc
                let s = SnowLook.ballSize * th.look.body / (1 - 0.82 * k)
                out.append(.sprite(Sprite(art: Art.snowball.rawValue, x: p.x, y: p.y, w: s * th.look.side, h: s, angle: k * 6)))
            }
        }
    }

    // MARK: Wishing star

    private func stepWish(_ dt: Float) {
        guard var w = wish else { return }
        let t = now - w.t0
        if t > Self.wishTime { wish = nil; return }
        // The star crosses from 1 s to 3.4 s, shedding glitter that drifts down and twinkles.
        if t > 1, t < 3.4, now - w.lastShed > 0.018 {
            w.lastShed = now
            let head = w.from + (w.to - w.from) * Float((t - 1) / 2.4)
            w.glitter.append((head + SIMD2(Float.random(in: -8...8), Float.random(in: -8...8)),
                              SIMD2(Float.random(in: -10...10), Float.random(in: 6...18)), now, Double.random(in: 4...7),
                              Float.random(in: 7...15), Float.random(in: 0...6.28)))
        }
        for i in w.glitter.indices {
            w.glitter[i].v.y += 3 * dt
            w.glitter[i].p += w.glitter[i].v * dt
        }
        w.glitter.removeAll { now - $0.born > $0.life }
        wish = w
    }

    private func wishItems(into out: inout [Item]) {
        guard let w = wish else { return }
        let t = Float(now - w.t0), T = Float(Self.wishTime)
        let dark = 0.55 * max(0, min(1, t / 1.2, (T - t) / 2))
        out.append(.shade(alpha: dark, rect: w.rect))
        for g in w.glitter {                                            // twinkling dust
            let age = Float(now - g.born), life = Float(g.life)
            let a = max(0, min(1, age / 0.3, (life - age) / 1.5)) * (0.55 + 0.45 * sin(age * 7 + g.phase))
            out.append(.sprite(Sprite(art: Art.sparkle.rawValue, x: g.p.x, y: g.p.y, w: g.size, h: g.size, angle: age * 0.8, alpha: a)))
        }
        if t > 1, t < 3.4 {                                             // the star and its trail
            let k = (t - 1) / 2.4
            let head = w.from + (w.to - w.from) * k
            let dir = simd_normalize(w.to - w.from), len: Float = 400
            let mid = head - dir * len / 2
            let fade = min(1, k * 5, (1 - k) * 5)
            out.append(.sprite(Sprite(art: Art.streak.rawValue, x: mid.x, y: mid.y, w: len, h: 28, angle: atan2(dir.y, dir.x), alpha: fade)))
            out.append(.sprite(Sprite(art: Art.star.rawValue, x: head.x, y: head.y, w: 76, h: 76, angle: t * 2, alpha: fade)))
        }
        let text = max(0, min(1, (t - 2.6) / 1.4, (T - 0.8 - t) / 1.6))
        if text > 0 {
            out.append(.caption("Make a wish", x: Float(w.rect.midX), y: Float(w.rect.midY) - Float(w.rect.height) * 0.05, size: 52, alpha: text))
        }
    }

    /// Where something resting on `key` at dx sits now, or nil if it should fall: the surface closed,
    /// left, was flicked down, or jumped (zoom, full screen, another Space).
    private func ride(_ key: SurfaceKey, _ dx: Float, from p: SIMD2<Float>, _ sp: Snowpack) -> SIMD2<Float>? {
        guard let s = sp.visitSurface(key), s.vy < 700, let top = sp.snowTop(key, x: Float(s.x) + dx) else { return nil }
        let at = SIMD2(Float(s.x) + dx, top)
        return simd_length(at - p) < 150 ? at : nil
    }

    private func stepSnowmen(_ dt: Float, _ sp: Snowpack, pointer: SIMD2<Float>?) {
        guard !snowmen.isEmpty else { lastPointer = nil; return }
        let bottom = (sp.screens.lazy.map { Float($0.frame.maxY) }.max() ?? 0) + 60
        let pointerV = pointer.flatMap { m in lastPointer.map { (m - $0) / dt } } ?? .zero
        let speedSquared = simd_length_squared(pointerV)
        lastPointer = pointer
        var i = 0
        while i < snowmen.count {
            var f = snowmen[i]
            var keep = true
            switch f.state {
            case .standing(let key, let dx):
                guard let at = ride(key, dx, from: f.p, sp) else { f.state = .falling; f.v = .zero; break }
                f.p = at
                if now - f.born > Self.snowmanLife { f.state = .melting(now); break }
                // Hit the visible body and head, not the smaller loose balls or the twig tips.
                let pushed = now - f.born > Self.pushGuard && speedSquared > 40 * 40 && pointer.map { m in
                    f.look.hit(m - f.p)
                } == true
                let tested = autoOpen.map { now - f.born > $0 + 3 } == true
                if pushed || tested {
                    topple(f, push: tested ? SIMD2(400, -60) : pointerV, key: key)
                    keep = false
                } else {
                    f.react(now: now, dt: dt, pointer: pointer, moving: speedSquared > 0, reduceMotion: reduceMotion)
                }
            case .falling:
                let prevY = f.p.y
                f.v.y = min(f.v.y + Physics.gravity * dt, Physics.maxFall)
                f.p += f.v * dt
                if let hit = landing(x: f.p.x, from: prevY, to: f.p.y, target: nil, sp) {
                    f.p.y = hit.y
                    f.v = .zero
                    f.state = .standing(hit.s.key, dx: f.p.x - Float(hit.s.x))
                }
            case .melting(let t0):
                keep = now - t0 < 2.5
            }
            if f.p.y > bottom { keep = false }
            if keep { snowmen[i] = f; i += 1 } else { snowmen.remove(at: i) }
        }
    }

    /// The snowman's balls fly off with the push, tumbling; each shatters into snow where it lands.
    private func topple(_ f: Snowman, push: SIMD2<Float>, key: SurfaceKey) {
        let base = SIMD2(max(-400, min(400, push.x * 0.35)), max(-300, min(0, push.y * 0.35)))
        let turn: Float = push.x >= 0 ? 1 : -1
        let body = f.look.body, head = f.look.head
        let pose = f.pose(at: now)
        let balls: [(ball: Ball, up: Float, radius: Float, snow: Float)] = [
            (.bottom, 20 * body, 20 * body, 420), (.middle, 36 * body, 22 * body, 260),
            (.head, f.look.headUp, 25 * head, 200)]
        for (k, b) in balls.enumerated() {
            let fk = Float(k)
            let ratio = (b.ball == .head ? head : body) / Self.snowUnit
            pieces.append(Piece(ball: b.ball, look: f.look, pose: pose, face: f.face, p: f.p - SIMD2(0, b.up),
                                v: base * (0.6 + 0.25 * fk) + SIMD2(Float.random(in: -40...40), -(60 + 50 * fk) + Float.random(in: -20...20)),
                                spin: turn * Float.random(in: 2...6), radius: b.radius, snow: b.snow * ratio * ratio, key: key))
        }
    }

    private func stepPieces(_ dt: Float, _ sp: Snowpack) {
        guard !pieces.isEmpty else { return }
        let bottom = (sp.screens.lazy.map { Float($0.frame.maxY) }.max() ?? 0) + 60
        var i = 0
        while i < pieces.count {
            var p = pieces[i]
            var keep = true
            let prevBottom = p.p.y + p.radius
            p.v.y = min(p.v.y + Physics.gravity * dt, Physics.maxFall)
            p.p += p.v * dt
            p.angle += p.spin * dt
            let b = p.p.y + p.radius                                   // shatters where it lands
            if let hit = (p.key.flatMap { landing(x: p.p.x, from: prevBottom, to: b, target: $0, sp) }) ?? landing(x: p.p.x, from: prevBottom, to: b, target: nil, sp) {
                sp.burst(x: p.p.x, y: hit.y - 2, mass: p.snow, speed: 0.45)
                keep = false
            }
            if p.p.y > bottom { keep = false }
            if keep { pieces[i] = p; i += 1 } else { pieces.remove(at: i) }
        }
    }

    // MARK: Magical candy cane

    /// The candy cane stands in for the pointer for 45 s (the controller hides the real one meanwhile:
    /// `CursorHider`). Its click point is on the stick, so where you click never moves. It leans with
    /// the pointer's speed, sheds glitter and real snow (which lands and piles up) as it moves, twinkles
    /// at rest, and a click makes it tap its hook down with a burst.
    struct Cane {
        var t0: Double
        var p = SIMD2<Float>.zero, v = SIMD2<Float>.zero   // the pointer and its smoothed speed (points/s)
        var lean: Float = -0.26, leanV: Float = 0           // starts at caneRest
        var tapAt = -10.0, burst: SIMD2<Float>?             // the last tap, where its hook hit
        var wasDown = true                                  // the click that opened the gift isn't a tap
        var shed: Float = 0, snowShed: Float = 0            // distance moved since the last glitter / snow
        var lastTwinkle = 0.0
    }
    /// A piece of glitter the cane shed.
    struct Dust { var p, v: SIMD2<Float>; var born: Double; var life: Float, size: Float, spin: Float; var art: Int }
    static let caneTime = 45.0
    static let caneUnit: Float = 0.48                       // points per SVG unit: 17 × 47 pt on screen
    static let caneRest: Float = -0.26                      // radians: leaning left like a pointer (-15°)
    private static let caneHot = SIMD2<Float>(30, 48)       // the click point in candy-cane.svg
    private static let caneCentre = SIMD2<Float>(20, 57)    // the image's centre (viewBox 2 8 36 98)
    private static let caneHead = SIMD2<Float>(20, 15)      // the top of the hook
    /// The tap: added to the cane's angle over 0.38 s (lift back, strike, bounce, back); the hook hits at 0.16 s.
    private static let tapKeys: [(t: Float, a: Float)] = [(0, 0), (0.09, 0.47), (0.16, -0.82), (0.22, -0.61), (0.26, -0.70), (0.38, 0)]

    /// Use the click point to select the display. The sprite's centre can be on the other
    /// side of a monitor boundary, or off screen altogether.
    var caneHotspot: CGPoint? { cane.map { CGPoint(x: CGFloat($0.p.x), y: CGFloat($0.p.y)) } }
    /// Ends the cane early (the snow paused, or the menu opened): the real pointer comes back.
    func endCane() { cane = nil }

    private static func tapAngle(_ t: Float) -> Float {
        guard t > 0, t < tapKeys.last!.t else { return 0 }
        let i = tapKeys.lastIndex { $0.t <= t }!
        let (a, b) = (tapKeys[i], tapKeys[i + 1])
        let k = (t - a.t) / (b.t - a.t)
        return a.a + (b.a - a.a) * k * k * (3 - 2 * k)                  // smoothstep between keys
    }

    private func caneAngle(_ c: Cane) -> Float { c.lean + Self.tapAngle(Float(now - c.tapAt)) }
    private func canePoint(_ c: Cane, _ art: SIMD2<Float>) -> SIMD2<Float> {
        c.p + rotate((art - Self.caneHot) * Self.caneUnit, caneAngle(c))
    }

    private func shedDust(at p: SIMD2<Float>, v: SIMD2<Float>, life: ClosedRange<Float> = 0.5...1.1) {
        guard dust.count < 150 else { return }
        dust.append(Dust(p: p, v: v, born: now, life: Float.random(in: life), size: Float.random(in: 4...8),
                         spin: Float.random(in: -4...4), art: Art.glitter0.rawValue + Int.random(in: 0..<4)))
    }

    private func stepCane(_ dt: Float, _ sp: Snowpack, pointer: SIMD2<Float>?) {
        dust.removeAll { Float(now - $0.born) > $0.life }
        for i in dust.indices { dust[i].v.y += 40 * dt; dust[i].v *= 1 - min(1, 1.5 * dt); dust[i].p += dust[i].v * dt }
        guard var c = cane else { return }
        if now - c.t0 > Self.caneTime { cane = nil; return }
        if let m = pointer {
            let first = c.p == .zero
            let moved = first ? 0 : simd_length(m - c.p)
            c.v += ((first ? .zero : (m - c.p) / max(dt, 0.001)) - c.v) * min(1, 12 * dt)
            c.p = m
            // Leans back from the way it moves, on a spring, so it swings a little and settles.
            let target = Self.caneRest - max(-0.35, min(0.35, c.v.x * 0.0005))
            c.leanV += (120 * (target - c.lean) - 12 * c.leanV) * dt
            c.lean += c.leanV * dt
            // Moving: glitter from the hook every 9 points, a pinch of real snow every 40.
            let head = canePoint(c, Self.caneHead)
            c.shed += moved; c.snowShed += moved
            while c.shed > 9 {
                c.shed -= 9
                shedDust(at: head + SIMD2(Float.random(in: -3...3), Float.random(in: -3...3)),
                         v: -c.v * 0.08 + SIMD2(Float.random(in: -25...25), Float.random(in: -20...20)))
            }
            if c.snowShed > 40 {
                c.snowShed = 0
                sp.sprinkle(x: head.x, y: head.y, vx: -c.v.x * 0.05, vy: -20, mass: 5)
            }
            // At rest: now and then a twinkle by the hook.
            if simd_length(c.v) < 20, now - c.lastTwinkle > 0.7 {
                c.lastTwinkle = now
                shedDust(at: head + SIMD2(Float.random(in: -7...7), Float.random(in: -7...7)), v: .zero, life: 0.6...0.9)
            }
        }
        // A click: tap. The hook hits at 0.16 s: a burst, glitter and a puff of snow there.
        if sp.mouseDown && !c.wasDown { c.tapAt = now; c.burst = nil }
        c.wasDown = sp.mouseDown
        if c.burst == nil, now - c.tapAt >= 0.16, now - c.tapAt < 1 {
            let head = canePoint(c, Self.caneHead)
            c.burst = head
            for k in 0..<10 {
                let a = Float(k) / 10 * 2 * .pi
                shedDust(at: head, v: SIMD2(cos(a), sin(a)) * Float.random(in: 60...120))
            }
            sp.burst(x: head.x, y: head.y, mass: 40, speed: 0.3)
        }
        cane = c
    }

    private func caneItems(into out: inout [Item]) {
        for d in dust {
            let k = Float(now - d.born) / d.life
            out.append(.sprite(Sprite(art: d.art, x: d.p.x, y: d.p.y, w: d.size, h: d.size, angle: d.spin * Float(now - d.born),
                                      alpha: max(0, min(1, k * 8, (1 - k) * 2)))))
        }
        guard let c = cane, c.p != .zero else { return }
        let t = Float(now - c.t0), alpha = max(0, min(1, t / 0.3, (Float(Self.caneTime) - t) / 0.5))
        let centre = canePoint(c, Self.caneCentre)
        out.append(.sprite(Sprite(art: Art.cane.rawValue, x: centre.x, y: centre.y, w: 36 * Self.caneUnit, h: 98 * Self.caneUnit,
                                  angle: caneAngle(c), alpha: alpha)))
        if let b = c.burst {
            let k = Float(now - c.tapAt - 0.16) / 0.3
            if k < 1 {
                let size = 24 * (0.6 + 0.6 * k)
                out.append(.sprite(Sprite(art: Art.burst.rawValue, x: b.x, y: b.y, w: size, h: size, alpha: 1 - k * k)))
            }
        }
    }

    // MARK: What to draw

    /// Everything to draw this frame, back to front.
    func items(into out: inout [Item]) {
        out.removeAll(keepingCapacity: true)
        throwItems(into: &out)
        if let f = flight {
            let t = Float(now - f.t0)
            let flip = f.dir
            let sp = Self.pose(-1, t), sleighC = toGlobal(f, sp.center, t)
            let sleighArt = Art.sleigh.rawValue
            out.append(.sprite(Sprite(art: sleighArt, x: sleighC.x, y: sleighC.y, w: flip * Self.sleighSize.x, h: Self.sleighSize.y,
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
        for f in snowmen {
            var squash: Float = 1, alpha: Float = 1
            if case .melting(let t0) = f.state { let k = Float(now - t0) / 2.5; squash = 1 - 0.6 * k; alpha = 1 - k }
            let rest = f.state == .falling ? 0 : f.id
            f.look.draw(at: f.p, pose: f.pose(at: now), face: f.face, squash: squash, alpha: max(0, alpha), resting: rest, into: &out)
        }
        for p in pieces {
            p.look.part(p.ball, at: p.p, pose: p.pose, face: p.face, loose: true, angle: p.angle, into: &out)
        }
        wishItems(into: &out)
        caneItems(into: &out)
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
