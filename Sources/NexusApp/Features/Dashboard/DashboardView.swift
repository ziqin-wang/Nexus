import SwiftUI
import Charts
import NexusCore

/// The state of everything at a glance: one strip of readings, what needs a decision, then each module in
/// a few lines. No figure stands in two places.
struct DashboardView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var width: CGFloat = 1_040

    /// Two columns, but narrow ones: rows take a second line instead of cutting names off.
    private var narrow: Bool { width < 928 && TwoColumns.columns(for: width) == 2 }

    /// The cards the user has switched on, in their order. Cards about the same things are drawn as one,
    /// where the first of them stands.
    private var parts: [DashboardCard] {
        var parts = [DashboardCard]()
        for card in shown {
            switch card {
            case .vitals where parts.contains(.health), .health where parts.contains(.vitals), .gpu where parts.contains(.fleet), .fleet where parts.contains(.gpu): continue
            case .attention where container.attentionItems().isEmpty: continue
            default: parts.append(card)
            }
        }
        return parts
    }

    private var shown: [DashboardCard] {
        container.settings.dashboardCards.filter { $0.visible && container.settings.isEnabled($0.card.module) }.map(\.card)
    }

    var body: some View {
        @Bindable var router = router
        Page(maxWidth: 1120, spacing: NX.Space.l) {
            header
            TwoColumns {
                ForEach(parts) { card in
                    part(card).layoutValue(key: FullWidth.self, value: [.health, .vitals, .attention].contains(card))
                }
            }
            .offeredWidth($width)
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
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func part(_ card: DashboardCard) -> some View {
        switch card {
        case .health, .vitals: ReadingStrip(shown: shown)
        case .attention: AttentionSection()
        case .fleet, .gpu: FleetSection(shown: shown, narrow: narrow)
        case .network: NetworkSection()
        case .research: ResearchSection(narrow: narrow)
        case .subscriptions: RenewalsSection()
        case .aiUsage: AIUsageSection()
        case .events: RecentEventsSection()
        }
    }
}

/// A part of the dashboard that lies directly on the page. Its title opens the module it is about.
struct DashSection<Content: View>: View {
    var title: String
    var module: AppModule
    var detail: String?
    @ViewBuilder var content: Content
    @Environment(Router.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: NX.Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: NX.Space.s) {
                Button { router.open(module) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: module.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(NX.module(module)).accessibilityHidden(true)
                        Text(title).font(NX.Font.sectionTitle)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(NX.textTertiary)
                    }
                    .padding(.horizontal, 7).frame(height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).hoverHighlight(radius: NX.Radius.small).padding(.horizontal, -7)
                .help(L("Open %@", module.title)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let detail { Text(detail).font(NX.Font.callout).foregroundStyle(NX.textTertiary).monospacedDigit().lineLimit(1) }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Readings

/// This Mac, the servers, their GPUs and the network, one figure each. A click opens the module.
struct ReadingStrip: View {
    /// The cards that are switched on. What one of them already says is left out here.
    let shown: [DashboardCard]
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    private struct Cell: Identifiable {
        let id: String, module: AppModule, value: String
        var fraction: Double?, color: Color = NX.data, detail: String?, tone: Tone?, help = ""
    }

    var body: some View {
        Card {
            CardColumns(minimum: 96, spacing: NX.Space.xl, lineSpacing: 18, fillsLastRow: false) {
                ForEach(cells) { c in
                    Button { router.open(c.module) } label: {
                        Reading(label: c.id, value: c.value, fraction: c.fraction, color: c.color, detail: c.detail ?? " ", tone: c.tone, keepsBarSpace: true)
                            .padding(8).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).hoverHighlight(radius: NX.Radius.small).padding(-8)
                    .help([c.help, L("Open %@", c.module.title)].filter { !$0.isEmpty }.joined(separator: "\n"))
                }
            }
        }
    }

    private var cells: [Cell] { (shown.contains(.vitals) ? mac : []) + (shown.contains(.health) ? rest : []) }

    private var mac: [Cell] {
        let snap = container.local.latest
        let cpu = snap?.cpu.value?.total, memory = snap?.memory.value, disk = snap?.disk.value
        func cell(_ title: String, _ fraction: Double?, _ detail: String?, _ color: Color, _ reason: UnavailableReason?) -> Cell {
            Cell(id: title, module: .localMonitor, value: fraction.map { NXFormat.percent($0) } ?? "—", fraction: fraction ?? 0, color: color, detail: detail ?? reason?.title, help: reason?.explanation ?? "")
        }
        var cells = [
            cell(L("CPU of This Mac"), cpu, snap.map { L("%@ cores", $0.system.logicalCores) }, Tone.load(cpu, NX.cpu, warn: 0.85), snap?.cpu.unavailableReason),
            cell(L("Memory"), memory?.usedFraction, memory.map { L("Pressure: %@", $0.pressure.title) }, Tone.load(memory?.usedFraction, NX.memory, warn: 0.9), snap?.memory.unavailableReason),
            cell(L("Disk"), disk?.usedFraction, disk.map { L("%@ free", NXFormat.bytes($0.available, style: .file)) }, Tone.load(disk?.usedFraction, NX.disk, warn: 0.85), snap?.disk.unavailableReason),
        ]
        // A Mac without a battery has nothing to say about it.
        if let b = snap?.battery.value { cells.append(cell(L("Battery"), b.level, b.state.title, b.state == .discharging && b.level < 0.2 ? NX.critical : NX.battery, nil)) }
        return cells
    }

    private var rest: [Cell] {
        let w = container.workspace, s = container.settings, servers = w.servers, gpu = servers.gpuSummary
        var cells = [Cell]()
        if !shown.contains(.vitals), let snap = container.local.latest {
            let cpu = snap.cpu.value?.total
            cells.append(
                Cell(
                    id: L("CPU of This Mac"), module: .localMonitor, value: cpu.map { NXFormat.percent($0) } ?? "—", fraction: cpu ?? 0, color: Tone.load(cpu, NX.cpu, warn: 0.85),
                    detail: snap.memory.value.map { L("Memory %@", NXFormat.percent($0.usedFraction)) }))
        }
        if s.isEnabled(.servers), !servers.servers.isEmpty {
            let online = servers.onlineCount, all = servers.monitored.count, offline = servers.offlineCount
            cells.append(
                Cell(
                    id: L("Servers"), module: .servers, value: all > 0 ? "\(online)/\(all)" : "—", fraction: all > 0 ? Double(online) / Double(all) : 0,
                    detail: all == 0 ? L("Not monitored") : offline > 0 ? L("%@ offline", offline) : L("online"), tone: offline > 0 ? .critical : nil))
            if servers.servers.contains(where: { !(servers.runtime[$0.id]?.latest?.gpus.isEmpty ?? true) }) {
                cells.append(
                    Cell(
                        id: L("GPUs"), module: .servers, value: gpu.total > 0 ? "\(gpu.busy)/\(gpu.total)" : "—", fraction: gpu.total > 0 ? Double(gpu.busy) / Double(gpu.total) : 0, color: NX.gpu,
                        detail: gpu.total > 0 ? L("busy · %@ idle", gpu.idle) : L("none reporting")))
            }
        }
        if s.isEnabled(.network) {
            let net = w.network.glance(now: .now), tone = net.verdict.level.tone
            cells.append(
                Cell(
                    id: L("Network"), module: .network, value: net.latency.map { NXFormat.milliseconds($0) } ?? net.overview.link?.kind.title ?? "—", detail: net.verdict.title,
                    tone: [.warning, .critical].contains(tone) ? tone : nil))
        }
        // Where the page says more about these, a bare count is not worth a place.
        if s.isEnabled(.research), !shown.contains(.research) {
            cells.append(Cell(id: L("Experiments"), module: .research, value: "\(w.research.running.count)", detail: L("running")))
        }
        if s.isEnabled(.subscriptions), !shown.contains(.subscriptions) {
            cells.append(Cell(id: L("Renewals"), module: .subscriptions, value: "\(w.subscriptions.upcoming(days: 7).count)", detail: L("within 7 days")))
        }
        return cells
    }
}

// MARK: - Attention

/// Absent as long as nothing needs attention; the line under the date says so.
struct AttentionSection: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let items = container.attentionItems()
        VStack(alignment: .leading, spacing: 2) {
            SectionTitle(title: L("Needs attention"))
            ForEach(items.prefix(6)) { item in
                AttentionRow(symbol: Tone(item.severity).symbol, color: Tone(item.severity).color, subject: item.title, sentence: item.detail, open: { router.open(item.module) }) {
                    Text(item.module.title).font(NX.Font.callout).foregroundStyle(NX.textTertiary)
                }
            }
            if items.count > 6 {
                Button(L("+%@ more", items.count - 6)) { router.open(.notifications) }.buttonStyle(.quiet).padding(.leading, 31)
            }
        }
    }
}

// MARK: - Fleet

/// Every server in one line, its GPUs as small columns.
struct FleetSection: View {
    let shown: [DashboardCard]
    var narrow = false
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let store = container.workspace.servers
        DashSection(title: L("Server fleet"), module: .servers, detail: shown.contains(.gpu) ? gpus(store.gpuSummary) : nil) {
            if store.servers.isEmpty {
                VStack(alignment: .leading, spacing: NX.Space.s) {
                    Text(L("Add a Linux server to monitor CPU, memory and GPUs.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                    Button(L("Add Server")) { router.open(.servers); router.newItemRequest += 1 }.buttonStyle(.quiet(NX.accent)).padding(.horizontal, -7)
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(store.servers) { s in
                        Button { router.openServer(s.id) } label: { FleetRow(server: s, runtime: store.runtime[s.id] ?? ServerRuntime(), showsLoad: shown.contains(.fleet), narrow: narrow) }
                            .buttonStyle(.plain).hoverHighlight(radius: NX.Radius.small).padding(.horizontal, -8)
                    }
                }
                .padding(.vertical, -4)
            }
        }
    }

    /// All GPUs together. How many are busy stands in the strip above, if that is shown.
    private func gpus(_ g: ServerStore.GPUFleetSummary) -> String? {
        guard g.total > 0 else { return nil }
        return [
            shown.contains(.health) ? nil : L("GPUs %@/%@ busy", g.busy, g.total),
            g.averageUtilization.map { L("Utilisation %@", NXFormat.percent($0 / 100)) },
            g.memoryTotalMiB > 0 ? L("VRAM %@", NXFormat.percent(g.memoryUsedMiB / g.memoryTotalMiB)) : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }
}

struct FleetRow: View {
    var server: ServerConfig
    var runtime: ServerRuntime
    /// CPU and memory. Without them there is room for larger columns.
    var showsLoad = true
    /// The figures go below the name.
    var narrow = false

    var body: some View {
        let online = runtime.state.isOnline
        HStack(alignment: narrow ? .firstTextBaseline : .center, spacing: narrow ? 10 : NX.Space.l) {
            StatusDot(tone: ServerStateBadge(state: runtime.state).tone).help(runtime.state.title)
            if narrow {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: NX.Space.m) { name; Spacer(minLength: 0); about.layoutPriority(1) }
                    HStack(spacing: NX.Space.l) { load }
                }
            } else {
                VStack(alignment: .leading, spacing: 1) { name; about }.frame(maxWidth: .infinity, alignment: .leading)
                load
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 8).frame(height: narrow ? 62 : 46)
        .contentShape(Rectangle())
        .opacity(online || runtime.state == .connecting ? 1 : 0.75)
        .accessibilityElement(children: .combine)
    }

    private var name: some View { Text(server.name).font(NX.Font.body).help(server.name) }

    /// What the machine has, or why nothing is known of it.
    private var about: some View {
        let online = runtime.state.isOnline
        return Text(!online ? runtime.state.title : runtime.latest.map { L("%@ cores · %@", $0.cpuCores ?? 0, NXFormat.bytes($0.memoryTotal)) } ?? server.host)
            .font(NX.Font.caption).foregroundStyle(online ? NX.textTertiary : NX.textSecondary)
    }

    @ViewBuilder private var load: some View {
        let snap = runtime.latest, online = runtime.state.isOnline
        if showsLoad {
            meter(L("CPU"), online ? snap?.cpuUsage : nil, NX.cpu)
            meter(L("Memory"), online ? snap?.memoryFraction : nil, NX.memory)
        }
        HStack(spacing: showsLoad ? 2 : 3) {
            if let gpus = snap?.gpus, online, !gpus.isEmpty {
                ForEach(gpus) { g in
                    GPUCell(utilization: g.utilization, memory: g.memoryFraction, radius: showsLoad ? 2 : 3).frame(width: showsLoad ? 8 : 16, height: showsLoad ? 20 : 24)
                }
            } else {
                Text(online ? L("No GPU") : "—").font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
        }
        .frame(width: showsLoad ? 78 : 150, alignment: .leading)
    }

    private func meter(_ label: String, _ v: Double?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).foregroundStyle(NX.textTertiary)
                Spacer(minLength: 2)
                Text(v.map { NXFormat.percent($0) } ?? "—").monospacedDigit()
            }
            .font(NX.Font.caption)
            MeterBar(fraction: v, color: Tone.load(v, color, warn: 0.9), height: 4)
        }
        .frame(maxWidth: narrow ? .infinity : 72)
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
                Rectangle().fill(utilization == nil ? NX.track : NX.gpu.opacity(0.16))
                if let u = utilization {
                    Rectangle().fill(NX.gpu).frame(height: max(2, geo.size.height * min(1, u / 100)))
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

// MARK: - Network

struct NetworkSection: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        DashSection(title: L("Network"), module: .network) {
            NetworkCardBody(monitor: container.workspace.network, now: .now) { router.openNetwork(episode: $0) }
        }
    }
}

// MARK: - Research

struct ResearchSection: View {
    var narrow = false
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let store = container.workspace.research, agenda = store.agenda()
        let due = Array((agenda.today + agenda.soon).prefix(3))
        DashSection(title: L("Research"), module: .research) {
            if due.isEmpty && agenda.running.isEmpty {
                Text(L("Nothing due and nothing running.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            }
            if !due.isEmpty {
                VStack(spacing: 2) { ForEach(due) { TodoRow(todo: $0.todo, project: $0.project, showProject: true, narrow: narrow) } }.padding(.vertical, -4).padding(.trailing, -7)
            }
            if !agenda.running.isEmpty {
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    VStack(alignment: .leading, spacing: NX.Space.m) {
                        ForEach(agenda.running.prefix(due.isEmpty ? 4 : 2)) { t in
                            Button { router.openTask(t, in: store) } label: { running(t, now: ctx.date) }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func running(_ t: ResearchTask, now: Date) -> some View {
        let progress = t.estimatedProgress(now: now)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(t.name).font(NX.Font.callout).lineLimit(1)
                Spacer(minLength: 4)
                Text(NXFormat.duration(t.runtime(now: now), units: 1) + (progress.map { " · ~\(NXFormat.percent($0))" } ?? "")).font(NX.Font.caption).foregroundStyle(NX.textTertiary).monospacedDigit()
            }
            if progress != nil { MeterBar(fraction: progress, height: 4) }
        }
        .contentShape(Rectangle())
        .help(L("Progress is estimated from elapsed vs. expected time."))
    }
}

// MARK: - Renewals

struct RenewalsSection: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let store = container.workspace.subscriptions
        let upcoming = store.upcoming(days: 30), summary = store.summary(rates: container.settings.exchangeRates)
        DashSection(title: L("Subscriptions"), module: .subscriptions) {
            if summary.activeCount + summary.trialCount > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(NXFormat.currency(summary.monthly, code: summary.currency)).font(NX.Font.metricL).minimumScaleFactor(0.7)
                    Text(L("per month")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
                .lineLimit(1)
            }
            ChargeStrip(days: 14, now: container.now, ground: false) { router.openSubscription($0) }
            if upcoming.isEmpty {
                Text(L("Nothing renews in the next 30 days.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            }
            VStack(spacing: 0) {
                ForEach(upcoming.prefix(3)) { u in
                    Button { router.openSubscription(u.id) } label: {
                        HStack(spacing: 8) {
                            Monogram(name: u.subscription.name, color: u.subscription.color, size: 20)
                            Text(u.subscription.name).font(NX.Font.callout).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(NXFormat.due(u.date)).font(NX.Font.caption).foregroundStyle(u.daysAway <= 3 ? NX.accent : NX.textTertiary)
                            Text(NXFormat.currency(u.subscription.myPrice, code: u.subscription.currency)).font(NX.Font.callout).monospacedDigit().frame(minWidth: 64, alignment: .trailing)
                        }
                        .frame(height: 32).padding(.horizontal, 8).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).hoverHighlight(radius: NX.Radius.small).padding(.horizontal, -8)
                }
            }
            .padding(.vertical, -4)
        }
    }
}

// MARK: - AI usage

struct AIUsageSection: View {
    @Environment(AppContainer.self) private var container
    @State private var pointed: Date?

    var body: some View {
        if container.usage.hasStatistics { automatic(container.usage) } else { manual }
    }

    /// Local statistics: what today would have cost through the API, and the last 14 days by model.
    private func automatic(_ usage: LocalUsageStore) -> some View {
        let today = UsageDashboard(usage.snapshot, range: .today, now: container.now)
        let month = UsageDashboard(usage.snapshot, range: .days30, now: container.now)
        let from = month.slots.suffix(14).first ?? month.first
        let points = month.points(.cost).filter { $0.start >= from }, mixed = points.mixed
        let models = month.parts.filter { m in points.contains { $0.part == m.id && $0.value > 0 } }
        let latest = usage.snapshot.coverage.values.compactMap(\.last).max()
        let color: (UsagePart) -> Color = { usage.snapshot.color($0.model) }
        let day = pointed.flatMap { at in month.slots.last { $0 <= at } }
        return DashSection(title: L("AI usage"), module: .aiUsage, detail: latest.map { L("Latest event %@", NXFormat.relative($0, now: container.now)) }) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(NXFormat.cost(today.totals)).font(NX.Font.metricL)
                    Text(L("API-equivalent cost today")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
                .lineLimit(1)
                .help(L("API list prices, not a bill or remaining quota."))
                // Breaks between facts, never within one.
                FlowLayout(spacing: 4, lineSpacing: 2) {
                    let facts = facts(today)
                    ForEach(facts.indices, id: \.self) { i in Text(facts[i] + (i < facts.count - 1 ? " ·" : "")).fixedSize() }
                }
                .font(NX.Font.caption).foregroundStyle(NX.textTertiary).monospacedDigit()
                .accessibilityElement(children: .combine)
            }
            Chart(points) { p in
                BarMark(x: .value("Day", p.start, unit: .day), y: .value("Cost", p.value), width: .ratio(0.5))
                    .foregroundStyle(by: .value("Model", p.part))
                    .opacity((day == nil || day == p.start ? 1 : 0.4) * (p.estimated && mixed ? NX.estimated : 1))
                    .cornerRadius(3)
            }
            .chartForegroundStyleScale(domain: month.parts.isEmpty ? [""] : month.parts.map(\.id), range: month.parts.isEmpty ? [NX.others] : month.parts.map(color))
            .chartXAxis { dayNames }
            .chartYAxis(.hidden)
            .chartLegend(.hidden)
            .chartPointer($pointed, mark: day.map { slotMiddle($0, .day) }, gap: 20) { month.tip(at: day ?? month.now, .cost, width: 200, color: color) }
            .frame(height: 96)
            .accessibilityLabel(L("Cost per day, last 14 days"))
            // Whose colours these are, with today's cost where a model was used today.
            FlowLayout(spacing: 14) {
                ForEach(models) { m in
                    let cost = m.model.map(today.totals(of:)) ?? UsageTotals()
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(color(m)).frame(width: 8, height: 8)
                        Text(m.name).foregroundStyle(NX.textSecondary)
                        if cost.requests > 0 { Text(NXFormat.cost(cost)).fontWeight(.medium) }
                    }
                    .fixedSize()
                }
                if mixed { Text(L("Faded: estimated")).foregroundStyle(NX.textTertiary).fixedSize() }
            }
            .font(NX.Font.caption).monospacedDigit()
        }
    }

    /// Every fourth day, counted back from today, so that today always has its name.
    @AxisContentBuilder private var dayNames: some AxisContent {
        AxisMarks(values: [12, 8, 4, 0].compactMap { Calendar.current.date(byAdding: .hour, value: 12 - $0 * 24, to: Calendar.current.startOfDay(for: .now)) }) { v in
            AxisValueLabel(anchor: .top) {
                if let d = v.as(Date.self) { Text(Calendar.current.isDateInToday(d) ? L("Today") : NXFormat.day(d)).font(.system(size: 10)).foregroundStyle(NX.textTertiary).fixedSize() }
            }
        }
    }

    /// What else there is to say about today.
    private func facts(_ today: UsageDashboard) -> [String] {
        [
            L("New tokens %@ · %@ requests", NXFormat.tokens(today.totals.newTokens, atLeast: today.totals.atLeast.new), NXFormat.integer(today.totals.requests)),
            NXFormat.estimate(today.totals).map { L("plus %@ estimated", $0) },
            today.costChangeText.map { L("vs yesterday %@", $0) },
        ].compactMap { $0 }
    }

    /// Without local collection: the records the user entered.
    private var manual: some View {
        let store = container.workspace.ai
        let daily = AIUsageMath.daily(store.records, days: 14, now: container.now)
        let tools = Array(Set(daily.map(\.tool))).sorted()
        let colors = Dictionary(uniqueKeysWithValues: tools.enumerated().map { ($1, NX.series($0)) })
        let today = daily.filter { Calendar.current.isDateInToday($0.day) }
        let shown = pointed.map { at in daily.filter { Calendar.current.isDate($0.day, inSameDayAs: at) } } ?? []
        let midnight = Calendar.current.startOfDay(for: container.now)
        let ends = [-13, 1].map { Calendar.current.date(byAdding: .day, value: $0, to: midnight) ?? midnight }
        return DashSection(title: L("AI usage"), module: .aiUsage) {
            if daily.isEmpty {
                Text(L("No usage recorded.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(today.isEmpty ? "—" : NXFormat.compact(Double(today.map(\.tokens).reduce(0, +)))).font(NX.Font.metricL)
                    Text(L("tokens today")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
                .help(L("Local and entered figures; not provider quota."))
                Chart(daily) { d in
                    BarMark(x: .value("Day", d.day, unit: .day), y: .value("Tokens", d.tokens), width: .ratio(0.5))
                        .foregroundStyle(by: .value("Tool", d.tool))
                        .opacity(shown.isEmpty || d.day == shown[0].day ? 1 : 0.4)
                        .cornerRadius(3)
                }
                .chartForegroundStyleScale(domain: tools, range: tools.map { colors[$0] ?? NX.data })
                .chartXScale(domain: ends[0]...ends[1])
                .chartXAxis { dayNames }
                .chartYAxis(.hidden)
                .chartLegend(.hidden)
                .chartPointer($pointed, mark: shown.first.map { slotMiddle($0.day, .day) }, gap: 20) {
                    ChartTip(title: shown.first.map { NXFormat.longDay($0.day) } ?? "", rows: shown.map { ($0.tool, NXFormat.compact(Double($0.tokens)), colors[$0.tool]) }, width: 150)
                }
                .frame(height: 96)
                FlowLayout(spacing: 14) { ForEach(tools, id: \.self) { LegendSwatch(color: colors[$0] ?? NX.data, label: $0).fixedSize() } }
            }
        }
    }
}

// MARK: - Events

struct RecentEventsSection: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        let events = container.workspace.events.events.prefix(5)
        DashSection(title: L("Recent events"), module: .notifications) {
            if events.isEmpty {
                Text(L("No events yet. Alerts and state changes will appear here.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            }
            VStack(spacing: 0) { ForEach(Array(events)) { row($0) } }.padding(.vertical, -4)
        }
    }

    private func row(_ e: NexusEvent) -> some View {
        HStack(spacing: 10) {
            Image(systemName: e.category.symbol).font(.system(size: 11)).foregroundStyle(e.severity == .info ? NX.textTertiary : Tone(e.severity).color).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(e.displayTitle).font(NX.Font.callout).fontWeight(e.isRead ? .regular : .medium)
                Text(e.displayMessage).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
            Spacer(minLength: 4)
            Text(NXFormat.relative(e.date)).font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize()
        }
        .lineLimit(1)
        .frame(height: 40)
        .help(e.displayTitle + "\n" + e.displayMessage)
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
                            Text(config.card.title)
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
