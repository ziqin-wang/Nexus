import SwiftUI
import AppKit
import NexusCore

/// Compact status-item label. Renders as a template image so it adapts to the menu bar.
struct MenuBarLabel: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        let items = container.settings.menuBarItems
        let snap = container.local.latest
        let w = container.workspace
        HStack(spacing: 4) {
            Image(systemName: hasIssue ? "circle.hexagongrid.circle.fill" : "circle.hexagongrid")
            ForEach(items) { item in
                switch item {
                case .cpu: Text(snap?.cpu.value.map { "CPU \(Int(($0.total * 100).rounded()))%" } ?? "CPU –")
                case .memory: Text(snap?.memory.value.map { L("MEM %@%", Int(($0.usedFraction * 100).rounded())) } ?? L("MEM –"))
                case .battery: Text(snap?.battery.value.map { "\(Int(($0.level * 100).rounded()))%\($0.state == .charging ? "⚡︎" : "")" } ?? "")
                case .gpu: Text(w.servers.gpuSummary.averageUtilization.map { "GPU \(Int($0.rounded()))%" } ?? "GPU –")
                case .servers: Text("\(w.servers.onlineCount)/\(w.servers.monitored.count)")
                case .networkIssues: Text("NET \(w.network.glance(now: .now).menuBarText)")
                case .tasks: Text(L("RUN %@", w.research.running.count))
                case .renewals: Text(L("DUE %@", w.subscriptions.upcoming(days: 7).count))
                case .aiCost: if let d = aiToday { Text(NXFormat.cost(d.totals)) }
                case .aiTokens: if let d = aiToday { Text(NXFormat.tokens(d.totals.newTokens, atLeast: d.totals.atLeast.new)) }
                }
            }
        }
        .monospacedDigit()
    }

    /// Today's AI usage, while the module is on and there is any to show.
    private var aiToday: UsageDashboard? {
        guard container.settings.isEnabled(.aiUsage), container.usage.hasStatistics else { return nil }
        return UsageDashboard(container.usage.snapshot, range: .today, now: container.now)
    }

    private var hasIssue: Bool {
        let w = container.workspace
        return w.servers.offlineCount > 0 || (w.network.isRunning && w.network.glance(now: .now).verdict.level == .problem)
    }
}

/// Everything at a glance: this Mac, the devices, what needs attention, then today. Every title and row
/// opens its module.
struct MenuBarPanel: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let w = container.workspace
        let alerts = w.events.unread(minimum: .warning), due = w.research.agenda().today
        let running = w.research.running, upcoming = w.subscriptions.upcoming(days: 7)
        VStack(alignment: .leading, spacing: 16) {
            header
            gauges
            devices
            if !alerts.isEmpty {
                PanelSection(title: L("Unread alerts"), count: alerts.count, open: { open(.notifications) }) {
                    ForEach(alerts.prefix(3)) { e in
                        HStack(spacing: 6) {
                            Image(systemName: Tone(e.severity).symbol).font(.system(size: 11)).foregroundStyle(Tone(e.severity).color).frame(width: 18)
                            Text(e.displayTitle).font(NX.Font.callout).help(e.displayTitle)
                            Spacer(minLength: 4)
                            Text(NXFormat.relative(e.date)).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                        }
                    }
                }
            }
            if container.settings.isEnabled(.aiUsage) && container.usage.hasStatistics { AIUsageMenuSection { open(.aiUsage) } }
            if !due.isEmpty {
                PanelSection(title: L("To Do Today"), count: due.count, open: { open(.research) }) {
                    ForEach(due.prefix(3)) { item in
                        HStack(spacing: 6) {
                            CheckCircle(isOn: !item.todo.isOpen, label: item.todo.title) { w.research.toggleTodo(item.todo.id, in: item.project.id) }.frame(width: 18)
                            Text(item.todo.title).font(NX.Font.callout).help(item.todo.title)
                            Spacer(minLength: 4)
                            Text(item.project.name).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                        }
                    }
                }
            }
            if !running.isEmpty {
                PanelSection(title: L("Running experiments"), count: running.count, open: { open(.research) }) {
                    ForEach(running.prefix(3)) { t in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 4) {
                                Text(t.name).font(NX.Font.callout).help(t.name)
                                Spacer(minLength: 4)
                                Text(NXFormat.duration(t.runtime(now: .now))).font(NX.Font.caption).foregroundStyle(NX.textTertiary).monospacedDigit()
                            }
                            MeterBar(fraction: t.estimatedProgress(now: .now), height: 3)
                        }
                    }
                }
            }
            if !upcoming.isEmpty {
                PanelSection(title: L("Renewing this week"), count: upcoming.count, open: { open(.subscriptions) }) {
                    ForEach(upcoming.prefix(3)) { u in
                        HStack(spacing: 6) {
                            Monogram(name: u.subscription.name, color: u.subscription.color, size: 18)
                            Text(u.subscription.name).font(NX.Font.callout)
                            Spacer(minLength: 4)
                            Text(NXFormat.due(u.date)).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                            Text(NXFormat.currency(u.subscription.myPrice, code: u.subscription.currency)).font(NX.Font.callout).monospacedDigit().frame(minWidth: 68, alignment: .trailing)
                        }
                    }
                }
            }
            footer
        }
        .lineLimit(1)
        .padding(14)
        .frame(width: 340)
        .onAppear { ActivityMonitor.shared.monitor?.setMenuPanelOpen(true) }
        .onDisappear { ActivityMonitor.shared.monitor?.setMenuPanelOpen(false) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            BrandMark(size: 22)
            Text("NEXUS").font(.system(size: 12, weight: .bold)).tracking(1.4)
            Text(container.mode == .simulation ? L("Simulation mode") : L("Live mode")).font(NX.Font.caption)
                .foregroundStyle(container.mode == .simulation ? NX.simulated : NX.textTertiary)
            Spacer()
            Button(L("Open NEXUS")) { open(nil) }.buttonStyle(.quiet(NX.accent)).padding(.trailing, -7)
        }
    }

    // MARK: Now

    private var gauges: some View {
        let snap = container.local.latest
        return HStack(spacing: 8) {
            gauge(L("CPU"), snap?.cpu.value?.total, Tone.load(snap?.cpu.value?.total, warn: 0.85), detail: snap.map { L("%@ cores", $0.system.logicalCores) })
            gauge(L("Memory"), snap?.memory.value?.usedFraction, Tone.load(snap?.memory.value?.usedFraction, warn: 0.9), detail: snap?.memory.value?.pressure.title)
            gauge(L("Disk"), snap?.disk.value?.usedFraction, Tone.load(snap?.disk.value?.usedFraction, warn: 0.85), detail: snap?.disk.value.map { L("%@ free", NXFormat.bytes($0.available, style: .file)) })
            gauge(L("Battery"), snap?.battery.value?.level, NX.data, detail: snap?.battery.value?.state.title)
        }
    }

    private func gauge(_ title: String, _ value: Double?, _ color: Color, detail: String?) -> some View {
        Button { open(.localMonitor) } label: {
            VStack(spacing: 4) {
                RingGauge(fraction: value, color: color, lineWidth: 4) {
                    Text(value.map { "\(Int(($0 * 100).rounded()))" } ?? "–").font(.system(size: 13, weight: .medium)).monospacedDigit()
                }
                .frame(width: 48, height: 48)
                Text(title).font(NX.Font.captionMedium).padding(.top, 2)
                Text(detail ?? " ").font(NX.Font.micro).foregroundStyle(NX.textTertiary)
            }
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value.map { NXFormat.percent($0) } ?? "—")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open(.localMonitor) }
    }

    private var devices: some View {
        let w = container.workspace, gpu = w.servers.gpuSummary, offline = w.servers.offlineCount
        return VStack(spacing: 0) {
            row(L("Servers"), "\(w.servers.onlineCount)/\(w.servers.monitored.count)", detail: offline > 0 ? L("%@ offline", offline) : L("online"),
                tone: offline > 0 ? .critical : nil, module: .servers)
            row(L("GPUs"), gpu.total > 0 ? "\(gpu.busy)/\(gpu.total)" : "—",
                detail: gpu.total > 0 ? L("busy · %@ idle · avg %@%", gpu.idle, Int((gpu.averageUtilization ?? 0).rounded())) : L("none reporting"), tone: nil, module: .servers)
            if container.settings.isEnabled(.network) {
                let net = w.network.glance(now: .now), level = net.verdict.level.tone
                row(L("Network"), net.latency.map { NXFormat.milliseconds($0) } ?? "", detail: net.verdict.title, tone: [.warning, .critical].contains(level) ? level : nil, module: .network)
            }
        }
    }

    /// Name, figure and what it means, each in its own column.
    private func row(_ title: String, _ value: String, detail: String, tone: Tone?, module: AppModule) -> some View {
        Button { open(module) } label: {
            HStack(spacing: 6) {
                Text(title).font(NX.Font.callout).foregroundStyle(NX.textSecondary).frame(width: 56, alignment: .leading)
                Text(value).font(NX.Font.bodyMedium).monospacedDigit().frame(minWidth: 50, alignment: .leading)
                if let tone { Image(systemName: tone.symbol).font(.system(size: 10)).foregroundStyle(tone.color) }
                Text(detail).font(NX.Font.callout).foregroundStyle(tone == nil ? NX.textTertiary : NX.textPrimary).monospacedDigit()
                Spacer(minLength: 0)
            }
            .frame(height: 24).padding(.horizontal, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(radius: NX.Radius.small)
        .padding(.horizontal, -6)
    }

    // MARK: Actions

    private var footer: some View {
        HStack(spacing: 0) {
            ForEach([AppModule.dashboard, .localMonitor, .servers, .network, .research, .notifications], id: \.self) { m in
                Button { open(m) } label: { Image(systemName: m.symbol) }.help(m.title).accessibilityLabel(m.title)
            }
            Spacer()
            Menu {
                ForEach(AppLanguage.allCases) { lang in
                    Button(lang.nativeName) { LanguageSwitcher.apply(lang, container: container) }
                }
            } label: { Image(systemName: "globe") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(NX.textSecondary).fixedSize().padding(.horizontal, 6).help(L("Language")).accessibilityLabel(L("Language"))
            Button { open(.settings) } label: { Image(systemName: "gearshape") }.help(L("Settings")).accessibilityLabel(L("Settings"))
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help(L("Quit NEXUS")).accessibilityLabel(L("Quit NEXUS"))
        }
        .buttonStyle(.quiet)
        .padding(.horizontal, -7)
    }

    private func open(_ module: AppModule?) {
        if let module { router.open(module) }
        openWindow(id: AppScene.main)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// A part of the panel: a quiet title that opens the module, and a few rows. How many there are in all is
/// said only when some are left out.
private struct PanelSection<Accessory: View, Content: View>: View {
    var title: String
    var count = 0
    var open: () -> Void
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Button(action: open) {
                    HStack(spacing: 4) {
                        Text(count > 3 ? "\(title)  \(count)" : title).font(NX.Font.captionMedium).monospacedDigit()
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).opacity(hovering ? 1 : 0)
                    }
                    .foregroundStyle(hovering ? NX.textPrimary : NX.textTertiary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).onHover { hovering = $0 }
                Spacer(minLength: 4)
                accessory
            }
            content
        }
    }
}

extension PanelSection where Accessory == EmptyView {
    init(title: String, count: Int = 0, open: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(title: title, count: count, open: open, accessory: { EmptyView() }, content: content)
    }
}

/// Today's AI usage in the menu bar panel: cost first, then the tools, their limits and the latest calls.
struct AIUsageMenuSection: View {
    @Environment(AppContainer.self) private var container
    var open: () -> Void

    var body: some View {
        let usage = container.usage
        let d = UsageDashboard(usage.snapshot, range: .today, now: container.now)
        let new = NXFormat.tokens(d.totals.newTokens, atLeast: d.totals.atLeast.new)
        PanelSection(title: L("AI usage today"), open: open) {
            if usage.watching {
                HStack(spacing: 4) {
                    Circle().fill(NX.good).frame(width: 5, height: 5)
                    Text(L("Live event")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                }
            }
            if usage.enabled {
                Button { usage.refresh() } label: { Image(systemName: "arrow.clockwise").font(.system(size: 10)).foregroundStyle(NX.textSecondary).contentShape(Rectangle()) }
                    .buttonStyle(.plain).disabled(usage.busy).help(L("Catch up now")).accessibilityLabel(L("Catch up now"))
            }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    headline(d, L("New %@ · %@ requests", new, NXFormat.integer(d.totals.requests)))
                    headline(d, L("New %@", new))
                }
                // The cost of the only tool in use is the one above.
                let used = d.sources.filter { (d.bySource[$0]?.requests ?? 0) > 0 }
                if used.count > 1 { tools(d, used) }
                limits(usage.snapshot)
                latest(usage.snapshot)
            }
        }
    }

    /// Cost first. The number of requests gives way when the line would not fit.
    private func headline(_ d: UsageDashboard, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(NXFormat.cost(d.totals)).font(NX.Font.metricM)
                .help([NXFormat.estimate(d.totals).map { L("plus %@ estimated", $0) }, L("Estimate, not a bill")].compactMap { $0 }.joined(separator: "\n"))
            Text(detail).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            Spacer(minLength: 0)
            if let change = d.costChangeText {
                Text(L("vs yesterday %@", change)).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
        }
        .lineLimit(1)
    }

    private func tools(_ d: UsageDashboard, _ used: [LocalSource]) -> some View {
        let total = d.totals.spent.doubleValue
        return bars {
            ForEach(used, id: \.self) { s in
                let t = d.bySource[s] ?? UsageTotals()
                GridRow {
                    name(s, s.rawValue)
                    MeterBar(fraction: total > 0 ? t.spent.doubleValue / total : 0, color: s.color)
                    Text(NXFormat.cost(t)).fontWeight(.medium).gridColumnAlignment(.trailing).fixedSize()
                }
            }
        }
    }

    /// What is left of the official limits, as long as the last statement still describes the present.
    @ViewBuilder private func limits(_ snapshot: UsageSnapshot) -> some View {
        let now = Date.now
        let known = snapshot.limits(now: now).filter { !$0.isStale(now) && $0.leftText(now) != nil }
        if !known.isEmpty {
            bars {
                ForEach(known.prefix(3)) { q in
                    let left = q.left(now).map { $0 / 100 }
                    GridRow {
                        name(q.source, q.title)
                        if let left { MeterBar(fraction: left, color: Tone.load(1 - left)) } else { Color.clear.frame(height: 1) }
                        Text(q.resets.map { L("Starts again %@", NXFormat.relative($0, now: now)) } ?? "").foregroundStyle(NX.textTertiary).gridColumnAlignment(.trailing).fixedSize()
                        Text(q.leftText(now) ?? "").fontWeight(.medium).gridColumnAlignment(.trailing).fixedSize()
                    }
                }
            }
        }
    }

    private func bars(@ViewBuilder rows: () -> some View) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6, content: rows)
            .font(NX.Font.caption).monospacedDigit().lineLimit(1)
    }

    private func name(_ source: LocalSource, _ text: String) -> some View {
        HStack(spacing: 6) {
            SourceSwatch(source: source)
            Text(text).foregroundStyle(NX.textSecondary)
        }
        .frame(width: 96, alignment: .leading)
    }

    private func latest(_ snapshot: UsageSnapshot) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: 5) {
                ForEach(snapshot.recent.prefix(3)) { r in
                    HStack(spacing: 6) {
                        SourceSwatch(source: r.source)
                        Text(modelName(r.model)).font(NX.Font.monoSmall)
                        Text(NXFormat.relative(r.time, now: context.date)).foregroundStyle(NX.textTertiary)
                        Spacer(minLength: 4)
                        Text(r.uncertain ? L("Not counted") : costText(NXFormat.usd(r.cost), estimated: r.estimated)).foregroundStyle(NX.textSecondary)
                    }
                }
            }
            .font(NX.Font.caption).monospacedDigit().lineLimit(1)
        }
    }
}
