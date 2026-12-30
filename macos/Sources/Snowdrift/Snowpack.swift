import AppKit

/// Coordinates the snow on every surface: which surfaces exist this frame (windows, Dock, ground),
/// their piles, window motion, the mouse plow, growth, falling lumps, and the landing maps the GPU
/// uses to stop flakes. The per-pile physics lives on `Pile`; the tunables in `Physics`.
///
/// Cost model (it runs all day):
/// - Falling flakes stay on the GPU. Piles grow from the known landing *rate* (flakes/sec are
///   fixed at startup), as random bumps on whichever surface is exposed at a random x.
/// - Slumping runs at 20 Hz and only on piles still changing; full piles stop growing.
/// - Window physics is a few float operations per window per frame.
/// - The landing map is rebuilt only when something changed.
@MainActor
final class Snowpack {
    private let tracker: WindowTracker
    private let dock: DockInfo
    private let lead: Double
    private let rateScale: Float
    private let pointsPerCm: Float

    private(set) var screens: [ScreenInfo]
    private(set) var surfaces: [Surface] = []
    private(set) var occluders: [Occluder] = []    // front to back, including windows without ledges
    private var occluderScratch: [Occluder] = []
    // Reused by buildSurfaces. Swapping the arrays keeps the previous frame alive for the
    // geometry comparison without making the new frame copy-on-write.
    private var surfaceScratch: [Surface] = []
    private(set) var piles: [SurfaceKey: Pile] = [:]
    /// Windows' measured corners (Precise Corners), by window.
    var cornerProfiles: [CGWindowID: [Float]] = [:] { didSet { surfacesDirty = true; mapsDirty = true } }
    private(set) var clumps: [Clump] = []
    private(set) var dockRect: CGRect?
    /// Screens with an app in full screen (no Santa visits there).
    private(set) var fullScreen: Set<Int> = []
    /// Per screen, screen-local: [0, mapSize) = top of the first surface below (landing flakes stop),
    /// [mapSize, 2*mapSize) = ground top (all flakes stop).
    private(set) var maps: [[Float]] = []
    private var owner: [[Int32]] = []         // per screen, index into `mapSurfaces` per landing-map entry
    private var mapSurfaces: [Surface] = []   // surfaces as they were when the maps were built

    private var lastFrame: CFTimeInterval?
    private var simTime: Double = 0
    private var lastSurfaces: [SurfaceKey: Surface] = [:]
    /// Snow of windows that left the screen but still exist (on another Space, minimized, app hidden):
    /// kept as it was and put back when the window returns. Dropped once the window is closed.
    private var parked: [CGWindowID: Pile] = [:]
    private var lastParkCheck: CFTimeInterval = 0
    /// The last time the mouse button was down: a window moving fast with it up is moved by the system
    /// (a Space switch slides every window off and back at 5,000–8,000 pt/s, measured), not by the user.
    private var lastMouseDown: CFTimeInterval = 0
    /// Until then a window is being moved by the system (the renderers draw at the display's top rate).
    private(set) var systemMotionUntil: CFTimeInterval = 0
    private var mapsDirty = true
    private var pileRevision: UInt64 = 0
    private var surfacesDirty = true
    private var lastSurfaceSampled: CFTimeInterval = -1
    private var lastMouse: SIMD2<Float>?
    private(set) var mouseDown = false     // one sample for window drags and candy cane taps

    var snowfall = NaturalSnowfall()
    var blizzard: Float = 0

    /// During a clear spell each display can keep its last frame until the piles or
    /// their masks change. Sliding and wobbling affect drawing between map updates.
    var stillFrame: UInt64? {
        guard snowfall.maximum == 0, blizzard <= 0.01, clumps.isEmpty, !mapsDirty,
              !piles.values.contains(where: { $0.sliding || $0.lean != 0 || $0.squash != 0 }) else { return nil }
        return pileRevision
    }

    /// The app's settings: where snow settles, how deep it piles, whether window snow wobbles.
    private(set) var settle = (windows: true, dock: true, ground: true)
    // Accumulation checks the depth limit on the landing map's copy of each surface. A full
    // pile won't dirty that map on its own, even when switching to a deeper weather preset.
    var depthScale: Float = 1 { didSet { surfacesDirty = true; mapsDirty = true } }
    var wobble = true

    /// Snow stops settling somewhere: what lies there falls off as lumps; turned back on, it collects anew.
    func setSettle(windows: Bool, dock: Bool, ground: Bool) {
        settle = (windows, dock, ground)
        surfacesDirty = true
        if !windows { parked.removeAll() }
        for (key, p) in piles {
            let on: Bool
            switch key { case .window: on = windows; case .dock: on = dock; case .ground: on = ground }
            guard !on else { continue }
            if let s = lastSurfaces[key] {
                spawnClumps(mass: p.mass, x0: Float(s.x), width: Float(p.h.count) * Physics.colW, y: Float(s.y) - p.lift, heights: p.h)
            }
            piles[key] = nil; lastSurfaces[key] = nil
        }
        mapsDirty = true
    }

    /// Runs once per frame after the snow (Santa's visit).
    var afterFrame: ((CFTimeInterval) -> Void)?

    /// --log / --debug: print why snow leaves a window.
    var debugLog = false
    private func log(_ msg: @autoclosure () -> String) {
        if debugLog { print(String(format: "[%.2f] ", CACurrentMediaTime()) + msg()) }
    }

    init(tracker: WindowTracker, dock: DockInfo, screens: [ScreenInfo], lead: Double, rateScale: Float, pointsPerCm: Float) {
        self.tracker = tracker; self.dock = dock; self.screens = []
        self.lead = lead; self.rateScale = rateScale; self.pointsPerCm = pointsPerCm
        resetScreens(screens)
    }

    // MARK: Screens and settings

    func dockChanged() { dockRect = dock.platter(on: screens); mapsDirty = true; surfacesDirty = true }

    func setLandingRate(_ rate: Float, screen i: Int) {
        if screens.indices.contains(i) { screens[i].landingRate = rate }
    }

    /// Menu bar / Dock sizes or refresh rates changed on the same displays.
    func updateScreenMetrics(_ new: [ScreenInfo]) {
        guard new.count == screens.count else { return resetScreens(new) }
        for i in screens.indices {
            screens[i].menuBar = new[i].menuBar
            screens[i].dockThickness = new[i].dockThickness
            screens[i].maxFPS = new[i].maxFPS
        }
        dockChanged()
    }

    /// Displays were added, removed or rearranged. Window snow is kept (global coordinates);
    /// ground and Dock snow start over, since their screens changed.
    func resetScreens(_ new: [ScreenInfo]) {
        resetInput()
        let rates = screens.map(\.landingRate)
        screens = new
        snowfall.setDisplayHeight(new.map { $0.frame.height }.max() ?? 0)
        for i in screens.indices where i < rates.count { screens[i].landingRate = rates[i] }
        maps = screens.map { _ in Array(repeating: 0, count: 2 * Physics.mapSize) }
        owner = screens.map { _ in Array(repeating: -1, count: Physics.mapSize) }
        for key in piles.keys { if case .window = key { continue }; piles[key] = nil; lastSurfaces[key] = nil }
        surfaces = []; occluders = []; mapSurfaces = []; surfacesDirty = true; lastSurfaceSampled = -1
        dockRect = dock.platter(on: screens)
        mapsDirty = true
    }

    /// Menu: Clear All Snow.
    func clearAll() {
        for p in piles.values { p.clear() }
        parked.removeAll()
        clumps.removeAll()
        mapsDirty = true
    }

    // MARK: Frame

    /// A pause or a new display layout breaks the pointer path. Rebase time too:
    /// the first frame back mustn't move flakes by a second or replay missed deposits.
    func resetInput() {
        lastFrame = nil
        lastMouse = nil
        mouseDown = false
        lastMouseDown = 0
        pileRevision &+= 1     // redraw once after showing the overlay again
    }

    /// Advance to `now`. Every screen's renderer calls this; only the first call per frame works.
    func frame(now: CFTimeInterval, snapshot: (windows: [TrackedWindow], time: CFTimeInterval)? = nil,
               pointer: SIMD2<Float>? = nil) {
        let dt = lastFrame.map { now - $0 } ?? 1.0 / 60
        guard dt > 0.004, !screens.isEmpty else { return }
        lastFrame = now
        snowfall.advance(by: dt)
        let fdt = Float(min(dt, Physics.maxFrameStep))

        // Windows are dragged with the mouse: poll them fast from the moment a button goes down.
        let wasDown = mouseDown
        mouseDown = CGEventSource.buttonState(.combinedSessionState, button: .left)
        if mouseDown && !wasDown { tracker.orderMayHaveChanged() }

        let (windows, sampled) = snapshot ?? tracker.snapshot()
        let movingWindow = windows.contains { abs($0.velocity.dx) + abs($0.velocity.dy) > 1 }
        if surfacesDirty || sampled != lastSurfaceSampled || movingWindow {
            buildSurfaces(windows: windows, sampled: sampled, now: now)
            syncPiles()
            lastSurfaceSampled = sampled
            surfacesDirty = false
        }
        pruneParked(now)
        if mouseDown { lastMouseDown = now }
        moveWindowSnow(fdt, now: now)
        plow(to: pointer ?? mouseLocation(), dt: fdt)
        simTime += min(dt, 0.25)
        while simTime >= Physics.tick {
            simTime -= Physics.tick
            accumulate(Float(Physics.tick))
            slumpAll()
        }
        if !clumps.isEmpty {
            if mapsDirty { buildMaps(); mapsDirty = false }     // lumps must see piles that just lifted off
            stepClumps(fdt)
        }
        if mapsDirty { buildMaps(); mapsDirty = false }
        afterFrame?(now)
    }

    // MARK: Surfaces

    private func buildSurfaces(windows: [TrackedWindow], sampled: CFTimeInterval, now: CFTimeInterval) {
        let ahead = min(max(now - sampled, 0), 0.1) + lead
        swap(&surfaces, &surfaceScratch)
        surfaces.removeAll(keepingCapacity: true)
        surfaces.reserveCapacity(windows.count + screens.count + 1)
        swap(&occluders, &occluderScratch)
        occluders.removeAll(keepingCapacity: true)
        let depthStep = 0.7 / Float(max(windows.count, 1))
        // An app in full screen has a window spanning the screen's width from the menu bar line (or
        // the very top) down to the bottom edge, i.e. over the Dock's area. With the Dock showing, no
        // normal window can be sized like that (maximized ones stop above the Dock). Measured on a
        // notched MacBook: full screen = (0, 33, 1470, 923), maximized = (0, 33, 1470, 844).
        let wasFullScreen = fullScreen
        fullScreen = Set(screens.indices.filter { i in
            let s = screens[i]
            return windows.contains { w in
                w.canSettle && w.frame.minX <= s.frame.minX + 1 && w.frame.maxX >= s.frame.maxX - 1 &&
                w.frame.maxY >= s.frame.maxY - 1 && w.frame.minY <= s.frame.minY + s.menuBar + 1
            }
        })
        if fullScreen != wasFullScreen, debugLog {
            let covering = windows.filter { w in screens.contains { s in w.frame.minX <= s.frame.minX + 1 && w.frame.maxX >= s.frame.maxX - 1 && w.frame.maxY >= s.frame.maxY - 1 } }
            log("full screen on screens \(fullScreen.sorted()) (screens \(screens.map(\.frame)), covering windows \(covering.map { "\($0.id): \($0.frame)" }))")
        }
        if settle.dock, let d = dockRect, let ds = screens.firstIndex(where: { $0.dockThickness > 0 }), !fullScreen.contains(ds) {
            occluders.append(Occluder(frame: d, depth: 0.1))
            surfaces.append(Surface(key: .dock, x: d.minX, y: d.minY, width: d.width, height: d.height, depth: 0.1,
                                dropsAtEdges: true, maxHeight: Physics.dockMax * depthScale, radius: dock.cornerRadius(on: screens)))
        }
        for (i, w) in windows.enumerated() {
            let depth = 0.2 + depthStep * Float(i)
            let f = w.frame.offsetBy(dx: w.velocity.dx * ahead, dy: w.velocity.dy * ahead)
            // A tiled, maximized or partly off-screen window still covers the windows behind
            // it. Only its *ledge* depends on the menu bar, the midpoint and the setting.
            let ledge = settle.windows && w.canSettle && screens.contains { s in
                f.minY > s.frame.minY + s.menuBar + 1 && s.frame.contains(CGPoint(x: f.midX, y: f.minY))
            }
            let measured = cornerProfiles[w.id]
            let profile = measured ?? Self.standardCorner
            let radius = ledge ? min(profile.first ?? 0, Float(min(f.width, f.height) / 2)) : 0
            occluders.append(Occluder(frame: f, depth: depth, radius: radius))
            if f != w.frame {
                // Prediction can uncover a trailing strip before the real window moves.
                // Mask the sampled position too, *behind* this window's own moving snow.
                occluders.append(Occluder(frame: w.frame, depth: depth + depthStep * 0.5, radius: radius))
            }
            guard ledge else { continue }
            // The corner: measured for this window (Precise Corners) or the standard one. Snow sits only
            // from the flat top along the first two-thirds of the corner's curve; the window hides the rest.
            let cut = measured == nil ? Self.standardCut : Self.along(profile, share: Physics.cornerSnowShare)
            guard f.width > CGFloat(2 * cut) + 8 else { continue }
            surfaces.append(Surface(key: .window(w.id), x: f.minX + CGFloat(cut), y: f.minY, width: f.width - CGFloat(2 * cut), height: f.height,
                                depth: depth, dropsAtEdges: true, maxHeight: Physics.windowMax * depthScale,
                                profile: profile, cornerOffset: cut, visibleTop: visibleTop(of: f, depth: depth),
                                vx: Float(w.velocity.dx), vy: Float(w.velocity.dy)))
        }
        for i in screens.indices where settle.ground { surfaces.append(screenBottom(i)) }
        if occluders != occluderScratch || surfaces.count != surfaceScratch.count || zip(surfaces, surfaceScratch).contains(where: {
            $0.key != $1.key || $0.x != $1.x || $0.y != $1.y || $0.width != $1.width || $0.depth != $1.depth
        }) {
            mapsDirty = true
        }
    }

    /// Depth alone can't hide the part of a deep pile protruding above an almost level
    /// foreground window. Subtract the covered runs of its ledge without touching the pile.
    private func visibleTop(of frame: CGRect, depth: Float) -> [Range<CGFloat>]? {
        var runs: [Range<CGFloat>] = []
        let width = frame.minX..<frame.maxX
        for body in occluders {
            if body.depth >= depth { break }
            guard let cut = body.span(at: frame.minY), cut.overlaps(width) else { continue }
            if runs.isEmpty { runs.append(width) }
            for i in runs.indices.reversed() {
                let run = runs[i]
                guard cut.overlaps(run) else { continue }
                runs.remove(at: i)
                if cut.upperBound < run.upperBound { runs.insert(cut.upperBound..<run.upperBound, at: i) }
                if cut.lowerBound > run.lowerBound { runs.insert(run.lowerBound..<cut.lowerBound, at: i) }
            }
            if runs.isEmpty { return [] }
        }
        return runs.isEmpty ? nil : runs
    }

    func covered(_ point: CGPoint, nearerThan depth: Float) -> Bool {
        for body in occluders {
            if body.depth >= depth { break }
            if body.contains(point) { return true }
        }
        return false
    }

    private func syncPiles() {
        var seen = Set<SurfaceKey>()
        for s in surfaces {
            seen.insert(s.key)
            let cols = Int(Float(s.width) / Physics.colW)
            if let p = piles[s.key] {
                let before = p.h.count
                let cut = p.resize(to: cols)                     // shrunk: the cut-off part falls
                if cut > 0 {
                    spawnClumps(mass: cut, x0: Float(s.x) + Float(p.h.count) * Physics.colW,
                                width: Float(before - p.h.count) * Physics.colW, y: Float(s.y), heights: [])
                }
                if before != p.h.count { mapsDirty = true }
            } else if case .window(let id) = s.key, let p = parked.removeValue(forKey: id) {
                p.resetMotion()                                  // fresh: not the animation's speed
                p.riding = true                                  // it may still be easing in
                _ = p.resize(to: cols)                           // back from another Space: its snow returns
                piles[s.key] = p
                log("window \(s.key) is back: \(Int(p.mass)) pt² of snow put back")
                mapsDirty = true
            } else {
                piles[s.key] = Pile(columns: cols)
            }
            lastSurfaces[s.key] = s
        }
        // A window left the screen. Still there (another Space, minimized, app hidden): its snow is kept
        // for when it returns. Closed: its snow falls. One window-list query covers all that left.
        let gone = piles.keys.filter { if case .window = $0 { return !seen.contains($0) } else { return false } }
        guard !gone.isEmpty else { return }
        let existing = WindowTracker.existingWindowIDs()
        for key in gone {
            guard case .window(let id) = key else { continue }      // Dock hidden in full screen keeps its snow
            if existing?.contains(id) ?? true, let p = piles[key] {
                parked[id] = p
                log("window \(key) left the screen but still exists: \(Int(p.mass)) pt² of snow kept for its return")
            } else if let p = piles[key], let s = lastSurfaces[key] {
                log("window \(key) closed: \(Int(p.mass)) pt² of snow falls")
                spawnClumps(mass: p.mass, x0: Float(s.x), width: Float(p.h.count) * Physics.colW, y: Float(s.y) - p.lift, heights: p.h)
            }
            piles[key] = nil; lastSurfaces[key] = nil; mapsDirty = true
        }
    }

    /// Every 10 s: drop kept snow whose window has been closed meanwhile.
    private func pruneParked(_ now: CFTimeInterval) {
        guard !parked.isEmpty, now - lastParkCheck > 10 else { return }
        lastParkCheck = now
        guard let existing = WindowTracker.existingWindowIDs() else { return }
        parked = parked.filter { existing.contains($0.key) }
    }

    /// The standard window corner (Apple's continuous corner at Physics.windowCornerRadius) as a profile:
    /// drop in pt at d = i + 0.5 pt from the side.
    static let standardCorner: [Float] = {
        let r = Physics.windowCornerRadius, table = Physics.continuousCorner
        return (0..<Int(1.5 * r)).map { i -> Float in
            let t = max(0, (Float(i) + 0.5) / r * 16 - 0.5), k = Int(t)
            guard k < table.count - 1 else { return 0 }
            return r * (table[k] + (table[k + 1] - table[k]) * (t - Float(k)))
        }.filter { $0 > 0 }
    }()
    private static let standardCut = along(standardCorner, share: Physics.cornerSnowShare)

    /// The point `share` of the way along the corner's curve (by length) from the flat top, as its distance
    /// from the window's side (pt). The curve runs from (d = count, drop 0) down to (0, count) on the side.
    static func along(_ profile: [Float], share: Float) -> Float {
        guard !profile.isEmpty else { return 0 }
        var pts: [(d: Float, y: Float)] = [(Float(profile.count), 0)]
        for i in stride(from: profile.count - 1, through: 0, by: -1) { pts.append((Float(i) + 0.5, profile[i])) }
        pts.append((0, Float(profile.count)))      // a corner is symmetric: it meets the side as far down as it reaches in
        var lengths: [Float] = [], total: Float = 0
        for k in 1..<pts.count { let l = hypot(pts[k].d - pts[k - 1].d, pts[k].y - pts[k - 1].y); lengths.append(l); total += l }
        var run: Float = 0
        for (k, l) in lengths.enumerated() {
            if run + l >= total * share {
                let f = (total * share - run) / max(l, 0.0001)
                return pts[k].d + (pts[k + 1].d - pts[k].d) * f
            }
            run += l
        }
        return 0
    }

    // MARK: Window motion

    private func moveWindowSnow(_ dt: Float, now: CFTimeInterval) {
        let maxThrowSpeed = (2 * Physics.slabGravity * Physics.maxThrowCm * pointsPerCm).squareRoot()
        let handsOff = now - lastMouseDown > 0.3                  // the tracker trails a release a little
        for s in surfaces {
            guard case .window = s.key, let p = piles[s.key] else { continue }
            // Moved fast by the system (a Space switch, coming back from one): the snow rides along with
            // its window and starts fresh after, instead of taking the animation's speed for its own.
            // It stays locked on through the animation's slow ease-out, until the window stands still.
            let speed = hypot(s.vx, s.vy)
            if handsOff && (speed > 1500 || (p.riding && speed > 1)) {
                p.riding = true
                p.resetMotion()
                systemMotionUntil = now + 0.5
                continue
            }
            if p.riding { p.riding = false; log("window \(s.key) stopped after a system move: its snow rides on normally") }
            let wasLifted = p.lift > 0
            if p.stepSlab(yw: Float(s.y), vw: s.vy, dt: dt, maxThrowSpeed: maxThrowSpeed) == nil {
                log("window \(s.key) slab broke: lift \(Int(p.lift)) pt, slab speed \(Int(p.slabV)) pt/s, window speed \(Int(s.vy)) pt/s")
                breakApart(p, s)
            }
            if wasLifted || p.lift > 0 { mapsDirty = true }
            if p.contact { p.slideOffset += p.stepSideways(vx: s.vx, dt: dt) }
            if wobble { _ = p.stepWobble(dt: dt) } else { p.lean = 0; p.leanV = 0; p.squash = 0; p.squashV = 0 }
            if p.applySlide() {
                log("window \(s.key) snow slid (snow speed \(Int(p.us)), window \(Int(s.vx)) pt/s)")
                mapsDirty = true
                spillEdges(p, s, vx: p.us)
            }
        }
    }

    /// A broken slab becomes lumps, each a little different so they spread apart. Lumps fall under
    /// lighter gravity than the slab, so their upward speed is capped to what's left of maxThrowCm.
    private func breakApart(_ p: Pile, _ s: Surface) {
        let room = max(0, Physics.maxThrowCm * pointsPerCm - p.lift)
        let minVy = -(2 * Physics.gravity * room).squareRoot()
        let (vx, vy) = (p.us, p.slabV)
        let budget = max(1, Physics.maxClumps - clumps.count)
        let group = max(3, Int((Float(p.h.count) / Float(budget)).rounded(.up)))
        for c in p.breakIntoChunks(on: s, group: group) {
            addClump(x: c.x, y: c.y, vx: vx + Float.random(in: -30...30), vy: max(minVy, vy + Float.random(in: -25...5)),
                     mass: c.mass, gk: Float.random(in: 0.75...1.25))
        }
        mapsDirty = true
    }

    /// Snow gathered past a pile's ends becomes a falling lump once there's enough of it.
    private func spillEdges(_ p: Pile, _ s: Surface, vx: Float) {
        if p.edgeLoss.left > Physics.clumpMass {
            addClump(x: Float(s.x) - 2, y: Float(s.y) - p.lift - 3, vx: min(0, vx), vy: 0, mass: p.edgeLoss.left)
            p.edgeLoss.left = 0
        }
        if p.edgeLoss.right > Physics.clumpMass {
            addClump(x: Float(s.x + s.width) + 2, y: Float(s.y) - p.lift - 3, vx: max(0, vx), vy: 0, mass: p.edgeLoss.right)
            p.edgeLoss.right = 0
        }
    }

    // MARK: Mouse plow

    private func mouseLocation() -> SIMD2<Float> {
        let loc = NSEvent.mouseLocation     // Cocoa: bottom-left origin of the primary screen
        return [Float(loc.x), Float(screens[0].frame.height - loc.y)]
    }

    /// Costs one mouse read per frame; nothing else unless the cursor's circle moved through snow.
    private func plow(to m: SIMD2<Float>, dt: Float) {
        defer { lastMouse = m }
        guard let prev = lastMouse, abs(m.x - prev.x) > 0.01 else { return }
        let r = Physics.plowRadius

        // Both lists run front to back. Stop at the nearest body, even without a pile.
        let point = CGPoint(x: CGFloat(m.x), y: CGFloat(m.y))
        let stop = occluders.first { $0.contains(point) }?.depth ?? .infinity
        for s in surfaces {
            if s.depth >= stop { return }
            let sx = Float(s.x), w = Float(s.width), sy = Float(s.y)
            if m.x + r >= sx, m.x - r < sx + w, s.visible(at: m.x), let p = piles[s.key] {
                guard m.y - r <= sy - p.lift else { continue }            // the circle reaches above the base
                let before = debugLog ? p.h : []
                guard let result = p.plow(on: s, fromX: prev.x, fromY: prev.y, toX: m.x, toY: m.y) else { continue }
                if debugLog {                                           // --log: which way the push moved the snow
                    func centre(_ h: [Float]) -> Float { h.indices.reduce(0) { $0 + Float($1) * h[$1] } / max(0.001, h.reduce(0, +)) }
                    let changed = p.h.indices.filter { abs(p.h[$0] - before[$0]) > 0.001 }
                    let x0 = Float(s.x)
                    log(String(format: "push %@: pointer (%.0f,%.0f)→(%.0f,%.0f), snow top %.0f; changed x %.0f…%.0f; snow's centre moved %+.1f pt",
                               "\(s.key)", prev.x, prev.y, m.x, m.y, sy - p.lift - (p.h.max() ?? 0),
                               x0 + Float(changed.first ?? 0) * Physics.colW, x0 + Float(changed.last ?? 0) * Physics.colW,
                               (centre(p.h) - centre(before)) * Physics.colW))
                }
                mapsDirty = true
                // A fast push throws powder up ahead of the pointer (a slow one just piles it). Drawing
                // only: the puffs carry no snow, so the push still keeps every bit of it.
                let speed = abs(m.x - prev.x) / max(dt, 0.001), dir: Float = m.x > prev.x ? 1 : -1
                if speed > 120, let top = snowTop(s.key, x: m.x + dir * r * 0.8) {
                    for _ in 0..<min(3, Int(speed / 250) + 1) {
                        addClump(x: m.x + dir * r * 0.8 + Float.random(in: -3...3), y: top - 2,
                                 vx: dir * speed * 0.35 + Float.random(in: -40...40), vy: -Float.random(in: 60...140) - speed * 0.15,
                                 mass: 0, gk: Float.random(in: 0.8...1.2))
                    }
                }
                if result.spill > 0 {                                   // pushed off an end: lumps keep some swing
                    let vx = max(-300, min(300, (m.x - prev.x) / max(dt, 0.001) * 0.6))
                    let lumps = min(6, max(1, Int(result.spill / (2 * Physics.clumpMass))))
                    for _ in 0..<lumps {
                        addClump(x: result.rightEnd ? sx + w + 2 : sx - 2, y: sy - p.lift - 3,
                                 vx: vx + Float.random(in: -30...30), vy: Float.random(in: -40 ... -10),
                                 mass: result.spill / Float(lumps), gk: Float.random(in: 0.75...1.25))
                    }
                }
                return
            }
        }
    }

    // MARK: Growth and slumping (20 Hz)

    private func accumulate(_ dt: Float) {
        for (si, s) in screens.enumerated() where s.landingRate > 0 {
            let rate = snowfall.maximum + 49 * blizzard
            guard rate > 0 else { continue }
            // Volume per landing chosen so exposed snow rises 10 pt in `fillTime` seconds.
            let volume = (10 / Physics.fillTime) * Float(s.frame.width) / s.landingRate
            let expected = s.landingRate * dt * rateScale * rate
            var count = Int(expected)
            if Float.random(in: 0..<1) < expected - Float(count) { count += 1 }
            for _ in 0..<count {
                let j = Int.random(in: 0..<Physics.mapSize)
                let k = Int(owner[si][j])
                guard k >= 0, k < mapSurfaces.count, let pile = piles[mapSurfaces[k].key] else { continue }
                // Near the top of a screen, a window sees a change before the ground does.
                // Thin the candidate landings by the weather when they left the sky.
                if snowfall.varying {
                    let age = Double(maps[si][j]) / 45  // typical settling flake, pt/s
                    if Float.random(in: 0..<rate) >= snowfall.strength(age: age) + 49 * blizzard { continue }
                }
                // Full = average height reached (not every column at the cap, which looks flat).
                guard pile.mean < Physics.fullAt * mapSurfaces[k].maxHeight else { continue }
                let x = Float(s.frame.minX) + (Float(j) + Float.random(in: 0..<1)) * Float(s.frame.width) / Float(Physics.mapSize)
                pile.deposit(col: Int((x - Float(mapSurfaces[k].x)) / Physics.colW), mass: volume)
                mapsDirty = true
            }
        }
    }

    private func slumpAll() {
        for s in surfaces {
            guard let p = piles[s.key], p.awake else { continue }
            if p.slump(on: s) { mapsDirty = true }
            if s.dropsAtEdges { spillEdges(p, s, vx: 0) }
        }
    }

    // MARK: Lumps

    /// Snow left without a surface falls as lumps. Each starts inside the snow it came from (given
    /// the pile's column heights) with its share of the mass, a little push and its own drag, so
    /// they crumble down instead of falling as one straight row.
    private func spawnClumps(mass: Float, x0: Float, width: Float, y: Float, heights: [Float]) {
        guard mass > 1 else { return }
        let n = max(1, min(24, Int(mass / Physics.clumpMass)))
        let total = heights.reduce(0, +)
        for i in 0..<n {
            let cols = heights[i * heights.count / n ..< (i + 1) * heights.count / n]
            let share: Float = total > 0 ? cols.reduce(0, +) / total : 1 / Float(n)
            let top: Float = total > 0 ? (cols.max() ?? 0) : 0
            guard mass * share >= 0.5 else { continue }
            addClump(x: x0 + (Float(i) + Float.random(in: 0..<1)) * width / Float(n), y: y - 3 - top * Float.random(in: 0.2...1),
                     vx: Float.random(in: -15...15), vy: Float.random(in: -30...5), mass: mass * share, gk: Float.random(in: 0.8...1.25))
        }
    }

    private func addClump(x: Float, y: Float, vx: Float = 0, vy: Float = 0, mass: Float, gk: Float = 1) {
        guard clumps.count < Physics.maxClumps, x.isFinite, y.isFinite else { return }
        clumps.append(Clump(x: x, y: y, vx: vx, vy: vy, mass: mass, size: mass == 0 ? 1.6 : min(8, max(2.5, sqrt(mass) * 0.9)), gk: gk,   // mass 0: powder
                            reach: Float.random(in: Physics.lumpReachCm) * pointsPerCm))
    }

    /// Use the first screen below the start of a fall, even if this step has
    /// already crossed its bottom. A thrown lump can also be above every screen.
    private func landingScreen(x: Float, fromY y: Float) -> Int? {
        var nearest: Int?
        for (i, screen) in screens.enumerated() {
            let f = screen.frame
            guard x >= Float(f.minX), x < Float(f.maxX), y < Float(f.maxY) else { continue }
            if y >= Float(f.minY) { return i }
            if let nearest, screens[nearest].frame.minY <= f.minY { continue }
            nearest = i
        }
        return nearest
    }

    private func stepClumps(_ dt: Float) {
        var i = 0
        while i < clumps.count {
            var c = clumps[i]
            let previousY = c.y
            c.vy = min(c.vy + Physics.gravity * c.gk * dt, Physics.maxFall)
            c.vx *= 1 - min(1, 1.5 * dt)                            // air drag
            c.x += c.vx * dt
            c.y += c.vy * dt
            if c.vy > 0 { c.fallen += c.vy * dt }
            clumps[i] = c
            var done = true
            if c.fallen >= c.reach {
                // faded out before reaching anything
            } else if let si = landingScreen(x: c.x, fromY: min(previousY, c.y)) {
                let s = screens[si]
                let j = min(Physics.mapSize - 1, max(0, Int((c.x - Float(s.frame.minX)) / Float(s.frame.width) * Float(Physics.mapSize))))
                let landY = maps[si][j] + Float(s.frame.minY)
                // Land only when falling onto a surface from just above it. A lump that's deep below a
                // surface line is in front of that window's face, so it keeps falling.
                if c.vy > 0 && c.y >= landY && c.y - landY < max(20, c.vy * dt * 2) {
                    let k = Int(owner[si][j])
                    if k >= 0, k < mapSurfaces.count, let pile = piles[mapSurfaces[k].key] {
                        pile.deposit(col: Int((c.x - Float(mapSurfaces[k].x)) / Physics.colW), mass: c.mass * c.alpha)
                        mapsDirty = true
                    }
                } else if c.y < Float(s.frame.maxY) + 20 {
                    done = false
                }
            }
            if done { clumps.swapAt(i, clumps.count - 1); clumps.removeLast() } else { i += 1 }
        }
    }

    // MARK: Gift surprises

    /// A burst of snow from (x, y): lumps that fly out (scaled by `speed`) and land as a little drift.
    func burst(x: Float, y: Float, mass: Float, speed: Float = 1) {
        let n = 14
        for _ in 0..<n {
            addClump(x: x + Float.random(in: -6...6), y: y, vx: Float.random(in: -90...90) * speed, vy: Float.random(in: -260 ... -140) * speed,
                     mass: mass / Float(n), gk: Float.random(in: 0.8...1.2))
        }
    }

    /// One lump of snow (the candy cane's sprinkle): falls, lands and piles up like any lump.
    func sprinkle(x: Float, y: Float, vx: Float, vy: Float, mass: Float) {
        addClump(x: x, y: y, vx: vx, vy: vy, mass: mass, gk: Float.random(in: 0.8...1.2))
    }

    /// The pointer where the mouse plow last saw it (global points), for the snowman's push.
    var pointer: SIMD2<Float>? { lastMouse }

    // MARK: Queries (Santa's gifts)

    /// A bare screen edge can still hold a gift or snowman. Keep it out of the snow simulation
    /// and its landing maps when the user turns off accumulation at the bottom.
    func screenBottom(_ i: Int) -> Surface {
        let frame = screens[i].frame
        return Surface(key: .ground(i), x: frame.minX, y: frame.maxY, width: frame.width, height: 0,
                       depth: 0.95, dropsAtEdges: false, maxHeight: Physics.groundMax * depthScale)
    }

    func visitSurface(_ key: SurfaceKey) -> Surface? {
        if case .ground(let i) = key, !settle.ground, screens.indices.contains(i) { return screenBottom(i) }
        return surfaces.first { $0.key == key }
    }

    /// Global x stretches on screen `si` where `key`'s top is the first thing falling snow reaches (not
    /// under another window): read off the flakes' landing map, so snow and gifts agree on what's exposed.
    func exposedSpans(_ key: SurfaceKey, screen si: Int) -> [ClosedRange<Float>] {
        guard screens.indices.contains(si) else { return [] }
        let step = Float(screens[si].frame.width) / Float(Physics.mapSize), left = Float(screens[si].frame.minX)
        var spans: [ClosedRange<Float>] = []
        var start: Int?
        for j in 0...Physics.mapSize {
            let k = j < Physics.mapSize ? Int(owner[si][j]) : -1
            let mine = k >= 0 && k < mapSurfaces.count && mapSurfaces[k].key == key
            if mine && start == nil { start = j }
            if !mine, let a = start { spans.append(left + Float(a) * step ... left + Float(j) * step); start = nil }
        }
        return spans
    }

    /// The snow's top (global y) on surface `key` at global x, or nil if that surface is gone or x is
    /// off its ends.
    func snowTop(_ key: SurfaceKey, x: Float) -> Float? {
        guard let s = visitSurface(key) else { return nil }
        let lx = x - Float(s.x)
        guard lx >= 0, lx < Float(s.width) else { return nil }
        if case .ground = key, !settle.ground { return Float(s.y) }
        guard let p = piles[key], !p.h.isEmpty else { return nil }
        let col = min(p.h.count - 1, Int(lx / Physics.colW))
        return Float(s.y) + s.drop(column: col) - p.lift - p.h[col]
    }

    // MARK: Landing maps

    private func buildMaps() {
        pileRevision &+= 1
        mapSurfaces = surfaces
        for (si, s) in screens.enumerated() {
            buildMap(for: s.frame, index: si, heights: &maps[si], owners: &owner[si])
        }
    }

    /// Borrow both rows once per display instead of mutating nested arrays for every column.
    private func buildMap(for screen: CGRect, index: Int, heights: inout [Float], owners: inout [Int32]) {
        let step = Float(screen.width) / Float(Physics.mapSize)
        let left = Float(screen.minX), top = Float(screen.minY)
        for j in 0..<Physics.mapSize {
            heights[j] = .infinity
            // Even without a ground pile all flakes fade at the screen edge.
            heights[Physics.mapSize + j] = Float(screen.height)
            owners[j] = -1
        }
        for (k, surf) in surfaces.enumerated() {
            if case .ground(let g) = surf.key, g != index { continue }
            guard surf.overlaps(screen), surf.visibleTop?.isEmpty != true, let p = piles[surf.key] else { continue }
            let sx = Float(surf.x), sw = Float(surf.width)
            let j0 = max(0, Int(ceil((sx - left) / step - 0.5)))
            let j1 = min(Physics.mapSize - 1, Int(floor((sx + sw - left) / step - 0.5)))
            guard j0 <= j1 else { continue }
            let isGround = surf.key == .ground(index)
            let columns = p.h
            for j in j0...j1 {
                let x = left + (Float(j) + 0.5) * step
                let col = min(columns.count - 1, max(0, Int((x - sx) / Physics.colW)))
                let y = Float(surf.y) + surf.drop(column: col) - p.lift - columns[col] - top
                if y < heights[j] {
                    // A window without a ledge can't win the map itself, but flakes and
                    // gifts shouldn't land on a hidden window behind it.
                    if case .window = surf.key, !surf.visible(at: x) || covered(CGPoint(x: CGFloat(x), y: CGFloat(y + top)), nearerThan: surf.depth) { continue }
                    heights[j] = y; owners[j] = Int32(k)
                }
                if isGround { heights[Physics.mapSize + j] = y }
            }
        }
    }
}
