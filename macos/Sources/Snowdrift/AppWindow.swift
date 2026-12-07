import AppKit
import SwiftUI

/// The Snowdrift window: a sidebar of sections (Home, Snow, Appearance, Santa & Gifts, Accuracy, System,
/// About). Made when first opened and released when closed: no CPU while it's shut (measured: back to the
/// usual few % the moment it closes). SwiftUI keeps about 25 MB of its own caches after the first open
/// (+23 MB, then +5, then flat over three open/close cycles), until Snowdrift quits. While
/// it's open Snowdrift is a normal app (Dock icon, app menu, ⌘W / ⌘Q); closed, it's menu-bar only again.
@MainActor
final class AppWindow: NSObject {
    private let model: AppModel
    private var window: NSWindow?
    private let onClose: () -> Void
    private var closeObserver: NSObjectProtocol?

    init(controller: Controller, onClose: @escaping () -> Void) {
        model = AppModel(controller)
        self.onClose = onClose
    }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 580),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.contentViewController = NSHostingController(rootView: AppView(model: model))
            w.title = "Snowdrift"
            w.titlebarAppearsTransparent = true
            w.minSize = NSSize(width: 720, height: 480)
            w.setContentSize(NSSize(width: 860, height: 580))
            w.isReleasedWhenClosed = false
            // Not the window's delegate: AppKit kept the delegate (and so this object) alive after closing.
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.closed() }
            }
            w.center()
            w.setFrameAutosaveName("SnowdriftWindow")
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = Self.mainMenu()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// `--window-shots DIR`: each section of this window saved as a PNG (README pictures), drawn from
    /// the window's own views (no permission needed; the desktop is never captured).
    func shots(to dir: String, done: @escaping () -> Void) {
        show()
        Task { @MainActor in
            defer { done() }
            for p in Pane.allCases {
                model.pane = p
                try? await Task.sleep(for: .milliseconds(900))
                guard let view = window?.contentView?.superview ?? window?.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                let url = URL(fileURLWithPath: dir).appendingPathComponent("window-\(p.rawValue).png")
                if (try? rep.representation(using: .png, properties: [:])?.write(to: url)) != nil { print("shots: \(url.path)") }
            }
        }
    }

    /// Something changed (from the menu bar, a gift, the 2 s load reading): redraw.
    func refresh() { model.objectWillChange.send() }

    private func closed() {
        if let o = closeObserver { NotificationCenter.default.removeObserver(o); closeObserver = nil }
        window?.toolbar = nil
        window?.contentViewController = nil
        window = nil
        NSApp.mainMenu = nil
        NSApp.setActivationPolicy(.accessory)
        onClose()
    }

    private static func mainMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(NSMenuItem(title: "Hide Snowdrift", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: "Quit Snowdrift", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let window = NSMenu(title: "Window")
        window.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        window.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        for sub in [app, window] {
            let item = NSMenuItem()
            item.submenu = sub
            main.addItem(item)
        }
        return main
    }
}

@MainActor
final class AppModel: ObservableObject {
    unowned let c: Controller
    /// The section shown (kept here: SwiftUI's @State needs macro plugins the command-line tools lack).
    var pane: Pane? = .home { willSet { objectWillChange.send() } }
    var update: Updates.State = .idle { willSet { objectWillChange.send() } }
    func checkForUpdates() {
        update = .checking
        Task { @MainActor in update = await Updates.check() }
    }
    init(_ c: Controller) { self.c = c }

    /// A setting of the controller as a SwiftUI binding.
    func bind<T>(_ kp: ReferenceWritableKeyPath<Controller, T>) -> Binding<T> {
        Binding(get: { self.c[keyPath: kp] }, set: { self.c[keyPath: kp] = $0; self.objectWillChange.send() })
    }
}

enum Pane: String, CaseIterable, Identifiable {
    case home, snow, look, santa, access, system, about
    var id: Self { self }
    var title: String { ["Home", "Snow", "Appearance", "Santa & Gifts", "Accuracy", "System", "About"][Self.allCases.firstIndex(of: self)!] }
    var symbol: String { ["house", "snowflake", "paintpalette", "gift", "checkmark.shield", "desktopcomputer", "info.circle"][Self.allCases.firstIndex(of: self)!] }
}

private struct AppView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let pane = model.pane
        NavigationSplitView {
            List(selection: Binding(get: { model.pane }, set: { model.pane = $0 })) {
                Section {
                    ForEach(Pane.allCases.filter { $0 != .about }) { p in Label(p.title, systemImage: p.symbol).tag(p) }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Snowdrift").font(.headline).foregroundStyle(.primary)
                        Text(model.c.snowOn ? "Snowing · \(["light", "medium", "heavy"][model.c.snowfallChoice])" : "Snow is off")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .textCase(nil)
                    .padding(.bottom, 8)
                }
                Section { Label(Pane.about.title, systemImage: Pane.about.symbol).tag(Pane.about) }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            Group {
                switch pane ?? .home {
                case .home: HomePane(model: model)
                case .snow: SnowPane(model: model)
                case .look: LookPane(model: model)
                case .santa: SantaPane(model: model)
                case .access: AccessPane(model: model)
                case .system: SystemPane(model: model)
                case .about: AboutPane(model: model)
                }
            }
            .navigationTitle((pane ?? .home).title)
        }
    }
}

// MARK: Panes

private struct HomePane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let c = model.c
        Form {
            Section {
                SnowPreview(snowing: c.snowOn, density: [0.5, 1, 1.8][c.snowfallChoice], color: c.snowColor,
                            flakeSize: c.flakeSize, depth: c.pileDepth)
                    .frame(height: 190)
                    .overlay(alignment: .topLeading) {
                        Label(c.snowOn ? "Snowing on your desktop now" : "Snow is off", systemImage: "circle.fill")
                            .labelStyle(StatusLabel(on: c.snowOn)).padding(12)
                    }
                    .listRowInsets(EdgeInsets())
            }
            Section {
                Toggle("Snow", isOn: model.bind(\.snowOn))
                Picker("Snowfall", selection: model.bind(\.snowfallChoice)) { Text("Light").tag(0); Text("Medium").tag(1); Text("Heavy").tag(2) }
                    .pickerStyle(.segmented)
            }
            Section {
                LabeledContent("Clear All Snow") { Button("Clear") { c.clearAllSnow() } }
                LabeledContent("Send Santa Now") { Button("Send") { c.sendSantaSoon() }.disabled(!c.snowOn) }
            }
        }
        .formStyle(.grouped)
    }
}

private struct SnowPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            Section {
                Picker("Snowfall", selection: model.bind(\.snowfallChoice)) { Text("Light").tag(0); Text("Medium").tag(1); Text("Heavy").tag(2) }
                Picker("Wind", selection: model.bind(\.windChoice)) { Text("Calm").tag(0); Text("Breeze").tag(1); Text("Windy").tag(2) }
            }
            .pickerStyle(.segmented)
            Section("Where it settles") {
                Toggle(isOn: model.bind(\.onWindows)) { Text("On windows"); Text("Piles up on the tops of open windows") }
                Toggle(isOn: model.bind(\.onDock)) { Text("On the Dock"); Text("Rests on the Dock’s glass") }
                Toggle(isOn: model.bind(\.onGround)) { Text("At the bottom of the screen"); Text("A drift along the bottom edge") }
            }
            Section {
                Text("Snow pauses by itself while the screen is locked, the displays sleep or the screensaver runs. Low Power Mode halves the frame rate.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct LookPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let c = model.c
        Form {
            Section {
                SnowPreview(snowing: true, density: 0.8, color: c.snowColor, flakeSize: c.flakeSize, depth: c.pileDepth, shading: c.shading)
                    .frame(height: 160)
                    .listRowInsets(EdgeInsets())
            }
            Section {
                LabeledContent("Snow colour") {
                    HStack(spacing: 14) {
                        ForEach(Controller.snowColors.indices, id: \.self) { i in
                            Swatch(index: i, selected: c.snowColor == i) { model.bind(\.snowColor).wrappedValue = i }
                        }
                    }
                }
                Picker("Flake size", selection: model.bind(\.flakeSize)) { Text("Small").tag(0); Text("Medium").tag(1); Text("Large").tag(2) }
                    .pickerStyle(.segmented)
                Picker("How deep it piles", selection: model.bind(\.pileDepth)) { Text("Thin").tag(0); Text("Medium").tag(1); Text("Deep").tag(2) }
                    .pickerStyle(.segmented)
            }
            Section {
                Toggle(isOn: model.bind(\.shading)) { Text("Soft shading"); Text("Smooth, lit piles instead of flat ones") }
                Toggle(isOn: model.bind(\.wobble)) { Text("Wobble"); Text("Snow on a moving window leans and bounces") }
            }
        }
        .formStyle(.grouped)
    }
}

private struct SantaPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let c = model.c, col = c.collection
        Form {
            Section {
                Toggle(isOn: model.bind(\.santaOn)) { Text("Santa visits"); Text("A sleigh crosses the screen and drops a gift") }
                Picker(selection: model.bind(\.santaOften)) { Text("Rarely").tag(0); Text("Sometimes").tag(1); Text("Often").tag(2) } label: {
                    Text("How often")
                    Text(["every 40–90 minutes", "every 20–45 minutes", "every 10–23 minutes"][c.santaOften])
                }
                .pickerStyle(.segmented)
                .disabled(!c.santaOn)
                LabeledContent("Send Santa Now") { Button("Send") { c.sendSantaSoon() }.disabled(!c.snowOn) }
            }
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
                    ForEach(col.finds, id: \.name) { f in GiftCard(name: f.name, count: f.count) }
                }
                .padding(.vertical, 4)
            } header: {
                HStack { Text("Your collection"); Spacer(); Text("\(col.opened) gift\(col.opened == 1 ? "" : "s") opened").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
    }
}

private struct AccessPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let c = model.c
        Form {
            Section {
                Text("Snowdrift works without any permission. These two make the snow fit exactly. Each only reads what it says, and nothing is saved or sent.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Permission(title: "Precise Dock", symbol: "dock.rectangle", permission: "Accessibility", on: DockInfo.accessAllowed,
                           text: "Reads the Dock’s real size, so the snow fits it whatever you pin, open or minimize. Without it the Dock is estimated from its settings.") { c.preciseDockTapped() }
            }
            Section {
                Permission(title: "Precise Corners", symbol: "macwindow", permission: "Screen Recording", on: CornerProbe.allowed,
                           text: "Looks once at each window’s top corner when it first appears, so snow fits apps with bigger or smaller rounding. Without it every window gets the standard corner.") { c.preciseCornersTapped() }
            }
        }
        .formStyle(.grouped)
    }
}

private struct SystemPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let c = model.c
        Form {
            Section {
                if c.canLaunchAtLogin {
                    Toggle(isOn: model.bind(\.launchAtLogin)) { Text("Launch at Login"); Text("Start Snowdrift when you log in") }
                }
                Toggle(isOn: model.bind(\.showInMenuBar)) { Text("Show in Menu Bar"); Text("The ❄ with quick actions. Hidden, open Snowdrift again from Applications to get here") }
                Toggle(isOn: model.bind(\.warnBusy)) { Text("Warn When Mac Is Busy"); Text("If the CPU or GPU stays at 85% or more for 10 seconds") }
                Toggle(isOn: model.bind(\.hideSharing)) { Text("Hide from Screen Sharing"); Text("Snow stays off screenshots and shared screens") }
            }
            Section("What Snowdrift uses right now") {
                if let s = c.lastLoad, c.snowOn {
                    HStack(spacing: 12) {
                        Usage(value: String(format: "%.1f%%", s.ownCPU), title: "CPU", note: "of one core")
                        Usage(value: String(format: "%.1f%%", s.ownGPU), title: "GPU", note: "of the graphics chip")
                        Usage(value: String(format: "%.0f MB", s.ownMB), title: "Memory", note: "updated every 2 s")
                    }
                } else {
                    Text(c.snowOn ? "Measuring…" : "Nothing while the snow is off.").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct AboutPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("Snowdrift").font(.title2.bold())
            Text("Version \(Updates.current) · macOS 14 or later")
                .foregroundStyle(.secondary)
            Text("Snow that falls over your desktop, piles up on your windows and the Dock, and now and then brings a visit from Santa.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 380)
            HStack {
                Button("Check for Updates") { model.checkForUpdates() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.update == .checking)
                Link("GitHub", destination: Updates.repo)
                    .buttonStyle(.bordered)
            }
            .padding(.top, 6)
            Group {
                switch model.update {
                case .idle: Text("Snowdrift goes online only when you click Check for Updates.")
                case .checking: Text("Checking…")
                case .latest: Text("You have the latest version.")
                case .failed: Text("Couldn’t reach GitHub. Try again later.")
                case .available(let version, let url):
                    HStack(spacing: 6) { Text("Snowdrift \(version) is available."); Link("Download", destination: url) }
                }
            }
            .font(.callout).foregroundStyle(.secondary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Check for Updates: one request to GitHub's public releases list, only when the button is clicked.
/// Mac releases are tagged vX.Y.Z (Windows ones windows-vX.Y.Z, skipped). Nothing about the Mac is sent.
enum Updates {
    static let repo = URL(string: "https://github.com/mhbemani/snowdrift")!
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    enum State: Equatable { case idle, checking, latest, failed, available(String, URL) }

    /// The newest Mac release above `current`, from (tag, page) pairs, newest first or not.
    static func newer(than current: String, in releases: [(tag: String, url: URL)]) -> (String, URL)? {
        func parts(_ v: String) -> [Int] { v.split(separator: ".").map { Int($0) ?? 0 } }
        let mac = releases.compactMap { r -> (String, URL)? in
            guard r.tag.hasPrefix("v"), parts(String(r.tag.dropFirst())).count >= 2 else { return nil }
            return (String(r.tag.dropFirst()), r.url)
        }
        guard let best = mac.max(by: { parts($0.0).lexicographicallyPrecedes(parts($1.0)) }) else { return nil }
        return parts(current).lexicographicallyPrecedes(parts(best.0)) ? best : nil
    }

    static func check() async -> State {
        struct Release: Decodable { let tag_name: String; let html_url: URL; let draft: Bool; let prerelease: Bool }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/mhbemani/snowdrift/releases?per_page=30")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONDecoder().decode([Release].self, from: data) else { return .failed }
        let found = newer(than: current, in: list.filter { !$0.draft && !$0.prerelease }.map { ($0.tag_name, $0.html_url) })
        return found.map { .available($0.0, $0.1) } ?? .latest
    }
}

// MARK: Pieces

private struct StatusLabel: LabelStyle {
    let on: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 7)).foregroundStyle(on ? Color.green : Color.gray)
            configuration.title.font(.callout.weight(.medium)).foregroundStyle(.white)
        }
    }
}

private struct Swatch: View {
    let index: Int, selected: Bool, pick: () -> Void
    var body: some View {
        let c = Controller.snowColors[index]
        Button(action: pick) {
            Circle().fill(Color(red: Double(c.rgb.x), green: Double(c.rgb.y), blue: Double(c.rgb.z)))
                .overlay(Circle().strokeBorder(.quaternary))
                .frame(width: 24, height: 24)
                .padding(3)
                .overlay(Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .help(c.name)
        .accessibilityLabel(c.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct GiftCard: View {
    let name: String, count: Int
    var body: some View {
        VStack(spacing: 6) {
            Text(count > 0 ? "×\(count)" : "?")
                .font(.headline)
                .foregroundStyle(count > 0 ? .white : .secondary)
                .frame(width: 42, height: 42)
                .background(Circle().fill(count > 0 ? Color(red: 0.78, green: 0.2, blue: 0.24) : Color.secondary.opacity(0.15)))
            Text(name).font(.caption.weight(.medium)).multilineTextAlignment(.center).lineLimit(2)
                .frame(height: 30, alignment: .center).padding(.horizontal, 4)
            Text(count > 0 ? "found" : "not found yet").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).strokeBorder(count > 0 ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.tertiary),
                                                                   style: StrokeStyle(lineWidth: 1, dash: count > 0 ? [] : [4, 3])))
    }
}

private struct Permission: View {
    let title: String, symbol: String, permission: String, on: Bool, text: String, action: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Color.accentColor).frame(width: 32)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(title).font(.headline)
                    Text(on ? "On" : "Off").font(.caption.bold())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(on ? Color.green.opacity(0.18) : Color.secondary.opacity(0.15)))
                        .foregroundStyle(on ? Color.green : Color.secondary)
                }
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Uses macOS’s \(permission) permission").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(on ? "Open Settings…" : "Allow…", action: action)
                .buttonStyle(.bordered)
                .tint(on ? nil : .accentColor)
        }
        .padding(.vertical, 4)
    }
}

private struct Usage: View {
    let value: String, title: String, note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.bold()).monospacedDigit()
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5)))
    }
}

/// A small live picture of the snow with the current settings: two windows with piles and falling
/// flakes. Drawn at 30 fps only while it's on screen in the open window.
private struct SnowPreview: View {
    let snowing: Bool, density: Double, color: Int, flakeSize: Int, depth: Int
    var shading = true

    var body: some View {
        let rgb = Controller.snowColors[color].rgb
        let snow = Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
        let scale = [0.7, 1, 1.5][flakeSize], pile = [4.0, 8, 13][depth]
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !snowing)) { tl in
            Canvas { ctx, size in
                let t = tl.date.timeIntervalSinceReferenceDate
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.13, green: 0.19, blue: 0.31)))
                let windows = [CGRect(x: size.width * 0.08, y: size.height * 0.42, width: size.width * 0.42, height: size.height * 0.7),
                               CGRect(x: size.width * 0.58, y: size.height * 0.6, width: size.width * 0.32, height: size.height * 0.6)]
                for (i, w) in windows.enumerated() {
                    ctx.fill(Path(roundedRect: w, cornerRadius: 8), with: .color(Color(red: 0.23 + 0.04 * Double(i), green: 0.32 + 0.04 * Double(i), blue: 0.5 + 0.05 * Double(i))))
                    // A lumpy mound: full height in the middle, thinning out over the corners.
                    var mound = Path()
                    let x0 = w.minX + 4, x1 = w.maxX - 4, steps = 48
                    mound.move(to: CGPoint(x: x0, y: w.minY + 2))
                    for k in 0...steps {
                        let x = x0 + (x1 - x0) * Double(k) / Double(steps)
                        let edge = min(1, min(x - x0, x1 - x) / 14)
                        let lump = 0.8 + 0.2 * sin(x / 7 + Double(i) * 2) * sin(x / 17)
                        mound.addLine(to: CGPoint(x: x, y: w.minY - pile * edge * lump))
                    }
                    mound.addLine(to: CGPoint(x: x1, y: w.minY + 2))
                    mound.closeSubpath()
                    ctx.fill(mound, with: shading ? .linearGradient(Gradient(colors: [snow, snow.opacity(0.82)]),
                                                                     startPoint: CGPoint(x: 0, y: w.minY - pile), endPoint: CGPoint(x: 0, y: w.minY + 2))
                                                  : .color(snow))
                }
                guard snowing else { return }
                let n = Int(40 * density)
                for i in 0..<n {
                    let r = sin(Double(i) * 12.9898) * 43758.5453, fx = r - r.rounded(.down)
                    let speed = 18 + Double(i % 5) * 7, d = (1.6 + Double(i % 3)) * scale
                    let y = (t * speed + Double(i) * 37).truncatingRemainder(dividingBy: size.height + 10) - 5
                    let x = fx * size.width + sin(t * 0.8 + Double(i)) * 4
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: d, height: d)), with: .color(snow.opacity(0.9)))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }
}
