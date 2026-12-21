import AppKit
import SwiftUI
import NexusCore

// Development preview of the Network page, started with `--network-lab`. It shows the production
// page (`NetworkPageContent`) without the rest of the app: no app services, settings, stored
// configuration or databases, and nothing is written to disk. It starts on simulated data; reading
// this Mac needs a confirmation in the window, and so do quality checks there. `--redacted-only`
// removes the option to show real addresses. The Development menu holds the data-source and cost
// panels and the acceptance summary (counts and durations only) for real-environment checks.
// `--network-lab-render <dir>` writes screenshots of simulated scenarios and quits.

@MainActor
@Observable
final class NetworkLabModel {
    enum Source: String { case simulated, system }

    private(set) var monitor: NetworkMonitor
    let state = NetworkPageState()
    private(set) var source: Source = .simulated
    /// Settings for the preview only (quality checks and their targets); never saved.
    private(set) var settings = AppSettings()
    var showsDevelopment = false
    var confirmingSystem = false
    /// The acceptance summary being shown, generated when opened.
    var summary: String?
    let allowReveal: Bool

    @ObservationIgnored private var powerObservers: [NSObjectProtocol] = []

    init(allowReveal: Bool = !CommandLine.arguments.contains("--redacted-only")) {
        self.allowReveal = allowReveal
        monitor = NetworkMonitor(mode: .simulation, folder: nil, settings: { AppSettings() }, post: { _ in })
    }

    var isSimulated: Bool { source == .simulated }
    var store: NetworkObservationStore { monitor.store }
    var quality: NetworkQualityChecker { monitor.quality }

    func startSimulated(running: Bool = true, now: Date = Date()) {
        removePowerObservers()
        monitor.stop()
        monitor = NetworkMonitor(mode: .simulation, folder: nil, settings: { AppSettings() }, post: { _ in })
        monitor.startSimulated(now: now, running: running)
        source = .simulated
        state.revealAddresses = false
    }

    /// Reads this Mac. Called only from the confirmation dialog. Quality checks start off, and
    /// nothing is written to disk.
    func startSystem() {
        monitor.stop()
        settings = AppSettings()
        monitor = NetworkMonitor(mode: .live, folder: nil, settings: { [weak self] in self?.settings ?? AppSettings() }, post: { _ in })
        source = .system
        state.revealAddresses = false
        monitor.start()
        addPowerObservers()
    }

    /// Simulated checks are always on; real ones go through the sheet.
    func requestQuality() {
        if !isSimulated { state.confirmingQuality = true }
    }

    func setQuality(_ targets: [QualityTarget]?) {
        settings.network.qualityChecks = targets != nil
        if let targets { settings.network.targets = targets.map(\.display) }
        monitor.applySettings()
    }

    func perform(_ action: SimulatedNetwork.Action) { monitor.perform(action) }

    func simulateSleep(seconds: Double = 8) {
        perform(.sleep)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.perform(.wake) }
    }

    private func addPowerObservers() {
        let center = NSWorkspace.shared.notificationCenter
        powerObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.monitor.systemWillSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.monitor.systemDidWake() }
            },
        ]
    }

    private func removePowerObservers() {
        powerObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        powerObservers = []
    }

    static var systemReadingDisclosure: String {
        L("NEXUS will read, on this Mac only: connection status and interface types, this Mac's addresses, the default router and its hardware address, DNS server addresses, Wi-Fi signal, noise, rate and channel, whether tunnel interfaces exist, and the byte counters of each interface (names and counts only).\n\nIt will not read the Wi-Fi network name (no Location permission is requested), proxy settings or other apps' connections, and it sends no packets. Quality checks stay off until you turn them on. Readings stay in memory and are cleared when the window closes.")
    }
}

// MARK: - App

struct NetworkLabApp: App {
    @NSApplicationDelegateAdaptor(NetworkLabDelegate.self) private var delegate

    var body: some Scene {
        Window(L("Network · developer preview"), id: "network-lab") {
            NetworkLabWindow(model: delegate.model)
        }
        .defaultSize(width: 1400, height: 960)
        .windowToolbarStyle(.unified(showsTitle: true))
    }
}

@MainActor
final class NetworkLabDelegate: NSObject, NSApplicationDelegate {
    let model = NetworkLabModel()

    override init() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--lang"), args.indices.contains(i + 1), let lang = AppLanguage(rawValue: args[i + 1]) {
            NXLocalization.shared.language = lang
        } else {
            NXLocalization.shared.language = .systemDefault
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--network-lab-render"), args.indices.contains(i + 1) {
            NSApp.setActivationPolicy(.accessory)
            NetworkLabRenderer.run(directory: URL(fileURLWithPath: args[i + 1], isDirectory: true))
            return
        }
        NSApp.setActivationPolicy(.regular)
        model.startSimulated()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

// MARK: - Window

struct NetworkLabWindow: View {
    @Bindable var model: NetworkLabModel

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    NetworkLabContent(model: model, now: max(context.date, Date()), width: max(560, geo.size.width - 2 * NX.Space.xl))
                        .environment(\.locale, NXLocalization.shared.locale)
                }
                .padding(NX.Space.xl)
            }
        }
        .background(NX.canvas)
        .frame(minWidth: 720, minHeight: 560)
        .toolbar { NetworkLabToolbar(model: model) }
        .sheet(isPresented: Binding(get: { model.summary != nil }, set: { if !$0 { model.summary = nil } })) {
            NetworkAcceptanceSheet(text: model.summary ?? "")
        }
        .sheet(isPresented: Bindable(model.state).confirmingQuality) {
            NetworkQualitySheet(initial: model.settings.network.qualityTargets, simulated: model.isSimulated) { model.setQuality($0) }
        }
        .alert(L("Read this Mac's network?"), isPresented: $model.confirmingSystem) {
            Button(L("Start reading")) { model.startSystem() }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(NetworkLabModel.systemReadingDisclosure)
        }
    }
}

/// Shows the acceptance summary for the user to read before copying it anywhere.
private struct NetworkAcceptanceSheet: View {
    var text: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: NX.Space.m) {
            Text(L("Acceptance summary")).font(NX.Font.sectionTitle)
            Text(L("Generated on this Mac. It holds counts and durations only. Read it before sharing; nothing is sent anywhere."))
                .font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            ScrollView {
                Text(text)
                    .font(NX.Font.mono)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(NX.Space.m)
            }
            .background(NX.track.opacity(0.4), in: RoundedRectangle(cornerRadius: NX.Radius.medium))
            HStack {
                Spacer()
                Button(copied ? L("Copied") : L("Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                }
                Button(L("Close")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(NX.Space.xl)
        .frame(width: 640, height: 620)
    }
}

private struct NetworkLabToolbar: ToolbarContent {
    @Bindable var model: NetworkLabModel

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Picker(L("Data source"), selection: Binding(
                get: { model.source },
                set: { next in
                    if next == .system, model.source != .system { model.confirmingSystem = true }
                    if next == .simulated, model.source != .simulated { model.startSimulated() }
                }
            )) {
                Text(L("Simulated")).tag(NetworkLabModel.Source.simulated)
                Text(L("This Mac")).tag(NetworkLabModel.Source.system)
            }
            .pickerStyle(.segmented)
            .help(L("Simulated data is fictional. Reading this Mac asks for confirmation first."))

            if model.isSimulated {
                Menu {
                    ForEach(SimulatedNetwork.Place.allCases, id: \.self) { place in
                        Button(L("Join %@", place.title)) { model.perform(.join(place)) }
                    }
                    Divider()
                    Button(L("Disconnect")) { model.perform(.disconnect) }
                    Button(L("Change Wi-Fi channel")) { model.perform(.roam) }
                    Button(L("Weaken signal")) { model.perform(.weakenSignal) }
                    Button(L("Restore signal")) { model.perform(.restoreSignal) }
                    Button(L("Tunnel interface on")) { model.perform(.tunnel(true)) }
                    Button(L("Tunnel interface off")) { model.perform(.tunnel(false)) }
                    Divider()
                    Button(L("Sleep for 8 seconds")) { model.simulateSleep() }
                } label: {
                    Label(L("Simulate"), systemImage: "theatermasks")
                }
            } else {
                Toggle(isOn: Binding(get: { model.quality.isOn }, set: { $0 ? model.requestQuality() : model.setQuality(nil) })) {
                    Label(L("Quality checks"), systemImage: "stopwatch")
                }
                .help(L("Measures latency to the router and the targets you confirm. Asks before sending anything."))
            }

            if model.allowReveal || model.isSimulated {
                Toggle(isOn: Bindable(model.state).revealAddresses) {
                    Label(L("Show addresses"), systemImage: model.state.revealAddresses ? "eye" : "eye.slash")
                }
                .help(L("Addresses are redacted by default. Turn redaction back on before taking screenshots."))
            }

            Menu {
                Toggle(L("Show development panels"), isOn: $model.showsDevelopment)
                Picker(L("Refresh every"), selection: Binding(get: { model.store.refreshInterval }, set: { model.store.refreshInterval = $0 })) {
                    Text("2 s").tag(2.0)
                    Text("5 s").tag(5.0)
                    Text("15 s").tag(15.0)
                }
                Divider()
                Button(L("Acceptance summary…")) {
                    model.summary = NetworkAcceptanceSummary.text(for: model.store, quality: model.quality.isSimulated ? nil : model.quality.sent, now: Date())
                }
            } label: {
                Label(L("Development"), systemImage: "hammer")
            }
            .help(L("Sources, cost, refresh interval and the acceptance summary."))
        }
    }
}

// MARK: - Content

/// The production page with a banner saying where the data comes from, and the development
/// panels behind a toggle.
struct NetworkLabContent: View {
    @Bindable var model: NetworkLabModel
    var now: Date
    var width: CGFloat
    var staticRender = false

    private var store: NetworkObservationStore { model.store }
    private var wide: Bool { width >= 1100 }

    var body: some View {
        VStack(alignment: .leading, spacing: NX.Space.l) {
            banner
            NetworkPageContent(monitor: model.monitor, state: model.state, now: now, width: width,
                               requestQuality: model.requestQuality, staticRender: staticRender)
            if model.showsDevelopment {
                developmentPanels
                NetworkCompactPreviews(monitor: model.monitor, now: now)
            }
        }
        .frame(width: width, alignment: .topLeading)
    }

    @ViewBuilder
    private var banner: some View {
        if model.isSimulated {
            Notice(tone: .simulated, title: L("Developer preview · simulated data"),
                   message: L("A fictional week of network history. Nothing on this Mac is read and nothing is sent."))
        } else {
            if model.quality.isOn {
                Notice(tone: .info, title: L("Developer preview · this Mac, with quality checks"),
                       message: L("Every %@ s: one ICMP echo to the router and one TCP handshake with each of %@ references. Nothing is written to disk.",
                                  String(Int(model.quality.interval)), String(model.quality.targets.count)))
            } else {
                Notice(tone: .info, title: L("Developer preview · this Mac, read passively"),
                       message: L("Local system interfaces only. No packets are sent and nothing is written to disk."))
            }
            if model.state.revealAddresses {
                Notice(tone: .warning, title: L("Real addresses are shown"), message: L("Turn redaction back on before taking screenshots or sharing this window."))
            }
        }
    }

    // MARK: Development panels

    private var developmentPanels: some View {
        let columns = wide ? 2 : 1
        return Grid(alignment: .topLeading, horizontalSpacing: NX.Space.l, verticalSpacing: NX.Space.l) {
            if columns == 2 {
                GridRow {
                    sourcesCard
                    costCard.frame(width: 340)
                }
            } else {
                GridRow { sourcesCard }
                GridRow { costCard }
            }
        }
    }

    private var sourcesCard: some View {
        Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(L("Data sources"), symbol: "list.bullet.rectangle", subtitle: L("Development only: how each reading arrives"))
                Grid(alignment: .leading, horizontalSpacing: NX.Space.m, verticalSpacing: 6) {
                    GridRow {
                        ForEach([L("Source"), L("Pushed"), L("Read"), L("Changed"), L("Last"), L("CPU")], id: \.self) {
                            Text($0).font(NX.Font.captionMedium).foregroundStyle(NX.textTertiary)
                        }
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(ObservationSource.allCases, id: \.self) { s in
                        let a = store.activity[s] ?? SourceActivity()
                        GridRow {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.title).font(NX.Font.callout)
                                Text(s.api).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                            }
                            Text(s.isEventDriven ? String(a.events) : "—").font(NX.Font.callout).monospacedDigit()
                            Text(String(a.reads)).font(NX.Font.callout).monospacedDigit()
                            Text(String(a.effective)).font(NX.Font.callout).monospacedDigit()
                            Text(a.lastAt.map { NXFormat.relative($0, now: now) } ?? "—").font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                            Text(a.cpuSeconds > 0 ? L("%@ ms", String(format: "%.1f", a.cpuSeconds * 1000)) : "—").font(NX.Font.caption).monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    private var costCard: some View {
        let c = store.cost
        return Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(L("Collection cost"), symbol: "gauge.with.dots.needle.33percent",
                           subtitle: c.since.map { L("Since %@", NXFormat.relative($0, now: now)) } ?? L("Not started"))
                Grid(alignment: .leading, horizontalSpacing: NX.Space.l, verticalSpacing: NX.Space.m) {
                    GridRow {
                        MetricBlock(label: L("Observation CPU"), value: c.observationCPUPercent.map { String(format: "%.3f", $0) } ?? "—", unit: "%",
                                    detail: L("%@ ms in total", String(format: "%.1f", c.observationCPU * 1000)))
                        MetricBlock(label: L("Whole process CPU"), value: c.processCPUPercent.map { String(format: "%.2f", $0) } ?? "—", unit: "%",
                                    detail: L("Includes this window"))
                    }
                    GridRow {
                        MetricBlock(label: L("Memory"), value: c.memoryFootprint.map { NXFormat.bytes($0) } ?? "—", detail: L("Whole process"))
                        MetricBlock(label: L("Wake-ups"), value: c.wakeupsPerMinute.map { String(format: "%.1f", $0) } ?? "—", unit: L("/min"),
                                    detail: L("Reads plus system updates"))
                    }
                }
                Divider()
                Text(L("Network use, at three levels")).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
                Grid(alignment: .leading, horizontalSpacing: NX.Space.l, verticalSpacing: NX.Space.m) {
                    GridRow {
                        MetricBlock(label: L("Quality checks"), value: checksValue, detail: checksDetail)
                        MetricBlock(label: L("This process's sockets"), value: socketsValue(c.processNetwork), detail: socketsDetail(c.processNetwork))
                    }
                    GridRow {
                        MetricBlock(label: L("All interfaces, since start"),
                                    value: L("↓ %@  ↑ %@", NXFormat.dataAmount(store.transferred.allInterfaces.received), NXFormat.dataAmount(store.transferred.allInterfaces.sent)),
                                    detail: L("Every app on this Mac; tunnelled data counted again"), font: NX.Font.metricS)
                            .gridCellColumns(2)
                    }
                }
                Text(L("macOS offers no public way to read one process's network bytes. Sockets are sampled at each refresh; Activity Monitor's Network tab shows this process's bytes sent and received."))
                    .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
                if model.isSimulated {
                    Text(L("Simulated data: these figures describe the simulation, not real collection."))
                        .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                }
            }
        }
    }

    private var checksValue: String {
        let sent = model.quality.sent
        return sent.checks == 0 ? (model.quality.isOn ? "0" : L("Off")) : String(sent.checks)
    }

    private var checksDetail: String {
        let sent = model.quality.sent
        if sent.checks == 0 { return model.quality.isOn ? L("Waiting for the first round") : L("Nothing sent") }
        return L("About %@ (estimated)", NXFormat.dataAmount(sent.estimatedBytes))
    }

    private func socketsValue(_ p: ProcessNetworkCheck) -> String {
        if p.samples == p.failedSamples { return "—" }
        return p.samplesWithSockets == 0 ? L("None") : String(p.maxSockets)
    }

    private func socketsDetail(_ p: ProcessNetworkCheck) -> String {
        let taken = p.samples - p.failedSamples
        if taken == 0 { return L("Not sampled yet") }
        if p.samplesWithSockets == 0 { return L("None in %@ samples", String(taken)) }
        return L("In %@ of %@ samples; connected in %@", String(p.samplesWithSockets), String(taken), String(p.samplesWithConnections))
    }

}

// MARK: - Compact forms preview

/// The dashboard card and the menu bar, as they appear in the app, for the preview and screenshots.
struct NetworkCompactPreviews: View {
    var monitor: NetworkMonitor
    var now: Date

    var body: some View {
        let g = monitor.glance(now: now)
        VStack(alignment: .leading, spacing: NX.Space.s) {
            SectionTitle(title: L("Dashboard card and menu bar"), detail: L("Same verdict, compact forms"))
            HStack(alignment: .top, spacing: NX.Space.l) {
                Card {
                    VStack(alignment: .leading, spacing: NX.Space.s) {
                        CardHeader(L("Network"), symbol: "network") { EmptyView() }
                        NetworkCardBody(monitor: monitor, now: now) { _ in }
                    }
                }
                .frame(width: 340)
                VStack(alignment: .leading, spacing: NX.Space.m) {
                    HStack(spacing: 6) {
                        Image(systemName: g.verdict.level == .problem ? "circle.hexagongrid.circle.fill" : "circle.hexagongrid")
                        Text("CPU 14%")
                        Text("NET \(g.menuBarText)")
                    }
                    .font(.system(size: 13)).monospacedDigit()
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(NX.track.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                    HStack(spacing: 8) {
                        Image(systemName: g.overview.symbol).frame(width: 18).foregroundStyle(NX.textSecondary)
                        Text(L("Network")).font(NX.Font.callout)
                        Spacer()
                        Image(systemName: g.verdict.level.tone.symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(g.verdict.level.tone.color)
                        Text(g.latency.map { NXFormat.milliseconds($0) } ?? "").font(NX.Font.bodyMedium).monospacedDigit()
                        Text(g.verdict.title).font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
                    }
                    .padding(12)
                    .frame(width: 320)
                    .background(NX.surface, in: RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous).strokeBorder(NX.hairline))
                    Text(L("Menu bar item and its row in the panel")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - Screenshots (simulated data only)

@MainActor
enum NetworkLabRenderer {
    static func run(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !CommandLine.arguments.contains("--lang") { NXLocalization.shared.language = .simplifiedChinese }
        var now = Date()
        let model = NetworkLabModel(allowReveal: false)
        model.startSimulated(running: false, now: now)
        let state = model.state
        func shot(_ name: String, _ width: CGFloat = 1400, _ scheme: ColorScheme = .light) {
            write(page(model, now: now, width: width), scheme: scheme, to: directory.appendingPathComponent("network-\(name).png"))
        }
        shot("overview")
        shot("overview-dark", 1400, .dark)
        shot("medium", 1024)
        shot("narrow-dark", 720, .dark)

        // The latest slow spell, selected, with the pointer in the middle of it.
        if let slow = model.monitor.day.episodes.last(where: { if case .slowInternet = $0.kind { true } else { false } }) {
            state.selection = .episode(slow.id)
            state.previewHover = slow.start.addingTimeInterval(slow.duration / 2)
            shot("episode")
            state.previewHover = nil
        }
        state.range = .sevenDays
        shot("week")
        state.metric = .traffic
        shot("week-traffic")
        state.metric = .signal
        state.range = .oneDay
        shot("signal")
        state.metric = .latency
        state.range = .oneHour
        state.selection = .stage(.router)
        shot("hour-router")
        state.range = .oneDay
        state.selection = .stage(.internet)
        model.showsDevelopment = true
        shot("development")
        model.showsDevelopment = false
        write(NetworkCompactPreviews(monitor: model.monitor, now: now).padding(NX.Space.xl).frame(width: 760).background(NX.canvas)
                .environment(\.locale, NXLocalization.shared.locale),
              scheme: .light, to: directory.appendingPathComponent("network-compact.png"))

        // Weak Wi-Fi now: the verdict, chain and inspector turn to attention.
        func scenario(_ name: String, _ actions: [SimulatedNetwork.Action], minutes: Double, width: CGFloat = 1400, select: NetworkStage.ID = .internet) {
            let start = Date()
            model.startSimulated(running: false, now: start)
            model.monitor.replaySimulated(actions, at: start, for: minutes * 60)
            now = start.addingTimeInterval(minutes * 60 + 2)
            state.selection = .stage(select)
            state.range = .oneHour
            shot(name, width)
            write(NetworkCompactPreviews(monitor: model.monitor, now: now).padding(NX.Space.xl).frame(width: 760).background(NX.canvas)
                    .environment(\.locale, NXLocalization.shared.locale),
                  scheme: .light, to: directory.appendingPathComponent("network-\(name)-compact.png"))
        }
        scenario("weak-signal", [.weakenSignal], minutes: 8, select: .link)
        scenario("offline", [.disconnect], minutes: 4, width: 1024, select: .link)
        scenario("wired", [.tunnel(false), .join(.officeEthernet)], minutes: 6, width: 1024)
        scenario("hotspot", [.tunnel(false), .join(.phoneHotspot)], minutes: 6, width: 1024)

        // First use on a real Mac: nothing recorded yet and quality checks off.
        model.startSimulated(running: false, now: now)
        model.monitor.quality.turnOff()
        model.monitor.clearHistory()
        state.selection = .stage(.internet)
        state.range = .oneDay
        state.metric = .latency
        shot("first-use", 1400)

        // The acceptance summary of the simulated history, for checking its wording.
        model.startSimulated(running: false, now: now)
        try? NetworkAcceptanceSummary.text(for: model.store, quality: model.quality.sent, now: now).write(to: directory.appendingPathComponent("network-summary.txt"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    private static func page(_ model: NetworkLabModel, now: Date, width: CGFloat) -> some View {
        NetworkPageContent(monitor: model.monitor, state: model.state, now: now, width: width - 2 * NX.Space.xl,
                           requestQuality: {}, staticRender: true)
            .padding(NX.Space.xl)
            .environment(\.locale, NXLocalization.shared.locale)
            .frame(width: width)
            .background(NX.canvas)
    }

    private static func write(_ view: some View, scheme: ColorScheme, to url: URL) {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!
        var png: Data?
        appearance.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
            renderer.scale = 1.5
            if let cg = renderer.cgImage {
                png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
            }
        }
        if let png { try? png.write(to: url) }
    }
}
