import AppKit
import MetalKit
import ServiceManagement

/// Menu bar, settings, pause rules, displays and the Dock.
///
/// Pausing: drawing *and* window polling stop entirely (0 CPU) while any reason holds: snow turned
/// off, displays asleep, screen locked, screensaver running, no display. Low Power Mode halves the
/// frame rate.
@MainActor
final class Controller: NSObject {
    enum Snowfall: Int, CaseIterable { case light, medium, heavy
        var title: String { ["Light", "Medium", "Heavy"][rawValue] }
        var density: Float { [0.5, 1, 1.8][rawValue] }
    }
    enum Wind: Int, CaseIterable { case calm, breeze, windy
        var title: String { ["Calm", "Breeze", "Windy"][rawValue] }
        var speed: Float { [0, 6, 24][rawValue] }       // pt/s sideways
    }

    enum PauseReason: Hashable { case off, asleep, locked, screensaver, noDisplay }

    private let gpu: GPU
    private let dock: DockInfo
    private let snowpack: Snowpack
    private let tracker: WindowTracker
    private let baseFPS: Int
    private let screens: () -> [ScreenInfo]
    private var overlays: [(panel: NSPanel, view: MTKView, renderer: SnowRenderer)] = []
    private var pauseReasons: Set<PauseReason> = []
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let defaults = UserDefaults.standard

    private var snowfall: Snowfall {
        get { Snowfall(rawValue: defaults.object(forKey: "snowfall") as? Int ?? 1) ?? .medium }
        set { defaults.set(newValue.rawValue, forKey: "snowfall") }
    }
    private var wind: Wind {
        get { Wind(rawValue: defaults.object(forKey: "wind") as? Int ?? 1) ?? .breeze }
        set { defaults.set(newValue.rawValue, forKey: "wind") }
    }
    private var santaVisits: Bool {
        get { defaults.object(forKey: "santaVisits") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "santaVisits") }
    }
    private let visit = Visit()
    /// The collection: gifts opened, and how often each surprise turned up.
    private var giftsOpened: Int {
        get { defaults.integer(forKey: "giftsOpened") }
        set { defaults.set(newValue, forKey: "giftsOpened") }
    }
    private var finds: [String: Int] {
        get { defaults.dictionary(forKey: "surpriseFinds") as? [String: Int] ?? [:] }
        set { defaults.set(newValue, forKey: "surpriseFinds") }
    }
    private lazy var visitView = VisitView(visit: visit)
    /// `--snapshots DIR`: the visit's layers (with windows as boxes) saved as PNGs every 0.2 s, for tests.
    var snapshotDir: String?
    private var lastSnapshot: CFTimeInterval = 0

    /// Keep the snow out of screen shares and recordings (on by default).
    private var hideFromSharing: Bool {
        get { defaults.object(forKey: "hideFromSharing") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "hideFromSharing") }
    }

    /// Tell the user when the Mac has been busy for 10 s and what Snowdrift uses (on by default).
    private var warnWhenBusy: Bool {
        get { defaults.object(forKey: "warnWhenBusy") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "warnWhenBusy") }
    }
    private lazy var load = LoadWatch(meter: gpu.meter)
    private let busyNotice = BusyNotice()
    private let dockNotice = PermissionNotice()
    private let cornerNotice = PermissionNotice()
    private let corners = CornerProbe()
    private weak var preciseDockItem: NSMenuItem?
    private weak var preciseCornersItem: NSMenuItem?
    /// The user chose Allow for Precise Corners (a later loss of the permission is worth one more ask).
    private var cornersWanted: Bool {
        get { defaults.bool(forKey: "cornersWanted") }
        set { defaults.set(newValue, forKey: "cornersWanted") }
    }
    /// The user chose Allow for the exact Dock (so a later loss of the permission is worth one more ask).
    private var dockAccessWanted: Bool {
        get { defaults.bool(forKey: "dockAccessWanted") }
        set { defaults.set(newValue, forKey: "dockAccessWanted") }
    }
    private var busyStreak = 0
    private var busyQuietUntil: CFTimeInterval = 0
    /// CPU or GPU % that counts as busy (`--busy-at P` lowers it to see the notice in tests).
    var busyThreshold: Double = 85

    init(gpu: GPU, dock: DockInfo, snowpack: Snowpack, tracker: WindowTracker, fps: Int,
         screens: @escaping () -> [ScreenInfo]) throws {
        self.gpu = gpu; self.dock = dock; self.snowpack = snowpack; self.tracker = tracker
        self.baseFPS = fps; self.screens = screens
        super.init()
        statusItem.button?.image = NSImage(systemSymbolName: "snowflake", accessibilityDescription: "Snowdrift")
        visit.enabled = santaVisits
        visitView.hideFromSharing = hideFromSharing
        snowpack.afterFrame = { [weak self] now in self?.visitFrame(now) }
        visit.onSurprise = { [weak self] s in
            guard let self else { return }
            self.giftsOpened += 1
            self.finds[s.rawValue, default: 0] += 1
            self.buildMenu()
        }
        try buildOverlays()
        buildMenu()
        observeSystem()
        busyNotice.onQuit = { NSApp.terminate(nil) }
        busyNotice.onNeverAgain = { [weak self] in self?.warnWhenBusy = false; self?.buildMenu() }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkLoad(); self?.readDock(); self?.measureCorners() }
        }
        RunLoop.main.add(timer, forMode: .common)
        corners.log = snowpack.debugLog
        if snowpack.debugLog { print("corners: Screen Recording \(CornerProbe.allowed ? "allowed" : "not allowed")") }
        offerDockAccess()
        offerCorners()
    }

    /// Precise Corners: every 2 s, windows seen for the first time get their corner measured once
    /// (nothing happens when no new window appeared).
    private func measureCorners() {
        let ids = snowpack.surfaces.compactMap { s -> CGWindowID? in if case .window(let id) = s.key { return id } else { return nil } }
        guard CornerProbe.allowed || !snowpack.cornerProfiles.isEmpty else { return }
        let existing = Set((CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [])
            .compactMap { ($0[kCGWindowNumber as String] as? NSNumber).map { CGWindowID($0.uint32Value) } })
        corners.update(ids, exists: { existing.contains($0) || ids.contains($0) }) { [weak self] in
            guard let self else { return }
            self.snowpack.cornerProfiles = self.corners.profiles
        }
    }

    /// Offered like Precise Dock: on first launch, and once per new version if allowed before but dropped.
    private func offerCorners() {
        guard !CornerProbe.allowed else { return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let offered = defaults.string(forKey: "cornersOffered")
        guard offered == nil || (cornersWanted && offered != version) else { return }
        defaults.set(version, forKey: "cornersOffered")
        cornerNotice.onAllow = { [weak self] in self?.allowCorners() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            self?.cornerNotice.show(symbol: "macwindow", title: "Let the snow fit every window's corners",
                                    text: "Apps round their windows differently. Snowdrift can look once at each new window's top corner to match its shape exactly. macOS asks you to allow this under Screen Recording. Snowdrift only looks at window corners, once per window, and never saves or sends anything.")
        }
    }

    private func allowCorners() {
        cornersWanted = true
        CornerProbe.requestAccess()
    }

    /// The exact Dock, when Accessibility is allowed: re-read every 2 s (a tenth of a millisecond).
    private func readDock() {
        guard dock.readExact() else { return }
        snowpack.dockChanged()
        if snowpack.debugLog { print("dock: \(dock.exact.map { "exact \($0)" } ?? "estimated (no Accessibility)") → platter \(snowpack.dockRect.map { "\($0)" } ?? "none")") }
        buildMenu()
    }

    /// The one-time offer: on first launch, and once per new version if it was allowed before but
    /// macOS dropped it (self-signed updates look like a new app to macOS).
    private func offerDockAccess() {
        guard !DockInfo.accessAllowed else { return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let offered = defaults.string(forKey: "dockAccessOffered")
        guard offered == nil || (dockAccessWanted && offered != version) else { return }
        defaults.set(version, forKey: "dockAccessOffered")
        dockNotice.onAllow = { [weak self] in self?.allowDockAccess() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.dockNotice.show(symbol: "dock.rectangle", title: "Let the snow fit your Dock exactly",
                                  text: "Snowdrift can read the Dock's real size, so snow sits right on it whatever you pin, open or minimize. macOS asks you to allow this under Accessibility. Snowdrift only reads where the Dock is; it doesn't see or control anything else.")
        }
    }

    private func allowDockAccess() {
        dockAccessWanted = true
        DockInfo.requestAccess()
    }

    /// Every 2 s. Five busy readings in a row (10 s): the notice, then quiet for 30 minutes. Nothing
    /// while the snow is paused (Snowdrift then uses nothing to free).
    private func checkLoad() {
        guard let s = load.sample() else { return }
        if snowpack.debugLog {
            print(String(format: "load: CPU %.0f%%, GPU %@; Snowdrift %.2f%% of a core, GPU %.2f%%, %.0f MB",
                         s.systemCPU, s.systemGPU.map { String(format: "%.0f%%", $0) } ?? "?", s.ownCPU, s.ownGPU, s.ownMB))
        }
        let busy = s.systemCPU >= busyThreshold || (s.systemGPU ?? 0) >= busyThreshold
        busyStreak = busy && pauseReasons.isEmpty && warnWhenBusy ? busyStreak + 1 : 0
        let now = CACurrentMediaTime()
        guard busyStreak >= 5, now >= busyQuietUntil, !busyNotice.isShown else { return }
        busyStreak = 0
        busyQuietUntil = now + 30 * 60
        busyNotice.show(s)
    }

    // MARK: Overlays (one per display)

    private func buildOverlays() throws {
        for o in overlays { o.view.isPaused = true; o.view.delegate = nil; o.panel.orderOut(nil); o.panel.close() }
        overlays = []
        let infos = screens()
        snowpack.resetScreens(infos)
        // NSScreen.screens can be momentarily empty while displays reconfigure: wait for the next change.
        if infos.isEmpty { pauseReasons.insert(.noDisplay) } else { pauseReasons.remove(.noDisplay) }
        for (i, screen) in NSScreen.screens.enumerated() where i < infos.count {
            overlays.append(try makeOverlay(on: screen, index: i))
        }
        applyPause()
    }

    private func makeOverlay(on screen: NSScreen, index: Int) throws -> (NSPanel, MTKView, SnowRenderer) {
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .statusBar                    // above normal windows and the Dock
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true             // safety: never catch a click
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = hideFromSharing ? .none : .readOnly
        panel.isReleasedWhenClosed = false

        let view = MTKView(frame: CGRect(origin: .zero, size: screen.frame.size), device: gpu.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
        view.preferredFramesPerSecond = currentFPS
        // Render at 1x instead of Retina 2x: flakes are soft dots, so it looks the same,
        // but each drawable is 4x smaller (GPU memory + compositor work).
        view.autoResizeDrawable = false
        view.drawableSize = screen.frame.size
        (view.layer as? CAMetalLayer)?.maximumDrawableCount = 2     // one fewer full-screen buffer
        // Depth buffer for window occlusion: memoryless on Apple GPUs = lives in tile memory, no RAM.
        view.depthStencilPixelFormat = GPU.depthFormat
        view.depthStencilStorageMode = gpu.device.supportsFamily(.apple1) ? .memoryless : .private
        view.clearDepth = 1

        let renderer = try SnowRenderer(gpu: gpu, size: screen.frame.size, screenIndex: index,
                                        snowpack: snowpack, tracker: tracker,
                                        density: snowfall.density, wind: wind.speed)
        snowpack.setLandingRate(renderer.landingRate, screen: index)
        view.delegate = renderer
        panel.contentView = view
        panel.orderFrontRegardless()
        return (panel, view, renderer)
    }

    // MARK: Santa's visit

    /// While the system moves windows (a Space switch), draw at the display's top rate so the snow keeps
    /// up with them; back to the normal rate after.
    private var boosted = false
    private func boostDuringSystemMotion(_ now: CFTimeInterval) {
        let want = now < snowpack.systemMotionUntil
        guard want != boosted else { return }
        boosted = want
        for o in overlays {
            o.view.preferredFramesPerSecond = want ? (o.panel.screen?.maximumFramesPerSecond ?? currentFPS) : currentFPS
        }
    }

    private func visitFrame(_ now: CFTimeInterval) {
        boostDuringSystemMotion(now)
        visit.mouseDown = NSEvent.pressedMouseButtons & 1 != 0
        visit.frame(now: now, snowpack: snowpack, wind: wind.speed)
        CursorHider.set(hidden: visit.caneActive)                    // the candy cane stands in for the pointer
        let blizzard = visit.blizzard
        for o in overlays where o.renderer.blizzard != blizzard { o.renderer.blizzard = blizzard }
        snowpack.growthBoost = 1 + 49 * blizzard                      // piles grow 50x as fast at its height
        visitView.update(screens: snowpack.screens, hidden: !pauseReasons.isEmpty)
        if let dir = snapshotDir, visit.isActive, now - lastSnapshot >= 0.2 {
            lastSnapshot = now
            visitView.snapshot(to: "\(dir)/visit-\(Int(now * 10)).png", surfaces: snowpack.surfaces, screens: snowpack.screens)
        }
    }

    /// `--santa S`: a visit S seconds from now.
    func sendSanta(after seconds: Double) { visit.sendNow(at: CACurrentMediaTime() + seconds) }

    /// `--surprise-cycle`, `--auto-open S`: gifts bring the surprises in turn / open themselves (tests).
    func testSurprises(cycle: Bool, autoOpen: Double?, only: String?) {
        visit.forcedSurprise = only.flatMap(Visit.Surprise.init(rawValue:))
        visit.cycleSurprises = cycle
        visit.autoOpen = autoOpen
    }

    /// `--santa-every S`: a visit every S seconds (tests).
    func sendSanta(every seconds: Double) {
        visit.testInterval = seconds
        sendSanta(after: seconds)
    }

    // MARK: Pause rules

    private var currentFPS: Int { ProcessInfo.processInfo.isLowPowerModeEnabled ? min(baseFPS, 30) : baseFPS }

    private func setPaused(_ reason: PauseReason, _ on: Bool) {
        if on { pauseReasons.insert(reason) } else { pauseReasons.remove(reason) }
        applyPause()
    }

    private func applyPause() {
        let paused = !pauseReasons.isEmpty
        for o in overlays {
            o.view.isPaused = paused
            o.view.preferredFramesPerSecond = currentFPS
            if pauseReasons.contains(.off) { o.panel.orderOut(nil) } else { o.panel.orderFrontRegardless() }
        }
        tracker.setRunning(!paused)
        if paused {                                                  // no frames: give the real pointer back
            visit.endCane()
            CursorHider.set(hidden: false)
            visitView.update(screens: snowpack.screens, hidden: true)
        }
    }

    private func observeSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setPaused(.asleep, true) }
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setPaused(.asleep, false) }
        }
        // Lock screen and screensaver are only announced as distributed notifications.
        let dn = DistributedNotificationCenter.default()
        // Anyone can post these, but the worst a fake one can do is pause or resume the snow.
        let events: [(String, PauseReason, Bool)] = [
            ("com.apple.screenIsLocked", .locked, true), ("com.apple.screenIsUnlocked", .locked, false),
            ("com.apple.screensaver.didstart", .screensaver, true), ("com.apple.screensaver.didstop", .screensaver, false)]
        for (name, reason, on) in events {
            dn.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setPaused(reason, on) }
            }
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPause() }
        }
        // Displays: plugged in, removed, rearranged, or a menu bar / Dock size change.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        // The Dock's width changes with its items: running apps get icons (launch/quit), and pinning or
        // unpinning only shows up in its preferences, so those are re-read every 10 s (one small file read).
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDock() }
            }
        }
        dockTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDock() }
        }
    }

    private var dockTimer: Timer?

    private func refreshDock() {
        if dock.refresh() { snowpack.dockChanged() }
    }

    private func screensChanged() {
        let new = screens()
        if !new.isEmpty, new.map(\.frame) == snowpack.screens.map(\.frame) {
            snowpack.updateScreenMetrics(new)                  // same displays: just Dock / menu bar sizes
        } else {
            do { try buildOverlays() } catch { NSLog("Snowdrift: rebuilding overlays failed: \(error)") }
        }
    }

    // MARK: Menu

    private func buildMenu() {
        let menu = NSMenu()
        let snow = item("Snow", #selector(toggleSnow(_:)))
        snow.state = pauseReasons.contains(.off) ? .off : .on
        menu.addItem(snow)
        menu.addItem(.separator())
        menu.addItem(submenu("Snowfall", Snowfall.allCases.map { ($0.title, $0.rawValue, $0 == snowfall) }, #selector(pickSnowfall(_:))))
        menu.addItem(submenu("Wind", Wind.allCases.map { ($0.title, $0.rawValue, $0 == wind) }, #selector(pickWind(_:))))
        menu.addItem(item("Clear All Snow", #selector(clearSnow)))
        let santa = item("Santa Visits", #selector(toggleSanta(_:)))
        santa.state = santaVisits ? .on : .off
        menu.addItem(santa)
        menu.addItem(item("Send Santa Now", #selector(sendSantaNow)))
        // The collection: what the gifts have brought so far.
        let opened = NSMenuItem(title: "Gifts Opened: \(giftsOpened)", action: nil, keyEquivalent: "")
        let found = NSMenu()
        for s in Visit.Surprise.allCases {
            let n = finds[s.rawValue] ?? 0
            let row = NSMenuItem(title: "\(Visit.surpriseNames[s] ?? s.rawValue)" + (n > 0 ? "  ×\(n)" : "  (not found yet)"), action: nil, keyEquivalent: "")
            row.isEnabled = false
            found.addItem(row)
        }
        opened.submenu = found
        menu.addItem(opened)
        let precise = item("Precise Dock…", #selector(preciseDock(_:)))
        precise.state = DockInfo.accessAllowed ? .on : .off
        preciseDockItem = precise
        menu.addItem(precise)
        let preciseCorners = item("Precise Corners…", #selector(preciseCorners(_:)))
        preciseCorners.state = CornerProbe.allowed ? .on : .off
        preciseCornersItem = preciseCorners
        menu.addItem(preciseCorners)
        let warn = item("Warn When Mac Is Busy", #selector(toggleWarn(_:)))
        warn.state = warnWhenBusy ? .on : .off
        menu.addItem(warn)
        let hide = item("Hide from Screen Sharing", #selector(toggleHide(_:)))
        hide.state = hideFromSharing ? .on : .off
        menu.addItem(hide)
        // Login items are only allowed for a real app bundle (not `swift run`).
        if Bundle.main.bundleURL.pathExtension == "app" {
            let login = item("Launch at Login", #selector(toggleLogin(_:)))
            login.state = SMAppService.mainApp.status == .enabled ? .on : .off
            menu.addItem(login)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Snowdrift", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        statusItem.menu = menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        return i
    }

    private func submenu(_ title: String, _ choices: [(String, Int, Bool)], _ action: Selector) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (name, tag, selected) in choices {
            let i = item(name, action)
            i.tag = tag
            i.state = selected ? .on : .off
            sub.addItem(i)
        }
        parent.submenu = sub
        return parent
    }

    @objc private func toggleSnow(_ sender: NSMenuItem) {
        setPaused(.off, sender.state == .on)
        sender.state = pauseReasons.contains(.off) ? .off : .on
    }

    @objc private func pickSnowfall(_ sender: NSMenuItem) {
        guard let choice = Snowfall(rawValue: sender.tag) else { return }
        snowfall = choice
        for (i, o) in overlays.enumerated() { snowpack.setLandingRate(o.renderer.setDensity(choice.density), screen: i) }
        buildMenu()
    }

    @objc private func pickWind(_ sender: NSMenuItem) {
        guard let choice = Wind(rawValue: sender.tag) else { return }
        wind = choice
        for o in overlays { o.renderer.wind = choice.speed }
        buildMenu()
    }

    @objc private func clearSnow() { snowpack.clearAll() }

    @objc private func toggleSanta(_ sender: NSMenuItem) {
        santaVisits.toggle()
        visit.enabled = santaVisits
        buildMenu()
    }

    @objc private func sendSantaNow() { visit.sendNow(at: CACurrentMediaTime() + 1) }

    /// Registers / removes Snowdrift as a login item (macOS shows it in System Settings → General →
    /// Login Items, where it can also be turned off).
    @objc private func toggleLogin(_ sender: NSMenuItem) {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            NSLog("Snowdrift: launch at login failed: \(error)")
        }
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        buildMenu()
    }

    /// Off: asks macOS for Accessibility. On: opens its settings pane (only the user can switch it off).
    @objc private func preciseDock(_ sender: NSMenuItem) {
        if DockInfo.accessAllowed {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        } else {
            allowDockAccess()
        }
    }

    /// Off: asks macOS for Screen Recording. On: opens its settings pane (only the user can switch it off).
    @objc private func preciseCorners(_ sender: NSMenuItem) {
        if CornerProbe.allowed {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        } else {
            allowCorners()
        }
    }

    @objc private func toggleWarn(_ sender: NSMenuItem) {
        warnWhenBusy.toggle()
        buildMenu()
    }

    @objc private func toggleHide(_ sender: NSMenuItem) {
        hideFromSharing.toggle()
        visitView.hideFromSharing = hideFromSharing
        for o in overlays { o.panel.sharingType = hideFromSharing ? .none : .readOnly }
        buildMenu()
    }
}

/// The menu runs its own event loop (no frames meanwhile): the candy cane ends and the real pointer
/// comes back while it's open.
extension Controller: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        preciseDockItem?.state = DockInfo.accessAllowed ? .on : .off     // the permissions as macOS has them now
        preciseCornersItem?.state = CornerProbe.allowed ? .on : .off
        visit.endCane()
        CursorHider.set(hidden: false)
    }
}
