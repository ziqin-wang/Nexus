import SwiftUI
import NexusCore

// The Network page. One question per block, top to bottom:
// - how is it now (verdict, the last 24 hours at a glance, the chain from this Mac to the internet);
// - how good has it been (one chart: latency, Wi-Fi signal or traffic, over 1 h, 24 h or 7 days);
// - what happened (outages and slow spells, grouped by day);
// - and one inspector for whatever is selected.

/// What the page shows; kept by the router so it survives moving between modules.
@MainActor
@Observable
final class NetworkPageState {
    enum Metric: String, CaseIterable { case latency, signal, traffic }
    /// A stage of the chain, or one of the things that happened.
    enum Selection: Equatable { case stage(NetworkStage.ID), episode(String) }

    var selection: Selection = .stage(.internet)
    var range: TimeRange = .oneDay
    var metric: Metric = .latency
    /// Addresses are redacted unless the user shows them; never remembered across launches.
    var revealAddresses = false {
        didSet { redactor.revealsAddresses = revealAddresses }
    }
    var confirmingQuality = false
    /// Screenshots cannot hover; this places the pointer readout.
    var previewHover: Date?
    /// One key per session, so a redacted address keeps the same tag while the app runs.
    private(set) var redactor = NetworkRedactor()

    var selectedStage: NetworkStage.ID? { if case .stage(let id) = selection { id } else { nil } }
    var selectedEpisode: String? { if case .episode(let id) = selection { id } else { nil } }
}

struct NetworkPage: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    private var monitor: NetworkMonitor { container.workspace.network }

    var body: some View {
        @Bindable var state = router.network
        GeometryReader { geo in
            Page {
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    NetworkPageContent(monitor: monitor, state: state, now: max(context.date, Date()),
                                       width: max(560, geo.size.width - 2 * NX.Space.xl), requestQuality: requestQuality)
                }
                if monitor.mode == .live { storageFooter }
            }
        }
        .navigationTitle(L("Network"))
        .navigationSubtitle(subtitle)
        .toolbar {
            ModeToolbarBadge()
            ToolbarItemGroup(placement: .primaryAction) {
                if monitor.mode == .live {
                    Toggle(isOn: Binding(get: { container.settings.network.qualityChecks }, set: { $0 ? requestQuality() : setQuality(false) })) {
                        Label(L("Quality checks"), systemImage: "stopwatch")
                    }
                    .help(L("Measures latency to your router and the targets you confirmed. Off by default."))
                }
                Toggle(isOn: $state.revealAddresses) {
                    Label(L("Show addresses"), systemImage: state.revealAddresses ? "eye" : "eye.slash")
                }
                .help(L("Addresses are shown shortened with a tag by default, so the page can be shared on screen."))
            }
        }
        .sheet(isPresented: $state.confirmingQuality) {
            NetworkQualitySheet(initial: container.settings.network.qualityTargets, simulated: monitor.isSimulated) { targets in
                container.settingsStore.update {
                    $0.network.targets = targets.map(\.display)
                    $0.network.qualityChecks = true
                }
                container.applyNetworkSettings()
                state.metric = .latency
            }
        }
        .onChange(of: router.refreshRequest) { monitor.store.refreshNow() }
    }

    private var subtitle: String {
        if monitor.isSimulated { return L("Simulated network") }
        let s = container.settings.network
        if s.qualityChecks, !s.qualityTargets.isEmpty {
            return L("Quality checks every %@ s · %@", String(Int(monitor.quality.interval)), s.qualityTargets.map(\.display).joined(separator: ", "))
        }
        return L("Observing only · nothing is sent")
    }

    private var storageFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock").font(.system(size: 10))
            Text(L("Kept only on this Mac: one summary per minute for 7 days, %@. No network names or addresses are stored.", NXFormat.bytes(UInt64(max(0, monitor.storedBytes)), style: .file)))
            Spacer()
            Button(L("Settings…")) { router.open(.settings) }.buttonStyle(.link)
        }
        .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
    }

    /// Turning checks on goes through the sheet the first time; after that the confirmed targets
    /// are reused.
    private func requestQuality() {
        if monitor.mode == .live, !container.settings.network.qualityTargets.isEmpty {
            setQuality(true)
        } else {
            router.network.confirmingQuality = true
        }
    }

    private func setQuality(_ on: Bool) {
        container.settingsStore.update { $0.network.qualityChecks = on }
        container.applyNetworkSettings()
    }
}

// MARK: - Content

/// The page body, also used by the development preview and its screenshots.
struct NetworkPageContent: View {
    var monitor: NetworkMonitor
    @Bindable var state: NetworkPageState
    var now: Date
    var width: CGFloat
    var requestQuality: () -> Void
    /// Screenshot export cannot draw AppKit controls, so they are replaced by plain text.
    var staticRender = false

    private var store: NetworkObservationStore { monitor.store }
    /// Inspector beside the chart from here: a 13-inch window with the sidebar is about this wide.
    private var wide: Bool { width >= 920 }
    private var redactor: NetworkRedactor { state.redactor }

    var body: some View {
        let snapshot = store.snapshot
        let quality = monitor.quality.summary(now: now)
        let verdict = NetworkVerdict(snapshot, quality: quality)
        let overview = NetworkOverview(snapshot)
        let stages = NetworkStage.chain(snapshot, quality: quality, redactor: redactor)
        let timeline = monitor.range(state.range.duration)
        let day = monitor.day
        VStack(alignment: .leading, spacing: NX.Space.l) {
            NetworkHero(verdict: verdict, overview: overview, stages: stages, viaTunnel: snapshot.isDefaultRouteViaTunnel,
                        day: monitor.dayCells(), dayPeriod: day.period, selection: state.selectedStage) { state.selection = .stage($0) }
            if wide {
                HStack(alignment: .top, spacing: NX.Space.l) {
                    VStack(alignment: .leading, spacing: NX.Space.l) {
                        timelineCard(timeline, quality)
                        eventsCard(timeline)
                    }
                    .frame(maxWidth: .infinity)
                    inspector(stages, snapshot, quality, timeline).frame(width: 340)
                }
            } else {
                timelineCard(timeline, quality)
                eventsCard(timeline)
                inspector(stages, snapshot, quality, timeline)
            }
        }
        .frame(width: width, alignment: .topLeading)
    }

    // MARK: Inspector

    @ViewBuilder
    private func inspector(_ stages: [NetworkStage], _ snapshot: NetworkSnapshot, _ quality: NetworkQualitySummary, _ timeline: NetworkRange) -> some View {
        if let id = state.selectedEpisode, let e = timeline.episodes.first(where: { $0.id == id }) ?? monitor.range(TimeRange.sevenDays.duration).episodes.first(where: { $0.id == id }) {
            let window = e.start.addingTimeInterval(-90)...e.end.addingTimeInterval(90)
            NetworkInspector(title: e.title, symbol: e.symbol, subtitle: e.kind.isSpan ? NXFormat.seconds(e.duration) : NXFormat.dayTime(e.start, now: now),
                             tone: e.tone, facts: NetworkFact.facts(for: e, now: now), snapshot: snapshot, now: now,
                             changes: store.log.changes.filter { window.contains($0.at) }, redactor: redactor) {
                Button(L("Back to the chain")) { state.selection = .stage(.internet) }.buttonStyle(.link).opacity(staticRender ? 0 : 1)
            }
        } else {
            let stage = stages.first { $0.id == (state.selectedStage ?? .internet) } ?? stages[stages.count - 1]
            NetworkInspector(title: stage.title, symbol: stage.symbol, subtitle: stage.value, tone: stage.condition.tone,
                             facts: NetworkFact.facts(for: stage.id, in: snapshot, quality: quality, redactor: redactor),
                             snapshot: snapshot, now: now) {
                if !quality.isOn, stage.id == .internet || stage.id == .router, snapshot.isConnected, !staticRender {
                    Button(L("Turn on quality checks…"), action: requestQuality)
                }
            }
        }
    }

    // MARK: Timeline

    private var rangeTitle: String {
        switch state.range {
        case .oneHour: L("Last hour")
        case .sevenDays: L("Last 7 days")
        default: L("Last 24 hours")
        }
    }

    static func metricTitle(_ m: NetworkPageState.Metric) -> String {
        switch m {
        case .latency: L("Latency")
        case .signal: L("Wi-Fi signal")
        case .traffic: L("Traffic")
        }
    }

    private func timelineCard(_ t: NetworkRange, _ quality: NetworkQualitySummary) -> some View {
        Card {
            VStack(alignment: .leading, spacing: NX.Space.l) {
                CardHeader(L("Quality and changes"), symbol: "waveform.path.ecg",
                           subtitle: L("%@ · one point per %@", rangeTitle, NXFormat.seconds(t.bucketSize))) {
                    HStack(spacing: NX.Space.s) {
                        if staticRender {
                            TagChip(text: Self.metricTitle(state.metric))
                            TagChip(text: state.range.title)
                        } else {
                            Picker(L("Show"), selection: $state.metric) {
                                ForEach(NetworkPageState.Metric.allCases, id: \.self) { Text(Self.metricTitle($0)).tag($0) }
                            }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                            RangePicker(range: $state.range, options: [.oneHour, .oneDay, .sevenDays])
                        }
                    }
                }
                periodRow(t.period)
                chart(t, quality)
            }
        }
    }

    private func periodRow(_ p: NetworkPeriod) -> some View {
        let none = p.awake == 0
        let unmeasured = !none && p.checked == 0
        let blocks = Group {
            MetricBlock(label: L("Online"), value: p.onlineShare.map(NetworkPeriodText.share) ?? "—",
                        detail: p.awake > 0 ? L("Of %@ awake", NXFormat.duration(p.awake)) : L("No records yet"))
            MetricBlock(label: L("Outages"), value: none ? "—" : String(p.outages), detail: none ? " " : p.outages > 0 ? L("%@ in total", NXFormat.seconds(p.offline)) : L("None"))
            MetricBlock(label: L("Slow spells"), value: none || unmeasured ? "—" : String(p.problems),
                        detail: none ? " " : unmeasured ? L("Not measured") : p.problems > 0 ? L("%@ in total", NXFormat.seconds(p.problemTime)) : L("None"))
            MetricBlock(label: L("Internet latency"), value: p.internetMedian.map { String(Int($0.rounded())) } ?? "—", unit: p.internetMedian == nil ? nil : "ms",
                        detail: p.routerMedian.map { L("Median · router %@", NXFormat.milliseconds($0)) } ?? L("Median"))
            MetricBlock(label: L("Data"), value: none ? "—" : "↓ " + NXFormat.dataAmount(p.received), detail: none ? " " : "↑ " + NXFormat.dataAmount(p.sent))
        }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: NX.Space.xl) { blocks; Spacer(minLength: 0) }
            Grid(alignment: .leading, horizontalSpacing: NX.Space.xl, verticalSpacing: NX.Space.m) {
                GridRow { blocks }.gridCellColumns(1)
            }
        }
    }

    @ViewBuilder
    private func chart(_ t: NetworkRange, _ quality: NetworkQualitySummary) -> some View {
        let marks: [NetworkQualityTimeline.Mark] = state.range == .oneHour
            ? store.log.groups.filter { t.domain.contains($0.start) }.map {
                .init(id: "g\($0.id)", date: $0.start, symbol: $0.headline.kind.symbol, color: $0.headline.kind.tone.color, title: $0.title(redactor))
            }
            : state.range == .sevenDays ? []
            : t.episodes.filter { !$0.kind.isSpan }.map { .init(id: $0.id, date: $0.start, symbol: $0.symbol, color: $0.tone.color, title: $0.title) }
        let bars = t.episodes.filter { $0.kind.isSpan }.map {
            NetworkQualityTimeline.Bar(id: $0.id, start: $0.start, end: $0.end, color: $0.tone.color, title: $0.title)
        }
        let common = (bands: t.bands, sleeps: t.sleeps, gap: t.bucketSize * 2.5)
        let highlight = bars.first { $0.id == state.selectedEpisode }
        let empty = t.period.awake == 0 ? L("Nothing recorded yet. The first minute appears a minute after NEXUS starts observing.") : nil
        switch state.metric {
        case .latency:
            if !quality.isOn, t.internet.isEmpty, t.router.isEmpty {
                NetworkQualityOffView(height: 200, staticRender: staticRender, turnOn: requestQuality)
            } else {
                NetworkQualityTimeline(
                    lines: [.init(id: "router", label: L("Router"), color: QualityLane.router.color, points: t.router),
                            .init(id: "internet", label: L("Internet"), color: QualityLane.internet.color, points: t.internet)],
                    misses: t.misses, scale: .latency((t.internet + t.router).map(\.value)),
                    bands: common.bands, sleeps: common.sleeps, marks: marks, bars: bars, highlight: highlight, domain: t.domain, gap: common.gap,
                    emptyText: empty ?? L("No latency measured in this range"), emptySymbol: "stopwatch",
                    accessibility: L("Router and internet latency over time with network changes"), initialHover: state.previewHover)
            }
        case .signal:
            NetworkQualityTimeline(
                lines: [.init(id: "rssi", label: L("Wi-Fi signal"), color: NX.series(0), points: t.rssi)],
                scale: .signal, bands: common.bands, sleeps: common.sleeps, marks: marks, bars: bars, highlight: highlight, domain: t.domain, gap: common.gap,
                emptyText: empty ?? L("No Wi-Fi signal readings in this range"), emptySymbol: "wifi",
                accessibility: L("Wi-Fi signal over time with network changes"), initialHover: state.previewHover)
        case .traffic:
            NetworkQualityTimeline(
                lines: [.init(id: "down", label: L("Download"), color: NX.series(0), points: t.download),
                        .init(id: "up", label: L("Upload"), color: NX.series(1), points: t.upload)],
                scale: .rate((t.download + t.upload).map(\.value)),
                bands: common.bands, sleeps: common.sleeps, marks: marks, bars: bars, highlight: highlight, domain: t.domain, gap: common.gap,
                emptyText: empty ?? L("No traffic recorded in this range"), emptySymbol: "arrow.up.arrow.down",
                accessibility: L("Download and upload speed on this connection over time"), initialHover: state.previewHover)
        }
    }

    // MARK: What happened

    private func eventsCard(_ t: NetworkRange) -> some View {
        Card {
            VStack(alignment: .leading, spacing: NX.Space.s) {
                CardHeader(L("What happened"), symbol: "list.bullet.rectangle",
                           subtitle: L("%@ · %@ recorded", rangeTitle, String(NetworkEpisodeList.listed(t.episodes).count)))
                NetworkEpisodeList(episodes: t.episodes, selection: state.selectedEpisode, now: now, recorded: t.period.awake > 0, measured: t.period.checked > 0) { state.selection = .episode($0.id) }
            }
        }
    }
}

// MARK: - Quality checks sheet

/// Says exactly what quality checks send before anything is sent. The targets are editable and
/// contacted only after "Start checks".
struct NetworkQualitySheet: View {
    var simulated: Bool
    var confirm: ([QualityTarget]) -> Void
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(initial: [QualityTarget], simulated: Bool, confirm: @escaping ([QualityTarget]) -> Void) {
        self.simulated = simulated
        self.confirm = confirm
        _text = State(initialValue: (initial.isEmpty ? QualityTarget.suggested : initial).map(\.inputText).joined(separator: ", "))
    }

    private var parsed: Result<[QualityTarget], Error> { Result { try QualityTarget.parseList(text) } }
    private var targets: [QualityTarget] { (try? parsed.get()) ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: NX.Space.l) {
            HStack(spacing: NX.Space.m) {
                IconTile(symbol: "stopwatch", color: NX.accent, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Quality checks")).font(NX.Font.sectionTitle)
                    Text(L("Measures latency from this Mac to your router and the internet.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
            }
            VStack(alignment: .leading, spacing: NX.Space.s) {
                Text(L("Every 10 seconds (every 30 on a metered network, in Low Data Mode or Low Power Mode):")).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
                row(symbol: "wifi.router", title: L("Router"), text: L("One ICMP echo, about 90 bytes. Skipped when the default route goes through a tunnel."))
                row(symbol: "globe", title: L("Internet"), text: L("One TCP handshake with each target, closed at once with no content sent, about 340 bytes each."))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Targets")).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
                TextField(L("Addresses or host names, separated by commas"), text: $text)
                    .textFieldStyle(.roundedBorder)
                    .font(NX.Font.mono)
                Group {
                    switch parsed {
                    case .success(let t):
                        Text(t.map(\.display).joined(separator: "  ·  ") + (t.allSatisfy(\.isAddress) ? "" : "  —  " + L("Host names are looked up through your DNS servers before each handshake.")))
                    case .failure(let e):
                        Text(e.localizedDescription).foregroundStyle(NX.critical)
                    }
                }
                .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                Text(L("Port 443 unless you add one (host:port). Up to three; a round fails only when none answers. Your own server works too."))
                    .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
            HStack(spacing: NX.Space.xl) {
                MetricBlock(label: L("Estimated traffic"), value: NXFormat.dataAmount(QualitySent.hourlyBytes(targets: max(1, targets.count), interval: 10)),
                            unit: L("/ hour"), detail: L("Less on metered networks"), font: NX.Font.metricS)
                MetricBlock(label: L("Results"), value: L("On this Mac"), detail: L("One summary per minute, kept 7 days"), font: NX.Font.metricS)
            }
            Text(simulated ? L("Simulation mode: checks are fictional and nothing is sent.")
                           : L("Nothing else is sent or changed: no proxy settings or other apps' traffic are read, and no network settings are modified. Turn the checks off at any time in the toolbar or in Settings."))
                .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Start checks")) {
                    confirm(targets)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(targets.isEmpty)
            }
        }
        .padding(NX.Space.xl)
        .frame(width: 540)
    }

    private func row(symbol: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: NX.Space.m) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(NX.accent).frame(width: 18)
            Text(title).font(NX.Font.bodyMedium).frame(width: 64, alignment: .leading)
            Text(text).font(NX.Font.callout).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Compact forms

/// The verdict with its context: the dashboard card and the menu bar panel say the same thing.
struct NetworkGlanceSummary: View {
    var glance: NetworkGlance

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: NX.Space.s) {
                StatusDot(tone: glance.verdict.level.tone, size: 8)
                Text(glance.verdict.title).font(NX.Font.metricS).lineLimit(1)
                Spacer(minLength: 4)
                if let ms = glance.latency {
                    Text(NXFormat.milliseconds(ms)).font(NX.Font.bodyMedium).monospacedDigit().foregroundStyle(NX.textSecondary)
                }
            }
            Text(glance.overview.status == .connected
                 ? [glance.overview.title, glance.overview.detail].filter { !$0.isEmpty }.joined(separator: " · ")
                 : glance.overview.detail)
                .font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
        }
    }
}

/// The dashboard card's content: the verdict, the last 24 hours, and the latest problem, which
/// opens the page with it selected.
struct NetworkCardBody: View {
    var monitor: NetworkMonitor
    var now: Date
    var open: (String) -> Void

    var body: some View {
        let day = monitor.day
        VStack(alignment: .leading, spacing: NX.Space.s) {
            NetworkGlanceSummary(glance: monitor.glance(now: now))
            NetworkDayStrip(cells: monitor.dayCells(count: 48)).frame(height: 14).padding(.top, 4)
            HStack {
                Text(NetworkPeriodText.online(day.period))
                Spacer()
                Text(NetworkPeriodText.problems(day.period)).lineLimit(1)
            }
            .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
            if let latest = day.episodes.last(where: { $0.kind.isProblem }) {
                Divider().padding(.vertical, 2)
                Button { open(latest.id) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: latest.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(latest.tone.color).frame(width: 14)
                        Text(L("Latest: %@", latest.title)).font(NX.Font.callout).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(NXFormat.dayTime(latest.start, now: now)).font(NX.Font.caption).foregroundStyle(NX.textTertiary).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Show it on the Network page"))
            }
        }
    }
}
