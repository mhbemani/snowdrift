import AppKit
import QuartzCore

extension VisitAtlas {
    /// Shared sprite order for the desktop and the settings window's collection. Each caller
    /// owns its images so closing the window or ending the visit can release them.
    static func images() -> [CGImage]? {
        guard let data = Data(base64Encoded: png), let src = CGImageSourceCreateWithData(data as CFData, nil),
              let atlas = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let cut = rects.compactMap { atlas.cropping(to: $0) }
        return cut.count == rects.count ? cut : nil
    }
}

/// Draws `Visit` with Core Animation at full Retina sharpness (the snow overlay draws at 1x, which
/// would blur the sprites' outlines). A full-screen, click-through panel exists per screen only while
/// something moves on it (the team, a falling gift, glints). A resting gift is drawn in its own small
/// panel, which also takes its clicks, so it doesn't keep a full-screen layer for the window server to
/// blend every frame. Layers are only touched when the picture changed.
@MainActor
final class VisitView {
    /// The sprite sheet, cut up (by Visit.Art), and the deer frames darkened for the far reindeer.
    /// Decoded when a visit starts and dropped when it ends, so the atlas does not sit idle for the
    /// 20–45 minutes between visits.
    private var images: [CGImage] = []
    private var shaded: [CGImage] = []
    private var panels: [Int: (panel: NSPanel, root: CALayer)] = [:]
    private final class SpriteLayer: CALayer {
        var drawn: Visit.Sprite?
        var drawnOrigin = CGPoint.zero
        var drawnZ = -1
    }
    private var spriteLayers: [Int: [SpriteLayer]] = [:]
    private var ropeLayers: [Int: [CAShapeLayer]] = [:]
    private var shadeLayers: [Int: CALayer] = [:]          // the wishing star's darkened sky
    private var captionLayers: [Int: CATextLayer] = [:]
    private var buttons: [Int: GiftPanel] = [:]
    private struct GiftPanel { let panel: NSPanel; var frame: CGRect; let root: CALayer; var layers: [SpriteLayer] = [] }
    private var items: [Visit.Item] = []
    private var drawn: [Visit.Item] = []          // what the layers show now
    private let visit: Visit
    private(set) var replacesPointer = false
    var hideFromSharing = true {
        didSet {
            for p in panels.values { p.panel.sharingType = hideFromSharing ? .none : .readOnly }
            for b in buttons.values { b.panel.sharingType = hideFromSharing ? .none : .readOnly }
        }
    }

    init(visit: Visit) { self.visit = visit }

    private func loadArt() -> Bool {
        if !images.isEmpty { return true }
        guard let cut = VisitAtlas.images() else { return false }
        images = cut
        shaded = (1...3).map { Self.darken(cut[$0], by: 0.8) ?? cut[$0] }
        return true
    }

    private static func darken(_ img: CGImage, by k: CGFloat) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        ctx.draw(img, in: r)
        ctx.setBlendMode(.sourceAtop)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1 - k))
        ctx.fill(r)
        return ctx.makeImage()
    }

    /// Mirrors the model onto layers. `screens` in global top-left points.
    func update(screens: [ScreenInfo], hidden: Bool) {
        if hidden || !visit.isActive {
            replacesPointer = false
            if !panels.isEmpty || !buttons.isEmpty { tearDown() }
            if !visit.isActive && !images.isEmpty { images = []; shaded = [] }   // the visit is over: free the art
            return
        }
        guard loadArt() else { replacesPointer = false; return }
        visit.items(into: &items)
        // A resting gift doesn't change for seconds (it only wiggles every ~5 s): don't touch the
        // layers then, so the window server doesn't recomposite an unchanged picture 60 times a second.
        if items == drawn && !(panels.isEmpty && buttons.isEmpty) { return }
        // Keep both buffers: a blink or wave changes the list on consecutive frames.
        defer { swap(&drawn, &items) }
        replacesPointer = false
        let pointerScreen = visit.caneHotspot.flatMap { p in screens.firstIndex { $0.frame.contains(p) } }
        // Which screen each item is on (by its centre).
        func screen(_ x: Float, _ y: Float) -> Int? {
            let point = CGPoint(x: CGFloat(x), y: CGFloat(y))
            return screens.firstIndex { $0.frame.contains(point) } ?? screens.firstIndex { $0.frame.insetBy(dx: -200, dy: -200).contains(point) }
        }
        var used: [Int: (sprites: Int, ropes: Int)] = [:]
        var resting: [Int: [(z: Int, s: Visit.Sprite)]] = [:]
        var shaded = Set<Int>(), captioned = Set<Int>()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (z, item) in items.enumerated() {
            switch item {
            case .sprite(let s):
                if s.gift > 0 { resting[s.gift, default: []].append((z, s)); continue }
                let si = s.art == Visit.Art.cane.rawValue ? pointerScreen : screen(s.x, s.y)
                guard let si, let root = root(si, screens) else { continue }
                let n = used[si, default: (0, 0)].sprites
                used[si, default: (0, 0)].sprites = n + 1
                apply(s, to: spriteLayer(si, n, root), origin: screens[si].frame.origin, z: z)
                if s.replacesPointer { replacesPointer = panels[si]?.panel.isVisible == true }
            case .shade(let alpha, let rect):
                guard let si = screen(Float(rect.midX), Float(rect.midY)), let root = root(si, screens) else { continue }
                used[si] = used[si] ?? (0, 0)
                let l = shadeLayers[si] ?? { let l = CALayer(); l.backgroundColor = CGColor(red: 0.02, green: 0.04, blue: 0.1, alpha: 1); root.addSublayer(l); shadeLayers[si] = l; return l }()
                l.frame = root.bounds
                l.opacity = alpha
                l.zPosition = CGFloat(z)
                l.isHidden = false
                shaded.insert(si)
            case .caption(let text, let x, let y, let size, let alpha):
                guard let si = screen(x, y), let root = root(si, screens) else { continue }
                used[si] = used[si] ?? (0, 0)
                let l = captionLayers[si] ?? { let l = CATextLayer(); l.alignmentMode = .center; l.contentsScale = 2; root.addSublayer(l); captionLayers[si] = l; return l }()
                let base = NSFont.systemFont(ofSize: CGFloat(size), weight: .bold)
                let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: CGFloat(size)) } ?? base
                if (l.string as? NSAttributedString)?.string != text {
                    let shadow = NSShadow(); shadow.shadowColor = NSColor(calibratedRed: 1, green: 0.85, blue: 0.5, alpha: 0.7); shadow.shadowBlurRadius = 14
                    l.string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(calibratedRed: 1, green: 0.96, blue: 0.88, alpha: 1), .shadow: shadow])
                }
                let o = screens[si].frame.origin
                l.frame = CGRect(x: CGFloat(x) - o.x - 400, y: CGFloat(y) - o.y - CGFloat(size) * 0.75, width: 800, height: CGFloat(size) * 1.6)
                l.opacity = alpha
                l.zPosition = CGFloat(z)
                l.isHidden = false
                captioned.insert(si)
            case .rope(let r):
                guard let si = screen(r.a.x, r.a.y), let root = root(si, screens) else { continue }
                let n = used[si, default: (0, 0)].ropes
                used[si, default: (0, 0)].ropes = n + 1
                let layer = ropeLayer(si, n, root)
                let o = SIMD2(Float(screens[si].frame.minX), Float(screens[si].frame.minY))
                let path = CGMutablePath()
                func pt(_ v: SIMD2<Float>) -> CGPoint { CGPoint(x: CGFloat(v.x - o.x), y: CGFloat(v.y - o.y)) }
                path.move(to: pt(r.a))
                path.addQuadCurve(to: pt(r.b), control: pt(r.c))
                layer.path = path
                layer.strokeColor = r.far ? CGColor(red: 0.66, green: 0.47, blue: 0.16, alpha: 1) : CGColor(red: 0.79, green: 0.54, blue: 0.17, alpha: 1)
                layer.lineWidth = r.far ? 1.3 : 1.6
                layer.zPosition = CGFloat(z)
                layer.isHidden = false
            }
        }
        // Hide what wasn't used this frame; drop panels for screens with nothing on them.
        for (si, layers) in spriteLayers { for l in layers.dropFirst(used[si]?.sprites ?? 0) { l.isHidden = true } }
        for (si, layers) in ropeLayers { for l in layers.dropFirst(used[si]?.ropes ?? 0) { l.isHidden = true } }
        for (si, l) in shadeLayers where !shaded.contains(si) { l.isHidden = true }
        for (si, l) in captionLayers where !captioned.contains(si) { l.isHidden = true }
        updateGifts(resting)
        CATransaction.commit()
        for si in panels.keys where used[si] == nil { closePanel(si) }
        // The candy cane is the pointer: above menus and everything, like the real one.
        let level: NSWindow.Level = pointerScreen != nil ? NSWindow.Level(Int(CGWindowLevelForKey(.cursorWindow))) : .statusBar
        for p in panels.values where p.panel.level != level { p.panel.level = level }
    }

    private func apply(_ s: Visit.Sprite, to layer: SpriteLayer, origin o: CGPoint, z: Int) {
        let old = layer.drawn
        // A moving main splat must not rewrite the stationary fragments' layer properties.
        if old != s || layer.drawnOrigin != o || layer.drawnZ != z {
            if old?.art != s.art || old?.shade != s.shade {
                layer.contents = s.shade < 1 && (1...3).contains(s.art) ? shaded[s.art - 1] : images[s.art]
            }
            if old?.w != s.w || old?.h != s.h {
                layer.bounds = CGRect(x: 0, y: 0, width: CGFloat(abs(s.w)), height: CGFloat(s.h))
            }
            if old?.x != s.x || old?.y != s.y || layer.drawnOrigin != o {
                layer.position = CGPoint(x: CGFloat(s.x) - o.x, y: CGFloat(s.y) - o.y)
            }
            if old?.angle != s.angle || old.map({ $0.w < 0 }) != (s.w < 0) {
                var t = CATransform3DMakeRotation(CGFloat(s.angle), 0, 0, 1)
                if s.w < 0 { t = CATransform3DScale(t, -1, 1, 1) }
                layer.transform = t
            }
            if old?.alpha != s.alpha { layer.opacity = s.alpha }
            if layer.drawnZ != z { layer.zPosition = CGFloat(z) }
            layer.drawn = s; layer.drawnOrigin = o; layer.drawnZ = z
        }
        if layer.isHidden { layer.isHidden = false }
    }

    private static func spriteLayer(in root: CALayer) -> SpriteLayer {
        let l = SpriteLayer()
        l.contentsGravity = .resize
        l.contentsScale = 2
        l.minificationFilter = .trilinear
        root.addSublayer(l)
        return l
    }

    private func root(_ si: Int, _ screens: [ScreenInfo]) -> CALayer? {
        if let p = panels[si] { return p.root }
        guard let primary = NSScreen.screens.first, screens.indices.contains(si) else { return nil }
        let f = screens[si].frame                                // top-left global → Cocoa bottom-left
        let frame = CGRect(x: f.minX, y: primary.frame.height - f.maxY, width: f.width, height: f.height)
        let panel = Self.panel(frame, clicks: false, sharing: hideFromSharing)
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        // y down, like the model. Not on the view's own layer: AppKit resets that one's flip to match
        // the (unflipped) view, which drew everything mirrored vertically. A child layer keeps it.
        let host = CALayer()
        view.layer = host
        view.wantsLayer = true
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: frame.size)
        root.isGeometryFlipped = true
        host.addSublayer(root)
        panel.contentView = view
        panel.orderFrontRegardless()
        panels[si] = (panel, root)
        return root
    }

    private func spriteLayer(_ si: Int, _ n: Int, _ root: CALayer) -> SpriteLayer {
        var list = spriteLayers[si, default: []]
        while list.count <= n { list.append(Self.spriteLayer(in: root)) }
        spriteLayers[si] = list
        return list[n]
    }

    private func ropeLayer(_ si: Int, _ n: Int, _ root: CALayer) -> CAShapeLayer {
        var list = ropeLayers[si, default: []]
        while list.count <= n {
            let l = CAShapeLayer()
            l.fillColor = nil
            l.lineCap = .round
            root.addSublayer(l)
            list.append(l)
        }
        ropeLayers[si] = list
        return list[n]
    }

    private func closePanel(_ si: Int) {
        panels[si]?.panel.orderOut(nil)
        panels[si]?.panel.close()
        panels[si] = nil; spriteLayers[si] = nil; ropeLayers[si] = nil; shadeLayers[si] = nil; captionLayers[si] = nil
    }

    private func tearDown() {
        drawn = []
        for si in Array(panels.keys) { closePanel(si) }
        for b in buttons.values { b.panel.orderOut(nil); b.panel.close() }
        buttons = [:]
    }

    // MARK: Test snapshots

    /// Renders each visit panel's real layer tree (Core Animation's own `render(in:)`, so what the
    /// screen shows, flips included) over the surfaces (windows as cream boxes) into a PNG, without
    /// capturing anything else on screen.
    func snapshot(to path: String, surfaces: [Surface], screens: [ScreenInfo]) {
        for si in screens.indices {
            let f = screens[si].frame
            let gifts = buttons.values.filter { f.contains(CGPoint(x: $0.frame.midX, y: (NSScreen.screens.first?.frame.height ?? 0) - $0.frame.midY)) }
            guard panels[si] != nil || !gifts.isEmpty else { continue }
            guard let ctx = CGContext(data: nil, width: Int(f.width), height: Int(f.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            ctx.setFillColor(CGColor(red: 0.13, green: 0.19, blue: 0.31, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: f.width, height: f.height))
            for s in surfaces.reversed() where s.height > 0 {          // CG is y up: flip each box
                ctx.setFillColor(CGColor(red: 0.98, green: 0.95, blue: 0.91, alpha: 1))
                ctx.fill(CGRect(x: s.x - f.minX, y: f.height - (s.y - f.minY) - s.height, width: s.width, height: s.height))
            }
            panels[si]?.panel.contentView?.layer?.render(in: ctx)
            for g in gifts {                                            // Cocoa frame → this screen's y-up image
                ctx.saveGState()
                ctx.translateBy(x: g.frame.minX - f.minX, y: g.frame.minY - ((NSScreen.screens.first?.frame.height ?? 0) - f.maxY))
                g.panel.contentView?.layer?.render(in: ctx)
                ctx.restoreGState()
            }
            guard let img = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(dest, img, nil)
            CGImageDestinationFinalize(dest)
        }
    }

    // MARK: Resting gifts and snowmen

    /// One small panel per resting thing: draws it (a gift also takes its clicks). Moves only when the
    /// window under it moved.
    private func updateGifts(_ sprites: [Int: [(z: Int, s: Visit.Sprite)]]) {
        guard let primary = NSScreen.screens.first else { return }
        let live = visit.resting
        for id in buttons.keys where !live.contains(where: { $0.id == id }) {
            buttons[id]?.panel.orderOut(nil); buttons[id]?.panel.close(); buttons[id] = nil
        }
        for (id, r, clicks) in live {
            let frame = CGRect(x: r.minX, y: primary.frame.height - r.maxY, width: r.width, height: r.height)
            if buttons[id] == nil {
                let panel = Self.panel(frame, clicks: clicks, sharing: hideFromSharing)
                let view: NSView
                if clicks {
                    let button = GiftButton(frame: CGRect(origin: .zero, size: frame.size))
                    button.onClick = { [weak self] in self?.visit.open(id) }
                    button.onHover = { [weak self] on in self?.visit.setHover(id, on) }
                    view = button
                } else {
                    view = NSView(frame: CGRect(origin: .zero, size: frame.size))
                    view.wantsLayer = true
                }
                let root = CALayer()                                   // y down, as in `root(_:_:)`
                root.frame = view.bounds
                root.isGeometryFlipped = true
                view.layer?.addSublayer(root)
                panel.contentView = view
                panel.orderFrontRegardless()
                buttons[id] = GiftPanel(panel: panel, frame: frame, root: root)
            } else if let b = buttons[id], abs(b.frame.minX - frame.minX) > 0.5 || abs(b.frame.minY - frame.minY) > 0.5 {
                b.panel.setFrameOrigin(frame.origin)
                buttons[id]!.frame = frame
            }
            guard var b = buttons[id] else { continue }
            let mine = sprites[id] ?? []
            while b.layers.count < mine.count { b.layers.append(Self.spriteLayer(in: b.root)) }
            for (n, item) in mine.enumerated() { apply(item.s, to: b.layers[n], origin: r.origin, z: item.z) }
            for l in b.layers.dropFirst(mine.count) { l.isHidden = true }
            buttons[id] = b
        }
    }

    private static func panel(_ frame: CGRect, clicks: Bool, sharing hidden: Bool) -> NSPanel {
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = !clicks
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.sharingType = hidden ? .none : .readOnly
        p.isReleasedWhenClosed = false
        return p
    }
}

/// The landed gift's click target, a hand cursor, a hover lift. No fill: the window server passes
/// clicks through fully clear pixels, so the gift's own pixels are what take the click (a 1% white
/// fill to widen it showed as a faint lighter box around the gift on dark wallpapers).
private final class GiftButton: NSView {
    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.pointingHand.set(); onHover?(true) }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set(); onHover?(false) }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}
