import Charts
import SwiftUI
import NexusCore

// Network page components. Built for the production network page, dashboard card and menu bar;
// the development preview uses them unchanged. Every value comes from a `NetworkSnapshot`, the
// quality checks or the minute history, and addresses pass through `NetworkRedactor`.

// MARK: - Tones

extension NetworkStage.Condition {
    var tone: Tone {
        switch self {
        case .normal: .good
        case .attention: .warning
        case .absent, .notChecked: .neutral
        case .waiting: .paused
        }
    }
}

extension NetworkVerdict.Level {
    var tone: Tone {
        switch self {
        case .good: .good
        case .attention: .warning
        case .problem: .serious
        case .neutral: .neutral
        case .paused: .paused
        }
    }
}

extension NetworkOverview {
    var symbol: String {
        switch status {
        case .connected: link?.kind.symbol ?? "network"
        case .disconnected: "wifi.slash"
        case .asleep: "moon.zzz"
        case .waking, .waiting: "hourglass"
        }
    }

    /// Fraction for the Wi-Fi glyph's bars.
    var signalFraction: Double? {
        signal.map { [0.25, 0.5, 0.75, 1][$0.rawValue] }
    }
}

extension NetworkChange.Kind {
    var tone: Tone {
        switch self {
        case .connected, .readyAfterWake: .good
        case .disconnected: .neutral
        case .sleep, .wake: .paused
        default: .info
        }
    }
}

extension NetworkEpisode {
    var tone: Tone {
        switch kind {
        case .offline: .neutral
        case .noInternet: .critical
        case .slowInternet: .serious
        case .slowRouter, .weakSignal: .warning
        case .switched, .tunnel: .info
        }
    }
}

extension QualityGrade {
    var tone: Tone {
        switch self {
        case .good: .good
        case .fair: .warning
        case .degraded: .serious
        }
    }
}

extension QualityLane {
    var color: Color { self == .internet ? NX.series(0) : NX.series(1) }
}

extension NetworkSeries.LinkState {
    var color: Color {
        switch self {
        case .wifi: NX.series(0)
        case .wired: NX.series(2)
        case .cellular: NX.series(3)
        case .other: NX.series(5)
        case .offline: NX.unknown.opacity(0.55)
        case .asleep: NX.paused.opacity(0.35)
        }
    }
}

// MARK: - Now

/// The first thing on the page: how the network is right now, the last 24 hours at a glance, and
/// the chain of stages to inspect.
struct NetworkHero: View {
    var verdict: NetworkVerdict
    var overview: NetworkOverview
    var stages: [NetworkStage]
    var viaTunnel: Bool
    var day: [NetworkRange.Cell]
    var dayPeriod: NetworkPeriod
    var selection: NetworkStage.ID?
    var select: (NetworkStage.ID) -> Void

    var body: some View {
        Card(padding: NX.Space.l) {
            VStack(alignment: .leading, spacing: NX.Space.l) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: NX.Space.xl) {
                        headline
                        Spacer(minLength: NX.Space.l)
                        today.frame(width: 300)
                    }
                    VStack(alignment: .leading, spacing: NX.Space.l) {
                        headline
                        today
                    }
                }
                Divider()
                NetworkChainStrip(stages: stages, viaTunnel: viaTunnel, selection: selection, select: select)
            }
        }
    }

    private var headline: some View {
        HStack(alignment: .center, spacing: NX.Space.l) {
            IconTile(symbol: overview.symbol, color: verdict.level.tone.color, size: 52)
            VStack(alignment: .leading, spacing: 5) {
                Text(verdict.title).font(NX.Font.pageTitle)
                if !overview.detail.isEmpty || overview.status == .connected {
                    Text([overview.status == .connected ? overview.title : nil, overview.detail.isEmpty ? nil : overview.detail]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(NX.Font.body).foregroundStyle(NX.textSecondary).lineLimit(2)
                }
                if !overview.facts.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(overview.facts, id: \.self) { TagChip(text: $0) }
                    }
                }
            }
        }
    }

    private var today: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("Last 24 hours")).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
                Spacer()
                Text(NetworkPeriodText.online(dayPeriod)).font(NX.Font.captionMedium).monospacedDigit()
            }
            NetworkDayStrip(cells: day).frame(height: 18)
            Text(NetworkPeriodText.problems(dayPeriod)).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
        }
    }
}

/// Short phrases about a period, shared by the hero, the timeline and the dashboard card.
enum NetworkPeriodText {
    static func online(_ p: NetworkPeriod) -> String {
        p.onlineShare.map { L("Online %@", share($0)) } ?? L("No records yet")
    }

    /// Whole percent, except just below 100 %, which shows one decimal rounded down, so a few
    /// minutes offline never read as "100%".
    static func share(_ s: Double) -> String {
        guard s < 1, s >= 0.99 else { return NXFormat.share(s) }
        return String(format: "%.1f%%", (s * 1000).rounded(.down) / 10)
    }

    static func problems(_ p: NetworkPeriod) -> String {
        if p.awake == 0 { return L("Nothing recorded in this period") }
        var parts: [String] = []
        if p.outages > 0 { parts.append(L("%@ outages, %@", String(p.outages), NXFormat.seconds(p.offline))) }
        if p.problems > 0 { parts.append(L("%@ slow spells, %@", String(p.problems), NXFormat.seconds(p.problemTime))) }
        // Without checks, slowness was never measured: say so rather than "no slow spells".
        if p.checked == 0 { return (parts.isEmpty ? [L("No outages")] : parts).joined(separator: " · ") + " · " + L("speed not measured") }
        return parts.isEmpty ? L("No outages or slow spells") : parts.joined(separator: " · ")
    }
}

/// A row of cells across a period: quality where measured, grey where offline, faint where asleep.
struct NetworkDayStrip: View {
    var cells: [NetworkRange.Cell]

    var body: some View {
        Canvas { context, size in
            guard !cells.isEmpty else { return }
            let w = size.width / CGFloat(cells.count)
            for (i, cell) in cells.enumerated() {
                let rect = CGRect(x: CGFloat(i) * w, y: 0, width: max(1, w - (w > 3 ? 1 : 0)), height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: min(2, w / 3)), with: .color(Self.color(cell)))
            }
        }
        .accessibilityLabel(L("Network quality over the last 24 hours"))
    }

    static func color(_ c: NetworkRange.Cell) -> Color {
        switch c {
        case .none: NX.track
        case .asleep: NX.paused.opacity(0.18)
        case .offline: NX.unknown.opacity(0.6)
        case .connected: NX.good.opacity(0.45)
        case .graded(let g): g.tone.color.opacity(g == .good ? 0.75 : 0.9)
        }
    }
}

// MARK: - Chain

/// The visual chain: this Mac, the link, the router, DNS, the internet. Display only; each stage
/// shows its own reading and is never judged by its neighbours.
struct NetworkChainStrip: View {
    var stages: [NetworkStage]
    var viaTunnel: Bool
    var selection: NetworkStage.ID?
    var select: (NetworkStage.ID) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) { tiles(compact: false) }
            HStack(spacing: 0) { tiles(compact: true) }
        }
    }

    @ViewBuilder
    private func tiles(compact: Bool) -> some View {
        ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
            if index > 0 {
                NetworkChainConnector(dashed: stages[index - 1].condition != .normal || stage.condition != .normal,
                                      tunnel: viaTunnel && index == 1)
            }
            NetworkStageTile(stage: stage, selected: selection == stage.id, compact: compact)
                .clickable { select(stage.id) }
        }
    }
}

private struct NetworkChainConnector: View {
    var dashed: Bool
    var tunnel: Bool

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.clear)
                .frame(height: 1)
                .overlay(
                    Line().stroke(NX.hairlineStrong, style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [3, 3] : []))
                )
            if tunnel {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(NX.accent)
                    .padding(4)
                    .background(NX.surface, in: Circle())
                    .overlay(Circle().strokeBorder(NX.hairline))
                    .help(L("Default route via tunnel interface"))
            }
        }
        .frame(minWidth: 8, maxWidth: 44)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: rect.minX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return p
        }
    }
}

private struct NetworkStageTile: View {
    var stage: NetworkStage
    var selected: Bool
    var compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: stage.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(NX.textSecondary)
                Text(stage.title).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary).lineLimit(1).fixedSize()
                Spacer(minLength: 2)
                StatusDot(tone: stage.condition.tone, size: 6)
            }
            Text(stage.value).font(NX.Font.metricS).lineLimit(1).minimumScaleFactor(0.7)
            if !compact {
                Text(stage.caption.isEmpty ? " " : stage.caption)
                    .font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.horizontal, NX.Space.s + 2)
        .padding(.vertical, NX.Space.s)
        .frame(minWidth: compact ? 84 : 150, maxWidth: .infinity, alignment: .leading)
        .background(selected ? NX.selection : .clear, in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous).strokeBorder(selected ? NX.accent.opacity(0.35) : .clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Inspector

/// The single inspector: every reading of the selected stage or episode, with source and age.
struct NetworkInspector<Footer: View>: View {
    var title: String
    var symbol: String
    var subtitle: String
    var tone: Tone
    var facts: [NetworkFact]
    var snapshot: NetworkSnapshot
    var now: Date
    /// System records from the same time, shown under an episode.
    var changes: [NetworkChange] = []
    var redactor = NetworkRedactor()
    @ViewBuilder var footer: Footer

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(title, symbol: symbol, subtitle: subtitle) {
                    StatusDot(tone: tone, size: 7)
                }
                Divider()
                ForEach(facts) { fact in
                    NetworkFactRow(fact: fact, beforeWake: snapshot.isFromBeforeWake(fact.observedAt), now: now)
                }
                if !changes.isEmpty {
                    Divider()
                    Text(L("System records at the time")).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
                    ForEach(changes.prefix(12)) { c in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(c.at, format: .nxDateTime.hour().minute().second()).font(NX.Font.monoSmall).foregroundStyle(NX.textTertiary)
                            Image(systemName: c.kind.symbol).font(.system(size: 9)).foregroundStyle(c.kind.tone.color)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.title(redactor)).font(NX.Font.caption)
                                if let d = c.detail(redactor) { Text(d).font(NX.Font.caption).foregroundStyle(NX.textTertiary).textSelection(.enabled) }
                            }
                        }
                    }
                }
                HStack { Spacer(); footer }
            }
        }
    }
}

private struct NetworkFactRow: View {
    var fact: NetworkFact
    var beforeWake: Bool
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: NX.Space.m) {
                Text(fact.label).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                Spacer(minLength: NX.Space.s)
                Text(fact.value).font(NX.Font.callout).multilineTextAlignment(.trailing).textSelection(.enabled)
            }
            if fact.source != nil || beforeWake {
                HStack(spacing: 6) {
                    if let source = fact.source {
                        Text(fact.observedAt.map { "\(source.title) · \(NXFormat.relative($0, now: now))" } ?? source.title)
                            .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                            .help(source.api)
                    }
                    if beforeWake { TagChip(text: L("From before sleep")) }
                }
            }
            if let note = fact.note {
                Text(note).font(NX.Font.caption).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Timeline

/// Latency, Wi-Fi signal or traffic over time, with the connection band, sleep, what happened and
/// a readout under the pointer: "how good" and "what changed" on one axis.
struct NetworkQualityTimeline: View {
    struct Line: Identifiable {
        var id: String
        var label: String
        var color: Color
        var points: [MetricPoint]
    }

    /// A moment worth marking: a change of network.
    struct Mark: Identifiable {
        var id: String
        var date: Date
        var symbol: String
        var color: Color
        var title: String
    }

    /// A span worth marking above the plot: an outage or a slow spell.
    struct Bar: Identifiable {
        var id: String
        var start: Date
        var end: Date
        var color: Color
        var title: String
    }

    /// The vertical axis. The connection band sits below `data`, the bars above it.
    struct Scale {
        var data: ClosedRange<Double>
        var ticks: [Double]
        var guide: Double?
        var label: (Double) -> String
        var clampsAbove = false

        private var span: Double { data.upperBound - data.lowerBound }
        var full: ClosedRange<Double> { (data.lowerBound - span * 0.09)...(data.upperBound + span * 0.07) }
        var band: ClosedRange<Double> { full.lowerBound...(data.lowerBound - span * 0.04) }
        var bars: ClosedRange<Double> { (data.upperBound + span * 0.03)...(data.upperBound + span * 0.06) }

        static var signal: Scale { Scale(data: -95 ... -30, ticks: [-90, -70, -50], guide: -70, label: { "\(Int($0)) dBm" }) }

        /// Zero to a round ceiling above most values; rarer spikes are drawn at the ceiling.
        static func latency(_ values: [Double]) -> Scale {
            let top = [20.0, 50, 100, 200, 500, 1000].first { $0 >= percentile(values, 0.995) * 1.15 } ?? 1000
            return Scale(data: 0...top, ticks: [0, top / 2, top], guide: nil, label: { $0 == 0 ? "0" : NXFormat.milliseconds($0) }, clampsAbove: true)
        }

        static func rate(_ values: [Double]) -> Scale {
            let high = max(1_000, percentile(values, 0.98) * 1.2)
            let magnitude = pow(10, log10(high).rounded(.down))
            let top = [1.0, 2, 5, 10].map { $0 * magnitude }.first { $0 >= high } ?? high
            return Scale(data: 0...top, ticks: [0, top / 2, top], guide: nil, label: { $0 == 0 ? "0" : NXFormat.rate($0) }, clampsAbove: true)
        }

        private static func percentile(_ values: [Double], _ p: Double) -> Double {
            let sorted = values.sorted()
            return sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
        }
    }

    var lines: [Line]
    var misses: [Date] = []
    var scale: Scale
    var bands: [NetworkRange.Band]
    var sleeps: [ClosedRange<Date>]
    var marks: [Mark] = []
    var bars: [Bar] = []
    /// The selected episode's span, tinted behind the lines.
    var highlight: Bar?
    var domain: ClosedRange<Date>
    var gap: TimeInterval
    var emptyText: String
    var emptySymbol: String
    var accessibility: String
    var height: CGFloat = 200
    /// For screenshots, which cannot hover.
    var initialHover: Date?

    @State private var hover: Date?

    private struct Segment: Identifiable {
        var id: String
        var color: Color
        var points: [MetricPoint]
    }

    private var segments: [Segment] {
        lines.flatMap { line in
            Self.split(line.points, gap: gap, from: domain.lowerBound).enumerated().map { Segment(id: "\(line.id)-\($0.offset)", color: line.color, points: $0.element) }
        }
    }

    private func y(_ v: Double) -> Double { scale.clampsAbove ? min(v, scale.data.upperBound) : v }

    /// Splits a series where readings are further apart than `gap`, so missing time is not drawn
    /// as a line.
    static func split(_ points: [MetricPoint], gap: TimeInterval, from start: Date) -> [[MetricPoint]] {
        var out: [[MetricPoint]] = []
        var current: [MetricPoint] = []
        for p in points where p.date >= start.addingTimeInterval(-gap) {
            if let last = current.last, p.date.timeIntervalSince(last.date) > gap {
                out.append(current)
                current = []
            }
            current.append(p)
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    static func axis(for domain: ClosedRange<Date>) -> (component: Calendar.Component, count: Int, format: Date.FormatStyle) {
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        if span <= 1_200 { return (.minute, 5, .nxDateTime.hour().minute()) }
        if span <= 5_400 { return (.minute, 15, .nxDateTime.hour().minute()) }
        if span <= 172_800 { return (.hour, 3, .nxDateTime.hour().minute()) }
        return (.day, 1, .nxDateTime.weekday(.abbreviated))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NX.Space.s) {
            if lines.allSatisfy({ $0.points.isEmpty }) {
                ZStack {
                    RoundedRectangle(cornerRadius: NX.Radius.medium).fill(NX.track.opacity(0.5))
                    Label(emptyText, systemImage: emptySymbol).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
                .frame(height: height)
            } else {
                chart.frame(height: height)
            }
            legend
        }
    }

    private var legend: some View {
        let states = bands.reduce(into: [NetworkSeries.LinkState]()) { if !$0.contains($1.state) { $0.append($1.state) } }
        return HStack(spacing: NX.Space.m) {
            ForEach(lines.filter { !$0.points.isEmpty }) { LegendSwatch(color: $0.color, label: $0.label) }
            if !states.isEmpty {
                Divider().frame(height: 10)
                ForEach(states, id: \.self) { LegendSwatch(color: $0.color, label: $0.title) }
            }
            Spacer(minLength: 0)
        }
    }

    private var chart: some View {
        let axis = Self.axis(for: domain)
        let shown = hover ?? initialHover
        return Chart {
            ForEach(Array(sleeps.enumerated()), id: \.offset) { _, range in
                RectangleMark(xStart: .value("Start", range.lowerBound), xEnd: .value("End", range.upperBound),
                              yStart: .value("Low", scale.band.upperBound), yEnd: .value("High", scale.data.upperBound))
                    .foregroundStyle(NX.paused.opacity(0.08))
            }
            if let h = highlight {
                RectangleMark(xStart: .value("Start", h.start), xEnd: .value("End", max(h.end, h.start.addingTimeInterval(minimumBar))),
                              yStart: .value("Low", scale.band.upperBound), yEnd: .value("High", scale.bars.upperBound))
                    .foregroundStyle(h.color.opacity(0.12))
            }
            ForEach(bands) { band in
                RectangleMark(xStart: .value("Start", band.start), xEnd: .value("End", band.end),
                              yStart: .value("Low", scale.band.lowerBound), yEnd: .value("High", scale.band.upperBound))
                    .foregroundStyle(band.state.color)
            }
            ForEach(bars) { bar in
                RectangleMark(xStart: .value("Start", bar.start), xEnd: .value("End", max(bar.end, bar.start.addingTimeInterval(minimumBar))),
                              yStart: .value("Low", scale.bars.lowerBound), yEnd: .value("High", scale.bars.upperBound))
                    .foregroundStyle(bar.color)
                    .cornerRadius(1.5)
            }
            if let guide = scale.guide {
                RuleMark(y: .value("Guide", guide))
                    .foregroundStyle(NX.warning.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
            }
            ForEach(segments) { segment in
                ForEach(segment.points) { p in
                    LineMark(x: .value("Time", p.date), y: .value("Value", y(p.value)), series: .value("Segment", segment.id))
                        .foregroundStyle(segment.color)
                        .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
            }
            ForEach(misses.filter { domain.contains($0) }, id: \.self) { date in
                PointMark(x: .value("Time", date), y: .value("Value", scale.data.upperBound))
                    .symbol(.cross)
                    .symbolSize(16)
                    .foregroundStyle(NX.critical.opacity(0.75))
            }
            ForEach(marks.filter { domain.contains($0.date) }) { m in
                RuleMark(x: .value("Change", m.date))
                    .foregroundStyle(m.color.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, spacing: 2) {
                        Image(systemName: m.symbol)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(m.color)
                            .help(m.title)
                    }
            }
            if let shown, domain.contains(shown) {
                RuleMark(x: .value("Pointer", shown))
                    .foregroundStyle(NX.textTertiary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        readout(at: shown)
                    }
            }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: scale.full)
        .chartLegend(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: scale.ticks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
                AxisValueLabel {
                    if let v = value.as(Double.self) { Text(scale.label(v)).font(.system(size: 10)).foregroundStyle(NX.textTertiary) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: axis.component, count: axis.count)) { value in
                // The last label is right-aligned to its tick so it never clips at the plot edge.
                AxisValueLabel(format: axis.format, anchor: value.index == value.count - 1 ? .topTrailing : .top)
                    .font(.system(size: 10)).foregroundStyle(NX.textTertiary)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p):
                            guard let frame = proxy.plotFrame else { return }
                            hover = proxy.value(atX: p.x - geo[frame].origin.x, as: Date.self)
                        case .ended:
                            hover = nil
                        }
                    }
            }
        }
        .accessibilityLabel(accessibility)
    }

    private var minimumBar: TimeInterval { domain.upperBound.timeIntervalSince(domain.lowerBound) / 250 }

    /// Values of each line nearest the pointer, the connection, and any span under it.
    private func readout(at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(date, format: .nxDateTime.weekday(.abbreviated).hour().minute()).font(NX.Font.captionMedium)
            ForEach(lines) { line in
                if let p = Self.nearest(line.points, to: date, within: gap) {
                    HStack(spacing: 5) {
                        Circle().fill(line.color).frame(width: 6, height: 6)
                        Text(line.label).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                        Spacer(minLength: NX.Space.s)
                        Text(scale.label(p.value)).font(NX.Font.captionMedium).monospacedDigit()
                    }
                }
            }
            if let band = bands.last(where: { $0.start <= date && date < $0.end }) {
                Text(band.state.title).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
            }
            ForEach(bars.filter { $0.start <= date && date <= $0.end }) { bar in
                Text(bar.title).font(NX.Font.captionMedium).foregroundStyle(bar.color)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minWidth: 150, alignment: .leading)
        .background(NX.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(NX.hairline))
        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
    }

    static func nearest(_ points: [MetricPoint], to date: Date, within gap: TimeInterval) -> MetricPoint? {
        var lo = 0, hi = points.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].date < date { lo = mid + 1 } else { hi = mid }
        }
        let candidates = [lo - 1, lo].filter { points.indices.contains($0) }.map { points[$0] }
        guard let best = candidates.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }),
              abs(best.date.timeIntervalSince(date)) <= gap else { return nil }
        return best
    }
}

/// Where latency would be, while quality checks are off: what turning them on sends.
struct NetworkQualityOffView: View {
    var height: CGFloat
    var staticRender = false
    var turnOn: () -> Void

    var body: some View {
        VStack(spacing: NX.Space.s) {
            Image(systemName: "stopwatch")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(NX.textTertiary)
            Text(L("Quality checks are off")).font(NX.Font.cardTitle)
            Text(L("Turn them on to measure latency to your router and the internet. Each round sends one ICMP echo and one TCP handshake per reference, about %@ an hour with two references.",
                   NXFormat.dataAmount(QualitySent.hourlyBytes(targets: 2, interval: 10))))
                .font(NX.Font.callout).foregroundStyle(NX.textSecondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            if staticRender {
                Text(L("Turn on quality checks…")).font(NX.Font.bodyMedium).foregroundStyle(.white)
                    .padding(.horizontal, NX.Space.m).padding(.vertical, 5)
                    .background(NX.accent, in: Capsule())
            } else {
                Button(L("Turn on quality checks…"), action: turnOn).buttonStyle(.borderedProminent).controlSize(.regular)
            }
        }
        .frame(maxWidth: .infinity, minHeight: height)
        .background(NX.track.opacity(0.4), in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
    }
}

// MARK: - What happened

/// Outages, slow spells and weak signal in the range, newest first, grouped by day. Changes of
/// network are marked on the timeline and only counted here.
struct NetworkEpisodeList: View {
    var episodes: [NetworkEpisode]
    var selection: String?
    var now: Date
    var limit = 40
    /// Shown before "Show all": a week can hold dozens; the newest matter most.
    var collapsedCount = 8
    @State private var expanded = false
    /// False before anything was recorded in the period: "nothing happened" would be a claim.
    var recorded = true
    /// False when no quality check ran in the period: slowness could not have been noticed.
    var measured = true
    var select: (NetworkEpisode) -> Void

    static func listed(_ episodes: [NetworkEpisode]) -> [NetworkEpisode] { episodes.filter(\.kind.isSpan) }

    private struct Day: Identifiable {
        var id: Date
        var episodes: [NetworkEpisode]
    }

    var body: some View {
        let listed = Self.listed(episodes)
        let shown = Array(listed.reversed().prefix(expanded ? limit : collapsedCount))
        let days = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.start) }
            .map { Day(id: $0.key, episodes: $0.value.sorted { $0.start > $1.start }) }
            .sorted { $0.id > $1.id }
        let changes = episodes.count - listed.count
        VStack(alignment: .leading, spacing: NX.Space.s) {
            if listed.isEmpty {
                Label(!recorded ? L("Nothing recorded in this period yet.")
                      : measured ? L("No outages or slow spells in this period.")
                      : L("No outages in this period. Quality checks were off, so speed was not measured."),
                      systemImage: recorded ? "checkmark.circle" : "clock")
                    .font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                    .padding(.vertical, NX.Space.s)
            }
            ForEach(days) { day in
                VStack(alignment: .leading, spacing: 2) {
                    Text(dayTitle(day.id)).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary).padding(.leading, NX.Space.s)
                    ForEach(day.episodes) { e in
                        row(e)
                            .background(selection == e.id ? NX.selection : .clear, in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
                            .hoverHighlight()
                            .clickable { select(e) }
                    }
                }
            }
            HStack(spacing: NX.Space.m) {
                if listed.count > collapsedCount {
                    Text(expanded ? L("Show fewer") : L("Show all %@", String(min(listed.count, limit))))
                        .font(NX.Font.captionMedium).foregroundStyle(NX.accent)
                        .clickable { expanded.toggle() }
                }
                if (expanded && listed.count > limit) || changes > 0 {
                    Text([expanded && listed.count > limit ? L("%@ earlier not shown", String(listed.count - limit)) : nil,
                          changes > 0 ? L("%@ changes of network are marked on the timeline.", String(changes)) : nil]
                        .compactMap { $0 }.joined(separator: " "))
                        .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                }
            }
            .padding(.leading, NX.Space.s)
        }
    }

    private func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDate(day, inSameDayAs: now) { return L("Today") }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(day, inSameDayAs: y) { return L("Yesterday") }
        return day.formatted(.nxDateTime.weekday(.wide).month().day())
    }

    private func row(_ e: NetworkEpisode) -> some View {
        let time = Date.FormatStyle(locale: NXLocalization.shared.locale).hour().minute()
        return HStack(alignment: .center, spacing: NX.Space.m) {
            Image(systemName: e.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(e.tone.color)
                .frame(width: 28, height: 28)
                .background(e.tone.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(e.title).font(NX.Font.bodyMedium).lineLimit(1)
                Text(["\(e.start.formatted(time))–\(e.end.formatted(time))", e.detail].compactMap { $0 }.joined(separator: " · "))
                    .font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
            }
            Spacer(minLength: NX.Space.s)
            Text(NXFormat.seconds(e.duration)).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary).monospacedDigit()
        }
        .padding(.horizontal, NX.Space.s)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
