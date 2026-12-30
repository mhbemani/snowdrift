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
    private var windowObservers: [NSObjectProtocol] = []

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
            let center = NotificationCenter.default
            windowObservers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.closed() }
            })
            windowObservers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.visibilityChanged() }
            })
            // A login item or permission may have changed while System Settings was in front.
            windowObservers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.refreshStatus() }
            })
            w.center()
            w.setFrameAutosaveName("SnowdriftWindow")
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = Self.mainMenu()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        visibilityChanged()
    }

    /// A covered, minimized or off-Space window doesn't need an animation clock.
    private func visibilityChanged() {
        let visible = window?.occlusionState.contains(.visible) == true
        if model.visible != visible { model.visible = visible }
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

    /// Something changed (from the menu bar or a gift): redraw.
    func refresh() { model.objectWillChange.send() }
    var needsReadings: Bool { model.visible && model.pane == .system }
    func refreshLoad() {
        if needsReadings { model.usage.sample = model.c.lastLoad }
    }

    func refreshPermissions() {
        if model.visible && model.pane == .access { model.refreshStatus() }
    }

    private func closed() {
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        windowObservers.removeAll()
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
    var pane: Pane? = .home {
        willSet { objectWillChange.send() }
        didSet { if pane != oldValue { refreshStatus() } }
    }
    var visible = false {
        willSet { objectWillChange.send() }
        didSet { if visible { refreshStatus() } }
    }
    let usage = UsageReadings()
    private(set) var permissions = (dock: false, corners: false)

    func refreshStatus() {
        guard visible else { return }
        switch pane {
        case .system:
            usage.sample = c.lastLoad
            c.refreshLoginItem()
        case .access:
            let current = (DockInfo.accessAllowed, CornerProbe.allowed)
            if current != permissions {
                objectWillChange.send()
                permissions = current
            }
        default: break
        }
    }
    lazy var artwork = GiftArtwork.make()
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
        let pane = model.pane ?? .home
        let weather = model.c.weather.current
        NavigationSplitView {
            List(selection: Binding(get: { model.pane }, set: { model.pane = $0 })) {
                Section {
                    ForEach(Pane.allCases.filter { $0 != .about }) { p in sidebarItem(p) }
                } header: {
                    HStack(spacing: 8) {
                        Image(systemName: "snowflake").font(.title2).foregroundStyle(.tint)
                            .frame(width: 32, height: 32)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Snowdrift").font(.headline).foregroundStyle(.primary)
                            Text(model.c.snowOn ? "\(weather.snowfall.title) snow · \(weather.wind.title)" : "Snow is off")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .textCase(nil)
                    .padding(.bottom, 8)
                }
                Section { sidebarItem(.about) }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            Group {
                switch pane {
                case .home, .snow, .look: SnowPane(model: model, pane: pane)
                case .santa: SantaPane(model: model)
                case .access: AccessPane(model: model)
                case .system: SystemPane(model: model)
                case .about: AboutPane(model: model)
                }
            }
            .navigationTitle(pane.title)
        }
    }

    private func sidebarItem(_ pane: Pane) -> some View {
        Label { Text(pane.title) } icon: { Image(systemName: pane.symbol).foregroundStyle(Color(nsColor: .labelColor)) }
            .tag(pane)
    }
}

// MARK: Panes

/// Keep the preview in place as the user switches between the three sets of snow controls.
private struct SnowPane: View {
    @ObservedObject var model: AppModel
    let pane: Pane

    var body: some View {
        let c = model.c
        GeometryReader { geo in
            Form {
                Section {
                    SnowPreview(c, fps: model.visible ? c.previewFPS : 0)
                        .frame(height: min(256, max(96, geo.size.height - (pane == .home ? 304 : pane == .snow ? 384 : 328))))
                }
                if pane == .look {
                    appearance
                } else {
                    Section {
                        if pane == .home {
                            WeatherPicker(selection: model.bind(\.weather.preset))
                            Toggle("Desktop snow", isOn: model.bind(\.snowOn))
                        }
                        Picker("Snowfall", selection: model.bind(\.weather.current.snowfall)) {
                            ForEach(Controller.Snowfall.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        if pane == .snow {
                            Picker("Wind", selection: model.bind(\.weather.current.wind)) {
                                ForEach(Controller.Wind.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            Toggle(isOn: model.bind(\.naturalSnowfall)) {
                                Text("Natural snowfall")
                                Text("Snow gradually gets heavier or lighter and occasionally stops, then starts again.")
                            }
                            .help("Changes take several minutes. Your snowfall setting controls the usual intensity.")
                        }
                    }
                    .pickerStyle(.segmented)
                    if pane == .home {
                        HStack(spacing: 12) {
                            Button("Clear All Snow", systemImage: "eraser", action: c.clearAllSnow)
                            Spacer()
                            SendSantaButton(model: model)
                        }
                        .controlSize(.large)
                    } else {
                        Section("Where snow settles") {
                            Toggle(isOn: model.bind(\.onWindows)) { Label("Window tops", systemImage: "macwindow") }
                            Toggle(isOn: model.bind(\.onDock)) { Label("Dock", systemImage: "dock.rectangle") }
                            Toggle(isOn: model.bind(\.onGround)) { Label("Bottom of the screen", systemImage: "desktopcomputer") }
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    @ViewBuilder private var appearance: some View {
        let color = model.c.weather.current.snowColor
        Section {
            LabeledContent("Snow colour") {
                HStack(spacing: 12) {
                    Text(Controller.snowColors[color].name).foregroundStyle(.secondary)
                    ForEach(Controller.snowColors.indices, id: \.self) { i in
                        Swatch(index: i, selected: color == i) { model.bind(\.weather.current.snowColor).wrappedValue = i }
                    }
                }
            }
            Picker("Flake size", selection: model.bind(\.weather.current.flakeSize)) { Text("Small").tag(0); Text("Medium").tag(1); Text("Large").tag(2) }
            Picker("Pile depth", selection: model.bind(\.weather.current.pileDepth)) { Text("Thin").tag(0); Text("Medium").tag(1); Text("Deep").tag(2) }
        }
        .pickerStyle(.segmented)
        Section {
            Toggle("Soft shading on snow piles", isOn: model.bind(\.shading))
            Toggle("Let snow lean and bounce on moving windows", isOn: model.bind(\.wobble))
        }
    }
}

private struct WeatherPicker: View {
    @Binding var selection: Weather.Preset

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Weather.Preset.allCases, id: \.self) { preset in
                Toggle(isOn: Binding(get: { selection == preset }, set: { if $0 { selection = preset } })) {
                    VStack(spacing: 4) {
                        Image(systemName: preset.symbol).font(.title2).frame(height: 24)
                        Text(preset.title).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .toggleStyle(.button)
                .help(preset.detail)
                .accessibilityLabel(preset.title)
                .accessibilityHint(preset.detail)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Weather presets")
    }
}

private extension Weather.Preset {
    var symbol: String {
        switch self {
        case .gentle: "snowflake"
        case .evening: "moon.stars.fill"
        case .storm: "wind.snow"
        case .custom: "slider.horizontal.3"
        }
    }

    var detail: String {
        switch self {
        case .gentle: "Light snow, calm air, small white flakes and thin piles."
        case .evening: "Medium snow, a breeze, moonlight blue flakes and medium piles."
        case .storm: "Heavy snow, strong wind, large white flakes and deep piles."
        case .custom: "Return to your last manual snowfall, wind, colour, flake size and pile depth."
        }
    }
}

private struct SendSantaButton: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let c = model.c
        Button(c.santaAction.rawValue, systemImage: "gift.fill", action: c.sendSantaSoon)
            .buttonStyle(.borderedProminent)
            .disabled(!c.canSendSanta)
            .help(c.snowOn ? "Send a one-time visit, even if automatic visits are off." : "Turn on desktop snow to send Santa.")
    }
}

private struct SantaPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let c = model.c, col = c.collection, art = model.artwork
        let found = Visit.Surprise.allCases.filter { col.finds[$0.rawValue, default: 0] > 0 }.count
        Form {
            Section {
                Toggle(isOn: model.bind(\.santaOn)) {
                    HStack(spacing: 12) {
                        if let sleigh = art.sleigh {
                            Image(decorative: sleigh, scale: 2).resizable().scaledToFit().frame(height: 48)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Automatic visits").font(.headline)
                            Text(c.santaOn ? ["Every 40–90 minutes", "Every 20–45 minutes", "Every 10–23 minutes"][c.santaOften] : "Only when you send Santa")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                Picker("How often", selection: model.bind(\.santaOften)) { Text("Rarely").tag(0); Text("Sometimes").tag(1); Text("Often").tag(2) }
                    .pickerStyle(.segmented).disabled(!c.santaOn)
                HStack(spacing: 12) {
                    Text(c.snowOn ? "Click a gift after it lands to open it." : "Turn on desktop snow for visits.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    SendSantaButton(model: model)
                }
            }
            Section {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(Visit.Surprise.allCases, id: \.self) { s in
                        GiftCard(surprise: s, image: art.icons[s], count: col.finds[s.rawValue, default: 0])
                    }
                }
                .padding(.vertical, 4)
                if let encore = col.finds["encore"], encore > 0 {
                    LabeledContent("Santa’s encore (retired)", value: "×\(encore)").font(.callout).foregroundStyle(.secondary)
                }
            } header: {
                HStack {
                    Text("Your collection")
                    Spacer()
                    Text("\(found) of \(Visit.Surprise.allCases.count) found · \(col.opened) gift\(col.opened == 1 ? "" : "s") opened").foregroundStyle(.secondary)
                }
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
                Text("Both permissions are optional. Snowdrift estimates the Dock and window corners until you allow it to measure them. Nothing it reads is saved or sent.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Permission(title: "Precise Dock", symbol: "dock.rectangle", permission: "Accessibility", on: model.permissions.dock,
                           text: "Follows the Dock’s edges as you pin apps, open them or minimize windows.") { c.preciseDockTapped() }
            }
            Section {
                Permission(title: "Precise Corners", symbol: "macwindow", permission: "Screen Recording", on: model.permissions.corners,
                           text: "Reads a small area of each window’s top corner once so the snow follows its curve.") { c.preciseCornersTapped() }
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
                    Toggle("Launch at Login", isOn: model.bind(\.launchAtLogin))
                        .disabled(!c.loginItemLoaded)
                }
                Toggle(isOn: model.bind(\.showInMenuBar)) { Text("Show in Menu Bar"); Text("If hidden, open Snowdrift from Applications to return here.") }
                Toggle(isOn: model.bind(\.warnBusy)) { Text("Warn When Mac Is Busy"); Text("When CPU or GPU use stays at 85% or higher for 10 seconds.") }
                Toggle("Hide from Screen Sharing", isOn: model.bind(\.hideSharing))
                Toggle(isOn: model.bind(\.smartBatterySaver)) {
                    Text("Smart Battery Saver")
                    Text(c.powerSummary)
                }
                .help("Plugging in restores normal speed. macOS Low Power Mode still limits snow to 30 fps and the preview to 15 fps, even with this switch off.")
            } footer: {
                Text("On battery, limit snow to 30 fps and the preview to 15 fps. At 20% charge or less, limit snow to 20 fps and pause the preview.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                UsageRow(readings: model.usage)
            } header: {
                Text("Snowdrift usage · updated every 2 seconds")
            }
        }
        .formStyle(.grouped)
    }
}

private struct AboutPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("Snowdrift").font(.title2.bold())
            Text("Version \(Updates.current) · macOS 14 or later")
                .foregroundStyle(.secondary)
            Text("Snow settles on your windows and Dock. Every so often, Santa flies by with a gift.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 380)
            HStack {
                Button("Check for Updates", systemImage: "arrow.clockwise") { model.checkForUpdates() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.update == .checking)
                Link(destination: Updates.repo) { Label("GitHub", systemImage: "arrow.up.right.square") }
                    .buttonStyle(.bordered)
            }
            .padding(.top, 8)
            Group {
                switch model.update {
                case .idle: Text("Snowdrift goes online only when you click Check for Updates.")
                case .checking: Text("Checking…")
                case .latest: Text("You have the latest version.")
                case .failed: Text("Couldn’t reach GitHub. Try again later.")
                case .available(let version, let url):
                    HStack(spacing: 8) { Text("Snowdrift \(version) is available."); Link("Download", destination: url) }
                }
            }
            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(32)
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
        func parts(_ version: Substring) -> [UInt]? {
            let fields = version.split(separator: ".", omittingEmptySubsequences: false)
            guard fields.count == 3, fields.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
            let numbers = fields.compactMap { UInt($0) }
            return numbers.count == 3 ? numbers : nil
        }
        // 1.3.0-preview.5 precedes 1.3.0. Only the installed version may have a suffix.
        let base = current.prefix { $0 != "-" }
        let installed = parts(base) ?? [0, 0, 0]
        var best: (version: [UInt], name: String, url: URL)?
        for release in releases where release.tag.hasPrefix("v") {
            let name = release.tag.dropFirst()
            guard let version = parts(name),
                  installed.lexicographicallyPrecedes(version) || (base != current && installed == version) else { continue }
            if let best, !best.version.lexicographicallyPrecedes(version) { continue }
            best = (version, String(name), release.url)
        }
        return best.map { ($0.name, $0.url) }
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

private struct Swatch: View {
    let index: Int, selected: Bool, pick: () -> Void
    var body: some View {
        let c = Controller.snowColors[index]
        Button(action: pick) {
            Circle().fill(Color(red: Double(c.rgb.x), green: Double(c.rgb.y), blue: Double(c.rgb.z)))
                .overlay(Circle().strokeBorder(.quaternary))
                .frame(width: 24, height: 24)
                .padding(4)
                .overlay(Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .help(c.name)
        .accessibilityLabel(c.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct Permission: View {
    let title: String, symbol: String, permission: String, on: Bool, text: String, action: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Color.accentColor).frame(width: 32)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(title).font(.headline)
                    Text(on ? "On" : "Off").font(.caption.bold())
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(on ? Color.green.opacity(0.16) : Color.secondary.opacity(0.12)))
                        .foregroundStyle(on ? Color.green : Color.secondary)
                }
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Permission: \(permission)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(on ? "Open Settings…" : "Allow…", action: action)
                .buttonStyle(.bordered)
                .tint(on ? nil : .accentColor)
        }
        .padding(.vertical, 4)
    }
}

/// Publish only to the three live figures. Invalidating the sidebar and settings form
/// on every sample can stall the main thread long enough to miss several snow frames.
@MainActor
final class UsageReadings: ObservableObject {
    @Published var sample: LoadWatch.Sample?
}

private struct UsageRow: View {
    @ObservedObject var readings: UsageReadings
    var body: some View {
        if let s = readings.sample {
            HStack(spacing: 12) {
                Usage(value: String(format: "%.1f%%", s.ownCPU), title: "CPU", note: "of one core")
                Usage(value: String(format: "%.1f%%", s.ownGPU), title: "GPU", note: "Metal draw time")
                Usage(value: String(format: "%.0f MB", s.ownMB), title: "Memory", note: "app footprint")
            }
        } else {
            Text("Measuring…").foregroundStyle(.secondary)
        }
    }
}

private struct Usage: View {
    let value: String, title: String, note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.bold()).monospacedDigit()
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary.opacity(0.5)))
    }
}
