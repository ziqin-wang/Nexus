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

struct MenuBarPanel: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let snap = container.local.latest
        let w = container.workspace
        let gpu = w.servers.gpuSummary
        let net = w.network.glance(now: .now)
        VStack(alignment: .leading, spacing: 12) {
            header
            HStack(spacing: 8) {
                gauge(L("CPU"), snap?.cpu.value?.total, Tone.load(snap?.cpu.value?.total, warn: 0.85), detail: snap.map { L("%@ cores", $0.system.logicalCores) })
                gauge(L("Memory"), snap?.memory.value?.usedFraction, Tone.load(snap?.memory.value?.usedFraction, warn: 0.9), detail: snap?.memory.value?.pressure.title)
                gauge(L("Disk"), snap?.disk.value?.usedFraction, Tone.load(snap?.disk.value?.usedFraction, warn: 0.85), detail: snap?.disk.value.map { L("%@ free", NXFormat.bytes($0.available, style: .file)) })
                gauge(L("Battery"), snap?.battery.value?.level, NX.data, detail: snap?.battery.value?.state.title)
            }
            Divider()
            row(symbol: "server.rack", title: L("Servers"), value: "\(w.servers.onlineCount)/\(w.servers.monitored.count)",
                detail: w.servers.offlineCount > 0 ? L("%@ offline", w.servers.offlineCount) : L("online"),
                tone: w.servers.offlineCount > 0 ? .critical : nil, module: .servers)
            row(symbol: "square.grid.3x3.fill", title: L("GPUs"), value: gpu.total > 0 ? "\(gpu.busy)/\(gpu.total)" : "—",
                detail: gpu.total > 0 ? L("busy · %@ idle · avg %@%", gpu.idle, Int((gpu.averageUtilization ?? 0).rounded())) : L("none reporting"),
                tone: nil, module: .servers)
            if container.settings.isEnabled(.network) {
                row(symbol: net.overview.symbol, title: L("Network"), value: net.latency.map { NXFormat.milliseconds($0) } ?? "",
                    detail: net.verdict.title, tone: [.warning, .critical].contains(net.verdict.level.tone) ? net.verdict.level.tone : nil, module: .network)
            }
            if container.settings.isEnabled(.aiUsage) && container.usage.hasStatistics {
                Divider()
                AIUsageMenuSection { open(.aiUsage) }
            }
            let due = w.research.agenda().today
            if !due.isEmpty {
                Divider()
                Text(L("To Do Today")).font(NX.Font.captionMedium).foregroundStyle(NX.textTertiary)
                ForEach(due.prefix(3)) { item in
                    HStack(spacing: 6) {
                        CheckCircle(isOn: !item.todo.isOpen, label: item.todo.title) { w.research.toggleTodo(item.todo.id, in: item.project.id) }
                        Text(item.todo.title).font(NX.Font.callout).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(item.project.name).font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
                    }
                }
            }
            if !w.research.running.isEmpty {
                Divider()
                Text(L("Running experiments")).font(NX.Font.captionMedium).foregroundStyle(NX.textTertiary)
                ForEach(w.research.running.prefix(3)) { t in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(t.name).font(NX.Font.callout).lineLimit(1)
                            Spacer()
                            Text(NXFormat.duration(t.runtime(now: .now))).font(NX.Font.caption).foregroundStyle(NX.textTertiary).monospacedDigit()
                        }
                        MeterBar(fraction: t.estimatedProgress(now: .now), height: 3)
                    }
                }
            }
            let upcoming = w.subscriptions.upcoming(days: 7)
            if !upcoming.isEmpty {
                Divider()
                Text(L("Renewing this week")).font(NX.Font.captionMedium).foregroundStyle(NX.textTertiary)
                ForEach(upcoming.prefix(3)) { u in
                    HStack(spacing: 8) {
                        Monogram(name: u.subscription.name, color: u.subscription.color, size: 18)
                        Text(u.subscription.name).font(NX.Font.callout).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(NXFormat.due(u.date)).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                        Text(NXFormat.currency(u.subscription.myPrice, code: u.subscription.currency)).font(NX.Font.callout).monospacedDigit()
                    }
                }
            }
            let alerts = w.events.unread(minimum: .warning).prefix(3)
            if !alerts.isEmpty {
                Divider()
                Text(L("Unread alerts")).font(NX.Font.captionMedium).foregroundStyle(NX.textTertiary)
                ForEach(Array(alerts)) { e in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: Tone(e.severity).symbol).foregroundStyle(Tone(e.severity).color).font(.system(size: 11))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(e.displayTitle).font(NX.Font.callout).lineLimit(1)
                            Text(NXFormat.relative(e.date)).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                        }
                    }
                }
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 340)
        .onAppear { ActivityMonitor.shared.monitor?.setMenuPanelOpen(true) }
        .onDisappear { ActivityMonitor.shared.monitor?.setMenuPanelOpen(false) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            BrandMark(size: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text("NEXUS").font(.system(size: 12, weight: .bold)).tracking(1.4)
                Text(container.mode == .simulation ? L("Simulation mode") : L("Live mode")).font(.system(size: 10))
                    .foregroundStyle(container.mode == .simulation ? NX.simulated : NX.good)
            }
            Spacer()
            Button(L("Open NEXUS")) { open(nil) }.controlSize(.small)
        }
    }

    private func gauge(_ title: String, _ value: Double?, _ color: Color, detail: String?) -> some View {
        VStack(spacing: 4) {
            RingGauge(fraction: value, color: color, lineWidth: 4) {
                Text(value.map { "\(Int(($0 * 100).rounded()))" } ?? "–").font(.system(size: 13, weight: .medium)).monospacedDigit()
            }
            .frame(width: 48, height: 48)
            Text(title).font(NX.Font.captionMedium)
            Text(detail ?? " ").font(.system(size: 9.5)).foregroundStyle(NX.textTertiary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) \(value.map { NXFormat.percent($0) } ?? "—")")
    }

    private func row(symbol: String, title: String, value: String, detail: String, tone: Tone?, module: AppModule) -> some View {
        Button { open(module) } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(NX.textSecondary)
                Text(title).font(NX.Font.callout)
                Spacer()
                if let tone { Image(systemName: tone.symbol).font(.system(size: 10)).foregroundStyle(tone.color) }
                Text(value).font(NX.Font.bodyMedium).monospacedDigit()
                Text(detail).font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        HStack(spacing: 2) {
            ForEach([AppModule.dashboard, .localMonitor, .servers, .network, .research, .notifications], id: \.self) { m in
                Button { open(m) } label: { Image(systemName: m.symbol).frame(width: 26, height: 22) }
                    .buttonStyle(.borderless).help(m.title).accessibilityLabel(m.title)
            }
            Spacer()
            Menu {
                ForEach(AppLanguage.allCases) { lang in
                    Button(lang.nativeName) { LanguageSwitcher.apply(lang, container: container) }
                }
            } label: { Image(systemName: "globe") }
            .menuStyle(.borderlessButton).fixedSize().help(L("Language"))
            Button { open(.settings) } label: { Image(systemName: "gearshape").frame(width: 26, height: 22) }.buttonStyle(.borderless).help(L("Settings")).accessibilityLabel(L("Settings"))
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power").frame(width: 26, height: 22) }.buttonStyle(.borderless).help(L("Quit NEXUS")).accessibilityLabel(L("Quit NEXUS"))
        }
        .foregroundStyle(NX.textSecondary)
    }

    private func open(_ module: AppModule?) {
        if let module { router.open(module) }
        openWindow(id: AppScene.main)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Today's AI usage in the menu bar panel: cost first, per tool, the latest calls and quick actions.
struct AIUsageMenuSection: View {
    @Environment(AppContainer.self) private var container
    var open: () -> Void

    var body: some View {
        let usage = container.usage
        let d = UsageDashboard(usage.snapshot, range: .today, now: container.now)
        let total = d.totals.spent.doubleValue
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("AI usage today")).font(NX.Font.captionMedium).foregroundStyle(NX.textTertiary)
                Spacer()
                if usage.watching {
                    HStack(spacing: 4) {
                        Circle().fill(NX.good).frame(width: 6, height: 6)
                        Text(L("Live event"))
                    }
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(NX.good)
                }
            }
            let new = NXFormat.tokens(d.totals.newTokens, atLeast: d.totals.atLeast.new)
            ViewThatFits(in: .horizontal) {
                headline(d, L("New %@ · %@ requests", new, NXFormat.integer(d.totals.requests)))
                headline(d, L("New %@", new))
            }
            ForEach(d.sources, id: \.self) { s in
                let t = d.bySource[s] ?? UsageTotals()
                HStack(spacing: 8) {
                    Text(s.rawValue).font(NX.Font.callout).frame(width: 92, alignment: .leading)
                    MeterBar(fraction: total > 0 ? t.spent.doubleValue / total : 0, color: s.color, height: 5)
                    Text(NXFormat.cost(t)).font(NX.Font.callout).fontWeight(.semibold).lineLimit(1).frame(width: 64, alignment: .trailing)
                }
                .monospacedDigit()
            }
            limits(usage.snapshot)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: 5) {
                    ForEach(usage.snapshot.recent.prefix(3)) { r in
                        HStack(spacing: 6) {
                            Text(NXFormat.relative(r.time, now: context.date)).foregroundStyle(NX.textTertiary).frame(width: 62, alignment: .leading)
                            SourceSwatch(source: r.source)
                            Text(modelName(r.model)).font(NX.Font.monoSmall).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(r.uncertain ? L("Not counted") : costText(NXFormat.usd(r.cost), estimated: r.estimated)).fontWeight(.semibold)
                        }
                        .font(NX.Font.caption).monospacedDigit()
                    }
                }
            }
            HStack {
                Button(L("Open AI usage"), action: open).controlSize(.small)
                if usage.enabled { Button(L("Catch up now")) { usage.refresh() }.controlSize(.small).disabled(usage.busy) }
                Spacer()
                Text(L("Estimate, not a bill")).font(.system(size: 10)).foregroundStyle(NX.textTertiary)
            }
        }
    }

    /// Cost first. The number of requests gives way when the line would not fit.
    private func headline(_ d: UsageDashboard, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(NXFormat.cost(d.totals)).font(NX.Font.metricM).help(NXFormat.estimate(d.totals).map { L("plus %@ estimated", $0) } ?? "")
            Text(detail).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            Spacer(minLength: 0)
            if let change = d.costChangeText {
                Text(L("vs yesterday %@", change)).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
        }
        .lineLimit(1)
    }

    /// What is left of the official limits, as long as the last statement still describes the present.
    @ViewBuilder private func limits(_ snapshot: UsageSnapshot) -> some View {
        let now = Date.now
        let known = snapshot.limits(now: now).filter { !$0.isStale(now) && $0.leftText(now) != nil }
        if !known.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(known.prefix(3)) { q in
                    HStack(spacing: 6) {
                        SourceSwatch(source: q.source)
                        Text(q.title).foregroundStyle(NX.textSecondary)
                        Spacer(minLength: 4)
                        if let resets = q.resets { Text(L("Starts again %@", NXFormat.relative(resets, now: now))).foregroundStyle(NX.textTertiary) }
                        Text(q.leftText(now) ?? "").fontWeight(.semibold)
                    }
                }
            }
            .font(NX.Font.caption).monospacedDigit().lineLimit(1)
        }
    }
}
