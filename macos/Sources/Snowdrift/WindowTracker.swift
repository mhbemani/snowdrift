import AppKit
import os

/// A window in front-to-back order, in global coordinates with a top-left origin (points, y down).
struct TrackedWindow: Equatable {
    var id: CGWindowID
    var frame: CGRect         // position when sampled
    var velocity: CGVector    // points per second, smoothed
    var canSettle = true      // panels and Snowdrift's settings hide snow but don't collect it
}

/// Reads every on-screen window's position. Needs no permission: window bounds are public,
/// only titles/pixels need Screen Recording (which we never ask for).
///
/// Asking WindowServer for the list costs ~1 ms of CPU but can *wait* ~10 ms, so it runs on its
/// own thread (never stalls drawing) at an adaptive rate: up to 60 Hz while a mouse button is down
/// (windows are dragged with the mouse) or right after something moved, otherwise 4 Hz.
final class WindowTracker: @unchecked Sendable {
    private struct Snapshot { var windows: [TrackedWindow] = []; var time: CFTimeInterval = 0 }
    private let shared = OSAllocatedUnfairLock(initialState: Snapshot())

    // Everything below is touched only on `queue`.
    private let queue = DispatchQueue(label: "snowdrift.windows", qos: .userInteractive)
    private let timer: DispatchSourceTimer
    private var last: [CGWindowID: TrackedWindow] = [:]
    private var lastPoll: CFTimeInterval = 0
    private var lastMotion: CFTimeInterval = 0
    private var fast = false
    private var fastInterval = 1.0 / 60
    private var velocityWeight: CGFloat = 0.5
    private var running = true
    private let ownPID = Int(getpid())
    private let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
    private var polls = 0
    private var pollTime: Double = 0
    private let debug: Bool

    init(debug: Bool = false) {
        self.debug = debug
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [unowned self] in poll() }
        timer.schedule(deadline: .now(), repeating: 0.25, leeway: .milliseconds(20))
        timer.resume()
    }

    /// Latest distinct sample (front to back). Its time drives motion prediction.
    func snapshot() -> (windows: [TrackedWindow], time: CFTimeInterval) {
        shared.withLock { ($0.windows, $0.time) }
    }

    /// Window lifetimes across Spaces, including minimized windows. Read just the IDs without
    /// converting every window's properties to a Swift Dictionary. A failed query isn't a close.
    static func existingWindowIDs() -> Set<CGWindowID>? {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as NSArray?
        else { return nil }
        var ids = Set<CGWindowID>()
        ids.reserveCapacity(list.count)
        for case let window as NSDictionary in list {
            if let id = window[kCGWindowNumber] as? NSNumber { ids.insert(id.uint32Value) }
        }
        return ids
    }

    /// A click, app activation or Space switch can reorder stationary windows. Don't wait
    /// for the next idle poll; WindowServer may finish the change a few frames later.
    func orderMayHaveChanged() {
        queue.async { [self] in
            guard running else { return }
            lastMotion = CACurrentMediaTime()
            if !fast { setFast(true); poll() }
        }
    }

    /// Stop polling entirely while the snow is off or the displays sleep.
    func setRunning(_ on: Bool) {
        queue.async { [self] in
            running = on
            if on { setFast(false); poll() } else { timer.schedule(deadline: .distantFuture, repeating: .never) }
        }
    }

    func stats() -> String {
        queue.sync { String(format: "window polls: %d, avg %.3f ms wall each, %d windows tracked",
                            polls, polls > 0 ? pollTime / Double(polls) * 1000 : 0, last.count) }
    }

    /// At reduced power, don't ask WindowServer for two or three samples per frame.
    /// The first click still polls immediately and stationary windows still cost 4 Hz.
    func setPowerMode(_ mode: PowerState.Mode) {
        let interval = 1.0 / Double(mode.desktopLimit ?? 60)
        queue.async { [self] in
            guard fastInterval != interval else { return }
            fastInterval = interval
            velocityWeight = pow(0.5, 60 * interval)    // same half-life at 30 and 20 Hz
            if fast && running { setFast(true) }
        }
    }

    private func setFast(_ on: Bool) {
        fast = on
        let interval = on ? fastInterval : 0.25
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(on ? 2 : 20))
    }

    private func poll() {
        guard running else { return }
        let now = CACurrentMediaTime()
        let dt = now - lastPoll
        lastPoll = now

        // NSArray/NSDictionary access avoids bridging every dictionary into a Swift Dictionary.
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as NSArray?
        else { return }
        var next: [TrackedWindow] = []
        next.reserveCapacity(last.count + 4)
        var nextLast: [CGWindowID: TrackedWindow] = [:]
        nextLast.reserveCapacity(last.count + 4)

        // Stage Manager: its strip thumbnails are app windows reported at the (tilted) thumbnail's
        // bounding box, each with a WindowManager overlay at exactly the same bounds. But it also lays
        // an overlay over a full-size window while you drag it (measured: Finder 920x464, Telegram
        // 850x696). What tells them apart: a window going into the strip suddenly *shrinks*.
        var stageThumbs: [CGRect] = []
        for case let w as NSDictionary in list where (w[kCGWindowOwnerName] as? String) == "WindowManager" {
            if let b = w[kCGWindowBounds] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) { stageThumbs.append(r) }
        }

        for case let w as NSDictionary in list {
            // Include floating app panels but exclude the Dock's screen-sized backing window,
            // menu bar and our own full-screen snow/visit overlays (status-bar level or above).
            guard let layer = w[kCGWindowLayer] as? Int, layer >= 0, layer < dockLevel,
                  (w[kCGWindowOwnerName] as? String) != "WindowManager",
                  (w[kCGWindowAlpha] as? Double ?? 1) > 0,
                  let id = w[kCGWindowNumber] as? CGWindowID,
                  let b = w[kCGWindowBounds] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b),
                  r.width >= 40, r.height >= 40,                              // skip tiny helper windows
                  r.minX.isFinite, r.minY.isFinite, r.width.isFinite, r.height.isFinite
            else { continue }
            var canSettle = layer == 0 && (w[kCGWindowOwnerPID] as? Int) != ownPID
            if canSettle, stageThumbs.contains(where: { $0.equalTo(r) }) {
                // A thumbnail is never a ledge. Keep the mask even when we first see a
                // full-size window mid-drag and can't yet tell which kind this is.
                canSettle = last[id].map { $0.canSettle && r.width >= $0.frame.width * 0.5 && r.height >= $0.frame.height * 0.5 } ?? false
            }

            var v = CGVector.zero
            // Two polls can land almost together (a mouse-down triggers an extra one): dividing by
            // a near-zero dt would give a huge or NaN speed, so keep the last speed then.
            // A snap, resize or return from the strip isn't a drag. Don't extrapolate it.
            if let prev = last[id], prev.frame.size == r.size, prev.canSettle == canSettle, dt < 0.1 {
                if dt < 0.005 { v = prev.velocity } else {
                    let raw = CGVector(dx: (r.minX - prev.frame.minX) / dt, dy: (r.minY - prev.frame.minY) / dt)
                    // Smooth: WindowServer doesn't update every poll, so raw speed flickers between 0 and 2x.
                    let keep = velocityWeight
                    v = CGVector(dx: prev.velocity.dx * keep + raw.dx * (1 - keep), dy: prev.velocity.dy * keep + raw.dy * (1 - keep))
                }
            }
            // The first move during idle polling (and any resize) deliberately has
            // zero velocity. Still switch to fast samples for the rest of the move.
            if abs(v.dx) + abs(v.dy) > 1 || (!last.isEmpty && last[id]?.frame != r) { lastMotion = now }
            let window = TrackedWindow(id: id, frame: r, velocity: v, canSettle: canSettle)
            nextLast[id] = window
            next.append(window)
        }
        if debug {
            // Why did a tracked window stop being tracked? (Its snow falls when that happens.)
            for id in last.keys where nextLast[id] == nil {
                var why = "not in the window list (closed/minimized/other Space)"
                for case let w as NSDictionary in list where (w[kCGWindowNumber] as? CGWindowID) == id {
                    let r = (w[kCGWindowBounds] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
                    why = String(format: "still listed: layer=%d alpha=%.2f owner=%@ bounds=%@ stageOverlayMatch=%d",
                                 w[kCGWindowLayer] as? Int ?? -1, w[kCGWindowAlpha] as? Double ?? -1,
                                 (w[kCGWindowOwnerName] as? String) ?? "?", NSStringFromRect(r),
                                 stageThumbs.contains { $0.equalTo(r) } ? 1 : 0)
                }
                print(String(format: "[%.2f] tracker: window %d dropped: %@", now, id, why))
            }
        }
        last = nextLast
        // A fresh timestamp makes every ledge, corner and overlap get rebuilt. Reuse
        // stationary samples, including z-order; moving samples need the latest time.
        let moving = next.contains { $0.velocity != .zero }
        shared.withLock { [next] snapshot in
            if moving || snapshot.windows != next { snapshot = Snapshot(windows: next, time: now) }
        }

        let active = CGEventSource.buttonState(.combinedSessionState, button: .left) || now - lastMotion < 0.3
        if active != fast { setFast(active) }
        polls += 1
        pollTime += CACurrentMediaTime() - now
    }
}
