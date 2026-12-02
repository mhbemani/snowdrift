import AppKit

/// The Dock's visible platter (the rounded glass bar). Read exactly through Accessibility when the
/// user allowed it (`readExact`); otherwise estimated: no other API exposes it (the Dock's own window
/// is full-screen), so it's computed the way the Dock lays
/// itself out, from its preferences (icon size, items) and the running apps. Measured from
/// screenshots on two displays (icon size 55):
///
///     |<-37->( icon )<----59---->( icon ) ... ( icon )<-59+27->( Trash )<-37->|   75 pt tall
///
/// natural width = (2·37 + (items − 1)·59 + separators·27) · iconSize/55. When that doesn't fit the
/// screen minus 40 pt on each side, the Dock shrinks *everything* to fit. Checked against four
/// measured Docks (21–25 items, 1470 and 1920 pt screens, shrunk and not): all within 1 pt.
/// Items are counted the way the Dock lays them out: Finder, pinned apps, running apps that aren't
/// pinned (in a separate "recents" section only when recent apps are shown), then a separator,
/// folders/stacks, Trash.
// ponytail: no magnification or spacer tiles; measured at icon size 55 only (assumed linear in it).
@MainActor
final class DockInfo {
    private static let referenceTile: CGFloat = 55
    private static let edge: CGFloat = 37, pitch: CGFloat = 59, separator: CGFloat = 27
    private static let height: CGFloat = 75, bottomGap: CGFloat = 5, screenMargin: CGFloat = 40
    private static let radiusPerHeight: CGFloat = 19.0 / 75           // measured on macOS 27: a ~circle, 19 pt on a 75 pt Dock

    /// The Dock's real frame, read through Accessibility when the user allowed it (`readExact`).
    private(set) var exact: CGRect?
    private var items = 0
    private var separators = 0
    private var tile: CGFloat = 55

    init() { _ = refresh() }

    /// Re-read the Dock's icon size and items. Returns true if anything changed.
    func refresh() -> Bool {
        let dock = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(dock)
        func pref<T>(_ key: String) -> T? { CFPreferencesCopyAppValue(key as CFString, dock) as? T }

        let newTile = CGFloat((pref("tilesize") as NSNumber?)?.doubleValue ?? 48).clamped(16, 128)
        let apps: [[String: Any]] = pref("persistent-apps") ?? []
        let pinned = Set(apps.compactMap { ($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String })
        let others = (pref("persistent-others") as [Any]?)?.count ?? 0
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
                  id != "com.apple.finder", !pinned.contains(id) else { return nil }
            return id
        })
        let showRecents = (pref("show-recents") as NSNumber?)?.boolValue ?? true
        var extras = running.count
        if showRecents {
            let recent: [[String: Any]] = pref("recent-apps") ?? []
            let recentIDs = recent.compactMap { ($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String }
            extras += min(3, recentIDs.filter { !pinned.contains($0) && !running.contains($0) }.count)
        }

        let newItems = 1 + apps.count + extras + others + 1                 // Finder … Trash
        let newSeparators = 1 + (showRecents && extras > 0 ? 1 : 0)
        defer { items = newItems; separators = newSeparators; tile = newTile }
        return newItems != items || newSeparators != separators || newTile != tile
    }

    /// The platter in global top-left coordinates, or nil when the Dock is hidden or on a side.
    func platter(on screens: [ScreenInfo]) -> CGRect? {
        guard let s = screens.first(where: { $0.dockThickness > 0 }) else { return nil }
        // Read through Accessibility: its left, right and height match the glass to the pixel, but its
        // frame sits 5 pt above the glass (measured from a screenshot: frame 995–1070, glass 1000–1075),
        // so the glass is placed by the measured bottom gap. Off screen (full screen): no Dock.
        if let e = exact {
            guard s.frame.intersects(e) else { return nil }
            return CGRect(x: e.minX, y: s.frame.maxY - Self.bottomGap - e.height, width: e.width, height: e.height)
        }
        let k = tile / Self.referenceTile
        let natural = (2 * Self.edge + CGFloat(max(1, items) - 1) * Self.pitch + CGFloat(separators) * Self.separator) * k
        let fit = min(1, max(0, s.frame.width - 2 * Self.screenMargin) / natural)   // shrinks to fit the screen
        let width = natural * fit, height = Self.height * k * fit
        let bottom = s.frame.maxY - Self.bottomGap
        return CGRect(x: s.frame.midX - width / 2, y: bottom - height, width: width, height: height)
    }

    func cornerRadius(on screens: [ScreenInfo]) -> Float {
        Float((platter(on: screens)?.height ?? Self.height) * Self.radiusPerHeight)
    }
}

// MARK: The exact frame, through Accessibility (opt-in)

extension DockInfo {
    /// Whether the user allowed Accessibility (no prompt).
    static var accessAllowed: Bool { AXIsProcessTrusted() }

    /// Shows macOS's own Accessibility prompt (it sends the user to System Settings to switch it on).
    static func requestAccess() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Reads the Dock's list of tiles (its AXList: the platter) through Accessibility: read-only, about
    /// a tenth of a millisecond. Returns true if the frame changed.
    func readExact() -> Bool {
        let new = Self.accessAllowed ? Self.accessibilityFrame() : nil
        defer { exact = new }
        return new != exact
    }

    private static func accessibilityFrame() -> CGRect? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        func value(_ e: AXUIElement, _ attr: String) -> CFTypeRef? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success ? v : nil
        }
        guard let children = value(app, kAXChildrenAttribute) as? [AXUIElement],
              let list = children.first(where: { value($0, kAXRoleAttribute) as? String == kAXListRole }),
              let pos = value(list, kAXPositionAttribute), let size = value(list, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, sz = CGSize.zero
        guard AXValueGetValue(pos as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &sz), sz.width > 0 else { return nil }
        return CGRect(origin: p, size: sz)                                   // global, top-left origin: like ours
    }
}

/// The one-time offer: "measure the Dock exactly", with Allow / Not Now. Shown on first launch, and
/// once again for a new version if the permission was allowed before but macOS dropped it (the app is
/// self-signed, so an update can look like a different app to macOS).
@MainActor
final class DockAccessNotice: NSObject {
    private var panel: NSPanel?
    var onAllow: (() -> Void)?

    func show() {
        guard panel == nil else { return }
        let width: CGFloat = 384
        let head = BusyNotice.header(symbol: "dock.rectangle", title: "Let the snow fit your Dock exactly",
                                     subtitle: "Snowdrift can read the Dock's real size, so snow sits right on it whatever you pin, open or minimize. macOS asks you to allow this under Accessibility. Snowdrift only reads where the Dock is; it doesn't see or control anything else.")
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

private extension CGFloat {
    func clamped(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat { Swift.min(hi, Swift.max(lo, self)) }
}
