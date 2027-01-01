import AppKit
import MetalKit
import ServiceManagement

/// Menu bar, settings, pause rules, displays and the Dock.
///
/// Pausing: drawing *and* window polling stop entirely (0 CPU) while any reason holds: snow turned
/// off, displays asleep, screen locked, screensaver running, no display. Power changes adjust
/// drawing rates in place without rebuilding the overlays or resetting piles.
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
    private var powerNotifications: PowerNotifications?
    private var power = PowerState(source: .unknown, lowPowerMode: false, saverEnabled: true)

    var weather = Weather(defaults: .standard) {
        didSet {
            guard weather != oldValue else { return }
            weather.save(to: defaults)
            applySettings(previousSnowfall: oldValue.current.snowfall)
        }
    }
    var naturalSnowfall: Bool {
        get { snowpack.snowfall.mode != .steady }
        set {
            defaults.set(newValue, forKey: "naturalSnowfall")
            snowpack.snowfall.setMode(newValue ? .natural : .steady)
            appWindow?.refresh()
        }
    }
    var previewSnowfall: NaturalSnowfall { snowpack.snowfall }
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
    var snowmanDemo = false
    var snowballDemo = false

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
    private var loadTask: Task<Void, Never>?
    private let busyNotice = BusyNotice()
    private let dockNotice = PermissionNotice()
    private let cornerNotice = PermissionNotice()
    private let corners = CornerProbe()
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
    /// The last load reading (every 2 s), for the app window.
    private(set) var lastLoad: LoadWatch.Sample?
    private var appWindow: AppWindow?

    // Appearance and where snow settles (the app window). 0/1/2 = small/medium/large, thin/medium/deep,
    // rarely/sometimes/often.
    static let snowColors: [(name: String, rgb: SIMD3<Float>)] = [("Pure white", [1, 1, 1]), ("Moonlight", [0.86, 0.91, 1]),
                                                                ("Lilac", [0.92, 0.88, 1]), ("Warm", [1, 0.96, 0.88])]
    private func bool(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
    var santaOften: Int {
        get {
            guard let value = defaults.object(forKey: "santaOften") as? Int, (0...2).contains(value) else { return 1 }
            return value
        }
        set { defaults.set(newValue, forKey: "santaOften"); applySettings() }
    }
    var shading: Bool { get { bool("shading") } set { defaults.set(newValue, forKey: "shading"); applySettings() } }
    var wobble: Bool { get { bool("wobble") } set { defaults.set(newValue, forKey: "wobble"); applySettings() } }
    var onWindows: Bool { get { bool("onWindows") } set { defaults.set(newValue, forKey: "onWindows"); applySettings() } }
    var onDock: Bool { get { bool("onDock") } set { defaults.set(newValue, forKey: "onDock"); applySettings() } }
    /// The ❄ in the menu bar (on by default). Off: opening Snowdrift again brings up its window.
    var showInMenuBar: Bool { get { bool("showInMenuBar") } set { defaults.set(newValue, forKey: "showInMenuBar"); buildMenu() } }
    var onGround: Bool { get { bool("onGround") } set { defaults.set(newValue, forKey: "onGround"); applySettings() } }

    /// Puts the settings above into the snow, the renderers and Santa's schedule.
    private func applySettings(previousSnowfall: Snowfall? = nil) {
        let current = weather.current, rgb = Self.snowColors[current.snowColor].rgb
        for (i, o) in overlays.enumerated() {
            // Only a change of snowfall affects the baseline landing rate.
            if let previousSnowfall, previousSnowfall != current.snowfall {
                snowpack.setLandingRate(o.renderer.setDensity(current.snowfall.density), screen: i)
            }
            o.renderer.wind = current.wind.speed
            o.renderer.setLook(tint: rgb, flakeScale: current.flakeScale, shading: shading)
        }
        if snowpack.depthScale != current.depthScale { snowpack.depthScale = current.depthScale }
        snowpack.wobble = wobble
        if snowpack.settle != (onWindows, onDock, onGround) { snowpack.setSettle(windows: onWindows, dock: onDock, ground: onGround) }
        visit.spacing = [2, 1, 0.5][santaOften]
        appWindow?.refresh()
    }
    private var busyQuietUntil: CFTimeInterval = 0
    /// CPU or GPU % that counts as busy (`--busy-at P` lowers it to see the notice in tests).
    var busyThreshold: Double = 85

    init(gpu: GPU, dock: DockInfo, snowpack: Snowpack, tracker: WindowTracker, fps: Int,
         screens: @escaping () -> [ScreenInfo], testRun: Bool = false, naturalDemo: Bool = false) throws {
        self.gpu = gpu; self.dock = dock; self.snowpack = snowpack; self.tracker = tracker
        self.baseFPS = fps; self.screens = screens
        super.init()
        snowpack.snowfall.setMode(naturalDemo ? .demo : (defaults.bool(forKey: "naturalSnowfall") ? .natural : .steady))
        statusItem.button?.image = NSImage(systemSymbolName: "snowflake", accessibilityDescription: "Snowdrift")
        visit.enabled = santaVisits
        visit.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        visitView.hideFromSharing = hideFromSharing
        snowpack.afterFrame = { [weak self] now in self?.visitFrame(now) }
        visit.onSurprise = { [weak self] s in
            guard let self, !testRun else { return }     // test gifts don't count towards the collection
            self.giftsOpened += 1
            self.finds[s.rawValue, default: 0] += 1
            self.buildMenu()
        }
        observeSystem()
        refreshPower()
        // A launch during display sleep missed the sleep notification. Pause polling too,
        // but keep running if even one display is awake (e.g. an external monitor).
        let displays = NSScreen.screens
        if !displays.isEmpty, displays.allSatisfy({ screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
            return CGDisplayIsAsleep(id) != 0
        }) {
            pauseReasons.insert(.asleep)
        }
        try buildOverlays()
        buildMenu()
        busyNotice.onQuit = { NSApp.terminate(nil) }
        busyNotice.onNeverAgain = { [weak self] in self?.warnWhenBusy = false; self?.buildMenu() }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDesktop() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        corners.log = snowpack.debugLog
        if snowpack.debugLog { print("corners: Screen Recording \(CornerProbe.allowed ? "allowed" : "not allowed")") }
        if !testRun {
            offerDockAccess()
            offerCorners()
        }
    }

    /// Measure the real overlay, including window polling, Metal presentation and any requested visits.
    func benchmark(seconds: Double) {
        busyQuietUntil = .infinity
        print("bench: \(gpu.device.name), requested \(baseFPS) fps, \(weather.current.snowfall.title) snow, \(weather.current.wind.title) wind; warming up 3 s")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [self] in
            print("bench: \(powerSummary); Smart Battery Saver \(smartBatterySaver ? "on" : "off")")
            for (i, o) in overlays.enumerated() {
                let s = snowpack.screens[i], pacer = o.renderer.pacer
                print("bench: screen \(i): \(Int(s.frame.width))×\(Int(s.frame.height)) pt, \(s.maxFPS) Hz, target \(pacer.target) fps, driver \(pacer.driver) Hz")
            }
            let counters0 = LoadWatch.processCounters()
            let gpu0 = gpu.meter.snapshot(), cpu0 = LoadWatch.ownCPUSeconds(), start = CACurrentMediaTime()
            // Wrap the normal callback only during the run. `now` is the start of Snowpack.frame.
            let after = snowpack.afterFrame
            var frames = 0, snowTime = 0.0, visitTime = 0.0
            snowpack.afterFrame = { now in
                let t = CACurrentMediaTime()
                after?(now)
                snowTime += t - now
                visitTime += CACurrentMediaTime() - t
                frames += 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
                let dt = CACurrentMediaTime() - start, cpu = LoadWatch.ownCPUSeconds() - cpu0
                let gpu1 = gpu.meter.snapshot(), mb = LoadWatch.footprintMB()
                let counters1 = LoadWatch.processCounters()
                for i in overlays.indices {
                    let drawn = gpu1.frames[i, default: 0] - gpu0.frames[i, default: 0]
                    print(String(format: "bench: screen %d: %d frames in %.2f s (%.2f fps)", i, drawn, dt, Double(drawn) / dt))
                }
                print(String(format: "bench: CPU %.2f%% of one core; Metal %.2f%%; footprint %.1f MiB (peak %.1f)",
                             cpu / dt * 100, (gpu1.seconds - gpu0.seconds) / dt * 100, mb.current, mb.peak))
                if let a = counters0, let b = counters1 {
                    if b.instructions > a.instructions {
                        print(String(format: "bench: %.1f million instructions/s", Double(b.instructions - a.instructions) / dt / 1e6))
                    }
                    if b.energyNJ > a.energyNJ {
                        print(String(format: "bench: estimated process power %.1f mW", Double(b.energyNJ - a.energyNJ) / dt / 1e6))
                    }
                }
                if frames > 0 {
                    print(String(format: "bench: mean wall time per tick: snow %.1f µs, visits %.1f µs; %d surfaces", snowTime * 1e6 / Double(frames),
                                 visitTime * 1e6 / Double(frames), snowpack.surfaces.count))
                }
                print("bench (including warm-up): \(tracker.stats())")
                NSApp.terminate(nil)
            }
        }
    }

    private func refreshDesktop() {
        if pauseReasons.isEmpty {
            checkLoad()
            readDock()
            measureCorners()
        } else if pauseReasons == [.off], appWindow?.needsReadings == true {
            // System still shows live readings with desktop snow off.
            checkLoad()
        }
        if pauseReasons.isEmpty || pauseReasons == [.off] { appWindow?.refreshPermissions() }
    }

    /// Precise Corners: every 2 s, windows seen for the first time get their corner measured once
    /// (nothing happens when no new window appeared).
    private func measureCorners() {
        let ids = snowpack.surfaces.compactMap { s -> CGWindowID? in if case .window(let id) = s.key { return id } else { return nil } }
        corners.update(ids) { [weak self] in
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

    /// A changed Dock frame affects snow geometry only. Keep the settings window out of this timer.
    private func readDock() {
        guard dock.readExact() else { return }
        snowpack.dockChanged()
        if snowpack.debugLog { print("dock: \(dock.exact.map { "exact \($0)" } ?? "estimated (no Accessibility)") → platter \(snowpack.dockRect.map { "\($0)" } ?? "none")") }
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
        guard loadTask == nil else { return }
        loadTask = Task { [weak self, load] in
            let sample = await load.sample()
            guard let self, !Task.isCancelled else { return }
            self.loadTask = nil
            if let sample { self.publishLoad(sample) }
        }
    }

    private func publishLoad(_ s: LoadWatch.Sample) {
        lastLoad = s
        appWindow?.refreshLoad()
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
        // Visit panels use the same display indices and frames as the snow overlays.
        CursorHider.set(hidden: false)
        visit.resetPointerTracking()
        visitView.update(screens: snowpack.screens, hidden: true)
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
        applySettings()            // new renderers get the look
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
        view.isPaused = true                         // applyPause starts all views once their rates are set
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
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
                                        density: weather.current.snowfall.density, wind: weather.current.wind.speed,
                                        pacer: framePacer(for: index))
        snowpack.setLandingRate(renderer.landingRate, screen: index)
        view.delegate = renderer
        panel.contentView = view
        panel.orderFrontRegardless()
        return (panel, view, renderer)
    }

    // MARK: Smart Battery Saver

    var smartBatterySaver: Bool {
        get { bool("smartBatterySaver") }
        set {
            defaults.set(newValue, forKey: "smartBatterySaver")
            refreshPower()
        }
    }

    var powerSummary: String {
        let source = power.source.description
        guard pauseReasons.isEmpty else { return "\(source) · Snow paused" }
        guard let limit = power.mode.desktopLimit else { return "\(source) · \(baseFPS) fps target" }
        let system = power.lowPowerMode ? " · Low Power Mode" : ""
        let preview = power.mode.previewFPS == 0 ? " · Still preview" : ""
        return "\(source)\(system) · Up to \(min(baseFPS, limit)) fps\(preview)"
    }

    private func refreshPower() {
        let next = PowerState.read(saverEnabled: smartBatterySaver)
        guard next != power else { return }
        let previous = power.mode
        power = next
        if power.mode != previous {
            tracker.setPowerMode(power.mode)
            applyFrameRates()
        }
        if snowpack.debugLog { print("power: \(powerSummary)") }
        appWindow?.refresh()
    }

    private func framePacer(for index: Int) -> FramePacer {
        FramePacer(requested: baseFPS, display: snowpack.screens[index].maxFPS, power: power.mode, boosted: boosted)
    }

    private func applyFrameRates() {
        for (i, o) in overlays.enumerated() {
            let pacer = framePacer(for: i), previous = o.renderer.pacer
            if o.view.isPaused || pacer.target != previous.target || pacer.driver != previous.driver {
                o.renderer.pacer = pacer
            }
            if o.view.preferredFramesPerSecond != pacer.driver { o.view.preferredFramesPerSecond = pacer.driver }
        }
    }

    /// While the system moves windows (a Space switch), draw at the display's top rate so the snow keeps
    /// up with them; back to the normal rate after. Energy limits always take precedence.
    private var boosted = false
    private func boostDuringSystemMotion(_ now: CFTimeInterval) {
        let want = now < snowpack.systemMotionUntil
        guard want != boosted else { return }
        boosted = want
        applyFrameRates()
    }

    // MARK: Santa's visit

    private func visitFrame(_ now: CFTimeInterval) {
        boostDuringSystemMotion(now)
        // Wait for the first desktop frame: the Dock and landing surfaces are ready and
        // a launch during display sleep won't spend the snowman's lifetime off screen.
        if snowmanDemo {
            visit.demoSnowman(in: snowpack, now: now)
            snowmanDemo = false
        }
        if snowballDemo {
            visit.demoSnowball(in: snowpack, now: now)
            snowballDemo = false
        }
        guard visit.needsFrame(at: now) else { return }
        let previousAction = appWindow == nil ? nil : santaAction
        visit.frame(now: now, snowpack: snowpack, wind: weather.current.wind.speed, pointer: snowpack.pointer)
        if let previousAction, previousAction != santaAction { appWindow?.refresh() }
        let blizzard = visit.blizzard
        for o in overlays where o.renderer.blizzard != blizzard { o.renderer.blizzard = blizzard }
        snowpack.blizzard = blizzard
        visitView.update(screens: snowpack.screens, hidden: !pauseReasons.isEmpty)
        // Only a fully opaque cane placed on the pointer's display can replace the real cursor.
        CursorHider.set(hidden: visitView.replacesPointer)
        if let dir = snapshotDir, visit.isActive, now - lastSnapshot >= 0.2 {
            lastSnapshot = now
            visitView.snapshot(to: "\(dir)/visit-\(Int(now * 10)).png", surfaces: snowpack.surfaces, screens: snowpack.screens)
        }
    }

    /// `--santa S`: a visit S seconds from now.
    func sendSanta(after seconds: Double) {
        visit.sendNow(at: CACurrentMediaTime() + seconds)
        appWindow?.refresh()
    }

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

    var previewFPS: Int {
        pauseReasons.isEmpty ? power.mode.previewFPS : 0
    }

    private func setPaused(_ reason: PauseReason, _ on: Bool) {
        if on { pauseReasons.insert(reason) } else { pauseReasons.remove(reason) }
        applyPause()
    }

    private func applyPause() {
        let paused = !pauseReasons.isEmpty
        if paused { boosted = false }
        applyFrameRates()
        for o in overlays {
            o.view.isPaused = paused
            if pauseReasons.contains(.off) { o.panel.orderOut(nil) } else { o.panel.orderFrontRegardless() }
        }
        tracker.setRunning(!paused)
        if paused {                                                  // no frames: give the real pointer back
            busyStreak = 0
            loadTask?.cancel()                                       // discard readings from before the pause
            loadTask = nil
            lastLoad = nil
            appWindow?.refreshLoad()
            load = LoadWatch(meter: gpu.meter)                      // don't count a long pause as a busy sample
            snowpack.resetInput()
            visit.endCane()
            visit.resetPointerTracking()
            CursorHider.set(hidden: false)
            visitView.update(screens: snowpack.screens, hidden: true)
        }
        appWindow?.refresh()     // the preview follows sleep and lock too
    }

    private func observeSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [tracker] _ in tracker.orderMayHaveChanged() }
        }
        ws.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.visit.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        }
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setPaused(.asleep, true) }
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshPower()  // the adapter may have changed while the Mac slept
                self?.setPaused(.asleep, false)
            }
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
        powerNotifications = PowerNotifications { [weak self] in self?.refreshPower() }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPower() }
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
        dockTimer?.tolerance = 1
    }

    private var dockTimer: Timer?

    private func refreshDock() {
        if dock.refresh() { snowpack.dockChanged() }
    }

    private func screensChanged() {
        let new = screens()
        if !new.isEmpty, new.count == overlays.count, new.map(\.frame) == snowpack.screens.map(\.frame) {
            // A refresh-rate change alone shouldn't reset the Dock and ground piles.
            snowpack.updateScreenMetrics(new)
            applyFrameRates()
        } else {
            do { try buildOverlays() } catch { NSLog("Snowdrift: rebuilding overlays failed: \(error)") }
        }
    }

    // MARK: Menu

    /// The ❄ menu: quick actions only; every setting lives in the Snowdrift window.
    private func buildMenu() {
        let menu = NSMenu()
        menu.addItem(item("Open Snowdrift…", #selector(openWindow)))
        menu.addItem(.separator())
        let snow = item("Snow", #selector(toggleSnow(_:)))
        snow.state = snowOn ? .on : .off
        menu.addItem(snow)
        menu.addItem(item("Clear All Snow", #selector(clearSnow)))
        menu.addItem(item(santaAction.rawValue, #selector(sendSantaNow)))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Snowdrift", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        statusItem.menu = menu
        statusItem.isVisible = showInMenuBar
        appWindow?.refresh()
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        return i
    }

    @objc private func openWindow() {
        if appWindow == nil {
            appWindow = AppWindow(controller: self) { [weak self] in
                self?.appWindow = nil
                self?.tracker.orderMayHaveChanged()
            }
        }
        appWindow?.show()
        tracker.orderMayHaveChanged()
    }

    /// Opening Snowdrift again (Finder, Launchpad, Spotlight) while it runs shows its window.
    func reopen() { openWindow() }

    /// `--window-shots DIR` (README pictures): every section of the window as a PNG, then quit.
    func windowShots(to dir: String) {
        openWindow()
        appWindow?.shots(to: dir) { NSApp.terminate(nil) }
    }

    var snowOn: Bool {
        get { !pauseReasons.contains(.off) }
        set { setPaused(.off, !newValue); buildMenu() }
    }
    var santaOn: Bool {
        get { santaVisits }
        set { santaVisits = newValue; visit.enabled = newValue; buildMenu() }
    }
    var warnBusy: Bool {
        get { warnWhenBusy }
        set { warnWhenBusy = newValue; buildMenu() }
    }
    var hideSharing: Bool {
        get { hideFromSharing }
        set {
            hideFromSharing = newValue
            visitView.hideFromSharing = newValue
            for o in overlays { o.panel.sharingType = newValue ? .none : .readOnly }
            buildMenu()
        }
    }
    var canLaunchAtLogin: Bool { Bundle.main.bundleURL.pathExtension == "app" }
    // SwiftUI can read a toggle's binding many times per update. Query ServiceManagement
    // off the render thread when System opens/regains focus, never from the binding.
    private var loginItemEnabled: Bool?
    private var loginQuery: Task<Void, Never>?
    var loginItemLoaded: Bool { loginItemEnabled != nil }

    func refreshLoginItem() {
        guard canLaunchAtLogin, loginQuery == nil else { return }
        loginQuery = Task { [weak self] in
            let enabled = await Task.detached(priority: .utility) { SMAppService.mainApp.status == .enabled }.value
            guard let self, !Task.isCancelled else { return }
            self.loginQuery = nil
            if self.loginItemEnabled != enabled {
                self.loginItemEnabled = enabled
                self.appWindow?.refresh()
            }
        }
    }

    var launchAtLogin: Bool {
        get { loginItemEnabled ?? false }
        set {
            loginQuery?.cancel()
            loginQuery = nil
            let service = SMAppService.mainApp
            do { if newValue { try service.register() } else { try service.unregister() } } catch {
                NSLog("Snowdrift: launch at login failed: \(error)")
            }
            let status = service.status
            loginItemEnabled = status == .enabled
            if status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            appWindow?.refresh()
        }
    }
    var collection: (opened: Int, finds: [String: Int]) {
        (giftsOpened, finds)
    }
    private(set) var clearedAt: Date?
    func clearAllSnow() {
        snowpack.clearAll()
        clearedAt = Date()
        appWindow?.refresh()
    }
    enum SantaAction: String {
        case send = "Send Santa Now", flying = "Santa’s on the way", full = "Open a gift first"
    }
    var santaAction: SantaAction {
        if visit.requested || visit.flight != nil { return .flying }
        return visit.gifts.count < Visit.maxGifts ? .send : .full
    }
    var canSendSanta: Bool { snowOn && santaAction == .send }
    func sendSantaSoon() {
        guard canSendSanta else { return }
        sendSanta(after: 1)
    }
    /// Off: asks macOS. On: opens its settings pane (only the user can switch a permission off).
    func preciseDockTapped() {
        if DockInfo.accessAllowed {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        } else { allowDockAccess() }
    }
    func preciseCornersTapped() {
        if CornerProbe.allowed {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        } else { allowCorners() }
    }

    @objc private func toggleSnow(_ sender: NSMenuItem) { snowOn.toggle() }
    @objc private func clearSnow() { clearAllSnow() }
    @objc private func sendSantaNow() { sendSantaSoon() }

}

/// The menu runs its own event loop (no frames meanwhile): the candy cane ends and the real pointer
/// comes back while it's open.
extension Controller: NSMenuDelegate, NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(sendSantaNow) {
            item.title = santaAction.rawValue
            return canSendSanta
        }
        return true
    }

    func menuWillOpen(_ menu: NSMenu) {
        CursorHider.set(hidden: false)
        visit.resetPointerTracking()
        guard visit.caneHotspot != nil else { return }
        visit.endCane()
        // Ending the cane here can leave no more frames scheduled to remove its sprite.
        visitView.update(screens: snowpack.screens, hidden: !pauseReasons.isEmpty)
    }
}

/// Opening Snowdrift again while it runs (Finder, Launchpad, Spotlight) shows its window.
extension Controller: NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reopen()
        return false
    }
}
