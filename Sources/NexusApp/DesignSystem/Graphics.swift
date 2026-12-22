import SwiftUI
import NexusCore

// Small graphics shared by the modules. Each one explains itself: a label or a date sits next to
// every mark, so none of them is ever just a line.

// MARK: - Days ahead

/// The coming days in one row, with whatever falls on each. Shows as many days as fit.
struct DayStrip<Mark: View>: View {
    var days = 14
    var now = Date()
    var column: CGFloat = 40
    var markHeight: CGFloat = 26
    @ViewBuilder var marks: (Date) -> Mark

    private var calendar: Calendar { NXLocalization.shared.calendar }

    var body: some View {
        GeometryReader { geo in
            let count = max(1, min(days, Int(geo.size.width / column)))
            HStack(alignment: .top, spacing: 0) {
                ForEach(0..<count, id: \.self) { i in
                    day(calendar.date(byAdding: .day, value: i, to: calendar.startOfDay(for: now)) ?? now, first: i == 0)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(height: 46 + markHeight)
    }

    private func day(_ date: Date, first: Bool) -> some View {
        let number = calendar.component(.day, from: date)
        let weekday = calendar.component(.weekday, from: date)
        return VStack(spacing: 4) {
            Text(number == 1 && !first ? calendar.shortStandaloneMonthSymbols[calendar.component(.month, from: date) - 1] : calendar.veryShortStandaloneWeekdaySymbols[weekday - 1])
                .font(.system(size: 10)).foregroundStyle(number == 1 && !first ? NX.textSecondary : NX.textTertiary).lineLimit(1).fixedSize()
                .frame(height: 12)
            Text("\(number)").font(first ? NX.Font.captionMedium : NX.Font.callout).monospacedDigit()
                .foregroundStyle(first ? NX.onAccent : calendar.isDateInWeekend(date) ? NX.textTertiary : NX.textPrimary)
                .frame(width: 24, height: 24)
                .background(first ? NX.accent : .clear, in: Circle())
            marks(date).frame(height: markHeight, alignment: .top)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(NXFormat.longDay(date))
    }
}

// MARK: - Shares

/// Parts of a whole as a ring. Point at a part to single it out; the list beside it carries the names.
struct ShareRing<Center: View>: View {
    struct Slice: Identifiable, Equatable {
        var id: String
        var value: Double
        var color: Color
    }

    var slices: [Slice]
    var lineWidth: CGFloat = 18
    @Binding var hovered: String?
    @ViewBuilder var center: Center

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height), radius = (size - lineWidth) / 2
            let arcs = arcs(gap: radius > 0 ? 2.5 / (2 * .pi * radius) : 0)
            ZStack {
                if arcs.isEmpty { Circle().inset(by: lineWidth / 2).stroke(NX.track, lineWidth: lineWidth) }
                ForEach(arcs, id: \.slice.id) { arc in
                    Circle().inset(by: lineWidth / 2)
                        .trim(from: arc.from, to: arc.to)
                        .stroke(arc.slice.color, lineWidth: lineWidth)
                        .rotationEffect(.degrees(-90))
                        .opacity(hovered == nil || hovered == arc.slice.id ? 1 : 0.35)
                }
                center.frame(maxWidth: size - lineWidth * 2 - 12)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .onContinuousHover { phase in
                guard case .active(let p) = phase else { hovered = nil; return }
                let dx = p.x - size / 2, dy = p.y - size / 2, distance = (dx * dx + dy * dy).squareRoot()
                guard distance > radius - lineWidth, distance < size / 2 + 4 else { hovered = nil; return }
                var turn = atan2(dx, -dy) / (2 * .pi)
                if turn < 0 { turn += 1 }
                hovered = arcs.first { turn >= $0.from && turn <= $0.to }?.slice.id ?? hovered
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .animation(.easeOut(duration: 0.15), value: hovered)
        .accessibilityHidden(true)
    }

    private func arcs(gap: Double) -> [(slice: Slice, from: Double, to: Double)] {
        let shown = slices.filter { $0.value > 0 }, total = shown.map(\.value).reduce(0, +)
        guard total > 0 else { return [] }
        var at = 0.0
        return shown.map { s in
            let from = at, part = s.value / total
            at += part
            let space = shown.count > 1 ? min(gap, part * 0.4) : 0
            return (s, from + space / 2, at - space / 2)
        }
    }
}

extension NX {
    /// Steps of the data hue for parts of a whole, the largest part first; the rest is grey.
    static func share(_ rank: Int) -> Color {
        let steps: [Color] = [
            .dynamic(light: 0x4153C9, dark: 0x9AA8FB), .dynamic(light: 0x6577E6, dark: 0x7889EE), .dynamic(light: 0x8D9BEF, dark: 0x5B6BCC),
            .dynamic(light: 0xB2BCF5, dark: 0x4654A1), .dynamic(light: 0xD0D7FA, dark: 0x363F77),
        ]
        return rank < steps.count ? steps[rank] : unknown.opacity(0.45)
    }
}

// MARK: - Intensity over time

/// Several like things over the same period, one row each: the stronger the colour, the higher the
/// load. Eight devices stay readable where eight lines would tangle. Pointing at a moment shows its values.
struct IntensityRows: View {
    struct Row: Identifiable {
        var id: String
        var name: String
        var points: [MetricPoint]
        var latest: Double?
    }

    var rows: [Row]
    var domain: ClosedRange<Date>
    /// Where the pointer is, as a fraction of the period.
    @State private var pointer: Double?

    var body: some View {
        let shown = domain.fitted(to: rows.compactMap(\.points.first?.date).min())
        let height: CGFloat = rows.count > 4 ? 16 : 22
        HStack(alignment: .top, spacing: NX.Space.m) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(rows) { Text($0.name).font(NX.Font.caption).foregroundStyle(NX.textSecondary).frame(height: height) }
            }
            GeometryReader { geo in
                let count = max(8, Int(geo.size.width / 9)), cell = geo.size.width / CGFloat(count)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows) { row in
                        let values = buckets(row.points, shown, count)
                        Canvas { context, size in
                            for (i, v) in values.enumerated() {
                                let rect = CGRect(x: CGFloat(i) * cell, y: 0, width: cell - 1.5, height: size.height)
                                context.fill(Path(roundedRect: rect, cornerRadius: 2.5), with: .color(v.map { NX.data.opacity(0.14 + 0.86 * min(1, $0 / 100)) } ?? NX.track.opacity(0.5)))
                            }
                        }
                        .frame(height: height)
                    }
                    axis(shown, width: geo.size.width)
                }
                .overlay(alignment: .topLeading) {
                    if let pointer {
                        RoundedRectangle(cornerRadius: 1).fill(NX.textPrimary.opacity(0.55)).frame(width: 1.5, height: CGFloat(rows.count) * (height + 4) - 4).offset(x: geo.size.width * pointer)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let p) = phase, geo.size.width > 0 { pointer = min(1, max(0, p.x / geo.size.width)) } else { pointer = nil }
                }
            }
            VStack(alignment: .trailing, spacing: 4) {
                ForEach(rows) { row in
                    Text(value(row, shown).map { "\(Int($0.rounded()))%" } ?? "—").font(NX.Font.captionMedium).monospacedDigit().frame(height: height)
                }
            }
            .frame(width: 36, alignment: .trailing)
        }
        .frame(height: CGFloat(rows.count) * (height + 4) + 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rows.map { "\($0.name): \($0.latest.map { "\(Int($0))%" } ?? "—")" }.joined(separator: ", "))
    }

    private func axis(_ domain: ClosedRange<Date>, width: CGFloat) -> some View {
        let format = TimeAxis.format(domain)
        return ZStack(alignment: .topLeading) {
            if let pointer {
                Text(date(at: pointer, domain).formatted(format)).foregroundStyle(NX.textPrimary).fixedSize()
                    .position(x: min(max(24, width * pointer), max(24, width - 24)), y: 7)
            } else {
                HStack {
                    Text(domain.lowerBound.formatted(format))
                    Spacer()
                    Text(L("Now"))
                }
                .foregroundStyle(NX.textTertiary)
            }
        }
        .font(.system(size: 10)).monospacedDigit().frame(height: 14)
    }

    private func date(at fraction: Double, _ domain: ClosedRange<Date>) -> Date {
        domain.lowerBound.addingTimeInterval(domain.upperBound.timeIntervalSince(domain.lowerBound) * fraction)
    }

    private func value(_ row: Row, _ domain: ClosedRange<Date>) -> Double? {
        guard let pointer else { return row.latest }
        let at = date(at: pointer, domain)
        guard let p = row.points.min(by: { abs($0.date.timeIntervalSince(at)) < abs($1.date.timeIntervalSince(at)) }),
              abs(p.date.timeIntervalSince(at)) <= max(90, domain.upperBound.timeIntervalSince(domain.lowerBound) / 40) else { return nil }
        return p.value
    }

    /// Mean per cell. A gap no longer than the sampling interval is bridged, longer ones stay empty.
    private func buckets(_ points: [MetricPoint], _ domain: ClosedRange<Date>, _ count: Int) -> [Double?] {
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        var sums = [Double](repeating: 0, count: count), n = [Int](repeating: 0, count: count)
        for p in points {
            let i = Int(p.date.timeIntervalSince(domain.lowerBound) / span * Double(count))
            guard i >= 0, i <= count else { continue }
            sums[min(i, count - 1)] += p.value; n[min(i, count - 1)] += 1
        }
        var result = zip(sums, n).map { $1 > 0 ? $0 / Double($1) : nil as Double? }
        let steps = zip(points, points.dropFirst()).map { $1.date.timeIntervalSince($0.date) }.sorted()
        let interval = steps.isEmpty ? 60 : steps[steps.count / 2]
        let bridge = Int((interval * 1.6 / (span / Double(count))).rounded(.up))
        var last: Int?
        for i in result.indices {
            guard result[i] != nil else { continue }
            if let last, i - last > 1, i - last <= bridge { for k in (last + 1)..<i { result[k] = result[last] } }
            last = i
        }
        if let last, last < count - 1, count - 1 - last <= bridge { for k in (last + 1)..<count { result[k] = result[last] } }
        return result
    }
}

// MARK: - Activity

/// Weeks of activity, one square a day, newest on the right.
struct ActivityGrid: View {
    var counts: [Date: Int]
    var weeks = 18
    var now = Date()

    private var calendar: Calendar { NXLocalization.shared.calendar }

    var body: some View {
        let today = calendar.startOfDay(for: now)
        let offset = (calendar.component(.weekday, from: today) - calendar.firstWeekday + 7) % 7
        let start = calendar.date(byAdding: .day, value: -offset - (weeks - 1) * 7, to: today) ?? today
        let peak = max(3, counts.values.max() ?? 0)
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(0..<weeks, id: \.self) { w in
                let first = calendar.date(byAdding: .day, value: w * 7, to: start) ?? start
                VStack(alignment: .leading, spacing: 3) {
                    // A month is named above the week it begins in.
                    Text(calendar.component(.day, from: first) <= 7 ? calendar.shortStandaloneMonthSymbols[calendar.component(.month, from: first) - 1] : " ")
                        .font(.system(size: 9)).foregroundStyle(NX.textTertiary).fixedSize().frame(width: 12, height: 12, alignment: .leading)
                    ForEach(0..<7, id: \.self) { d in
                        let day = calendar.date(byAdding: .day, value: d, to: first) ?? first
                        let n = counts[day] ?? 0
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(n == 0 ? NX.track.opacity(0.7) : NX.data.opacity(0.3 + 0.7 * min(1, Double(n) / Double(peak))))
                            .frame(width: 12, height: 12)
                            .opacity(day > today ? 0 : 1)
                            .help(day > today ? "" : "\(NXFormat.longDay(day)) · \(n)")
                    }
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(L("Active on %@ days in the last %@ weeks", counts.filter { $0.key >= start && $0.value > 0 }.count, weeks))
    }
}

// MARK: - Milestones

/// The way to the dates that matter, true to scale: how far along today is and how much room is left.
struct MilestoneLine: View {
    struct Stop: Identifiable {
        var id: UUID
        var title: String
        var date: Date
        var reached: Bool
    }

    var start: Date
    var stops: [Stop]
    var now = Date()

    var body: some View {
        let end = max(stops.map(\.date).max() ?? now, now.addingTimeInterval(86_400))
        GeometryReader { geo in
            let span = max(1, end.timeIntervalSince(start)), inset: CGFloat = 7
            let x = { (d: Date) in inset + (geo.size.width - inset * 2) * CGFloat(min(1, max(0, d.timeIntervalSince(start) / span))) }
            let places = labels(stops.map { (x($0.date), width($0)) }, in: geo.size.width)
            ZStack(alignment: .topLeading) {
                Capsule().fill(NX.data.opacity(0.22)).frame(height: 4).offset(y: 23)
                Capsule().fill(NX.data).frame(width: x(now), height: 4).offset(y: 23)
                Text(L("Today")).font(.system(size: 10, weight: .medium)).foregroundStyle(NX.accent).fixedSize()
                    .frame(width: 60).offset(x: min(max(0, x(now) - 30), geo.size.width - 60))
                RoundedRectangle(cornerRadius: 1).fill(NX.accent).frame(width: 2, height: 10).offset(x: x(now) - 1, y: 14)
                ForEach(Array(stops.enumerated()), id: \.element.id) { i, stop in
                    let late = !stop.reached && stop.date < Calendar.current.startOfDay(for: now)
                    Circle().fill(stop.reached ? NX.data : NX.canvas).overlay(Circle().strokeBorder(late ? NX.critical : NX.data, lineWidth: 2.5))
                        .frame(width: 14, height: 14).offset(x: x(stop.date) - 7, y: 18)
                    VStack(alignment: places[i].side.horizontal, spacing: 1) {
                        Text(stop.title).font(NX.Font.captionMedium)
                        Text(caption(stop)).font(NX.Font.caption).foregroundStyle(late ? NX.critical : NX.textTertiary)
                    }
                    .lineLimit(1)
                    .frame(width: places[i].width, alignment: places[i].side)
                    .offset(x: places[i].x, y: 40)
                    .help("\(stop.title) · \(NXFormat.fullDay(stop.date))")
                }
            }
        }
        .frame(height: 72)
        .accessibilityElement()
        .accessibilityLabel(stops.map { "\($0.title), \(caption($0))" }.joined(separator: "; "))
    }

    private func caption(_ stop: Stop) -> String {
        let c = Calendar.current
        let days = c.dateComponents([.day], from: c.startOfDay(for: now), to: c.startOfDay(for: stop.date)).day ?? 0
        if stop.reached { return NXFormat.day(stop.date) }
        return NXFormat.day(stop.date) + " · " + (days < 0 ? L("%@ days late", -days) : days == 0 ? L("Today") : LP("%@ day", "%@ days", days))
    }

    private func width(_ stop: Stop) -> CGFloat {
        let title = (stop.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]).width
        let detail = (caption(stop) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
        return min(160, ceil(max(title, detail)) + 6)
    }

    /// Labels sit centred under their stops, stay inside the edges, and make room for their neighbours.
    private func labels(_ stops: [(x: CGFloat, width: CGFloat)], in total: CGFloat) -> [(x: CGFloat, width: CGFloat, side: Alignment)] {
        let gap: CGFloat = 10
        var places = stops.map { s -> (x: CGFloat, width: CGFloat, side: Alignment) in
            let w = min(s.width, total), x = s.x - w / 2
            if x < 0 { return (0, w, .leading) }
            if x + w > total { return (total - w, w, .trailing) }
            return (x, w, .center)
        }
        for i in places.indices.dropLast().reversed() {
            places[i].x = min(places[i].x, places[i + 1].x - gap - places[i].width)
        }
        for i in places.indices {
            let left = i == 0 ? 0 : places[i - 1].x + places[i - 1].width + gap
            guard places[i].x < left else { continue }
            let right = places[i].x + places[i].width
            places[i].width = max(0, right - left)
            places[i].x = left
        }
        return places
    }
}

// MARK: - Time

/// Round intervals and matching labels for a time axis.
enum TimeAxis {
    static func format(_ domain: ClosedRange<Date>) -> Date.FormatStyle {
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        if span > 86_400 * 2 { return .nxDateTime.month(.abbreviated).day() }
        return span < 200 ? .nxDateTime.hour().minute().second() : .nxDateTime.hour().minute()
    }
}

extension ClosedRange<Date> {
    /// While only a little has been collected, the axis shows the last half, quarter or eighth of the
    /// range. Otherwise the first minutes are a speck at the right edge of an empty chart.
    func fitted(to first: Date?) -> ClosedRange<Date> {
        guard let first, first > lowerBound, first < upperBound else { return self }
        let span = upperBound.timeIntervalSince(lowerBound), needed = upperBound.timeIntervalSince(first)
        guard let part = [0.125, 0.25, 0.5].first(where: { needed <= span * $0 }) else { return self }
        return upperBound.addingTimeInterval(-span * part)...upperBound
    }
}
