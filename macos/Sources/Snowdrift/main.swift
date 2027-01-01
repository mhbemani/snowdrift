// Snowdrift: click-through overlay on every screen with Metal-drawn snow that piles up.
// Run: swift run -c release Snowdrift [options]
//   --seconds N   auto-quit after N seconds (safety net for test runs)
//   --bench S     measure the live desktop for S seconds after 3 s of warm-up, report and quit
//   --fps F       frame rate cap, 1–120 (default 60)
//   --lead L      predict window positions L frames ahead to hide overlay lag, 0–5 (default 1)
//   --snowrate R  pile growth speed multiplier, 0–100 (default 1; 20 to see piles quickly)
//   --debug       outline tracked windows + Dock estimate, print stats on quit (includes --log)
//   --log         print why snow leaves a window
//   --santa S     send Santa S seconds after start (otherwise he comes every 20–45 minutes)
//   --snowman-demo    put a snowman on the desktop immediately, without opening a gift
//   --snowball-demo   throw a snowball immediately, without changing the collection
//   --snowball-study FILE  export a repeatable animation for the art review (JSON)
//   --natural-demo    try a short flurry, clearing and restart without saving the setting
//   --santa-every S  a visit every S seconds, for testing (only one sleigh flies at a time)
//   --surprise-cycle  each opened gift brings the next surprise in turn (tests; normally a weighted roll)
//   --auto-open S     landed gifts open themselves after S seconds (tests)
//   --surprise NAME   every gift brings this surprise: snowman, blizzard, snowball, wish or cane (tests)
//   --snapshots D save the visit's layers as PNGs in folder D every 0.2 s (for tests)
//   --busy-at P   count CPU or GPU at P% as busy (default 85), to see the busy notice in tests
//   --selftest    check the physics invariants and exit
//   --pile-test F draw sample piles off-screen with the real shaders, save them 4× magnified as PNG F
//
// Files: main (startup) · Controller (menu, settings, pause, displays) · Snowpack (snow on surfaces)
// · Model (surfaces, piles, per-pile physics) · Physics (tunables) · WindowTracker · Dock
// · Renderer + Shaders (Metal) · Visit + VisitView + VisitAtlas (Santa) · SelfTest.

import AppKit

/// Command-line options, clamped to safe ranges (a bad value can't divide by zero or overflow).
struct Options {
    var seconds: Double?
    var bench: Double?
    var santa: Double?
    var santaEvery: Double?
    var snowmanDemo = false
    var snowballDemo = false
    var naturalDemo = false
    var surpriseCycle = false
    var autoOpen: Double?
    var surprise: String?
    var snapshots: String?
    var windowShots: String?
    var busyAt: Double?
    var fps = 60
    var leadFrames = 1.0
    var snowRate: Float = 1
    var debug = false, log = false, selfTest = false, openWindow = false

    init(_ args: [String]) {
        func value(_ name: String) -> Double? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count, let v = Double(args[i + 1]), v.isFinite else { return nil }
            return v
        }
        seconds = value("--seconds").map { max(0, $0) }
        bench = value("--bench").map { min(3600, max(1, $0)) }
        santa = value("--santa").map { min(3600, max(0, $0)) }
        santaEvery = value("--santa-every").map { min(3600, max(1, $0)) }
        snowmanDemo = args.contains("--snowman-demo")
        snowballDemo = args.contains("--snowball-demo")
        naturalDemo = args.contains("--natural-demo")
        surpriseCycle = args.contains("--surprise-cycle")
        autoOpen = value("--auto-open").map { min(600, max(0, $0)) }
        if let i = args.firstIndex(of: "--surprise"), i + 1 < args.count { surprise = args[i + 1] }
        if let i = args.firstIndex(of: "--snapshots"), i + 1 < args.count { snapshots = args[i + 1] }
        if let i = args.firstIndex(of: "--window-shots"), i + 1 < args.count { windowShots = args[i + 1] }
        busyAt = value("--busy-at").map { min(100, max(0, $0)) }
        fps = Int(min(120, max(1, value("--fps") ?? 60)))
        leadFrames = min(5, max(0, value("--lead") ?? 1))
        snowRate = Float(min(100, max(0, value("--snowrate") ?? 1)))
        debug = args.contains("--debug")
        log = debug || args.contains("--log")
        selfTest = args.contains("--selftest")
        openWindow = args.contains("--open")
    }
}

/// Screens in global top-left coordinates (what the window list uses); Cocoa is bottom-left with
/// the primary screen at the origin. Empty while displays reconfigure.
@MainActor func currentScreens() -> [ScreenInfo] {
    guard let primary = NSScreen.screens.first else { return [] }
    return NSScreen.screens.map { s in
        ScreenInfo(frame: CGRect(x: s.frame.minX, y: primary.frame.height - s.frame.maxY, width: s.frame.width, height: s.frame.height),
                   menuBar: s.frame.maxY - s.visibleFrame.maxY,
                   dockThickness: s.visibleFrame.minY - s.frame.minY,
                   maxFPS: s.maximumFramesPerSecond)
    }
}

/// Points per centimetre on the main display, from its physical size (EDID), for real-world distances.
@MainActor func pointsPerCentimetre() -> Float {
    let mm = CGDisplayScreenSize(CGMainDisplayID())
    guard let width = NSScreen.screens.first?.frame.width, mm.width > 0 else { return 49 }   // ~13" laptop
    return Float(width / (mm.width / 10))
}

if let i = CommandLine.arguments.firstIndex(of: "--snowball-study"), i + 1 < CommandLine.arguments.count {
    do { try snowballStudy(to: CommandLine.arguments[i + 1]) }
    catch { fputs("snowball study: \(error)\n", stderr); exit(1) }
    exit(0)
}

let options = Options(CommandLine.arguments)
if CommandLine.arguments.contains("--bench"), options.bench == nil || options.seconds != nil || options.windowShots != nil {
    fputs("Use --bench SECONDS without --seconds or --window-shots.\n", stderr)
    exit(2)
}
if options.log { setvbuf(stdout, nil, _IOLBF, 0) }      // --log lines arrive as they happen, even through a pipe
let tracker = WindowTracker(debug: options.log)
let dock = DockInfo()
let snowpack = Snowpack(tracker: tracker, dock: dock, screens: currentScreens(),
                        lead: options.leadFrames / Double(options.fps), rateScale: options.selfTest ? 1 : options.snowRate,
                        pointsPerCm: pointsPerCentimetre())
snowpack.debugLog = options.log
CursorHider.log = options.log

if let i = CommandLine.arguments.firstIndex(of: "--pile-test"), i + 1 < CommandLine.arguments.count {
    guard let device = MTLCreateSystemDefaultDevice(), let gpu = try? GPU(device: device, debug: false) else { fatalError("no Metal GPU") }
    pileTest(path: CommandLine.arguments[i + 1], gpu: gpu)
    exit(0)
}

if options.selfTest {
    let failures = selfTest(snowpack)
    print(failures.isEmpty ? "selftest: OK" : "selftest FAILED:\n" + failures.joined(separator: "\n"))
    exit(failures.isEmpty ? 0 : 1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)             // no Dock icon, no app menu

guard let device = MTLCreateSystemDefaultDevice() else { fatalError("Snowdrift needs a Metal GPU") }
let controller: Controller
do {
    controller = try Controller(gpu: try GPU(device: device, debug: options.debug), dock: dock, snowpack: snowpack,
                                tracker: tracker, fps: options.fps, screens: currentScreens,
                                testRun: options.bench != nil || options.snowmanDemo || options.snowballDemo || options.naturalDemo,
                                naturalDemo: options.naturalDemo)
} catch {
    fatalError("Snowdrift couldn't start the GPU: \(error)")
}

app.delegate = controller
if options.openWindow { controller.reopen() }
if let dir = options.windowShots { controller.windowShots(to: dir) }
if let p = options.busyAt { controller.busyThreshold = p }
if let s = options.santa { controller.sendSanta(after: s) }
if let s = options.santaEvery { controller.sendSanta(every: s) }
controller.snowmanDemo = options.snowmanDemo
controller.snowballDemo = options.snowballDemo
controller.testSurprises(cycle: options.surpriseCycle, autoOpen: options.autoOpen, only: options.surprise)
controller.snapshotDir = options.snapshots

if options.debug {
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
        print(tracker.stats())
        MainActor.assumeIsolated {
            let snow = snowpack.piles.values.reduce(0) { $0 + $1.mass }
            print("dock platter:", snowpack.dockRect.map { NSStringFromRect($0) } ?? "none")
            print(String(format: "piles: %d, total snow %.0f pt², awake %d, clumps %d, landing rates %@",
                         snowpack.piles.count, snow, snowpack.piles.values.filter(\.awake).count, snowpack.clumps.count,
                         snowpack.screens.map { String(format: "%.1f/s", $0.landingRate) }.joined(separator: " ")))
        }
    }
}

if let seconds = options.bench {
    controller.benchmark(seconds: seconds)
} else if let seconds = options.seconds {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { app.terminate(nil) }
}

app.run()
