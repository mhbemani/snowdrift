import SwiftUI

/// A miniature desktop. Snapshot the renderer's settings when a control changes, never read
/// preferences in the animation loop. This is a sample of settled snow, not a screen capture.
struct SnowPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private unowned let controller: Controller
    private let enabled, windows, dock, ground, shading, wobble: Bool
    private let fps: Int
    private let density, wind, scale, depth: Double
    private let snow: Color
    private let cleared: Date?
    static let sky = Color(red: 0.13, green: 0.19, blue: 0.31)

    init(_ c: Controller, fps: Int) {
        controller = c
        self.fps = fps
        enabled = c.snowOn
        windows = c.onWindows
        dock = c.onDock
        ground = c.onGround
        shading = c.shading
        wobble = c.wobble
        let weather = c.weather.current
        density = Double(weather.snowfall.density)
        wind = Double(weather.wind.speed)
        scale = Double(weather.flakeScale)
        depth = Double(weather.depthScale)
        let rgb = Controller.snowColors[weather.snowColor].rgb
        snow = Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
        cleared = c.clearedAt
    }

    var body: some View {
        let still = fps == 0 || reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / Double(max(1, fps)), paused: still)) { clock in
            let snowfall = controller.previewSnowfall
            Canvas { context, size in
                // After Clear All Snow, show fresh snow building back up at preview speed.
                let growth = still ? 1 : min(1, max(0, clock.date.timeIntervalSince(cleared ?? .distantPast) / 6))
                draw(&context, size, snowfall: snowfall, still: still, growth: growth)
            }
        }
        .background { Canvas { context, size in landscape(&context, size) } }
        .overlay(alignment: .topLeading) {
            if !enabled {
                Text("Preview · Desktop snow is off")
                    .font(.callout.weight(.medium)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Self.sky.opacity(0.9), in: RoundedRectangle(cornerRadius: 8)).padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityHidden(true)
    }

    /// The still wallpaper is separate from the animated canvas.
    private func landscape(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let w = size.width, h = size.height
        let horizon = Color(red: 0.27, green: 0.36, blue: 0.55)
        let sky = Gradient(colors: [Self.sky, horizon])
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(sky, startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
        let moon = CGPoint(x: w * 0.85, y: h * 0.23), r = min(16, h * 0.085)
        let halo = Gradient(colors: [.white.opacity(0.16), .clear])
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(halo, center: moon, startRadius: r, endRadius: 5 * r))
        ctx.fill(Path(ellipseIn: CGRect(x: moon.x - r, y: moon.y - r, width: 2 * r, height: 2 * r)), with: .color(.white.opacity(0.9)))
        for layer in 0...1 {
            var ridge = Path()
            ridge.move(to: CGPoint(x: 0, y: h))
            for i in 0...32 {
                let x = Double(i) / 32, phase = x * 16 + Double(layer) * 4
                let y = 0.64 + Double(layer) * 0.16 + 0.13 * sin(phase) + 0.04 * sin(phase * 3.5)
                ridge.addLine(to: CGPoint(x: x * w, y: y * h))
            }
            ridge.addLine(to: CGPoint(x: w, y: h))
            ctx.fill(ridge, with: .color(Self.sky.opacity(layer == 0 ? 0.5 : 0.85)))
        }
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize, snowfall: NaturalSnowfall, still: Bool, growth: Double) {
        let t = still ? 0 : snowfall.time
        let w = size.width, h = size.height
        guard w > 0, h > 0 else { return }
        let pile = growth * depth * min(9, h * 0.055)
        // Slide the front window briefly, then let its pile lean and spring back into place.
        let phase = t.truncatingRemainder(dividingBy: 10)
        let age = phase.truncatingRemainder(dividingBy: 5), direction: Double = phase < 5 ? 1 : -1
        let slide = -direction * cos(min(1, age / 0.6) * .pi)
        let bounce = wobble ? direction * sin(age * 11) * exp(-age * 2.8) : 0
        let back = CGRect(x: 0.14 * w, y: h * 0.26, width: w * 0.38, height: h * 0.44)
        let front = CGRect(x: (0.45 + 0.04 * slide) * w, y: h * 0.42, width: w * 0.32, height: h * 0.36)
        for rect in [back, front] {
            let shape = Path(roundedRect: rect, cornerRadius: 8)
            let fill = rect == back ? Self.sky : Color(red: 0.23, green: 0.32, blue: 0.5)
            ctx.fill(shape, with: .color(fill))
            ctx.stroke(shape, with: .color(.white.opacity(0.38)), lineWidth: 1)
            let bar = min(20, h * 0.13)
            for (i, light) in [Color.red, .yellow, .green].enumerated() {
                let d = bar * 0.32, x = rect.minX + 8 + Double(i) * (d + 4)
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: rect.minY + (bar - d) / 2, width: d, height: d)), with: .color(light))
            }
            let content = CGRect(x: rect.minX + 4, y: rect.minY + bar, width: rect.width - 8, height: rect.height - bar - 4)
            ctx.fill(Path(roundedRect: content, cornerRadius: 4), with: .color(.white.opacity(0.12)))
            // A few lines of type like the window on Snowdrift's icon.
            let line = min(4, content.height / 10)
            for (j, length) in [0.5, 0.66, 0.35].enumerated() {
                let y = content.minY + line * (2 + 2.5 * Double(j))
                let row = CGRect(x: content.minX + 8, y: y, width: content.width * length, height: line)
                ctx.fill(Path(roundedRect: row, cornerRadius: line / 2), with: .color(.white.opacity(0.16)))
            }
            if windows { mound(&ctx, on: rect, height: pile, lean: rect == front ? bounce : 0) }
        }
        let icon = min(16, h * 0.08), step = icon + 4
        let tray = CGRect(x: w / 2 - step * 4 - 2, y: h - icon - 12, width: 8 * step + 4, height: icon + 8)
        if ground { mound(&ctx, on: CGRect(x: -16, y: h, width: w + 32, height: 0), height: pile * 1.3) }
        ctx.fill(Path(roundedRect: tray, cornerRadius: 8), with: .color(.white.opacity(0.38)))
        for (i, tint) in [Color.blue, .white, .green, .red, .orange, .blue, .yellow, .white].enumerated() {
            let rect = CGRect(x: tray.minX + 4 + step * Double(i), y: tray.minY + 4, width: icon, height: icon)
            ctx.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(tint))
        }
        if dock { mound(&ctx, on: tray, height: pile * 0.8) }
        let base = min(140, max(40, w * h / 1200)) * density
        let count = Int((base * (still ? 1 : Double(snowfall.maximum))).rounded())
        // One fill per opacity instead of a separate Canvas draw for every flake.
        for group in 0..<4 {
            var flakes = Path()
            for i in stride(from: group, to: count, by: 4) {
                let seed = Double(i) * 12.9898, r = sin(seed) * 43758.5453
                let speed = 18 + Double(i % 5) * 7, d = (1.6 + Double(i % 3)) * scale
                let start = cos(seed) * 43758.5453
                let y = (t * speed + (start - floor(start)) * (h + 10)).truncatingRemainder(dividingBy: h + 10) - 5
                if !still && snowfall.varying && Double(i) + 0.5 > base * Double(snowfall.strength(age: (y + 5) / speed)) { continue }
                let drift = wind * (y + 5) / speed + sin(t * 0.8 + seed) * 4
                let x = ((r - floor(r)) * w + drift + w + 8).truncatingRemainder(dividingBy: w + 8) - 4
                flakes.addEllipse(in: CGRect(x: x, y: y, width: d, height: d))
            }
            ctx.fill(flakes, with: .color(snow.opacity(0.5 + Double(group) * 0.16)))
        }
    }

    private func mound(_ ctx: inout GraphicsContext, on rect: CGRect, height: Double, lean: Double = 0) {
        guard height > 0 else { return }
        let x0 = Double(rect.minX) + 4, x1 = Double(rect.maxX) - 4, y = Double(rect.minY)
        var path = Path()
        path.move(to: CGPoint(x: x0, y: y + 1))
        for i in 0...48 {
            let u = Double(i) / 48, x = (x1 - x0) * u
            let edge = min(1, min(x, x1 - x0 - x) / 12)
            let lump = 0.8 + 0.2 * sin(x / 7 + y) * sin(x / 17) + (u - 0.5) * lean
            path.addLine(to: CGPoint(x: x0 + x - edge * lean * 6, y: y - height * edge * lump))
        }
        path.addLine(to: CGPoint(x: x1, y: y + 1))
        let gradient = Gradient(colors: [snow, snow, snow.opacity(0.7)])
        let lit = GraphicsContext.Shading.linearGradient(gradient, startPoint: CGPoint(x: 0, y: y - height), endPoint: CGPoint(x: 0, y: y + 1))
        ctx.fill(path, with: shading ? lit : .color(snow))
    }
}
