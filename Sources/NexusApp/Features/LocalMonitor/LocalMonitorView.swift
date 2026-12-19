import SwiftUI
import NexusCore

struct LocalMonitorView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var range: TimeRange = .fiveMinutes
    @State private var historical: [LocalSeries: [MetricPoint]] = [:]
    @State private var loading = false

    private var local: LocalMonitorStore { container.local }

    private func series(_ s: LocalSeries) -> [MetricPoint] {
        range.isLive ? local.points(s, within: range.duration) : (historical[s] ?? [])
    }

    private var xDomain: ClosedRange<Date> {
        let end = range.isLive ? (local.latest?.timestamp ?? .now) : .now
        return end.addingTimeInterval(-range.duration)...end
    }

    var body: some View {
        let snap = local.latest
        Page {
            if snap == nil {
                LoadingRow(text: L("Taking the first sample…"))
            }
            overview(snap)
            HStack(alignment: .top, spacing: NX.Space.l) {
                cpuCard(snap)
                memoryCard(snap)
            }
            HStack(alignment: .top, spacing: NX.Space.l) {
                diskCard(snap)
                networkCard(snap)
            }
            HStack(alignment: .top, spacing: NX.Space.l) {
                batteryCard(snap)
                sensorsCard(snap)
            }
        }
        .navigationTitle(L("Local Monitor"))
        .navigationSubtitle("\(snap?.system.chipName ?? L("This Mac")) · \(L("Sampling every %@ s", NXFormat.number(local.interval, digits: 0)))")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                RangePicker(range: $range)
                    .help(L("Cadence adapts to window visibility, Low Power Mode and thermal state."))
            }
        }
        .task(id: range) { await loadHistory() }
        .onChange(of: router.refreshRequest) { Task { await local.refreshNow(); await loadHistory() } }
    }

    private func loadHistory() async {
        guard !range.isLive else { historical = [:]; return }
        loading = true
        var map: [LocalSeries: [MetricPoint]] = [:]
        for s in LocalSeries.allCases { map[s] = await local.series(s, range: range) }
        historical = map
        loading = false
    }

    // MARK: Overview

    private func overview(_ snap: LocalSnapshot?) -> some View {
        Card {
            HStack(spacing: 0) {
                overviewItem(L("CPU"), snap?.cpu.value.map { NXFormat.percent($0.total) }, snap?.cpu.unavailableReason, detail: snap.map { L("%@ cores", $0.system.logicalCores) })
                Divider().frame(height: 40)
                overviewItem(L("Memory"), snap?.memory.value.map { NXFormat.bytes($0.used) }, snap?.memory.unavailableReason, detail: snap?.memory.value.map { L("of %@", NXFormat.bytes($0.total)) })
                Divider().frame(height: 40)
                overviewItem(L("Disk free"), snap?.disk.value.map { NXFormat.bytes($0.available, style: .file) }, snap?.disk.unavailableReason, detail: snap?.disk.value.map { L("%@ used", NXFormat.percent($0.usedFraction)) })
                Divider().frame(height: 40)
                overviewItem(L("Network ↓"), snap?.network.value.map { NXFormat.rate($0.bytesInPerSecond) }, snap?.network.unavailableReason, detail: snap?.network.value.map { "↑ \(NXFormat.rate($0.bytesOutPerSecond))" })
                Divider().frame(height: 40)
                overviewItem(L("Battery"), snap?.battery.value.map { NXFormat.percent($0.level) }, snap?.battery.unavailableReason, detail: snap?.battery.value?.state.title)
                Divider().frame(height: 40)
                overviewItem(L("Uptime"), snap?.system.uptime.map { NXFormat.duration($0) }, nil, detail: snap.map { L("Thermal: %@", $0.system.thermal.title) })
            }
        }
    }

    private func overviewItem(_ label: String, _ value: String?, _ reason: UnavailableReason?, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
            if let value {
                Text(value).font(NX.Font.metricM).contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.75)
            } else if let reason {
                UnavailableValue(reason: reason).frame(height: 24)
            } else {
                Text("—").font(NX.Font.metricM).foregroundStyle(NX.textTertiary)
            }
            Text(detail ?? " ").font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, NX.Space.m)
        .accessibilityElement(children: .combine)
    }

    // MARK: CPU

    private func cpuCard(_ snap: LocalSnapshot?) -> some View {
        let points = series(.cpu)
        return Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(L("CPU"), symbol: "cpu", subtitle: coresSubtitle(snap)) {
                    if let c = snap?.cpu.value {
                        Text(L("user %@ · system %@", NXFormat.percent(c.user), NXFormat.percent(c.system))).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                    }
                }
                TimeSeriesChart(series: [ChartSeries(id: "cpu", name: L("CPU"), color: NX.series(0), points: points)], style: .percent, yDomain: 0...100, xDomain: xDomain, height: 160)
                SeriesStatsRow(stats: SeriesStatistics(points), style: .percent)
                if let cores = snap?.cpu.value?.perCore, !cores.isEmpty {
                    Divider()
                    Text(L("Per-core load")).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(Array(cores.enumerated()), id: \.offset) { i, v in
                            VStack(spacing: 3) {
                                GeometryReader { geo in
                                    ZStack(alignment: .bottom) {
                                        RoundedRectangle(cornerRadius: 3).fill(NX.track)
                                        RoundedRectangle(cornerRadius: 3).fill(NX.series(0))
                                            .frame(height: max(2, geo.size.height * v))
                                    }
                                }
                                .frame(height: 44)
                                Text("\(i + 1)").font(.system(size: 9)).foregroundStyle(NX.textTertiary)
                            }
                            .help(L("Core %@: %@", i + 1, NXFormat.percent(v)))
                        }
                    }
                    .animation(.smooth(duration: 0.4), value: cores)
                }
            }
        }
    }

    private func coresSubtitle(_ snap: LocalSnapshot?) -> String? {
        guard let s = snap?.system else { return nil }
        var parts = [L("%@ logical cores", s.logicalCores)]
        if let p = s.performanceCores { parts.append(L("%@ performance", p)) }
        if let e = s.efficiencyCores { parts.append(L("%@ efficiency", e)) }
        return parts.joined(separator: " · ")
    }

    // MARK: Memory

    private func memoryCard(_ snap: LocalSnapshot?) -> some View {
        Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(L("Memory"), symbol: "memorychip") {
                    if let m = snap?.memory.value {
                        StatusPill(tone: m.pressure == .normal ? .good : (m.pressure == .warning ? .warning : .critical), text: L("Pressure %@", m.pressure.title.lowercased()))
                    }
                }
                if let m = snap?.memory.value {
                    let segments = [
                        SegmentBar.Segment(id: "app", value: Double(m.appMemory), color: NX.series(0)),
                        SegmentBar.Segment(id: "wired", value: Double(m.wired), color: NX.series(1)),
                        SegmentBar.Segment(id: "compressed", value: Double(m.compressed), color: NX.series(2)),
                        SegmentBar.Segment(id: "cached", value: Double(m.cachedFiles), color: NX.series(3).opacity(0.55)),
                    ]
                    SegmentBar(segments: segments, total: Double(m.total), height: 12)
                    HStack(spacing: NX.Space.m) {
                        LegendSwatch(color: NX.series(0), label: L("App"), value: NXFormat.bytes(m.appMemory))
                        LegendSwatch(color: NX.series(1), label: L("Wired"), value: NXFormat.bytes(m.wired))
                        LegendSwatch(color: NX.series(2), label: L("Compressed"), value: NXFormat.bytes(m.compressed))
                        LegendSwatch(color: NX.series(3).opacity(0.55), label: L("Cached"), value: NXFormat.bytes(m.cachedFiles))
                    }
                } else if let r = snap?.memory.unavailableReason {
                    UnavailableValue(reason: r)
                }
                TimeSeriesChart(series: [
                    ChartSeries(id: "used", name: L("Used"), color: NX.series(2), points: series(.memory)),
                    ChartSeries(id: "pressure", name: L("Pressure"), color: NX.series(1), points: series(.memoryPressure)),
                ], style: .percent, yDomain: 0...100, xDomain: xDomain, height: 120)
                HStack(spacing: NX.Space.xl) {
                    MetricBlock(label: L("Swap used"), value: NXFormat.bytes(snap?.memory.value?.swapUsed), detail: snap?.memory.value.map { L("of %@ allocated", NXFormat.bytes($0.swapTotal)) }, font: NX.Font.metricS)
                    MetricBlock(label: L("Pressure level"), value: snap?.memory.value?.pressureLevel.map { NXFormat.percent($0) } ?? "—", detail: L("kernel memorystatus"), font: NX.Font.metricS)
                    Spacer()
                }
            }
        }
    }

    // MARK: Disk

    private func diskCard(_ snap: LocalSnapshot?) -> some View {
        Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(L("Startup disk"), symbol: "internaldrive")
                if let d = snap?.disk.value {
                    HStack(alignment: .firstTextBaseline) {
                        Text(NXFormat.bytes(d.used, style: .file)).font(NX.Font.metricM)
                        Text(L("used of %@", NXFormat.bytes(d.total, style: .file))).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                        Spacer()
                        Text(L("%@ available", NXFormat.bytes(d.available, style: .file))).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                    }
                    MeterBar(fraction: d.usedFraction, color: Tone.load(d.usedFraction, warn: 0.85, crit: 0.95) == .good ? NX.series(6) : Tone.load(d.usedFraction, warn: 0.85, crit: 0.95).color, height: 8)
                    if let r = d.readBytesPerSecond.unavailableReason, r == .disabledByUser || r == .notSupported {
                        UnavailableValue(reason: r)
                    } else {
                        TimeSeriesChart(series: [
                            ChartSeries(id: "read", name: L("Read"), color: NX.series(0), points: series(.diskRead)),
                            ChartSeries(id: "write", name: L("Write"), color: NX.series(1), points: series(.diskWrite)),
                        ], style: .rate, xDomain: xDomain, height: 120)
                    }
                } else if let r = snap?.disk.unavailableReason {
                    UnavailableValue(reason: r)
                }
            }
        }
    }

    // MARK: Network

    private func networkCard(_ snap: LocalSnapshot?) -> some View {
        Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(L("Network throughput"), symbol: "arrow.up.arrow.down", subtitle: L("System-wide aggregate of all interfaces"))
                if let r = snap?.network.unavailableReason, r == .disabledByUser {
                    Notice(tone: .paused, title: L("Throughput collection is off"), message: L("Enable it in Settings › Privacy."))
                } else {
                    TimeSeriesChart(series: [
                        ChartSeries(id: "in", name: L("Download"), color: NX.series(0), points: series(.netIn)),
                        ChartSeries(id: "out", name: L("Upload"), color: NX.series(1), points: series(.netOut)),
                    ], style: .rate, xDomain: xDomain, height: 150)
                    Text(L("Only total byte counters are read. NEXUS does not inspect connections, destinations or traffic content."))
                        .font(.system(size: 10)).foregroundStyle(NX.textTertiary)
                }
            }
        }
    }

    // MARK: Battery

    private func batteryCard(_ snap: LocalSnapshot?) -> some View {
        Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(L("Battery"), symbol: "battery.75percent")
                if let b = snap?.battery.value {
                    HStack(alignment: .center, spacing: NX.Space.l) {
                        RingGauge(fraction: b.level, color: b.state == .discharging && b.level < 0.2 ? NX.critical : NX.good, lineWidth: 8) {
                            VStack(spacing: 0) {
                                Text(NXFormat.percent(b.level)).font(NX.Font.metricM)
                                Image(systemName: b.state == .charging ? "bolt.fill" : (b.state == .discharging ? "battery.50percent" : "powerplug.fill"))
                                    .font(.system(size: 10)).foregroundStyle(NX.textSecondary)
                            }
                        }
                        .frame(width: 92, height: 92)
                        VStack(alignment: .leading, spacing: 0) {
                            KeyValueRow(L("State"), b.state.title)
                            KeyValueRow(L("Time remaining"), b.minutesRemaining.map { NXFormat.duration(Double($0) * 60) } ?? "Calculating…")
                            KeyValueRow(L("Health"), b.healthFraction.map { L("%@ of design capacity", NXFormat.percent($0)) } ?? (b.condition ?? "—"))
                            KeyValueRow(L("Condition"), b.condition ?? "—")
                            KeyValueRow(L("Cycle count"), b.cycleCount.map(String.init) ?? "—")
                            KeyValueRow(L("Battery temperature"), NXFormat.temperature(b.temperatureCelsius))
                            KeyValueRow(b.state == .discharging ? L("System draw") : L("Charge rate"), NXFormat.watts(b.batteryPowerWatts.map(abs)))
                            if let a = b.adapterWatts { KeyValueRow(L("Adapter"), NXFormat.watts(a)) }
                        }
                    }
                    TimeSeriesChart(series: [ChartSeries(id: "battery", name: L("Charge"), color: NX.good, points: series(.battery))], style: .percent, yDomain: 0...100, xDomain: xDomain, height: 90)
                } else if let r = snap?.battery.unavailableReason {
                    EmptyStateView(symbol: "powerplug", title: r == .notPresent ? "No battery" : r.title, message: r.explanation)
                }
            }
        }
    }

    // MARK: Sensors

    private func sensorsCard(_ snap: LocalSnapshot?) -> some View {
        Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(L("Thermals & power"), symbol: "thermometer.medium", subtitle: L("Only readings with a supported interface are shown"))
                if let s = snap?.system {
                    VStack(spacing: 0) {
                        KeyValueRow(L("Thermal state")) {
                            StatusPill(tone: s.thermal == .nominal ? .good : (s.thermal == .fair ? .info : (s.thermal == .serious ? .warning : .critical)), text: s.thermal.title, compact: true)
                        }
                        KeyValueRow(L("Low Power Mode"), s.lowPowerMode ? L("On") : L("Off"))
                        KeyValueRow(L("SoC temperature")) { measured(s.socTemperature, NXFormat.temperature) }
                        KeyValueRow(L("Package power")) { measured(s.packagePower, NXFormat.watts) }
                        KeyValueRow(L("Battery temperature"), NXFormat.temperature(snap?.battery.value?.temperatureCelsius))
                        KeyValueRow(L("Uptime"), NXFormat.duration(s.uptime, units: 3))
                        KeyValueRow(L("Chip"), s.chipName ?? "—")
                    }
                    Text(L("Apple silicon exposes no public API for die temperatures or package power, so NEXUS marks them unavailable rather than estimating. The thermal state comes from ProcessInfo."))
                        .font(.system(size: 10)).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func measured(_ m: Measured<Double>, _ format: (Double?) -> String) -> some View {
        switch m {
        case .value(let v): Text(format(v))
        case .unavailable(let r): UnavailableValue(reason: r, compact: true)
        }
    }
}
