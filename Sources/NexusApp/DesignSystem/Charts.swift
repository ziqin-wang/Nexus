import SwiftUI
import Charts
import NexusCore

struct ChartSeries: Identifiable {
    var id: String
    var name: String
    var color: Color
    var points: [MetricPoint]
}

enum ValueStyle {
    case percent
    case bytes
    case rate
    case milliseconds
    case watts
    case number(String)

    func format(_ v: Double) -> String {
        switch self {
        case .percent: return "\(Int(v.rounded()))%"
        case .bytes: return NXFormat.bytes(v)
        case .rate: return NXFormat.rate(v)
        case .milliseconds: return NXFormat.milliseconds(v)
        case .watts: return NXFormat.watts(v)
        case .number(let unit): return NXFormat.number(v) + (unit.isEmpty ? "" : " \(unit)")
        }
    }

    func axis(_ v: Double) -> String {
        switch self {
        case .percent: return "\(Int(v))%"
        case .bytes: return v < 1 ? "0" : NXFormat.bytes(v, style: .decimal)
        case .rate: return v < 1 ? "0" : NXFormat.rate(v)
        case .milliseconds: return "\(Int(v)) ms"
        case .watts: return "\(Int(v)) W"
        case .number: return NXFormat.compact(v)
        }
    }
}

/// Line chart for time series with a crosshair + tooltip on hover, a recessive grid and
/// a stable domain so streaming updates do not cause layout jumps.
struct TimeSeriesChart: View {
    var series: [ChartSeries]
    var style: ValueStyle = .percent
    var yDomain: ClosedRange<Double>? = nil
    var xDomain: ClosedRange<Date>? = nil
    var showArea = true
    var showLegend = true
    var height: CGFloat = 180

    @State private var hoverDate: Date?

    private var resolvedY: ClosedRange<Double> {
        if let yDomain { return yDomain }
        let maxValue = series.flatMap(\.points).map(\.value).max() ?? 1
        return 0...max(1, maxValue * 1.15)
    }

    private var resolvedX: ClosedRange<Date>? {
        if let xDomain { return xDomain }
        let dates = series.flatMap(\.points).map(\.date)
        guard let lo = dates.min(), let hi = dates.max(), hi > lo else { return nil }
        return lo...hi
    }

    private func nearest(_ points: [MetricPoint], to date: Date) -> MetricPoint? {
        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NX.Space.s) {
            if showLegend && series.count > 1 {
                FlowLayout(spacing: NX.Space.m) {
                    ForEach(series) { s in
                        LegendSwatch(color: s.color, label: s.name, value: s.points.last.map { style.format($0.value) })
                            .fixedSize()
                    }
                }
            }
            if series.allSatisfy({ $0.points.count < 2 }) {
                ZStack {
                    RoundedRectangle(cornerRadius: NX.Radius.medium).fill(NX.track.opacity(0.5))
                    Label(L("Collecting data…"), systemImage: "waveform.path.ecg").font(NX.Font.callout).foregroundStyle(NX.textTertiary)
                }
                .frame(height: height)
            } else {
                chart.frame(height: height)
            }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(series) { s in
                ForEach(s.points) { p in
                    if showArea && series.count == 1 {
                        AreaMark(x: .value("Time", p.date), yStart: .value("Base", resolvedY.lowerBound), yEnd: .value(s.name, p.value))
                            .foregroundStyle(LinearGradient(colors: [s.color.opacity(0.22), s.color.opacity(0.01)], startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                    }
                    LineMark(x: .value("Time", p.date), y: .value(s.name, p.value), series: .value("Series", s.id))
                        .foregroundStyle(s.color)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
            }
            if let hoverDate {
                RuleMark(x: .value("Time", hoverDate))
                    .foregroundStyle(NX.hairlineStrong)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                ForEach(series) { s in
                    if let p = nearest(s.points, to: hoverDate) {
                        PointMark(x: .value("Time", p.date), y: .value(s.name, p.value))
                            .symbolSize(60)
                            .foregroundStyle(s.color)
                    }
                }
            }
        }
        .chartYScale(domain: resolvedY)
        .modifier(OptionalXDomain(domain: resolvedX))
        .chartXScale(range: .plotDimension(startPadding: 0, endPadding: 6))
        .chartLegend(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
                AxisValueLabel {
                    if let v = value.as(Double.self) { Text(style.axis(v)).font(.system(size: 10)).foregroundStyle(NX.textTertiary) }
                }
            }
        }
        .chartXAxis {
            if let stride = xStride {
                AxisMarks(values: .stride(by: stride.component, count: stride.count)) { value in
                    // The last label is right-aligned to its tick so it never clips at the plot edge.
                    AxisValueLabel(format: axisDateFormat, anchor: value.index == value.count - 1 ? .topTrailing : .top)
                        .font(.system(size: 10)).foregroundStyle(NX.textTertiary)
                }
            } else {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: axisDateFormat).font(.system(size: 10)).foregroundStyle(NX.textTertiary)
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let frame = proxy.plotFrame else { return }
                            let x = location.x - geo[frame].origin.x
                            hoverDate = proxy.value(atX: x, as: Date.self)
                        case .ended:
                            hoverDate = nil
                        }
                    }
                if let hoverDate, let frame = proxy.plotFrame, let xPos = proxy.position(forX: hoverDate) {
                    let plot = geo[frame]
                    tooltip(for: hoverDate)
                        .fixedSize()
                        .position(x: min(max(plot.minX + xPos, plot.minX + 70), plot.maxX - 70), y: plot.minY + 24)
                        .allowsHitTesting(false)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(series.map { "\($0.name): \($0.points.last.map { style.format($0.value) } ?? L("no data"))" }.joined(separator: ", "))
    }

    /// Round tick intervals per range, so labels land on whole minutes/hours/days.
    private var xStride: (component: Calendar.Component, count: Int)? {
        guard let x = resolvedX else { return nil }
        let span = x.upperBound.timeIntervalSince(x.lowerBound)
        switch span {
        case ..<420: return (.minute, 1)
        case ..<1_200: return (.minute, 5)
        case ..<4_500: return (.minute, 15)
        case ..<25_000: return (.hour, 1)
        case ..<100_000: return (.hour, 6)
        default: return (.day, 1)
        }
    }

    private var axisDateFormat: Date.FormatStyle {
        guard let x = resolvedX else { return .nxDateTime.hour().minute() }
        let span = x.upperBound.timeIntervalSince(x.lowerBound)
        if span > 86_400 * 2 { return .nxDateTime.month(.abbreviated).day() }
        return .nxDateTime.hour().minute()
    }

    private func tooltip(for date: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(date, format: .nxDateTime.hour().minute().second()).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
            ForEach(series) { s in
                if let p = nearest(s.points, to: date) {
                    HStack(spacing: 5) {
                        Circle().fill(s.color).frame(width: 6, height: 6)
                        if series.count > 1 { Text(s.name).font(NX.Font.caption).foregroundStyle(NX.textSecondary) }
                        Text(style.format(p.value)).font(NX.Font.captionMedium).monospacedDigit()
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(NX.hairline))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

private struct OptionalXDomain: ViewModifier {
    var domain: ClosedRange<Date>?
    func body(content: Content) -> some View {
        if let domain { content.chartXScale(domain: domain) } else { content }
    }
}

/// Compact trend line without axes, for tiles and table rows.
struct Sparkline: View {
    var points: [MetricPoint]
    var color: Color = NX.accent
    var domain: ClosedRange<Double>? = nil
    var height: CGFloat = 28
    var fill = true

    var body: some View {
        Group {
            if points.count >= 2 {
                Chart(points) { p in
                    if fill {
                        AreaMark(x: .value("t", p.date), yStart: .value("b", domain?.lowerBound ?? 0), yEnd: .value("v", p.value))
                            .foregroundStyle(LinearGradient(colors: [color.opacity(0.2), color.opacity(0)], startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                    }
                    LineMark(x: .value("t", p.date), y: .value("v", p.value))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .interpolationMethod(.monotone)
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartLegend(.hidden)
                .chartYScale(domain: domain ?? (0...max(1, (points.map(\.value).max() ?? 1) * 1.1)))
            } else {
                Rectangle().fill(.clear)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Stat line under charts: current / average / peak.
struct SeriesStatsRow: View {
    var stats: SeriesStatistics
    var style: ValueStyle

    var body: some View {
        HStack(spacing: NX.Space.l) {
            stat(L("Now"), stats.latest)
            stat(L("Average"), stats.average)
            stat(L("Peak"), stats.peak)
            stat(L("Low"), stats.minimum)
            Spacer()
        }
    }

    private func stat(_ label: String, _ v: Double?) -> some View {
        HStack(spacing: 4) {
            Text(label).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            Text(v.map(style.format) ?? "—").font(NX.Font.captionMedium).monospacedDigit()
        }
    }
}
