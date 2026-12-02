import AppKit
import Metal

/// `Snowdrift --pile-test FILE.png`: grows a few piles the way the app does (flakes landing, slumping,
/// a push with the pointer), draws them off-screen with the real shaders at 1× and saves them
/// magnified 4× (nearest neighbour, so every real pixel shows), for judging the look.
@MainActor
func pileTest(path: String, gpu: GPU) {
    let ground = Surface(key: .ground(0), x: 0, y: 300, width: 400, height: 0, depth: 0.95, dropsAtEdges: false, maxHeight: Physics.groundMax)
    let win = Surface(key: .window(1), x: 30, y: 120, width: 220, height: 160, depth: 0.5, dropsAtEdges: true,
                      maxHeight: Physics.windowMax, radius: Physics.cornerRadius)
    let pushed = Surface(key: .window(2), x: 270, y: 200, width: 110, height: 80, depth: 0.4, dropsAtEdges: true,
                         maxHeight: Physics.windowMax, radius: Physics.cornerRadius)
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
    guard var px = SnowRenderer.renderPiles(gpu: gpu, size: size, piles: [(ground, g), (win, w), (pushed, q)],
                                            background: MTLClearColor(red: 0.16, green: 0.23, blue: 0.36, alpha: 1)) else {
        print("pile-test: couldn't render"); return
    }
    // The windows themselves (the overlay never draws them): one white app, one dark one.
    let (W, H) = (Int(size.width), Int(size.height))
    for (s, shade) in [(win, UInt8(246)), (pushed, UInt8(40))] {
        for y in Int(s.y)..<min(H, Int(s.y + s.height)) {
            for x in Int(s.x)..<Int(s.x + s.width) where px[(y * W + x) * 4 + 3] == 255 {
                let i = (y * W + x) * 4
                let r = Float(s.radius), lx = Float(x) - Float(s.x) + 0.5, d = min(lx, Float(s.width) - lx)
                if d < r, Float(y) - Float(s.y) < r - (r * r - (r - d) * (r - d)).squareRoot() { continue }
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
