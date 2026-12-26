import AppKit
@preconcurrency import ScreenCaptureKit

/// Precise Corners (opt-in): each window's real top corner, measured once from the window's own image.
///
/// Apps round their windows differently (measured on macOS 27: Finder ~16 pt, Telegram ~29 pt), and
/// nothing in macOS reports it: the window server keeps every window's shape as a plain rectangle and
/// only paints the rounding when compositing. So with Screen Recording allowed, the first time a window
/// is seen its top-left 40×40 pt are captured (ScreenCaptureKit: that window alone, without its shadow,
/// off the main thread), and the image's transparency gives how far its top edge has curved down at each
/// point from its side. Kept while the window exists; a new window is measured once too. Nothing is
/// saved or sent. Without the permission, windows keep the standard corner.
@MainActor
final class CornerProbe {
    private static let size = 40                         // pt captured: covers corners up to ~40 pt
    private static let scale = 2                         // px per pt, for half-point precision

    /// Measured corners: drop (pt) at d = i + 0.5 pt from the window's side; [] = square corner.
    private(set) var profiles: [CGWindowID: [Float]] = [:]
    private var tried = Set<CGWindowID>()                // measured or failed: never captured twice
    private var lastPrune: CFTimeInterval = 0
    private var busy = false
    var log = false

    static var allowed: Bool { CGPreflightScreenCaptureAccess() }
    /// macOS's own prompt (it sends the user to System Settings → Privacy & Security → Screen Recording).
    static func requestAccess() { _ = CGRequestScreenCaptureAccess() }

    /// Called with the windows on screen now: measures the ones never seen (one batch at a time) and
    /// forgets closed ones. `done` publishes changes after pruning or measuring.
    func update(_ ids: [CGWindowID], done: @escaping () -> Void) {
        guard !busy else { return }
        // Only ask WindowServer about other Spaces if a previously seen window is missing.
        // A minimized window can stay there for hours: use the same cadence as parked snow.
        let now = CACurrentMediaTime()
        if !tried.isEmpty, now - lastPrune >= 10, !tried.isSubset(of: ids) {
            lastPrune = now
            if let existing = WindowTracker.existingWindowIDs() {
                tried.formIntersection(existing.union(ids))
                let before = profiles.count
                profiles = profiles.filter { tried.contains($0.key) }
                if profiles.count != before { done() }
            }
        }
        let new = ids.filter { !tried.contains($0) }
        guard !new.isEmpty, Self.allowed else { return }
        busy = true
        tried.formUnion(new)
        Task { @MainActor in
            defer { busy = false; done() }
            let content: SCShareableContent
            do { content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) } catch {
                if log { print("corners: can't list windows: \(error.localizedDescription)") }
                return
            }
            for id in new {
                guard let w = content.windows.first(where: { $0.windowID == id }) else {
                    if log { print("corners: window \(id) not in the shareable list") }
                    continue
                }
                let app = w.owningApplication?.applicationName ?? "?"
                switch await Self.measure(w) {
                case .success(let p):
                    profiles[id] = p
                    if log { print("corners: window \(id) (\(app)) \(Int(w.frame.width))×\(Int(w.frame.height)): corner \(p.count) pt, drop by pt from the side \(p.prefix(30).map { String(format: "%.1f", $0) }.joined(separator: " "))") }
                case .failure(let why):
                    if log { print("corners: window \(id) (\(app)) not measured: \(why.reason)") }
                }
            }
        }
    }

    struct Failure: Error { let reason: String }

    /// The window's top-left corner from its own image: per point from its left side, the first row from
    /// the top that is mostly opaque.
    private static func measure(_ w: SCWindow) async -> Result<[Float], Failure> {
        guard w.frame.width > 2 * CGFloat(size), w.frame.height > 2 * CGFloat(size) else { return .failure(Failure(reason: "too small")) }
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = CGRect(x: 0, y: 0, width: size, height: size)
        cfg.width = size * scale
        cfg.height = size * scale
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        cfg.scalesToFit = true                               // fill the 2× image (else it lands 1× in its top-left quarter)
        let image: CGImage
        do { image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) } catch {
            return .failure(Failure(reason: "capture failed: \(error.localizedDescription)"))
        }
        let (pw, ph) = (image.width, image.height)
        var px = [UInt8](repeating: 0, count: pw * ph * 4)
        guard let ctx = CGContext(data: &px, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return .failure(Failure(reason: "no bitmap")) }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: pw, height: ph))      // row 0 of px = the image's top row
        var drop: [Float] = []
        for d in 0..<size {
            let x = min(pw - 1, d * pw / size + pw / size / 2)
            var row = ph
            for y in 0..<ph where px[(y * pw + x) * 4 + 3] > 127 { row = y; break }
            drop.append(Float(row) * Float(size) / Float(ph))
        }
        // A corner curves down near the side and is flat further in; anything else (a see-through top,
        // an odd shape) isn't trusted: the standard corner is used instead.
        guard let last = drop.last, last < 1 else { return .failure(Failure(reason: "top not flat 40 pt in (drop \(drop.last ?? -1))")) }
        guard (drop.first ?? 0) < Float(size) - 1 else { return .failure(Failure(reason: "no opaque pixels in the corner")) }
        while let l = drop.last, l == 0 { drop.removeLast() }
        return .success(drop)
    }
}

/// A one-time offer for a permission: what it's for, Allow / Not Now (the notices' frosted style).
@MainActor
final class PermissionNotice: NSObject {
    private var panel: NSPanel?
    var onAllow: (() -> Void)?

    func show(symbol: String, title: String, text: String) {
        guard panel == nil else { return }
        let width: CGFloat = 384
        let head = BusyNotice.header(symbol: symbol, title: title, subtitle: text)
        let later = NSButton(title: "Not Now", target: self, action: #selector(laterTapped))
        later.bezelStyle = .rounded
        let allow = NSButton(title: "Allow…", target: self, action: #selector(allowTapped))
        allow.bezelStyle = .rounded
        allow.keyEquivalent = "\r"
        allow.bezelColor = .controlAccentColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, later, allow])
        buttons.spacing = 8
        let all = NSStackView(views: [head, buttons])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 14
        all.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 14, right: 16)
        for v in [head, buttons] { v.translatesAutoresizingMaskIntoConstraints = false; v.widthAnchor.constraint(equalToConstant: width - 32).isActive = true }
        panel = BusyNotice.present(all, width: width)
    }

    private func close() { if let p = panel { panel = nil; BusyNotice.dismiss(p) } }
    @objc private func laterTapped() { close() }
    @objc private func allowTapped() { close(); onAllow?() }
}
