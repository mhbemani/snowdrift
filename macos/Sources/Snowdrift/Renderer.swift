// Falling flakes are *stateless GPU particles*: each flake's position is a closed-form
// function of time computed in the vertex shader (snow falls at terminal velocity, so
// position = start + speed * t is exact). The CPU never loops over flakes.
//
// Per frame, per screen: windows go into the depth buffer only (no color), so snow piles on a
// window behind another one are hidden for free; then piles, falling flakes, and clumps.
// The depth buffer is memoryless on Apple GPUs: it lives in tile memory and costs no RAM.

import AppKit
import MetalKit


private struct Flake { var y0, size, alpha, soft, fall, swayAmp, swayFreq, phase, lands: Float }   // matches MSL
private struct Uniforms {                       // 56 B, matches MSL
    var viewSize: SIMD2<Float>; var time: Float; var wind: Float; var dt: Float; var fade: Float = 1
    var tint: (Float, Float, Float) = (1, 1, 1); var flakeScale: Float = 1; var shading: Float = 1; var birthCount: Float = 0
    var epoch: Float = 0, pad: Float = 0
}
private struct Occ { var r: SIMD4<Float>; var depth: Float; var radius: Float = 0, p1: Float = 0, p2: Float = 0 }   // 32 B, matches MSL
private struct PileParams { var origin: SIMD2<Float>; var colW, depth, radius, startX, width: Float; var count: UInt32; var lean, squash, continuous: Float; var profileCount: UInt32 }   // 48 B

enum GPUError: Error { case unavailable(String) }

/// MTKView usually rounds to a divisor of the refresh rate (60 requested on 75 Hz can become 37.5).
/// Use native pacing when it fits; otherwise pick the nearest refresh to each deadline on this screen.
struct FramePacer {
    let target: Int
    let driver: Int
    private var next: CFTimeInterval?

    init(requested: Int, display: Int, power: PowerState.Mode = .normal, boosted: Bool = false) {
        let maximum = display > 0 ? display : max(1, requested)  // no useful refresh information yet
        let normal = min(max(1, requested), maximum)
        if let limit = power.desktopLimit { target = min(limit, normal) }
        else { target = boosted ? maximum : normal }
        driver = maximum % target == 0 ? target : maximum
    }

    mutating func shouldDraw(at now: CFTimeInterval) -> Bool {
        guard driver != target else { return true }
        let interval = 1.0 / Double(target)
        let deadline = next ?? now
        guard now + 0.5 / Double(driver) >= deadline else { return false }
        // Keep the fractional remainder across refreshes. After a stall or sleep, start fresh
        // instead of replaying missed frames. Use elapsed time even if the display varies its rate.
        next = (now - deadline >= interval ? now : deadline) + interval
        return true
    }
}

/// Everything on the GPU that every screen shares: the compiled shaders, pipelines and depth
/// states. Built once (compiling the shaders takes ~100 ms), not once per display.
@MainActor
final class GPU {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let flakePipeline, clumpPipeline, occPipeline, pilePipeline: MTLRenderPipelineState
    let rectPipeline: MTLRenderPipelineState?
    let depthWrite, depthTestOnly, depthOff: MTLDepthStencilState
    /// GPU time of all of Snowdrift's drawing (for the busy notice).
    let meter = GPUMeter()
    static let depthFormat = MTLPixelFormat.depth32Float

    init(device: MTLDevice, debug: Bool) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw GPUError.unavailable("command queue") }
        self.queue = queue
        let lib = try device.makeLibrary(source: shaderSource, options: nil)
        func pipeline(_ v: String, _ f: String, color: Bool = true) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: v)
            desc.fragmentFunction = lib.makeFunction(name: f)
            desc.depthAttachmentPixelFormat = Self.depthFormat
            guard let ca = desc.colorAttachments[0] else { throw GPUError.unavailable("color attachment") }
            ca.pixelFormat = .bgra8Unorm
            ca.writeMask = color ? .all : []
            ca.isBlendingEnabled = true
            ca.sourceRGBBlendFactor = .one; ca.sourceAlphaBlendFactor = .one
            ca.destinationRGBBlendFactor = .oneMinusSourceAlpha; ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: desc)
        }
        flakePipeline = try pipeline("flakeVertex", "flakeFragment")
        clumpPipeline = try pipeline("clumpVertex", "flakeFragment")
        occPipeline = try pipeline("occVertex", "occFragment", color: false)
        pilePipeline = try pipeline("pileVertex", "pileFragment")
        rectPipeline = debug ? try pipeline("rectVertex", "rectFragment") : nil
        func depth(_ compare: MTLCompareFunction, write: Bool) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare; d.isDepthWriteEnabled = write
            guard let state = device.makeDepthStencilState(descriptor: d) else { throw GPUError.unavailable("depth state") }
            return state
        }
        depthWrite = try depth(.less, write: true)
        depthTestOnly = try depth(.less, write: false)
        depthOff = try depth(.always, write: false)
    }
}

/// Draws one screen: window occluders (depth only), piles, falling flakes, lumps.
@MainActor
final class SnowRenderer: NSObject, MTKViewDelegate {
    private let gpu: GPU
    private let flakes: MTLBuffer
    private let landed: MTLBuffer               // 4 bytes per flake, written by the flake vertex shader
    private let mediumCount, landingsPerFlake: Float
    private var count: Int
    private var uniforms: Uniforms
    private var lastSnowTime: Double
    private var lastStillFrame: UInt64?
    private let snowpack: Snowpack
    private let screenIndex: Int
    private let tracker: WindowTracker          // only for --debug outlines
    var pacer: FramePacer
    /// Landing flakes per second reaching the ground line on this screen (feeds pile growth).
    var landingRate: Float { Float(count) * landingsPerFlake }

    /// Horizontal wind (pt/s). Changing it shifts flakes sideways once (positions are closed-form).
    var wind: Float {
        get { uniforms.wind }
        set { uniforms.wind = newValue }
    }

    /// Appearance: the snow's colour (RGB multiplier), flake size, and soft shading on the piles.
    func setLook(tint: SIMD3<Float>, flakeScale: Float, shading: Bool) {
        lastStillFrame = nil
        uniforms.tint = (tint.x, tint.y, tint.z); uniforms.flakeScale = flakeScale; uniforms.shading = shading ? 1 : 0
    }

    /// The blizzard surprise, 0...1: heavy, windy flakes over the normal snow. Their buffer exists only
    /// while a blizzard is on.
    var blizzard: Float = 0
    private var blizzardFlakes: (flakes: MTLBuffer, landed: MTLBuffer, count: Int)?

    // Scratch arrays reused every frame (no per-frame allocation).
    private var occ: [Occ] = []
    private var clumpData: [SIMD4<Float>] = []
    private var rects: [SIMD4<Float>] = []

    init(gpu: GPU, size: CGSize, screenIndex: Int, snowpack: Snowpack, tracker: WindowTracker,
         density: Float, wind: Float, pacer: FramePacer) throws {
        self.gpu = gpu
        lastSnowTime = snowpack.snowfall.time
        mediumCount = Float(size.width * size.height) / 4500
        count = max(1, Int(mediumCount * density))
        let heavy = max(1, Int(mediumCount * Controller.Snowfall.heavy.density))
        let capacity = Int(ceil(Float(heavy) * NaturalSnowfall.peak))
        (flakes, landed, landingsPerFlake) = try Self.makeFlakes(device: gpu.device, size: size, count: capacity)
        uniforms = Uniforms(viewSize: [Float(size.width), Float(size.height)], time: 0, wind: wind, dt: 1.0 / 60)
        self.snowpack = snowpack
        self.screenIndex = screenIndex
        self.tracker = tracker
        self.pacer = pacer
        super.init()
    }

    /// The buffer fits a surge at Heavy. Lighter weather draws a prefix of the same particles.
    private static func makeFlakes(device: MTLDevice, size: CGSize, count: Int) throws
        -> (MTLBuffer, MTLBuffer, Float) {
        let h = Float(size.height)
        let data = (0..<count).map { _ -> Flake in
            let depth = pow(Float.random(in: 0...1), 3)                   // mostly small/far, few big/near
            return Flake(y0: Float.random(in: 0...h), size: 2 + 7 * depth,  // 2–9 pt
                         alpha: depth > 0.6 ? 0.35 : Float.random(in: 0.5...0.9),
                         soft: depth > 0.6 ? 0.9 : 0.45,                    // near flakes are blurred
                         fall: 30 + 70 * depth + Float.random(in: 0...15),  // pt/s, near = faster
                         swayAmp: Float.random(in: 4...14), swayFreq: Float.random(in: 1.3...2.4),
                         phase: Float.random(in: 0...(2 * .pi)),
                         // Near (big, blurry) flakes pass in front of everything; the rest land.
                         lands: depth < 0.6 && Float.random(in: 0..<1) < 0.7 ? 1 : 0)
        }
        let rate = data.reduce(0) { $0 + $1.lands * $1.fall / (h + 20) }
        guard let flakes = device.makeBuffer(bytes: data, length: MemoryLayout<Flake>.stride * count, options: .storageModeShared),
              let landed = device.makeBuffer(length: 4 * count, options: .storageModeShared)
        else { throw GPUError.unavailable("flake buffers") }
        memset(landed.contents(), 0, 4 * count)
        return (flakes, landed, rate / Float(count))
    }

    /// Five times the normal snow, bigger and faster, none of it landing (the piles grow faster instead).
    /// Stateless flakes like the rest: the GPU moves them, the CPU never touches them.
    private static func makeBlizzard(device: MTLDevice, size: CGSize) -> (MTLBuffer, MTLBuffer, Int)? {
        let count = max(1, Int(Float(size.width * size.height) / 4500 * 5))
        let h = Float(size.height)
        let data = (0..<count).map { _ -> Flake in
            let depth = pow(Float.random(in: 0...1), 1.3)
            return Flake(y0: Float.random(in: 0...h), size: 3 + 10 * depth, alpha: Float.random(in: 0.55...0.95), soft: 0.6,
                         fall: 110 + 190 * depth + Float.random(in: 0...30), swayAmp: Float.random(in: 2...6),
                         swayFreq: Float.random(in: 1.5...3), phase: Float.random(in: 0...(2 * .pi)), lands: 0)
        }
        guard let flakes = device.makeBuffer(bytes: data, length: MemoryLayout<Flake>.stride * count, options: .storageModeShared),
              let landed = device.makeBuffer(length: 4 * count, options: .storageModeShared) else { return nil }
        return (flakes, landed, count)
    }

    /// Keep the existing trajectories even when switching presets.
    func setDensity(_ density: Float) -> Float {
        count = max(1, Int(mediumCount * density))
        return landingRate
    }

    /// Write bodies to depth before drawing any piles. Use the same pass for off-screen tests.
    private static func encodeOccluders(_ enc: MTLRenderCommandEncoder, gpu: GPU, screen: ScreenInfo,
                                        bodies: [Occluder], scratch: inout [Occ]) {
        scratch.removeAll(keepingCapacity: true)
        for body in bodies where body.frame.intersects(screen.frame) {
            let b = body.frame
            let rect = SIMD4(Float(b.minX - screen.frame.minX), Float(b.minY - screen.frame.minY), Float(b.width), Float(b.height))
            scratch.append(Occ(r: rect, depth: body.depth, radius: body.radius))
        }
        if screen.menuBar > 0 {
            scratch.append(Occ(r: [0, 0, Float(screen.frame.width), Float(screen.menuBar)], depth: 0.05))
        }
        guard !scratch.isEmpty else { return }
        enc.setRenderPipelineState(gpu.occPipeline)
        enc.setDepthStencilState(gpu.depthWrite)
        let strideBytes = MemoryLayout<Occ>.stride, batch = 4096 / strideBytes
        for chunk in stride(from: 0, to: scratch.count, by: batch) {
            let n = min(batch, scratch.count - chunk)
            scratch.withUnsafeBytes { enc.setVertexBytes($0.baseAddress! + chunk * strideBytes, length: n * strideBytes, index: 0) }
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n)
        }
    }

    /// A rectangular full-screen window can hide every pile. Keep simulating them,
    /// but skip the depth pass entirely when there's nothing left to draw in front.
    private static func encodePiles(_ enc: MTLRenderCommandEncoder, gpu: GPU, screen: ScreenInfo, index: Int,
                                    bodies: [Occluder], surfaces: [Surface], piles: [SurfaceKey: Pile], scratch: inout [Occ]) {
        let area = screen.frame.divided(atDistance: screen.menuBar, from: .minYEdge).remainder
        let cover = bodies.first { $0.radius == 0 && $0.frame.contains(area) }?.depth ?? .infinity
        var started = false
        // Blend back to front. Piles test the window depths but don't write them.
        for s in surfaces.reversed() {
            guard s.depth <= cover, s.overlaps(screen.frame), s.visibleTop?.isEmpty != true, let p = piles[s.key] else { continue }
            if case .ground(let g) = s.key, g != index { continue }
            if !started {
                encodeOccluders(enc, gpu: gpu, screen: screen, bodies: bodies, scratch: &scratch)
                enc.setRenderPipelineState(gpu.pilePipeline)
                enc.setDepthStencilState(gpu.depthTestOnly)
                started = true
            }
            encodePile(enc, s, p, screen: screen.frame)
        }
    }

    /// The depth pass clips individual pixels. A scissor also clips the whole column
    /// wherever the edge holding it is behind a nearer window, even above that window.
    private static func encodePile(_ enc: MTLRenderCommandEncoder, _ s: Surface, _ p: Pile, screen: CGRect) {
        let ox = Float(screen.minX), oy = Float(screen.minY)
        guard let runs = s.visibleTop else { return drawPile(enc, s, p, ox: ox, oy: oy) }
        guard !runs.isEmpty else { return }
        let width = Int(screen.width), height = Int(screen.height)
        for run in runs {
            let left = max(0, Int(ceil(run.lowerBound - screen.minX - 0.5)))
            let right = min(width, Int(ceil(run.upperBound - screen.minX - 0.5)))
            guard right > left else { continue }
            enc.setScissorRect(MTLScissorRect(x: left, y: 0, width: right - left, height: height))
            drawPile(enc, s, p, ox: ox, oy: oy)
        }
        enc.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: height))
    }

    /// One pile's draw calls. setVertexBytes is capped at 4 KB = 1024 floats: long piles go in chunks
    /// sharing one column.
    private static func drawPile(_ enc: MTLRenderCommandEncoder, _ s: Surface, _ p: Pile, ox: Float, oy: Float) {
        let n = p.h.count
        var start = 0
        while start < n - 1 || (n == 1 && start == 0) {
            let end = min(start + 1024, n)
            // The slide's part of a column not applied yet is drawn too, so sliding snow glides instead of
            // stepping 2 pt at a time; lean and squash are the wobble (stepWobble).
            var params = PileParams(origin: [Float(s.x) - ox + Float(start) * Physics.colW + p.slideOffset, Float(s.y) - oy - p.lift],
                                    colW: Physics.colW, depth: s.key == .dock ? s.depth - 0.001 : s.depth.nextUp, radius: s.radius,
                                    startX: Float(start) * Physics.colW, width: Float(s.width), count: UInt32(end - start),
                                    lean: p.lean, squash: p.squash, continuous: s.continuous ? 1 : 0, profileCount: UInt32(s.profile?.count ?? 0))
            p.h.withUnsafeBytes { enc.setVertexBytes($0.baseAddress! + start * 4, length: (end - start) * 4, index: 0) }
            let corner = s.profile.flatMap { $0.isEmpty ? nil : $0 } ?? [0]      // the window's measured corner, if any
            corner.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 3) }
            enc.setVertexBytes(&params, length: MemoryLayout<PileParams>.stride, index: 2)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: max(1, end - start - 1))
            if end == n { break }
            start = end - 1
        }
    }

    /// `--pile-test`: piles drawn off-screen with the real pipeline at 1× (as on screen), over a flat
    /// background, for checking the look. Returns BGRA pixels, one per point.
    static func renderPiles(gpu: GPU, screen: ScreenInfo, piles: [(Surface, Pile)], occluders: [Occluder] = [],
                            background: MTLClearColor) -> [UInt8]? {
        let (w, h) = (Int(screen.frame.width), Int(screen.frame.height))
        return renderOffscreen(gpu: gpu, width: w, height: h, background: background) { enc in
            var u = Uniforms(viewSize: [Float(w), Float(h)], time: 0, wind: 0, dt: 1.0 / 60)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            var scratch: [Occ] = []
            encodePiles(enc, gpu: gpu, screen: screen, index: 0, bodies: occluders, surfaces: piles.map { $0.0 },
                        piles: Dictionary(uniqueKeysWithValues: piles.map { ($0.0.key, $0.1) }), scratch: &scratch)
        }
    }

    /// Draw the second triangle alone first: vertices 1–3 must know they landed
    /// even if the GPU hasn't run vertex 0 (the only writer) yet.
    static func checkFlakeLanding(gpu: GPU) -> [String] {
        guard let state = gpu.device.makeBuffer(length: 4, options: .storageModeShared) else { return ["flake: no state buffer"] }
        state.contents().storeBytes(of: UInt32(0), as: UInt32.self)
        var f = Flake(y0: 290.5, size: 5, alpha: 0.88, soft: 0.45, fall: 60, swayAmp: 0, swayFreq: 1, phase: 0, lands: 1)
        // At t=7 the flake is half a point below the ledge, one point of travel per frame.
        let cases: [(String, Float, Float, Int, Bool)] = [
            ("already below a new ledge", 7, 200, 1, true), ("before writer", 7, 280, 1, false),
            ("crossing", 7, 280, 0, false), ("ledge removed", 7.1, 400, 0, false), ("next trip", 14, 400, 0, true)
        ]
        var failures: [String] = []
        for (name, time, land, start, visible) in cases {
            let pixels = renderOffscreen(gpu: gpu, width: 640, height: 400, background: MTLClearColorMake(0, 0, 0, 0)) { enc in
                var u = Uniforms(viewSize: [640, 400], time: time, wind: 0, dt: 1.0 / 60)
                let maps = [Float](repeating: land, count: 512) + [Float](repeating: 400, count: 512)
                enc.setRenderPipelineState(gpu.flakePipeline)
                enc.setDepthStencilState(gpu.depthOff)
                enc.setVertexBytes(&f, length: MemoryLayout<Flake>.stride, index: 0)
                enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                maps.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 2) }
                enc.setVertexBuffer(state, offset: 0, index: 3)
                enc.setVertexBytes(&f, length: MemoryLayout<Flake>.stride, index: 4) // no varying weather
                enc.drawPrimitives(type: .triangleStrip, vertexStart: start, vertexCount: 4 - start)
            }
            guard let pixels else { return ["flake: couldn't render \(name)"] }
            let count = stride(from: 3, to: pixels.count, by: 4).reduce(0) { $0 + (pixels[$1] > 0 ? 1 : 0) }
            if visible ? !(1...36).contains(count) : count != 0 { failures.append("flake: \(name) drew \(count) pixels") }
        }
        return failures
    }

    private static func renderOffscreen(gpu: GPU, width w: Int, height h: Int, background: MTLClearColor,
                                        draw: (MTLRenderCommandEncoder) -> Void) -> [UInt8]? {
        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        cd.usage = [.renderTarget]; cd.storageMode = .shared
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: GPU.depthFormat, width: w, height: h, mipmapped: false)
        dd.usage = [.renderTarget]; dd.storageMode = .private
        guard let color = gpu.device.makeTexture(descriptor: cd), let depth = gpu.device.makeTexture(descriptor: dd),
              let cmd = gpu.queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color; pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = background; pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth = 1
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        draw(enc)
        enc.endEncoding()
        cmd.commit(); cmd.waitUntilCompleted()
        guard cmd.status == .completed else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        color.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return px
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange newSize: CGSize) {
        lastStillFrame = nil
        uniforms.viewSize = [Float(view.bounds.width), Float(view.bounds.height)]
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        guard !view.isPaused, pacer.shouldDraw(at: now) else { return }
        snowpack.frame(now: now)
        guard screenIndex < snowpack.screens.count else { return }        // displays just changed

        // Keep simulation, pointer and visits live, but don't acquire a drawable
        // or resubmit identical piles when Natural snowfall has cleared the sky.
        let still = gpu.rectPipeline == nil ? snowpack.stillFrame : nil
        if let still, still == lastStillFrame {
            lastSnowTime = snowpack.snowfall.time
            return
        }

        // Split on a multiple of the history length. Preserve flake paths across the old
        // hourly reset, but keep the clock used for each frame precise throughout the day.
        let snowfall = snowpack.snowfall
        let epoch = floor(snowfall.time / 4096) * 4096
        uniforms.time = Float(snowfall.time - epoch)
        uniforms.epoch = Float(epoch)
        uniforms.birthCount = snowfall.varying ? Float(count) : 0
        // Each display checks crossings on the weather clock, excluding pauses.
        uniforms.dt = Float(snowfall.time - lastSnowTime)
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = gpu.queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        let screen = snowpack.screens[screenIndex].frame
        let ox = Float(screen.minX), oy = Float(screen.minY)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)

        // 1–2. Window masks (including windows that can't collect snow), then piles.
        Self.encodePiles(enc, gpu: gpu, screen: snowpack.screens[screenIndex], index: screenIndex, bodies: snowpack.occluders,
                         surfaces: snowpack.surfaces, piles: snowpack.piles, scratch: &occ)

        // 3. Falling flakes, in front of everything.
        enc.setDepthStencilState(gpu.depthOff)
        enc.setRenderPipelineState(gpu.flakePipeline)
        enc.setVertexBuffer(flakes, offset: 0, index: 0)
        snowpack.maps[screenIndex].withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 2) }
        enc.setVertexBuffer(landed, offset: 0, index: 3)
        let visible = Int((Float(count) * snowfall.maximum).rounded())
        if snowfall.varying {
            snowfall.history.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 4) }
        } else if visible > 0 || blizzard > 0.01 {
            // The shader doesn't read history in steady weather. Metal still needs a bound buffer.
            enc.setVertexBuffer(flakes, offset: 0, index: 4)
        }
        if visible > 0 { enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: visible) }

        // 3b. The blizzard: its own flakes, blown hard sideways, faded in and out.
        if blizzard > 0.01 {
            if blizzardFlakes == nil, let made = Self.makeBlizzard(device: gpu.device, size: CGSize(width: CGFloat(uniforms.viewSize.x), height: CGFloat(uniforms.viewSize.y))) {
                blizzardFlakes = (made.0, made.1, made.2)
            }
            if let b = blizzardFlakes {
                var u = uniforms
                u.birthCount = 0
                u.wind += 240
                u.fade = blizzard
                enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                enc.setVertexBuffer(b.flakes, offset: 0, index: 0)
                enc.setVertexBuffer(b.landed, offset: 0, index: 3)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: b.count)
                enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            }
        } else if blizzardFlakes != nil {
            blizzardFlakes = nil                                       // over: free its buffer
        }

        // 4. Clumps.
        clumpData.removeAll(keepingCapacity: true)
        for c in snowpack.clumps where Float(screen.minX) <= c.x && c.x < Float(screen.maxX) {
            let fade = c.alpha
            clumpData.append([c.x - ox, c.y - oy, c.size * (0.6 + 0.4 * fade), 0.95 * fade])   // thin out as they fall
        }
        if !clumpData.isEmpty {
            enc.setRenderPipelineState(gpu.clumpPipeline)
            for chunk in stride(from: 0, to: clumpData.count, by: 256) {                     // 4 KB = 256 × 16 B
                let n = min(256, clumpData.count - chunk)
                clumpData.withUnsafeBytes { enc.setVertexBytes($0.baseAddress! + chunk * 16, length: n * 16, index: 0) }
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n)
            }
        }

        if let rect = gpu.rectPipeline { drawOutlines(enc, rect, screen: screen) }
        enc.endEncoding()
        cmd.present(drawable)
        cmd.addCompletedHandler { [meter = gpu.meter, screenIndex] cb in
            if cb.status == .completed { meter.add(cb.gpuEndTime - cb.gpuStartTime, screen: screenIndex) }
        }
        cmd.commit()
        lastSnowTime = snowfall.time
        lastStillFrame = still
    }

    private func drawOutlines(_ enc: MTLRenderCommandEncoder, _ pipeline: MTLRenderPipelineState, screen: CGRect) {
        rects.removeAll(keepingCapacity: true)
        var all = tracker.snapshot().windows.map(\.frame)
        if let d = snowpack.dockRect { all.append(d) }
        for f in all where f.intersects(screen) {
            rects.append([Float(f.minX - screen.minX), Float(f.minY - screen.minY), Float(f.width), Float(f.height)])
        }
        guard !rects.isEmpty else { return }
        enc.setRenderPipelineState(pipeline)
        rects.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: min($0.count, 4096), index: 0) }
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: min(rects.count, 256))
    }
}
