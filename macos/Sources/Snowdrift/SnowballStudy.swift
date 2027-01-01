import AppKit

/// Export the actual model's sprites, so the review can replay and scrub without
/// screen recording, permissions, a GPU, or changes to the owner's preferences.
@MainActor
func snowballStudy(to path: String) throws {
    let frame = CGRect(x: 0, y: 0, width: 960, height: 600)
    let screen = ScreenInfo(frame: frame, menuBar: 0, dockThickness: 0)
    let sp = Snowpack(tracker: WindowTracker(), dock: DockInfo(), screens: [screen],
                      lead: 0, rateScale: 0, pointsPerCm: 38)
    sp.setSettle(windows: false, dock: false, ground: true)
    sp.setLandingRate(0, screen: 0)
    let visit = Visit()
    visit.enabled = false
    visit.reduceMotion = CommandLine.arguments.contains("--reduce-motion")
    let start = 10.0
    sp.frame(now: start, snapshot: ([], start))
    visit.demoSnowball(in: sp, now: start)
    var frames: [[[Double]]] = []
    var items: [Visit.Item] = []
    for tick in 0...780 {
        let now = start + Double(tick) / 60
        sp.frame(now: now, snapshot: ([], now))
        visit.frame(now: now, snowpack: sp, wind: 0, pointer: nil)
        visit.items(into: &items)
        frames.append(items.compactMap { item in
            guard case .sprite(let s) = item else { return nil }
            return [Double(s.art), Double(s.x), Double(s.y), Double(s.w), Double(s.h), Double(s.angle), Double(s.alpha)]
                .map { ($0 * 10000).rounded() / 10000 }
        })
    }
    let result: [String: Any] = [
        "width": 960, "height": 600, "fps": 60,
        "atlas": VisitAtlas.png,
        "rects": VisitAtlas.rects.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] },
        "frames": frames
    ]
    try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]).write(to: URL(fileURLWithPath: path))
    print("snowball study: \(frames.count) frames → \(path)")
}
