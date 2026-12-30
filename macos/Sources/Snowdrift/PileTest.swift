import AppKit
import Metal

/// Exercise both halves of visibility: where flakes can land and what Metal actually
/// shows. A synthetic display keeps the real mouse and desktop out of the scene.
@MainActor
func checkWindowOcclusion(_ sp: Snowpack) -> [String] {
    let screen = ScreenInfo(frame: CGRect(x: -80000, y: -300, width: 400, height: 280), menuBar: 30, dockThickness: 0)
    sp.resetScreens([screen])
    sp.setLandingRate(0, screen: 0)
    sp.setSettle(windows: true, dock: false, ground: false)
    var failures: [String] = []
    let gpu: GPU?
    if let device = MTLCreateSystemDefaultDevice() {
        do { gpu = try GPU(device: device, debug: false) }
        catch { return ["occlusion: couldn't create Metal pipelines: \(error)"] }
    } else { gpu = nil }  // CPU checks also run on CI hosts without Metal
    if let gpu { failures += SnowRenderer.checkFlakeLanding(gpu: gpu) }

    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(x: screen.frame.minX + x, y: screen.frame.minY + y, width: width, height: height)
    }
    let rear = TrackedWindow(id: 900001, frame: rect(10, 140, 380, 110), velocity: .zero)
    let key = SurfaceKey.window(rear.id)
    var now = CACurrentMediaTime() + 60
    func show(_ windows: [TrackedWindow]) {
        now += 1.0 / 60
        sp.frame(now: now, snapshot: (windows, now))
    }
    show([rear])
    guard let pile = sp.piles[key] else { return ["occlusion: no rear pile"] }
    for i in pile.h.indices { pile.h[i] = 8 }
    pile.awake = false
    let original = pile.h
    func check(_ name: String, _ windows: [TrackedWindow], expected: Int = 0, leftVisible: Bool = true) {
        show(windows)
        guard let surface = sp.visitSurface(key), sp.piles[key] === pile, pile.h == original else {
            failures.append("occlusion: \(name) lost or changed the covered pile"); return
        }
        let spans = sp.exposedSpans(key, screen: 0)
        if spans.contains(where: { $0.contains(Float(screen.frame.midX)) }) != (expected == 1600) {
            failures.append("occlusion: \(name) has the wrong landing surface at the overlap")
        }
        guard let gpu else { return }
        guard let pixels = SnowRenderer.renderPiles(gpu: gpu, screen: screen, piles: [(surface, pile)], occluders: sp.occluders,
                                                   background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)) else {
            failures.append("occlusion: \(name) couldn't render"); return
        }
        func visible(_ x: Int, _ y: Int) -> Bool { pixels[(y * 400 + x) * 4 + 3] != 0 }
        var count = 0
        for y in 132..<140 { for x in 100..<300 where visible(x, y) { count += 1 } }
        if count != expected || visible(50, 135) != leftVisible {
            failures.append("occlusion: \(name) showed \(count)/1600 overlap pixels, expected \(expected), left visible: \(visible(50, 135))")
        }
    }

    var front = TrackedWindow(id: 900002, frame: rect(100, 60, 200, 180), velocity: .zero)
    check("ordinary", [front, rear])
    front.velocity.dx = 900
    check("drag", [front, rear])
    front.velocity = .zero
    front.frame = rect(100, 31, 200, 209)
    check("tiled", [front, rear])
    check("z-order only", [rear, front], expected: 1600)
    front.frame = rect(0, 30, 400, 250)
    check("maximized", [front, rear], leftVisible: false)
    check("above a full-screen window", [rear, front], expected: 1600)
    if let gpu {
        // A one-point gap still lets the bottom row of the ground pile show.
        let ground = sp.screenBottom(0)
        let drift = Pile(columns: 200)
        for i in drift.h.indices { drift.h[i] = 8 }
        for gap in [0, 1] {
            let cover = Occluder(frame: rect(0, 30, 400, CGFloat(250 - gap)), depth: 0.2)
            guard let pixels = SnowRenderer.renderPiles(gpu: gpu, screen: screen, piles: [(ground, drift)], occluders: [cover],
                                                        background: MTLClearColorMake(0, 0, 0, 0)) else {
                failures.append("occlusion: couldn't render full-screen ground"); continue
            }
            let rows = (0..<280).filter { pixels[($0 * 400 + 200) * 4 + 3] != 0 }
            if rows.count != gap { failures.append("occlusion: \(gap) pt gap exposed \(rows.count) rows of ground") }
        }
    }
    front.frame = rect(-410, 48, 715, 180)
    check("midpoint off screen", [front, rear], leftVisible: false)
    front.canSettle = false
    front.frame = rect(100, 60, 200, 180)
    check("floating panel", [front, rear])
    front.frame = rect(100, 137, 200, 100)
    check("nearly level ledges", [front, rear])
    front.frame = rect(100, 40, 200, 96)
    check("bottom covers just the upper half of the pile", [front, rear], expected: 800)
    check("uncovered", [rear], expected: 1600)
    return failures
}

/// `Snowdrift --pile-test FILE.png`: grows a few piles the way the app does (flakes landing, slumping,
/// a push with the pointer), draws them off-screen with the real shaders at 1× and saves them
/// magnified 4× (nearest neighbour, so every real pixel shows), for judging the look.
@MainActor
func pileTest(path: String, gpu: GPU) {
    let ground = Surface(key: .ground(0), x: 0, y: 300, width: 400, height: 0, depth: 0.95, dropsAtEdges: false, maxHeight: Physics.groundMax)
    let win = Surface(key: .window(1), x: 30, y: 120, width: 220, height: 160, depth: 0.5, dropsAtEdges: true,
                      maxHeight: Physics.windowMax, radius: Physics.windowCornerRadius, continuous: true)
    let pushed = Surface(key: .window(2), x: 270, y: 200, width: 110, height: 80, depth: 0.4, dropsAtEdges: true,
                         maxHeight: Physics.windowMax, radius: Physics.windowCornerRadius, continuous: true)
    var gen = SystemRandomNumberGenerator()
    func grow(_ s: Surface, fill: Float) -> Pile {
        let p = Pile(columns: Int(Float(s.width) / Physics.colW))
        let target = fill * s.maxHeight * Float(p.h.count) * Physics.colW
        while p.mass < target {
            for _ in 0..<20 { p.deposit(col: Int.random(in: 0..<p.h.count, using: &gen), mass: 0.6) }
            _ = p.slump(on: s)
        }
        for _ in 0..<200 { _ = p.slump(on: s) }
        return p
    }
    let g = grow(ground, fill: 0.5), w = grow(win, fill: 0.6), q = grow(pushed, fill: 0.6)
    for k in 0..<20 {                                                   // the pointer pushes across
        let x = 285 + Float(k) * 2.5
        _ = q.plow(on: pushed, fromX: x, fromY: 197, toX: x + 2.5, toY: 197)
    }
    let size = CGSize(width: 400, height: 310)
    let screen = ScreenInfo(frame: CGRect(origin: .zero, size: size), menuBar: 0, dockThickness: 0)
    guard var px = SnowRenderer.renderPiles(gpu: gpu, screen: screen, piles: [(win, w), (pushed, q), (ground, g)],
                                            background: MTLClearColor(red: 0.16, green: 0.23, blue: 0.36, alpha: 1)) else {
        print("pile-test: couldn't render"); return
    }
    // The windows themselves (the overlay never draws them): one white app, one dark one.
    let (W, H) = (Int(size.width), Int(size.height))
    for (s, shade) in [(win, UInt8(246)), (pushed, UInt8(40))] {
        for y in Int(s.y)..<min(H, Int(s.y + s.height)) {
            for x in Int(s.x)..<Int(s.x + s.width) where px[(y * W + x) * 4 + 3] == 255 {
                let i = (y * W + x) * 4
                if Float(y) + 0.5 - Float(s.y) < s.drop(Float(x) - Float(s.x) + 0.5) { continue }   // the window's own corner (pixel centres)
                if px[i] == 92 && px[i + 1] == 59 && px[i + 2] == 41 { px[i] = shade; px[i + 1] = shade; px[i + 2] = shade }
            }
        }
    }
    let k = 4
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W * k, pixelsHigh: H * k, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: W * k * 4, bitsPerPixel: 32)!
    let out = rep.bitmapData!
    for y in 0..<(H * k) {
        for x in 0..<(W * k) {
            let i = ((y / k) * W + x / k) * 4, o = (y * W * k + x) * 4
            out[o] = px[i + 2]; out[o + 1] = px[i + 1]; out[o + 2] = px[i]; out[o + 3] = 255    // BGRA → RGBA
        }
    }
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    print("pile-test: saved \(path)")
}
