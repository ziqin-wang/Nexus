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
        return VStack(alignment: .leading, spacing: 3) {
            Text(container.now.formatted(.nxDateTime.weekday(.wide).month(.wide).day())).font(NX.Font.pageTitle)
            HStack(spacing: 6) {
                StatusDot(tone: tone)
                Text(headline).font(NX.Font.body).foregroundStyle(NX.textSecondary)
            }
        }
        .padding(.bottom, NX.Space.xs)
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
                if simulated { SimulatedBadge() }
                Button { router.open(module) } label: {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.quiet)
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
        let net = w.network.glance(now: .now)
        let gpu = w.servers.gpuSummary
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                DashCardHeader(title: L("System health"), symbol: "heart.text.square", module: .dashboard)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 136), spacing: NX.Space.l, alignment: .leading)], alignment: .leading, spacing: NX.Space.m) {
                    let cpu = container.local.latest?.cpu.value?.total ?? 0
                    tile(L("This Mac"), value: container.local.latest?.cpu.value.map { NXFormat.percent($0.total) } ?? "—", detail: L("CPU · %@", memoryText),
                         tone: cpu >= 0.95 ? .critical : cpu >= 0.85 ? .warning : nil, module: .localMonitor)
                    tile(L("Servers"), value: "\(w.servers.onlineCount)/\(w.servers.monitored.count)", detail: w.servers.monitored.isEmpty ? L("Not monitored") : w.servers.offlineCount > 0 ? L("%@ offline", w.servers.offlineCount) : L("online"),
                         tone: w.servers.offlineCount > 0 ? .critical : nil, module: .servers)
                    tile(L("GPUs"), value: gpu.total > 0 ? "\(gpu.busy)/\(gpu.total)" : "—", detail: gpu.total > 0 ? L("busy · %@ idle", gpu.idle) : L("none reporting"),
                         tone: nil, module: .servers)
                    tile(L("Network"), value: net.latency.map { NXFormat.milliseconds($0) } ?? net.overview.link?.kind.title ?? "—", detail: net.verdict.title,
                         tone: [.warning, .critical].contains(net.verdict.level.tone) ? net.verdict.level.tone : nil, module: .network)
                    tile(L("Experiments"), value: "\(w.research.running.count)", detail: L("running"), tone: nil, module: .research)
                    tile(L("Renewals"), value: "\(w.subscriptions.upcoming(days: 7).count)", detail: L("within 7 days"), tone: nil, module: .subscriptions)
                }
            }
        }
    }

    private var memoryText: String {
        guard let m = container.local.latest?.memory.value else { return L("Memory —") }
        return L("Memory %@", NXFormat.percent(m.usedFraction))
    }

    /// Colour appears only when something is wrong.
    private func tile(_ title: String, value: String, detail: String, tone: Tone?, module: AppModule) -> some View {
        Button { router.open(module) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                HStack(spacing: 5) {
                    Text(value).font(NX.Font.metricM).contentTransition(.numericText())
                    if let tone { Image(systemName: tone.symbol).font(.system(size: 11)).foregroundStyle(tone.color) }
                }
                Text(detail).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(radius: NX.Radius.small)
        .padding(-6)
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
                HStack(alignment: .top, spacing: NX.Space.s) {
                    vital(L("CPU"), fraction: snap?.cpu.value?.total, detail: snap.map { L("%@ cores", $0.system.logicalCores) },
                          color: Tone.load(snap?.cpu.value?.total, warn: 0.85), reason: snap?.cpu.unavailableReason)
                    vital(L("Memory"), fraction: snap?.memory.value?.usedFraction, detail: snap?.memory.value.map { L("Pressure: %@", $0.pressure.title) },
                          color: Tone.load(snap?.memory.value?.usedFraction, warn: 0.9), reason: snap?.memory.unavailableReason)
                    vital(L("Disk"), fraction: snap?.disk.value?.usedFraction, detail: snap?.disk.value.map { L("%@ free", NXFormat.bytes($0.available, style: .file)) },
                          color: Tone.load(snap?.disk.value?.usedFraction, warn: 0.85), reason: snap?.disk.unavailableReason)
                    vital(L("Battery"), fraction: snap?.battery.value?.level, detail: snap?.battery.value?.state.title,
                          color: batteryColor(snap?.battery.value), reason: snap?.battery.unavailableReason)
                }
            }
        }
    }

    private func batteryColor(_ b: BatterySample?) -> Color {
        guard let b, b.state == .discharging, b.level < 0.2 else { return NX.data }
        return NX.critical
    }

    /// How full each resource is, as a ring: readable at a glance and without an axis to explain.
    private func vital(_ title: String, fraction: Double?, detail: String?, color: Color, reason: UnavailableReason?) -> some View {
        VStack(spacing: NX.Space.s) {
            RingGauge(fraction: fraction, color: color, lineWidth: 7) {
                Text(fraction.map { NXFormat.percent($0) } ?? "—").font(NX.Font.metricS).contentTransition(.numericText())
                    .foregroundStyle(fraction == nil ? NX.textTertiary : NX.textPrimary)
            }
            .frame(width: 68, height: 68)
            .padding(.bottom, 2)
            VStack(spacing: 1) {
                Text(title).font(NX.Font.captionMedium)
                Text(detail ?? reason?.title ?? " ").font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
            .lineLimit(1).minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity)
        .help(reason?.explanation ?? "")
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
                        Image(systemName: "checkmark.circle").font(.system(size: 18, weight: .light)).foregroundStyle(NX.goodText)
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
            StatusDot(tone: ServerStateBadge(state: runtime.state).tone).help(runtime.state.title)
            VStack(alignment: .leading, spacing: 1) {
                Text(server.name).font(NX.Font.body)
                Text(!online ? runtime.state.title : snap.map { L("%@ cores · %@", $0.cpuCores ?? 0, NXFormat.bytes($0.memoryTotal)) } ?? server.host)
                    .font(NX.Font.caption).foregroundStyle(online ? NX.textTertiary : NX.textSecondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            miniMeter(L("CPU"), online ? snap?.cpuUsage : nil, Tone.load(snap?.cpuUsage, warn: 0.9))
            miniMeter(L("MEM"), online ? snap?.memoryFraction : nil, Tone.load(snap?.memoryFraction, warn: 0.9))
            HStack(spacing: 2) {
                if let gpus = snap?.gpus, online, !gpus.isEmpty {
                    ForEach(gpus) { g in
                        GPUCell(utilization: g.utilization, memory: g.memoryFraction).frame(width: 8, height: 18)
                    }
                } else {
                    Text(online ? L("No GPU") : "—").font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                }
            }
            .frame(width: 84, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .opacity(online || runtime.state == .connecting ? 1 : 0.75)
        .accessibilityElement(children: .combine)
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
        .frame(width: 72)
    }
}

/// One GPU as a small column whose height is its utilisation.
struct GPUCell: View {
    var utilization: Double?
    var memory: Double?
    var radius: CGFloat = 2

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Rectangle().fill(utilization == nil ? NX.track : NX.data.opacity(0.16))
                if let u = utilization {
                    Rectangle().fill(NX.data).frame(height: max(2, geo.size.height * min(1, u / 100)))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
        .help(L("Utilisation %@ · VRAM %@", utilization.map { NXFormat.percent($0 / 100) } ?? "—", memory.map { NXFormat.percent($0) } ?? "—"))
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
                    MetricBlock(label: L("Avg utilisation"), value: summary.averageUtilization.map { "\(Int($0.rounded()))" } ?? "—", unit: "%")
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
                                    GPUCell(utilization: rt.state.isOnline ? g.utilization : nil, memory: g.memoryFraction, radius: 4)
                                        .frame(width: 22, height: 26)
                                }
                            }
                            if !rt.state.isOnline { StatusPill(tone: .critical, text: L("stale"), compact: true) }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { router.openServer(s.id) }
                    }
                    Text(L("The height of each column is that GPU's utilisation.")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                }
            }
        }
    }
}

// MARK: - Network

struct NetworkHealthCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let monitor = container.workspace.network
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.s) {
                DashCardHeader(title: L("Network"), symbol: "network", module: .network, simulated: monitor.isSimulated)
                NetworkCardBody(monitor: monitor, now: .now) { router.openNetwork(episode: $0) }
            }
        }
    }
}

// MARK: - Research

struct ResearchCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let store = container.workspace.research, agenda = store.agenda()
        let due = Array((agenda.today + agenda.soon).prefix(3))
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                DashCardHeader(title: L("Research"), symbol: "flask", module: .research, simulated: store.simulated)
                if due.isEmpty && agenda.running.isEmpty {
                    Text(L("Nothing due and nothing running.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
                if !due.isEmpty {
                    VStack(spacing: 2) { ForEach(due) { TodoRow(todo: $0.todo, project: $0.project, showProject: true) } }.padding(.vertical, -2)
                }
                if !agenda.running.isEmpty {
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        VStack(alignment: .leading, spacing: NX.Space.s) {
                            ForEach(agenda.running.prefix(due.isEmpty ? 4 : 2)) { t in
                                Button { router.openTask(t, in: store) } label: { running(t, now: ctx.date) }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private func running(_ t: ResearchTask, now: Date) -> some View {
        let progress = t.estimatedProgress(now: now)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(t.name).font(NX.Font.callout).lineLimit(1)
                Spacer(minLength: 4)
                Text(NXFormat.duration(t.runtime(now: now), units: 1) + (progress.map { " · ~\(NXFormat.percent($0))" } ?? "")).font(NX.Font.caption).foregroundStyle(NX.textTertiary).monospacedDigit()
            }
            if progress != nil { MeterBar(fraction: progress, height: 3) }
        }
        .contentShape(Rectangle())
        .help(L("Progress is estimated from elapsed vs. expected time."))
    }
}

// MARK: - Renewals

struct RenewalsCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let store = container.workspace.subscriptions
        let upcoming = store.upcoming(days: 30), summary = store.summary(rates: container.settings.exchangeRates)
        Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                DashCardHeader(title: L("Subscriptions"), symbol: "creditcard", module: .subscriptions, simulated: false)
                if summary.activeCount + summary.trialCount > 0 {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(NXFormat.currency(summary.monthly, code: summary.currency)).font(NX.Font.metricL).lineLimit(1).minimumScaleFactor(0.7)
                        Text(L("per month")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                    }
                }
                ChargeStrip(days: 14, now: container.now) { router.openSubscription($0) }.padding(.horizontal, -NX.Space.s)
                if upcoming.isEmpty {
                    Text(L("Nothing renews in the next 30 days.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
                VStack(spacing: 2) {
                    ForEach(upcoming.prefix(3)) { u in
                        Button { router.openSubscription(u.id) } label: {
                            HStack(spacing: 8) {
                                Monogram(name: u.subscription.name, color: u.subscription.color, size: 20)
                                Text(u.subscription.name).font(NX.Font.callout).lineLimit(1)
                                Spacer(minLength: 4)
                                Text(NXFormat.due(u.date)).font(NX.Font.caption).foregroundStyle(u.daysAway <= 3 ? NX.accent : NX.textTertiary)
                                Text(NXFormat.currency(u.subscription.myPrice, code: u.subscription.currency)).font(NX.Font.callout).monospacedDigit().frame(minWidth: 58, alignment: .trailing)
                            }
                            .frame(minHeight: 28).padding(.horizontal, 6).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).hoverHighlight(radius: NX.Radius.small).padding(.horizontal, -6)
                    }
                }
            }
        }
    }
}

// MARK: - AI usage

struct AIUsageCard: View {
    @Environment(AppContainer.self) private var container
    @State private var pointed: Date?

    var body: some View {
        let usage = container.usage
        if usage.hasStatistics {
            automatic(usage)
        } else {
            manual
        }
    }

    /// Local statistics: today's API-equivalent cost, 14 days by tool, live state.
    private func automatic(_ usage: LocalUsageStore) -> some View {
        let today = UsageDashboard(usage.snapshot, range: .today, now: container.now)
        let month = UsageDashboard(usage.snapshot, range: .days30, now: container.now)
        let from = month.slots.suffix(14).first ?? month.first
        let points = month.points(.cost).filter { $0.start >= from }
        let latest = usage.snapshot.coverage.values.compactMap(\.last).max()
        return Card(fillHeight: true) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                DashCardHeader(title: L("AI usage"), symbol: "sparkles", module: .aiUsage, simulated: false)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(NXFormat.cost(today.totals)).font(NX.Font.metricL)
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
                Text(caption(today, month: month)).font(NX.Font.caption).foregroundStyle(NX.textSecondary).monospacedDigit().lineLimit(1)
                Chart(points) { p in
                    BarMark(x: .value("Day", p.start, unit: .day), y: .value("Cost", p.value), width: .ratio(0.55))
                        .foregroundStyle(by: .value("Tool", p.source.rawValue))
                        .opacity((pointed == nil || pointed == p.start ? 1 : 0.4) * (p.estimated ? 0.45 : 1))
                        .cornerRadius(3)
                }
                .chartForegroundStyleScale(domain: month.sources.map(\.rawValue), range: month.sources.map(\.color))
                .chartXAxis {
                    AxisMarks(values: [12, 8, 4, 0].compactMap { Calendar.current.date(byAdding: .hour, value: 12 - $0 * 24, to: Calendar.current.startOfDay(for: .now)) }) { v in
                        AxisValueLabel(anchor: .top) {
                            if let d = v.as(Date.self) { Text(Calendar.current.isDateInToday(d) ? L("Today") : NXFormat.day(d)).font(.system(size: 10)).foregroundStyle(NX.textTertiary) }
                        }
                    }
                }
                .chartYAxis(.hidden)
                .chartLegend(.hidden)
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                            guard case .active(let p) = phase, let frame = proxy.plotFrame,
                                  let date = proxy.value(atX: p.x - geo[frame].minX, as: Date.self) else { pointed = nil; return }
                            let day = Calendar.current.startOfDay(for: date)
                            pointed = points.contains { $0.start == day } ? day : nil
                        }
                    }
                }
                .frame(height: 84)
                .accessibilityLabel(L("Cost per day, last 14 days"))
                FlowLayout(spacing: 12) {
                    ForEach(month.sources, id: \.self) { s in
                        HStack(spacing: 5) {
                            SourceSwatch(source: s)
                            Text(s.rawValue)
                            Text(NXFormat.cost(today.bySource[s] ?? UsageTotals())).fontWeight(.semibold)
                        }
                        .fixedSize()
                    }
                }
                .font(NX.Font.caption).monospacedDigit()
                Text(L("API list prices, not a bill or remaining quota.")).font(.system(size: 10)).foregroundStyle(NX.textTertiary)
            }
        }
    }

    /// Today in one line, or the day under the pointer.
    private func caption(_ today: UsageDashboard, month: UsageDashboard) -> String {
        if let pointed {
            let parts = month.sources.map { ($0, month.totals(at: pointed, $0)) }.filter { $0.1.spent > 0 }
            let estimate = parts.map(\.1.estimatedCost).reduce(0, +)
            return ([NXFormat.longDay(pointed), NXFormat.usd(parts.map(\.1.cost).reduce(0, +))] + (estimate > 0 ? [L("plus %@ estimated", "≈ " + NXFormat.usd(estimate))] : [])
                    + (parts.count > 1 ? parts.map { "\($0.0.rawValue) \(NXFormat.cost($0.1))" } : [])).joined(separator: " · ")
        }
        return L("New tokens %@ · %@ requests", NXFormat.tokens(today.totals.newTokens, atLeast: today.totals.atLeast.new), NXFormat.integer(today.totals.requests))
            + (NXFormat.estimate(today.totals).map { " · " + L("plus %@ estimated", $0) } ?? "")
            + (today.costChangeText.map { " · " + L("vs yesterday %@", $0) } ?? "")
    }

    /// Without local collection: manually entered records, as before.
    private var manual: some View {
        let store = container.workspace.ai
        let daily = AIUsageMath.daily(store.records, days: 14, now: container.now)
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
            Image(systemName: event.category.symbol).font(.system(size: compact ? 11 : 13)).foregroundStyle(event.severity == .info ? NX.textSecondary : Tone(event.severity).color).frame(width: 18, height: compact ? 16 : 20)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(event.displayTitle).font(compact ? NX.Font.callout : NX.Font.bodyMedium).fontWeight(event.isRead ? .regular : .semibold).lineLimit(1)
                    if event.simulated && !compact { SimulatedBadge() }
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
