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

/// The middle of the month, day or hour of `date`: where its bar stands, and so where its name belongs.
/// A label centred between axis marks drifts away from the bar as soon as some marks are left out.
func slotMiddle(_ date: Date, _ unit: Calendar.Component) -> Date {
    guard let slot = Calendar.current.dateInterval(of: unit, for: date) else { return date }
    return slot.start.addingTimeInterval(slot.duration / 2)
}

/// Where the name of a date stands below a chart: under its time. Only at the very edges it grows inwards,
/// or it would be cut off.
func labelAnchor(_ date: Date?, in period: ClosedRange<Date>) -> UnitPoint {
    let span = period.upperBound.timeIntervalSince(period.lowerBound)
    guard let date, span > 0 else { return .top }
    let place = date.timeIntervalSince(period.lowerBound) / span
    return place > 0.93 ? .topTrailing : place < 0.07 ? .topLeading : .top
}

/// What a chart says about the place under the pointer.
struct ChartTip: View {
    var title: String
    var rows: [(name: String, value: String, color: Color?)]
    var width: CGFloat = 190

    var fullWidth: CGFloat { width + 20 }

    /// Narrower where there is little room beside what is pointed at.
    func fitting(_ room: CGFloat) -> ChartTip {
        ChartTip(title: title, rows: rows, width: min(width, max(100, room - 20)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary).monospacedDigit()
            ForEach(rows.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    if rows.contains(where: { $0.color != nil }) { RoundedRectangle(cornerRadius: 2).fill(rows[i].color ?? .clear).frame(width: 8, height: 8) }
                    Text(rows[i].name).foregroundStyle(NX.textSecondary)
                    Spacer(minLength: NX.Space.s)
                    Text(rows[i].value).fontWeight(.medium).monospacedDigit()
                }
                .font(NX.Font.callout)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.7).frame(width: width)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(NX.raised, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous).strokeBorder(NX.hairlineStrong))
        .shadow(color: .black.opacity(0.1), radius: 6, y: 2)
    }
}

extension View {
    /// Follows the pointer over a chart with dates along its base. The tip stands beside `mark`, on the
    /// side that has room, and hides nothing of what is pointed at.
    func chartPointer(_ date: Binding<Date?>, mark: Date?, gap: CGFloat = 12, tip: @escaping () -> ChartTip) -> some View {
        chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                    guard case .active(let p) = phase, let frame = proxy.plotFrame else { date.wrappedValue = nil; return }
                    date.wrappedValue = proxy.value(atX: p.x - geo[frame].minX, as: Date.self)
                }
                if let mark, let frame = proxy.plotFrame, let offset = proxy.position(forX: mark) {
                    // It may reach a little into the margins of the page.
                    let x = geo[frame].minX + offset, margin: CGFloat = 10, left = x - gap + margin, right = geo.size.width - x - gap + margin
                    let tip = tip().fitting(max(left, right))
                    tip.offset(x: tip.fullWidth <= right ? x + gap : max(-margin, x - gap - tip.fullWidth), y: geo[frame].minY)
                        .allowsHitTesting(false)
                }
            }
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
        let dates = series.flatMap(\.points).map(\.date)
        if let xDomain { return xDomain.fitted(to: dates.min()) }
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
                Text(L("Collecting data…")).font(NX.Font.callout).foregroundStyle(NX.textTertiary)
                    .frame(maxWidth: .infinity)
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
                            .foregroundStyle(LinearGradient(colors: [s.color.opacity(0.24), s.color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                    }
                    LineMark(x: .value("Time", p.date), y: .value(s.name, p.value), series: .value("Series", s.id))
                        .foregroundStyle(s.color)
                        .lineStyle(StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
                // Marks "now", so a short or flat line still reads as a live reading.
                if hoverDate == nil, let last = s.points.last {
                    PointMark(x: .value("Time", last.date), y: .value(s.name, last.value)).symbolSize(28).foregroundStyle(s.color)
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
            // Three lines are enough to read a height by; a percentage has them at 0, 50 and 100.
            AxisMarks(position: .leading, values: yDomain == 0...100 ? .stride(by: 50) : .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
                AxisValueLabel {
                    if let v = value.as(Double.self) { Text(style.axis(v)).font(.system(size: 10)).foregroundStyle(NX.textTertiary) }
                }
            }
        }
        .chartXAxis {
            if let stride = xStride, let x = resolvedX {
                AxisMarks(values: .stride(by: stride.component, count: stride.count)) { value in
                    AxisValueLabel(format: axisDateFormat, anchor: labelAnchor(value.as(Date.self), in: x)).font(.system(size: 10)).foregroundStyle(NX.textTertiary)
                }
            } else {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: axisDateFormat).font(.system(size: 10)).foregroundStyle(NX.textTertiary)
                }
            }
        }
        .chartPointer($hoverDate, mark: hoverDate) { tip(at: hoverDate ?? .distantPast) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(series.map { "\($0.name): \($0.points.last.map { style.format($0.value) } ?? L("no data"))" }.joined(separator: ", "))
    }

    /// Round tick intervals per range, so labels land on whole minutes/hours/days.
    private var xStride: (component: Calendar.Component, count: Int)? {
        guard let x = resolvedX else { return nil }
        let span = x.upperBound.timeIntervalSince(x.lowerBound)
        switch span {
        case ..<60: return (.second, 10)
        case ..<110: return (.second, 20)
        case ..<200: return (.second, 30)
        case ..<420: return (.minute, 1)
        case ..<1_200: return (.minute, 5)
        case ..<4_500: return (.minute, 15)
        case ..<25_000: return (.hour, 1)
        case ..<100_000: return (.hour, 6)
        default: return (.day, 1)
        }
    }

    private var axisDateFormat: Date.FormatStyle {
        resolvedX.map(TimeAxis.format) ?? .nxDateTime.hour().minute()
    }

    private func tip(at date: Date) -> ChartTip {
        let days = resolvedX.map { $0.upperBound.timeIntervalSince($0.lowerBound) > 80_000 } ?? false
        return ChartTip(
            title: days ? NXFormat.dateTime(date) : date.formatted(.nxDateTime.hour().minute().second()),
            rows: series.compactMap { s in nearest(s.points, to: date).map { (s.name, style.format($0.value), s.color) } }, width: 150)
    }
}

private struct OptionalXDomain: ViewModifier {
    var domain: ClosedRange<Date>?
    func body(content: Content) -> some View {
        if let domain { content.chartXScale(domain: domain) } else { content }
    }
}
