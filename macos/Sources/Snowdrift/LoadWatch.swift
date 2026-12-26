import AppKit
import IOKit
import os

/// GPU time Snowdrift's own drawing took, added up from each frame's command buffer (Metal reports
/// when the GPU started and finished it). Written from Metal's completion thread, read on main.
final class GPUMeter: Sendable {
    struct Totals { var seconds = 0.0, frames: [Int: Int] = [:] }
    private let totals = OSAllocatedUnfairLock(initialState: Totals())
    func add(_ seconds: Double, screen: Int) {
        totals.withLock {
            if seconds > 0, seconds < 1 { $0.seconds += seconds }
            $0.frames[screen, default: 0] += 1
        }
    }
    // The busy notice and --bench can read the same counters over different intervals.
    func snapshot() -> Totals { totals.withLock { $0 } }
}

/// Every 2 s: how busy the whole Mac is (CPU of all cores, the GPU's own utilization figure) and what
/// Snowdrift itself uses (CPU as a share of one core, GPU time of its drawing, memory). All of it is
/// readable without permissions. Costs one kernel call, one IORegistry read and one task_info a poll.
@MainActor
final class LoadWatch {
    struct Sample {
        var systemCPU: Double                 // %, all cores
        var systemGPU: Double?                // %, nil if the GPU doesn't report it
        var ownCPU: Double                    // % of one core
        var ownGPU: Double                    // % of the GPU's time
        var ownMB: Double                     // memory (physical footprint)
    }
    private let meter: GPUMeter
    private var lastTicks: (busy: UInt64, total: UInt64)?
    private var lastOwnCPU: Double?
    private var lastGPU = 0.0
    private var lastTime = CACurrentMediaTime()

    init(meter: GPUMeter) { self.meter = meter }

    /// nil on the first call (nothing to compare with yet).
    func sample() -> Sample? {
        let now = CACurrentMediaTime(), dt = max(0.001, now - lastTime)
        lastTime = now
        let ticks = Self.hostTicks(), own = Self.ownCPUSeconds(), gpu = meter.snapshot().seconds
        defer { lastTicks = ticks; lastOwnCPU = own; lastGPU = gpu }
        guard let t = ticks, let lt = lastTicks, let lo = lastOwnCPU, t.total > lt.total else { return nil }
        return Sample(systemCPU: Double(t.busy - lt.busy) / Double(t.total - lt.total) * 100,
                      systemGPU: Self.systemGPU(), ownCPU: (own - lo) / dt * 100, ownGPU: (gpu - lastGPU) / dt * 100, ownMB: Self.footprintMB().current)
    }

    private static func hostTicks() -> (busy: UInt64, total: UInt64)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return nil }
        let (user, sys, idle, nice) = (UInt64(info.cpu_ticks.0), UInt64(info.cpu_ticks.1), UInt64(info.cpu_ticks.2), UInt64(info.cpu_ticks.3))
        return (user + sys + nice, user + sys + idle + nice)
    }

    static func ownCPUSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return s(u.ru_utime) + s(u.ru_stime)
    }

    /// --bench only. Instructions help compare the same workload at different CPU clock speeds.
    /// Energy is the kernel's estimate for this process, not the whole Mac's battery drain.
    static func processCounters() -> (instructions: UInt64, energyNJ: UInt64)? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
        }
        guard result == 0 else { return nil }
        return (info.ri_instructions, info.ri_energy_nj)
    }

    /// The GPU's "Device Utilization %" from the IORegistry (Apple and Intel GPUs report it).
    private static func systemGPU() -> Double? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var best: Double?
        while true {
            let s = IOIteratorNext(it)
            guard s != 0 else { break }
            defer { IOObjectRelease(s) }
            if let stats = IORegistryEntryCreateCFProperty(s, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let u = stats["Device Utilization %"] as? NSNumber {
                best = max(best ?? 0, u.doubleValue)
            }
        }
        return best
    }

    static func footprintMB() -> (current: Double, peak: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard r == KERN_SUCCESS else { return (0, 0) }
        return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
    }
}

/// The notice shown when the Mac has been busy for a while: a small frosted panel at the top centre,
/// under the menu bar, that doesn't take focus from what you're doing. It says what's
/// busy, what Snowdrift itself uses (three tiles), and offers to quit.
@MainActor
final class BusyNotice: NSObject {
    private var panel: NSPanel?
    var onQuit: (() -> Void)?
    var onNeverAgain: (() -> Void)?

    var isShown: Bool { panel != nil }

    func show(_ s: LoadWatch.Sample) {
        close()
        let width: CGFloat = 384
        let p = Self.present(Self.content(s, width: width, target: self), width: width)
        panel = p
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self, weak p] in   // goes away by itself
            if let p, self?.panel === p { self?.close() }
        }
    }

    /// A frosted panel holding `content`, slid down into place at the top centre, under the menu bar,
    /// without taking focus. Shared by Snowdrift's notices.
    static func present(_ content: NSView, width: CGFloat) -> NSPanel {
        let frame = CGRect(x: 0, y: 0, width: width, height: content.fittingSize.height)
        let glass = NSVisualEffectView(frame: frame)                // frosted, like a notification
        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.maskImage = roundedMask(radius: 16)
        content.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(content)
        NSLayoutConstraint.activate([content.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
                                     content.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
                                     content.topAnchor.constraint(equalTo: glass.topAnchor),
                                     content.bottomAnchor.constraint(equalTo: glass.bottomAnchor)])

        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = glass
        if let path = ProcessInfo.processInfo.environment["SNOWDRIFT_NOTICE_PNG"] { save(glass, to: path) }   // tests
        let vf = NSScreen.main?.visibleFrame ?? .zero                    // top centre, under the menu bar
        let end = CGPoint(x: vf.midX - width / 2, y: vf.maxY - 10 - frame.height)
        p.setFrameOrigin(CGPoint(x: end.x, y: end.y + 12))               // slides down into place
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.25
            c.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().setFrameOrigin(end)
            p.animator().alphaValue = 1
        }
        return p
    }

    static func dismiss(_ p: NSPanel) {
        NSAnimationContext.runAnimationGroup({ c in c.duration = 0.18; p.animator().alphaValue = 0 },
                                             completionHandler: { MainActor.assumeIsolated { p.orderOut(nil); p.close() } })
    }

    /// The notices' header: a symbol in a tinted circle, a bold title and a grey line.
    static func header(symbol: String, title: String, subtitle: String) -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        icon.contentTintColor = .white
        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.systemBlue.cgColor
        badge.layer?.cornerRadius = 17
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)
        badge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([badge.widthAnchor.constraint(equalToConstant: 34), badge.heightAnchor.constraint(equalToConstant: 34),
                                     icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor), icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor)])
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 13, weight: .semibold)
        let sub = NSTextField(wrappingLabelWithString: subtitle)
        sub.font = .systemFont(ofSize: 12)
        sub.textColor = .secondaryLabelColor
        let text = NSStackView(views: [t, sub])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let head = NSStackView(views: [badge, text])
        head.spacing = 10
        head.alignment = .centerY
        return head
    }

    func close() {
        guard let p = panel else { return }
        panel = nil
        Self.dismiss(p)
    }

    @objc private func quitTapped() { close(); onQuit?() }
    @objc private func keepTapped() { close() }
    @objc private func neverTapped() { close(); onNeverAgain?() }

    private static func content(_ s: LoadWatch.Sample, width: CGFloat, target: BusyNotice) -> NSView {
        let gpu = s.systemGPU.map { String(format: " · GPU %.0f%%", $0) } ?? ""
        let head = header(symbol: "snowflake", title: "Your Mac is working hard",
                          subtitle: String(format: "CPU %.0f%%%@ for the last 10 seconds", s.systemCPU, gpu))

        // What Snowdrift uses: three tiles.
        let caption = NSTextField(labelWithString: "Snowdrift itself uses")
        caption.font = .systemFont(ofSize: 11, weight: .medium)
        caption.textColor = .secondaryLabelColor
        func tile(_ value: String, _ what: String) -> NSView {
            let v = NSTextField(labelWithString: value)
            v.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
            let w = NSTextField(labelWithString: what)
            w.font = .systemFont(ofSize: 11)
            w.textColor = .secondaryLabelColor
            let st = NSStackView(views: [v, w])
            st.orientation = .vertical
            st.alignment = .leading
            st.spacing = 1
            st.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
            st.wantsLayer = true
            st.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            st.layer?.cornerRadius = 8
            return st
        }
        let tiles = NSStackView(views: [tile(String(format: "%.1f%%", s.ownCPU), "of one CPU core"),
                                        tile(String(format: "%.1f%%", s.ownGPU), "of the GPU"),
                                        tile(String(format: "%.0f MB", s.ownMB), "of memory")])
        tiles.distribution = .fillEqually
        tiles.spacing = 8

        // Buttons: a quiet link, then Keep Running, then the main one.
        let never = NSButton(title: "Don't Ask Again", target: target, action: #selector(neverTapped))
        never.isBordered = false
        never.contentTintColor = .secondaryLabelColor
        never.font = .systemFont(ofSize: 12)
        let keep = NSButton(title: "Keep Running", target: target, action: #selector(keepTapped))
        keep.bezelStyle = .rounded
        let quit = NSButton(title: "Quit Snowdrift", target: target, action: #selector(quitTapped))
        quit.bezelStyle = .rounded
        quit.keyEquivalent = "\r"
        quit.bezelColor = .controlAccentColor                         // the main button, though the panel never takes focus
        never.setContentCompressionResistancePriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [never, spacer, keep, quit])
        buttons.spacing = 8

        let all = NSStackView(views: [head, caption, tiles, buttons])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 10
        all.setCustomSpacing(14, after: head)
        all.setCustomSpacing(14, after: tiles)
        all.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 14, right: 16)
        for v in [tiles, buttons] { v.translatesAutoresizingMaskIntoConstraints = false; v.widthAnchor.constraint(equalToConstant: width - 32).isActive = true }
        return all
    }

    static func roundedMask(radius: CGFloat) -> NSImage {
        let d = radius * 2 + 1
        let img = NSImage(size: CGSize(width: d, height: d), flipped: false) { r in
            NSColor.black.setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill(); return true
        }
        img.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        img.resizingMode = .stretch
        return img
    }

    /// Tests: the panel's layout as a PNG (the frosted material shows as plain there).
    static func save(_ view: NSView, to path: String) {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
