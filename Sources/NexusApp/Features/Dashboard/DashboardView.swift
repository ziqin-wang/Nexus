import SwiftUI
import Charts
import NexusCore

struct DashboardView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    private var visibleCards: [DashboardCard] {
        container.settings.dashboardCards.filter { $0.visible && container.settings.isEnabled($0.card.module) }.map(\.card)
    }

    var body: some View {
        @Bindable var router = router
        Page {
            header
            DashboardGrid(spacing: NX.Space.l) {
                ForEach(visibleCards) { card in
                    cardView(card)
                        .layoutValue(key: DashboardSpan.self, value: card.span)
                }
            }
        }
        .navigationTitle(L("Dashboard"))
        .navigationSubtitle(Date.now.formatted(.nxDateTime.weekday(.wide).month(.wide).day()))
        .toolbar {
            ModeToolbarBadge()
            ToolbarItem(placement: .primaryAction) {
                Button { router.showCustomizeDashboard = true } label: { Label(L("Customize"), systemImage: "rectangle.3.group") }
                    .help(L("Choose and reorder dashboard cards"))
            }
        }
        .sheet(isPresented: $router.showCustomizeDashboard) { DashboardCustomizer() }
    }

    private var header: some View {
        let items = container.attentionItems()
        let critical = items.filter { $0.severity == .critical }.count
        let warnings = items.filter { $0.severity == .warning }.count
        let tone: Tone = critical > 0 ? .critical : (warnings > 0 ? .warning : .good)
        let headline: String = critical > 0
            ? LP("%@ critical issue needs attention", "%@ critical issues need attention", critical)
            : (warnings > 0 ? LP("%@ warning to review", "%@ warnings to review", warnings) : L("No active alerts"))
        return HStack(alignment: .center, spacing: NX.Space.m) {
            Image(systemName: tone.symbol).font(.system(size: 22, weight: .semibold)).foregroundStyle(tone.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(NX.Font.pageTitle)
                Text(container.mode == .simulation
                     ? L("Simulation · servers, checks and experiments only")
                     : L("Live mode · showing sources you configured"))
                    .font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func cardView(_ card: DashboardCard) -> some View {
        switch card {
        case .health: HealthCard()
        case .vitals: VitalsCard()
        case .attention: AttentionCard()
        case .fleet: FleetCard()
        case .gpu: GPUCapacityCard()
        case .network: NetworkHealthCard()
        case .research: ResearchCard()
        case .subscriptions: RenewalsCard()
        case .aiUsage: AIUsageCard()
        case .events: RecentEventsCard()
        }
    }
}

/// Header for a dashboard card with a jump link to its module.
struct DashCardHeader: View {
    var title: String
    var symbol: String
    var module: AppModule
    var simulated = false
    @Environment(Router.self) private var router

    var body: some View {
        CardHeader(title, symbol: symbol) {
            HStack(spacing: 6) {
                if simulated { SimulatedBadge(compact: true) }
                Button { router.open(module) } label: {
                    Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(NX.textTertiary)
                .help(L("Open %@", module.title))
                .accessibilityLabel(L("Open %@", module.title))
            }
        }
    }
}

// MARK: - Health

struct HealthCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let w = container.workspace
        let net = w.network.summary
        let gpu = w.servers.gpuSummary
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                DashCardHeader(title: L("System health"), symbol: "heart.text.square", module: .dashboard)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: NX.Space.s)], spacing: NX.Space.s) {
                    tile(L("This Mac"), value: container.local.latest?.cpu.value.map { NXFormat.percent($0.total) } ?? "—", detail: L("CPU · %@", memoryText),
                         tone: Tone.load(container.local.latest?.cpu.value?.total, warn: 0.85), module: .localMonitor)
                    tile(L("Servers"), value: "\(w.servers.onlineCount)/\(w.servers.monitored.count)", detail: w.servers.monitored.isEmpty ? L("Not monitored") : w.servers.offlineCount > 0 ? L("%@ offline", w.servers.offlineCount) : L("online"),
                         tone: w.servers.offlineCount > 0 ? .critical : (w.servers.monitored.isEmpty ? .neutral : .good), module: .servers)
                    tile(L("GPUs"), value: gpu.total > 0 ? "\(gpu.busy)/\(gpu.total)" : "—", detail: gpu.total > 0 ? L("busy · %@ idle", gpu.idle) : L("none reporting"),
                         tone: gpu.total == 0 ? .neutral : .good, module: .servers)
                    tile(L("Network"), value: "\(net.checksPassing)/\(net.totalChecks)", detail: net.totalChecks == net.checksPaused ? L("Paused") : net.issueCount > 0 ? LP("%@ issue", "%@ issues", net.issueCount) : L("checks passing"),
                         tone: w.network.isPaused || net.totalChecks == net.checksPaused ? .paused : (net.issueCount > 0 ? .warning : (net.totalChecks == 0 ? .neutral : .good)), module: .network)
                    tile(L("Experiments"), value: "\(w.research.running.count)", detail: L("running"), tone: .info, module: .research)
                    tile(L("Renewals"), value: "\(w.subscriptions.upcoming(days: 7).count)", detail: L("within 7 days"), tone: .neutral, module: .subscriptions)
                }
            }
        }
    }

    private var memoryText: String {
        guard let m = container.local.latest?.memory.value else { return L("Memory —") }
        return L("Memory %@", NXFormat.percent(m.usedFraction))
    }

    private func tile(_ title: String, value: String, detail: String, tone: Tone, module: AppModule) -> some View {
        Button { router.open(module) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: tone.symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(tone.color)
                    Text(title).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                }
                Text(value).font(NX.Font.metricM).contentTransition(.numericText())
                Text(detail).font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(NX.Space.m)
            .background(NX.track.opacity(0.6), in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title): \(value), \(detail)")
    }
}

// MARK: - Vitals

struct VitalsCard: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        let local = container.local
        let snap = local.latest
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                DashCardHeader(title: L("This Mac"), symbol: "laptopcomputer", module: .localMonitor)
                HStack(spacing: NX.Space.m) {
                    vital(L("CPU"), value: snap?.cpu.value.map { NXFormat.percent($0.total) }, fraction: snap?.cpu.value?.total,
                          detail: snap.map { L("%@ cores", $0.system.logicalCores) } ?? "", color: NX.series(0),
                          points: local.points(.cpu, within: 300), reason: snap?.cpu.unavailableReason)
                    vital(L("Memory"), value: snap?.memory.value.map { NXFormat.percent($0.usedFraction) }, fraction: snap?.memory.value?.usedFraction,
                          detail: snap?.memory.value.map { L("Pressure: %@", $0.pressure.title) } ?? "", color: NX.series(2),
                          points: local.points(.memory, within: 300), reason: snap?.memory.unavailableReason)
                    vital(L("Disk"), value: snap?.disk.value.map { NXFormat.bytes($0.available, style: .file) }, fraction: snap?.disk.value?.usedFraction,
                          detail: snap?.disk.value.map { L("free of %@", NXFormat.bytes($0.total, style: .file)) } ?? "", color: NX.series(6),
                          points: [], reason: snap?.disk.unavailableReason)
                    vital(L("Battery"), value: snap?.battery.value.map { NXFormat.percent($0.level) }, fraction: snap?.battery.value?.level,
                          detail: snap?.battery.value?.state.title ?? "", color: batteryColor(snap?.battery.value),
                          points: local.points(.battery, within: 300), reason: snap?.battery.unavailableReason)
                }
            }
        }
    }

    private func batteryColor(_ b: BatterySample?) -> Color {
        guard let b else { return NX.good }
        if b.state == .discharging && b.level < 0.2 { return NX.critical }
        return NX.good
    }

    private func vital(_ title: String, value: String?, fraction: Double?, detail: String, color: Color, points: [MetricPoint], reason: UnavailableReason?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                Spacer()
            }
            if let value {
                Text(value).font(NX.Font.metricL).contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.7)
            } else if let reason {
                UnavailableValue(reason: reason).frame(height: 31)
            } else {
                Text("—").font(NX.Font.metricL).foregroundStyle(NX.textTertiary)
            }
            MeterBar(fraction: fraction, color: color, height: 4)
            Text(detail).font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
            Sparkline(points: points, color: color, domain: 0...100, height: 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Attention

struct AttentionCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let items = container.attentionItems()
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.s) {
                DashCardHeader(title: L("Needs attention"), symbol: "exclamationmark.bubble", module: .notifications)
                if items.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill").font(.system(size: 20)).foregroundStyle(NX.good)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Nothing needs attention")).font(NX.Font.bodyMedium)
                            Text(L("Only enabled sources with recent data contribute to health.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                        }
                    }
                    .padding(.vertical, NX.Space.m)
                } else {
                    VStack(spacing: 2) {
                        ForEach(items.prefix(6)) { item in
                            Button { router.open(item.module) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: Tone(item.severity).symbol).foregroundStyle(Tone(item.severity).color).font(.system(size: 12, weight: .semibold)).frame(width: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title).font(NX.Font.bodyMedium).lineLimit(1)
                                        Text(item.detail).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Text(item.module.title).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .hoverHighlight()
                        }
                        if items.count > 6 {
                            Text(L("+%@ more", items.count - 6)).font(NX.Font.caption).foregroundStyle(NX.textTertiary).padding(.leading, 34)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Fleet

struct FleetCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let store = container.workspace.servers
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.s) {
                DashCardHeader(title: L("Server fleet"), symbol: "server.rack", module: .servers, simulated: store.isSimulated)
                if store.servers.isEmpty {
                    EmptyStateView(symbol: "server.rack", title: L("No servers"), message: L("Add a Linux server to monitor CPU, memory and GPUs.")) {
                        Button(L("Add Server")) { router.open(.servers); router.newItemRequest += 1 }
                    }
                } else {
                    VStack(spacing: 2) {
                        ForEach(store.servers) { s in
                            FleetRow(server: s, runtime: store.runtime[s.id] ?? ServerRuntime())
                                .contentShape(Rectangle())
                                .onTapGesture { router.openServer(s.id) }
                                .hoverHighlight()
                        }
                    }
                }
            }
        }
    }
}

struct FleetRow: View {
    var server: ServerConfig
    var runtime: ServerRuntime

    var body: some View {
        let snap = runtime.latest
        let online = runtime.state.isOnline
        HStack(spacing: NX.Space.m) {
            ServerStateBadge(state: runtime.state, compact: true)
                .frame(width: 80, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(server.name).font(NX.Font.bodyMedium)
                Text(snap.map { L("%@ cores · %@", $0.cpuCores ?? 0, NXFormat.bytes($0.memoryTotal)) } ?? server.host)
                    .font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
            }
            .frame(width: 150, alignment: .leading)
            miniMeter(L("CPU"), online ? snap?.cpuUsage : nil, NX.series(0))
            miniMeter(L("MEM"), online ? snap?.memoryFraction : nil, NX.series(2))
            HStack(spacing: 2) {
                if let gpus = snap?.gpus, online, !gpus.isEmpty {
                    ForEach(gpus) { g in
                        GPUCell(utilization: g.utilization, memory: g.memoryFraction).frame(width: 10, height: 18)
                    }
                } else {
                    Text(online ? L("No GPU") : "—").font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                }
            }
            .frame(minWidth: 90, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .opacity(online || runtime.state == .connecting ? 1 : 0.75)
    }

    private func miniMeter(_ label: String, _ v: Double?, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(NX.Font.micro).foregroundStyle(NX.textTertiary)
                Spacer()
                Text(v.map { NXFormat.percent($0) } ?? "—").font(NX.Font.captionMedium).monospacedDigit()
            }
            MeterBar(fraction: v, color: c, height: 4)
        }
        .frame(width: 92)
    }
}

/// One GPU as a small column: fill height = utilisation, sequential blue by magnitude.
struct GPUCell: View {
    var utilization: Double?
    var memory: Double?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 2).fill(NX.track)
                if let u = utilization {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Self.color(u / 100))
                        .frame(height: max(2, geo.size.height * min(1, u / 100)))
                }
            }
        }
        .help(L("Utilisation %@ · VRAM %@", utilization.map { "\(Int($0))%" } ?? "—", memory.map { NXFormat.percent($0) } ?? "—"))
    }

    /// Single-hue sequential ramp (light → dark blue) for magnitude.
    static func color(_ f: Double) -> Color {
        let steps: [UInt32] = [0x9DC8F7, 0x6AABF1, 0x338CED, 0x2370CD, 0x1757AC]
        let i = min(steps.count - 1, max(0, Int((f * Double(steps.count)).rounded(.down))))
        return Color(hex: steps[i])
    }
}

struct ServerStateBadge: View {
    var state: ServerConnectionState
    var compact = false

    var tone: Tone {
        switch state {
        case .online: .good
        case .connecting: .info
        case .retrying: .warning
        case .offline: .critical
        case .notMonitored: .paused
        }
    }

    var body: some View {
        StatusPill(tone: tone, text: state.title, compact: compact)
    }
}

// MARK: - GPU capacity

struct GPUCapacityCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let store = container.workspace.servers
        let summary = store.gpuSummary
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                DashCardHeader(title: L("GPU capacity"), symbol: "square.grid.3x3.fill", module: .servers, simulated: store.isSimulated)
                HStack(spacing: NX.Space.xl) {
                    MetricBlock(label: L("GPUs reporting"), value: "\(summary.total)")
                    MetricBlock(label: L("Busy"), value: "\(summary.busy)")
                    MetricBlock(label: L("Idle"), value: "\(summary.idle)")
                    MetricBlock(label: L("Avg utilisation"), value: summary.averageUtilization.map { "\(Int($0))" } ?? "—", unit: "%")
                    MetricBlock(label: L("VRAM in use"), value: summary.memoryTotalMiB > 0 ? NXFormat.percent(summary.memoryUsedMiB / summary.memoryTotalMiB) : "—")
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(store.servers.filter { !(store.runtime[$0.id]?.latest?.gpus.isEmpty ?? true) }) { s in
                        let rt = store.runtime[s.id] ?? ServerRuntime()
                        HStack(spacing: NX.Space.m) {
                            Text(s.name).font(NX.Font.callout).frame(width: 110, alignment: .leading).lineLimit(1)
                            HStack(spacing: 3) {
                                ForEach(rt.latest?.gpus ?? []) { g in
                                    GPUCell(utilization: rt.state.isOnline ? g.utilization : nil, memory: g.memoryFraction)
                                        .frame(width: 22, height: 26)
                                }
                            }
                            if !rt.state.isOnline { StatusPill(tone: .critical, text: L("stale"), compact: true) }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { router.openServer(s.id) }
                    }
                    HStack(spacing: 6) {
                        Text(L("Utilisation")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                        ForEach([0.1, 0.3, 0.5, 0.7, 0.9], id: \.self) { f in
                            RoundedRectangle(cornerRadius: 2).fill(GPUCell.color(f)).frame(width: 14, height: 6)
                        }
                        Text("0 → 100%").font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                    }
                }
            }
        }
    }
}

// MARK: - Network

struct NetworkHealthCard: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        let net = container.workspace.network
        let s = net.summary
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                DashCardHeader(title: L("Network health"), symbol: "point.3.filled.connected.trianglepath.dotted", module: .network, simulated: net.isSimulated)
                if net.isPaused {
                    StatusPill(tone: .paused, text: L("Checks paused"))
                }
                VStack(alignment: .leading, spacing: 6) {
                    row(L("Nodes online"), "\(s.nodesOnline)", .good)
                    row(L("Nodes unreachable"), "\(s.nodesUnreachable)", s.nodesUnreachable > 0 ? .critical : .neutral)
                    row(L("Status unknown"), "\(s.nodesUnknown)", .neutral)
                    Divider().padding(.vertical, 2)
                    row(L("Checks passing"), "\(s.checksPassing)/\(s.totalChecks)", s.checksDown > 0 ? .warning : .good)
                    row(L("Paths verified"), "\(s.edgesVerified)/\(s.edgesVerified + s.edgesUnverified)", .info)
                    row(L("End-to-end failing"), "\(s.endToEndFailing)", s.endToEndFailing > 0 ? .critical : .neutral)
                }
                if net.isSimulated {
                    Text(L("Scenario: %@", net.scenario.title)).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                }
            }
        }
    }

    private func row(_ label: String, _ value: String, _ tone: Tone) -> some View {
        HStack(spacing: 6) {
            Image(systemName: tone.symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(tone.color).frame(width: 12)
            Text(label).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            Spacer()
            Text(value).font(NX.Font.bodyMedium).monospacedDigit()
        }
    }
}

// MARK: - Research

struct ResearchCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let store = container.workspace.research
        let running = store.running
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                DashCardHeader(title: L("Running experiments"), symbol: "flask", module: .research, simulated: store.simulated)
                if running.isEmpty {
                    Text(L("No experiments running.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                } else {
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        VStack(alignment: .leading, spacing: NX.Space.m) {
                            ForEach(running.prefix(4)) { t in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(t.name).font(NX.Font.bodyMedium).lineLimit(1)
                                    HStack {
                                        Text("\(container.workspace.servers.server(t.serverID)?.name ?? L("No server")) · \(NXFormat.duration(t.runtime(now: ctx.date)))")
                                            .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                                        Spacer()
                                        if let p = t.estimatedProgress(now: ctx.date) {
                                            Text("~\(NXFormat.percent(p))").font(NX.Font.captionMedium).monospacedDigit()
                                        }
                                    }
                                    MeterBar(fraction: t.estimatedProgress(now: ctx.date), color: NX.accent, height: 4)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { router.selectedTask = t.id; router.open(.research) }
                            }
                        }
                    }
                    Text(L("Progress is estimated from elapsed vs. expected time.")).font(.system(size: 10)).foregroundStyle(NX.textTertiary)
                }
            }
        }
    }
}

// MARK: - Renewals

struct RenewalsCard: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        let store = container.workspace.subscriptions
        let upcoming = store.upcoming(days: 30)
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                DashCardHeader(title: L("Upcoming renewals"), symbol: "creditcard", module: .subscriptions, simulated: false)
                if upcoming.isEmpty {
                    Text(L("Nothing renews in the next 30 days.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
                ForEach(upcoming.prefix(5)) { u in
                    HStack(spacing: 8) {
                        IconTile(symbol: u.subscription.symbol, color: NX.tint(u.subscription.tint), size: 24)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(u.subscription.name).font(NX.Font.callout).lineLimit(1)
                            Text(u.daysAway == 0 ? "Today" : (u.daysAway == 1 ? L("Tomorrow") : L("In %@ days", u.daysAway)))
                                .font(NX.Font.caption).foregroundStyle(u.daysAway <= 3 ? NX.warning : NX.textTertiary)
                        }
                        Spacer()
                        Text(NXFormat.currency(u.subscription.price, code: u.subscription.currency)).font(NX.Font.captionMedium).monospacedDigit()
                    }
                }
                let totals = store.totals()
                if !totals.isEmpty {
                    Divider()
                    HStack(spacing: NX.Space.m) {
                        ForEach(totals.prefix(3)) { t in
                            VStack(alignment: .leading, spacing: 0) {
                                Text(NXFormat.currency(t.monthly, code: t.currency)).font(NX.Font.metricS)
                                Text(L("per month")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - AI usage

struct AIUsageCard: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        let usage = container.usage
        if usage.enabled || !usage.snapshot.buckets.isEmpty {
            automatic(usage)
        } else {
            manual
        }
    }

    /// Local statistics: today's API-equivalent cost, 14 days by tool, live state.
    private func automatic(_ usage: LocalUsageStore) -> some View {
        let today = UsageDashboard(usage.snapshot, range: .today)
        let month = UsageDashboard(usage.snapshot, range: .days30)
        let from = month.slots.suffix(14).first ?? month.first
        let points = month.points(.cost).filter { $0.start >= from }
        let latest = usage.snapshot.coverage.values.compactMap(\.last).max()
        return Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                DashCardHeader(title: L("AI usage"), symbol: "sparkles", module: .aiUsage, simulated: false)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(NXFormat.usd(today.totals.cost)).font(NX.Font.metricL)
                    Text(L("API-equivalent cost today")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                    Spacer(minLength: 4)
                    if usage.watching, let latest {
                        TimelineView(.periodic(from: .now, by: 5)) { context in
                            HStack(spacing: 4) {
                                Circle().fill(NX.good).frame(width: 6, height: 6)
                                Text(NXFormat.relative(latest, now: context.date))
                            }
                            .font(NX.Font.caption).foregroundStyle(NX.good)
                        }
                    }
                }
                Text(L("New tokens %@ · %@ requests", today.totals.newTokens.map { NXFormat.compact(Double($0)) } ?? "—", NXFormat.integer(today.totals.requests))
                     + (NXFormat.change(today.costChange).map { " · " + L("vs yesterday %@", $0) } ?? ""))
                    .font(NX.Font.caption).foregroundStyle(NX.textSecondary).monospacedDigit()
                Chart(points) { p in
                    BarMark(x: .value("Day", p.start, unit: .day), y: .value("Cost", p.value))
                        .foregroundStyle(by: .value("Tool", p.source.rawValue))
                        .cornerRadius(2)
                }
                .chartForegroundStyleScale(domain: LocalSource.allCases.map(\.rawValue), range: LocalSource.allCases.map(\.color))
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartLegend(.hidden)
                .frame(height: 64)
                .accessibilityLabel(L("Cost per day, last 14 days"))
                HStack(spacing: 12) {
                    ForEach(LocalSource.allCases, id: \.self) { s in
                        HStack(spacing: 5) {
                            SourceSwatch(source: s)
                            Text(s.rawValue)
                            Text(NXFormat.usd(today.bySource[s]?.cost ?? 0)).fontWeight(.semibold)
                        }
                    }
                }
                .font(NX.Font.caption).monospacedDigit()
                Text(L("API list prices, not a bill or remaining quota.")).font(.system(size: 10)).foregroundStyle(NX.textTertiary)
            }
        }
    }

    /// Without local collection: manually entered records, as before.
    private var manual: some View {
        let store = container.workspace.ai
        let daily = AIUsageMath.daily(store.records, days: 14, now: Date())
        let tools = Array(Set(daily.map(\.tool))).sorted()
        return Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                DashCardHeader(title: L("AI usage"), symbol: "sparkles", module: .aiUsage, simulated: false)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    let today = daily.filter { Calendar.current.isDateInToday($0.day) }
                    Text(today.isEmpty ? "—" : NXFormat.compact(Double(today.map(\.tokens).reduce(0,+)))).font(NX.Font.metricL)
                    Text(L("tokens today")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
                if daily.isEmpty {
                    Text(L("No usage recorded.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                } else {
                    Chart(daily) { d in
                        BarMark(x: .value("Day", d.day, unit: .day), y: .value("Tokens", d.tokens))
                            .foregroundStyle(by: .value("Tool", d.tool))
                            .cornerRadius(2)
                    }
                    .chartForegroundStyleScale(domain: tools, range: tools.indices.map { NX.series($0) })
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .chartLegend(.hidden)
                    .frame(height: 64)
                    FlowLayout(spacing: 8) {
                        ForEach(Array(tools.enumerated()), id: \.element) { i, t in LegendSwatch(color: NX.series(i), label: t).fixedSize() }
                    }
                }
                Text(L("Local and entered figures; not provider quota.")).font(.system(size: 10)).foregroundStyle(NX.textTertiary)
            }
        }
    }
}

// MARK: - Events

struct RecentEventsCard: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        let events = container.workspace.events.events.prefix(6)
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.s) {
                DashCardHeader(title: L("Recent events"), symbol: "clock.arrow.circlepath", module: .notifications)
                if events.isEmpty {
                    Text(L("No events yet. Alerts and state changes will appear here.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
                ForEach(Array(events)) { e in
                    EventRow(event: e, compact: true)
                }
            }
        }
    }
}

struct EventRow: View {
    var event: NexusEvent
    var compact = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            IconTile(symbol: event.category.symbol, color: Tone(event.severity).color, size: compact ? 22 : 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(event.displayTitle).font(compact ? NX.Font.callout : NX.Font.bodyMedium).fontWeight(event.isRead ? .regular : .semibold).lineLimit(1)
                    if event.simulated && !compact { SimulatedBadge(compact: true) }
                }
                Text(event.displayMessage).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(compact ? 1 : 2)
            }
            Spacer(minLength: 4)
            Text(NXFormat.relative(event.date)).font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize()
        }
        .padding(.vertical, compact ? 2 : 4)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Customizer

struct DashboardCustomizer: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Customize Dashboard")).font(NX.Font.sectionTitle)
                Text(L("Show, hide and drag to reorder cards.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            }
            .padding(20)
            List {
                ForEach(container.settings.dashboardCards) { config in
                    HStack {
                        Image(systemName: "line.3.horizontal").foregroundStyle(NX.textTertiary)
                        Toggle(isOn: Binding(get: { config.visible }, set: { v in
                            container.settingsStore.update { s in
                                if let i = s.dashboardCards.firstIndex(where: { $0.card == config.card }) { s.dashboardCards[i].visible = v }
                            }
                        })) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(config.card.title)
                                Text(config.card.span == 2 ? L("Wide card") : L("Compact card")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .onMove { from, to in
                    container.settingsStore.update { $0.dashboardCards.move(fromOffsets: from, toOffset: to) }
                }
            }
            .frame(height: 380)
            HStack {
                Button(L("Restore Defaults")) { container.settingsStore.update { $0.dashboardCards = AppSettings.defaultDashboard } }
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 420)
    }
}
