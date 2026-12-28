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

    /// Every chart of the page is as high as the next one.
    private static let chartHeight: CGFloat = 132

    var body: some View {
        let snap = local.latest
        Page(maxWidth: 1120, spacing: NX.Space.l) {
            if let snap {
                TwoColumns(lineSpacing: 34) {
                    cpu(snap)
                    memory(snap)
                    disk(snap)
                    network(snap)
                    // A Mac without a battery has nothing to say about it.
                    if snap.battery.unavailableReason != .notPresent { battery(snap) }
                    system(snap)
                }
            } else {
                LoadingRow(text: L("Taking the first sample…"))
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

    // MARK: CPU

    private func cpu(_ snap: LocalSnapshot) -> some View {
        let points = series(.cpu), now = snap.cpu.value, s = snap.system
        let kinds = [s.performanceCores.map { L("%@ performance", $0) }, s.efficiencyCores.map { L("%@ efficiency", $0) }].compactMap { $0 }
        return TrendBlock(
            title: L("CPU"), value: now.map { NXFormat.percent($0.total) } ?? "—",
            note: now.map { L("user %@ · system %@", NXFormat.percent($0.user), NXFormat.percent($0.system)) } ?? snap.cpu.unavailableReason?.title
        ) {
            TrendStats(stats: SeriesStatistics(points), style: .percent)
        } content: {
            TimeSeriesChart(series: [ChartSeries(id: "cpu", name: L("CPU"), color: NX.cpu, points: points)], style: .percent, yDomain: 0...100, xDomain: xDomain, height: Self.chartHeight)
            if let cores = now?.perCore, !cores.isEmpty {
                HStack(alignment: .bottom, spacing: NX.Space.m) {
                    Text(L("%@ cores", s.logicalCores)).font(NX.Font.caption).foregroundStyle(NX.textSecondary).fixedSize().help(kinds.joined(separator: " · "))
                    HStack(spacing: 3) {
                        ForEach(Array(cores.enumerated()), id: \.offset) { i, v in
                            GeometryReader { geo in
                                ZStack(alignment: .bottom) {
                                    Rectangle().fill(NX.cpu.opacity(0.16))
                                    Rectangle().fill(NX.cpu).frame(height: max(2, geo.size.height * v))
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                            }
                            .help(L("Core %@: %@", i + 1, NXFormat.percent(v)))
                        }
                    }
                    .frame(height: 26)
                    .animation(.smooth(duration: 0.4), value: cores)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L("Per-core load") + ": " + cores.map { NXFormat.percent($0) }.joined(separator: ", "))
                }
            }
        }
    }

    // MARK: Memory

    private func memory(_ snap: LocalSnapshot) -> some View {
        let m = snap.memory.value, used = series(.memory), pressure = series(.memoryPressure)
        return TrendBlock(
            title: L("Memory"), value: m.map { NXFormat.bytes($0.used) } ?? "—",
            note: m.map { L("of %@", NXFormat.bytes($0.total)) + " · " + L("Pressure %@", $0.pressure.title.lowercased()) } ?? snap.memory.unavailableReason?.title
        ) {
            HStack(spacing: NX.Space.m) {
                LegendSwatch(color: NX.memory, label: L("Used"), value: used.last.map { ValueStyle.percent.format($0.value) })
                LegendSwatch(color: NX.memorySecond, label: L("Pressure"), value: pressure.last.map { ValueStyle.percent.format($0.value) }).help(L("Pressure level") + " · " + L("kernel memorystatus"))
            }
        } content: {
            TimeSeriesChart(
                series: [ChartSeries(id: "used", name: L("Used"), color: NX.memory, points: used), ChartSeries(id: "pressure", name: L("Pressure"), color: NX.memorySecond, points: pressure)],
                style: .percent, yDomain: 0...100, xDomain: xDomain, showLegend: false, height: Self.chartHeight)
            if let m {
                let parts = [("app", L("App"), m.appMemory), ("wired", L("Wired"), m.wired), ("compressed", L("Compressed"), m.compressed), ("cached", L("Cached"), m.cachedFiles)]
                VStack(alignment: .leading, spacing: 7) {
                    SegmentBar(segments: parts.enumerated().map { .init(id: $1.0, value: Double($1.2), color: NX.memoryParts[$0]) }, total: Double(m.total), height: 6)
                    FlowLayout(spacing: NX.Space.m) {
                        ForEach(parts.indices, id: \.self) { LegendSwatch(color: NX.memoryParts[$0], label: parts[$0].1, value: NXFormat.bytes(parts[$0].2)).fixedSize() }
                    }
                }
            }
        }
    }

    // MARK: Disk

    private func disk(_ snap: LocalSnapshot) -> some View {
        let d = snap.disk.value, read = series(.diskRead), write = series(.diskWrite)
        let hidden = d?.readBytesPerSecond.unavailableReason.flatMap { $0 == .disabledByUser || $0 == .notSupported ? $0 : nil }
        return TrendBlock(
            title: L("Startup disk"), value: d.map { L("%@ free", NXFormat.bytes($0.available, style: .file)) } ?? "—",
            note: d.map { L("of %@", NXFormat.bytes($0.total, style: .file)) + " · " + L("%@ used", NXFormat.percent($0.usedFraction)) } ?? snap.disk.unavailableReason?.title
        ) {
            if hidden == nil, d != nil {
                HStack(spacing: NX.Space.m) {
                    LegendSwatch(color: NX.disk, label: L("Read"), value: read.last.map { ValueStyle.rate.format($0.value) })
                    LegendSwatch(color: NX.diskSecond, label: L("Write"), value: write.last.map { ValueStyle.rate.format($0.value) })
                }
            }
        } content: {
            if let hidden {
                UnavailableValue(reason: hidden)
            } else if d != nil {
                TimeSeriesChart(
                    series: [ChartSeries(id: "read", name: L("Read"), color: NX.disk, points: read), ChartSeries(id: "write", name: L("Write"), color: NX.diskSecond, points: write)],
                    style: .rate, xDomain: xDomain, showLegend: false, height: Self.chartHeight)
            }
            if let d { MeterBar(fraction: d.usedFraction, color: Tone.load(d.usedFraction, NX.disk, warn: 0.85, crit: 0.95), height: 6).help(L("%@ used", NXFormat.bytes(d.used, style: .file))) }
        }
    }

    // MARK: Network

    private func network(_ snap: LocalSnapshot) -> some View {
        let n = snap.network.value, off = snap.network.unavailableReason == .disabledByUser
        return TrendBlock(
            title: L("Network throughput"), value: n.map { "↓ " + NXFormat.rate($0.bytesInPerSecond) } ?? "—",
            note: n.map { "↑ " + NXFormat.rate($0.bytesOutPerSecond) } ?? (off ? L("Throughput collection is off") : snap.network.unavailableReason?.title)
        ) {
            if !off {
                HStack(spacing: NX.Space.m) {
                    LegendSwatch(color: NX.download, label: L("Download"))
                    LegendSwatch(color: NX.upload, label: L("Upload"))
                }
            }
        } content: {
            if off {
                Text(L("Enable it in Settings › Privacy.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            } else {
                TimeSeriesChart(
                    series: [
                        ChartSeries(id: "in", name: L("Download"), color: NX.download, points: series(.netIn)), ChartSeries(id: "out", name: L("Upload"), color: NX.upload, points: series(.netOut)),
                    ], style: .rate, xDomain: xDomain, showLegend: false, height: Self.chartHeight)
            }
        }
        .help(L("System-wide aggregate of all interfaces") + "\n" + L("Only total byte counters are read. NEXUS does not inspect connections, destinations or traffic content."))
    }

    // MARK: Battery

    private func battery(_ snap: LocalSnapshot) -> some View {
        let b = snap.battery.value, low = b.map { $0.state == .discharging && $0.level < 0.2 } ?? false
        return TrendBlock(title: L("Battery"), value: b.map { NXFormat.percent($0.level) } ?? "—", note: b.map(outlook) ?? snap.battery.unavailableReason?.title) {
            if low { Image(systemName: Tone.critical.symbol).foregroundStyle(NX.critical).help(L("Low battery")) }
        } content: {
            if let b {
                TimeSeriesChart(
                    series: [ChartSeries(id: "battery", name: L("Charge"), color: low ? NX.critical : NX.battery, points: series(.battery))], style: .percent, yDomain: 0...100, xDomain: xDomain,
                    height: Self.chartHeight)
                facts([
                    (L("Health"), b.healthFraction.map { NXFormat.percent($0) } ?? "—", b.healthFraction.map { L("%@ of design capacity", NXFormat.percent($0)) } ?? ""),
                    (L("Condition"), b.condition.map { L($0) } ?? "—", ""),
                    (L("Cycle count"), b.cycleCount.map(String.init) ?? "—", ""),
                    (L("Temperature"), NXFormat.temperature(b.temperatureCelsius), ""),
                    (b.state == .discharging ? L("System draw") : L("Charge rate"), NXFormat.watts(b.batteryPowerWatts.map(abs)), ""),
                    (L("Adapter"), b.adapterWatts.map { NXFormat.watts($0) } ?? "—", ""),
                ])
            } else if let r = snap.battery.unavailableReason {
                Text(r.explanation).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            }
        }
    }

    /// "On battery · 5 h 12 min left"
    private func outlook(_ b: BatterySample) -> String {
        guard b.state == .charging || b.state == .discharging else { return b.state.title }
        let time = b.minutesRemaining.map { NXFormat.duration(Double($0) * 60) } ?? L("Calculating…")
        return b.state.title + " · " + (b.state == .charging ? L("Time until full") : L("Time remaining")) + " " + time
    }

    /// Pairs of a name and a value, two beside each other.
    private func facts(_ pairs: [(name: String, value: String, help: String)]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: NX.Space.xxl), GridItem(.flexible())], spacing: 2) {
            ForEach(pairs, id: \.name) { KeyValueRow($0.name, $0.value).help($0.help) }
        }
        .monospacedDigit().lineLimit(1)
    }

    // MARK: System

    /// What has no history: the state of the Mac as a whole.
    private func system(_ snap: LocalSnapshot) -> some View {
        let s = snap.system, m = snap.memory.value
        return VStack(alignment: .leading, spacing: NX.Space.m) {
            SectionTitle(title: L("System")).padding(.top, -NX.Space.xs)
            VStack(spacing: NX.Space.xs) {
                KeyValueRow(L("Chip"), s.chipName ?? "—")
                KeyValueRow(L("Uptime"), NXFormat.duration(s.uptime, units: 3))
                KeyValueRow(L("Thermal state")) {
                    HStack(spacing: 5) {
                        if s.thermal != .nominal { Image(systemName: Tone.warning.symbol).foregroundStyle(s.thermal == .critical ? NX.critical : NX.warning) }
                        Text(s.thermal.title)
                    }
                }
                KeyValueRow(L("Low Power Mode"), s.lowPowerMode ? L("On") : L("Off"))
                KeyValueRow(L("Swap used"), m.map { NXFormat.bytes($0.swapUsed) + " / " + NXFormat.bytes($0.swapTotal) } ?? "—")
                KeyValueRow(L("SoC temperature")) { measured(s.socTemperature, NXFormat.temperature) }
                KeyValueRow(L("Package power")) { measured(s.packagePower, NXFormat.watts) }
            }
            .monospacedDigit()
            .help(L("Apple silicon exposes no public API for die temperatures or package power, so NEXUS marks them unavailable rather than estimating. The thermal state comes from ProcessInfo."))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func measured(_ m: Measured<Double>, _ format: (Double?) -> String) -> some View {
        switch m {
        case .value(let v): Text(format(v))
        case .unavailable(let r): UnavailableValue(reason: r, compact: true)
        }
    }
}
