import SwiftUI
import Charts
import NexusCore

// MARK: - Calendar

/// Every charge on its day. Past months show what was paid, coming ones what is due.
struct SubscriptionCalendar: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var month = Date()

    private var calendar: Calendar { NXLocalization.shared.calendar }

    var body: some View {
        let now = container.now, start = calendar.dateInterval(of: .month, for: month)?.start ?? month
        let end = calendar.date(byAdding: .month, value: 1, to: start) ?? start
        let subs = container.workspace.subscriptions.subscriptions
        let charges = SubscriptionMath.charges(subs, from: start, to: end, now: now, calendar: calendar).filter { $0.date < end }
        let byDay = Dictionary(grouping: charges) { calendar.startOfDay(for: $0.date) }
        let lead = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        let days = calendar.range(of: .day, in: .month, for: start)?.count ?? 30
        let weeks = (lead + days + 6) / 7
        VStack(spacing: 0) {
            header(start, charges, current: calendar.isDate(start, equalTo: now, toGranularity: .month))
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    Text(calendar.shortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + i) % 7]).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8)
                }
            }
            .padding(.bottom, 4)
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(0..<weeks, id: \.self) { w in
                    GridRow {
                        ForEach(0..<7, id: \.self) { d in
                            let n = w * 7 + d - lead
                            let day = calendar.date(byAdding: .day, value: n, to: start) ?? start
                            DayCell(day: day, inMonth: (0..<days).contains(n), isToday: calendar.isDateInToday(day), isPast: day < calendar.startOfDay(for: now),
                                    charges: (0..<days).contains(n) ? byDay[day] ?? [] : [])
                                .overlay(alignment: .trailing) { if d < 6 { Rectangle().fill(NX.hairline).frame(width: 1) } }
                        }
                    }
                    .overlay(alignment: .top) { Rectangle().fill(NX.hairline).frame(height: 1) }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, NX.Space.xl)
        .padding(.top, NX.Space.l + 4)
        .padding(.bottom, NX.Space.m)
        .background(NX.canvas)
    }

    private func header(_ start: Date, _ charges: [SubscriptionMath.Charge], current: Bool) -> some View {
        let due = charges.filter(\.isDue), paid = charges.filter(\.isPaid)
        /// The running month says how much of it is still to come.
        let rest = !current || paid.isEmpty ? "" : " · " + (due.isEmpty ? L("all paid") : L("%@ still due", total(due)))
        return HStack(alignment: .firstTextBaseline, spacing: NX.Space.m) {
            Text(NXFormat.monthYear(start)).font(NX.Font.pageTitle).contentTransition(.numericText())
            Text(due.isEmpty && paid.isEmpty ? L("No charges") : total(charges) + rest).font(NX.Font.body).foregroundStyle(NX.textSecondary).monospacedDigit()
            Spacer()
            HStack(spacing: 2) {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }.keyboardShortcut(.leftArrow, modifiers: .command).accessibilityLabel(L("Previous month"))
                Button(L("Today")) { month = .now }.disabled(calendar.isDate(month, equalTo: .now, toGranularity: .month))
                Button { step(1) } label: { Image(systemName: "chevron.right") }.keyboardShortcut(.rightArrow, modifiers: .command).accessibilityLabel(L("Next month"))
            }
            .buttonStyle(.quiet)
        }
        .padding(.bottom, NX.Space.l)
    }

    private func step(_ n: Int) { month = calendar.date(byAdding: .month, value: n, to: calendar.dateInterval(of: .month, for: month)?.start ?? month) ?? month }

    /// One figure where rates allow it, otherwise one per currency.
    private func total(_ charges: [SubscriptionMath.Charge]) -> String {
        let summary = container.workspace.subscriptions.summary(rates: container.settings.exchangeRates)
        var sums: [String: Decimal] = [:]
        for c in charges where !c.isExpiry {
            if let v = summary.converted(c.amount, c.currency) { sums[summary.currency, default: 0] += v } else { sums[c.currency, default: 0] += c.amount }
        }
        return sums.sorted { $0.key < $1.key }.map { NXFormat.currency($0.value, code: $0.key) }.joined(separator: " + ")
    }
}

private struct DayCell: View {
    var day: Date
    var inMonth: Bool
    var isToday: Bool
    var isPast: Bool
    var charges: [SubscriptionMath.Charge]
    @State private var showingAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(NXLocalization.shared.calendar.component(.day, from: day))")
                .font(isToday ? NX.Font.captionMedium : NX.Font.caption).monospacedDigit()
                .foregroundStyle(isToday ? NX.onAccent : inMonth ? NX.textSecondary : NX.textTertiary.opacity(0.6))
                .frame(minWidth: 20, minHeight: 20)
                .background(isToday ? NX.accent : .clear, in: Circle())
                .padding(.leading, 2)
            ViewThatFits(in: .vertical) {
                entries(charges.count)
                entries(3)
                entries(2)
                entries(1)
                entries(0)
            }
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, minHeight: 54, maxHeight: .infinity, alignment: .topLeading)
    }

    private func entries(_ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(charges.prefix(n)) { ChargeEntry(charge: $0, isPast: isPast) }
            if charges.count > n {
                Button(L("%@ more", "\(charges.count - n)")) { showingAll = true }
                    .buttonStyle(.plain).font(NX.Font.caption).foregroundStyle(NX.textSecondary).padding(.leading, 6)
                    .popover(isPresented: $showingAll) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(NXFormat.longDay(day)).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
                            ForEach(charges) { ChargeEntry(charge: $0, isPast: isPast) }
                        }
                        .padding(NX.Space.m).frame(width: 230)
                        .panelSurface()
                    }
            }
        }
    }
}

private struct ChargeEntry: View {
    var charge: SubscriptionMath.Charge
    var isPast: Bool
    @Environment(Router.self) private var router

    var body: some View {
        let s = charge.subscription, amount = charge.isExpiry ? L("Expires") : NXFormat.currency(charge.amount, code: charge.currency)
        Button { router.subscriptions.selection = s.id } label: {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 1.5).fill(s.color).frame(width: 3, height: 12)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        Text(s.name).foregroundStyle(NX.textPrimary)
                        Spacer(minLength: 0)
                        Text(amount).foregroundStyle(NX.textSecondary).monospacedDigit()
                    }
                    Text(s.name).foregroundStyle(NX.textPrimary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(NX.Font.caption).lineLimit(1)
            .padding(.horizontal, 4)
            .frame(height: 19)
            .opacity(isPast || charge.isPaid ? 0.6 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(radius: 4, selected: router.subscriptions.selection == s.id)
        .help("\(s.name) · \(amount)")
        .accessibilityLabel("\(s.name), \(amount)")
    }
}

// MARK: - Analysis

struct SubscriptionAnalysis: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    private struct Change: Identifiable {
        var subscription: Subscription, from: PricePoint, to: PricePoint
        var id: String { "\(subscription.id)-\(to.date.timeIntervalSince1970)" }
    }

    var body: some View {
        let store = container.workspace.subscriptions
        let summary = store.summary(rates: container.settings.exchangeRates)
        let current = store.subscriptions.filter { $0.status(now: container.now) == .active }
        let ranked = current.compactMap { s in summary.converted(SubscriptionMath.yearlyCost(s), s.currency).map { (s, $0) } }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        Page(maxWidth: 980, spacing: 32) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                SectionTitle(title: L("Month by Month")) {
                    HStack(spacing: NX.Space.m) {
                        legend(NX.data, L("Paid"))
                        legend(NX.dataSoft, L("Expected"))
                    }
                }
                SpendingChart(months: summary.months, currency: summary.currency)
                if !summary.missingRates.isEmpty {
                    Text(L("Without amounts in %@", summary.missingRates.joined(separator: ", "))).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 48) { categories(summary).frame(minWidth: 400); ranking(ranked, summary).frame(minWidth: 320) }
                VStack(alignment: .leading, spacing: 32) { categories(summary); ranking(ranked, summary) }
            }
            changes(store.subscriptions)
        }
    }

    private func legend(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
            Text(label).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
        }
    }

    @State private var category: String?

    /// The five largest categories keep a colour of their own, the rest share one.
    @ViewBuilder private func categories(_ summary: SubscriptionSummary) -> some View {
        let all = summary.categories, top = all.count > 6 ? Array(all.prefix(5)) : all
        let rest = all.dropFirst(top.count)
        let parts = top.map { (id: $0.name, name: L($0.name), monthly: $0.monthly, fraction: $0.fraction) }
            + (rest.isEmpty ? [] : [(id: "rest", name: LP("%@ more category", "%@ more categories", rest.count), monthly: rest.map(\.monthly).reduce(0, +), fraction: rest.map(\.fraction).reduce(0, +))])
        VStack(alignment: .leading, spacing: NX.Space.m) {
            SectionTitle(title: L("By Category"), detail: L("per month"))
            if parts.isEmpty { Text(L("Nothing is being charged.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary) } else {
                HStack(alignment: .center, spacing: NX.Space.xl) {
                    ShareRing(slices: parts.enumerated().map { .init(id: $1.id, value: $1.fraction, color: $1.id == "rest" ? NX.share(9) : NX.share($0)) }, hovered: $category) {
                        let shown = parts.first { $0.id == category }
                        VStack(spacing: 1) {
                            Text(shown.map { NXFormat.percent($0.fraction) } ?? NXFormat.currency(summary.monthly.rounded(), code: summary.currency, digits: 0))
                                .font(NX.Font.metricS).lineLimit(1).minimumScaleFactor(0.6)
                            Text(shown?.name ?? L("per month")).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
                        }
                    }
                    .frame(width: 148)
                    VStack(spacing: 0) {
                        ForEach(Array(parts.enumerated()), id: \.element.id) { i, c in
                            HStack(spacing: NX.Space.s) {
                                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(c.id == "rest" ? NX.share(9) : NX.share(i)).frame(width: 10, height: 10)
                                Text(c.name).lineLimit(1)
                                Spacer(minLength: 4)
                                Text(NXFormat.percent(c.fraction)).foregroundStyle(NX.textTertiary)
                                Text(NXFormat.currency(c.monthly, code: summary.currency)).frame(width: 76, alignment: .trailing)
                            }
                            .font(NX.Font.callout).monospacedDigit()
                            .padding(.horizontal, 6).frame(height: 27)
                            .background(category == c.id ? NX.hover : .clear, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
                            .contentShape(Rectangle())
                            .onHover { category = $0 ? c.id : nil }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func ranking(_ list: [(Subscription, Decimal)], _ summary: SubscriptionSummary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionTitle(title: L("Most Expensive"), detail: L("per year"))
            ForEach(list.prefix(8), id: \.0.id) { s, yearly in
                Button { router.subscriptions.selection = s.id } label: {
                    HStack(spacing: 10) {
                        Monogram(name: s.name, color: s.color, size: 22)
                        Text(s.name).font(NX.Font.callout).lineLimit(1)
                        Spacer()
                        Text(NXFormat.currency(yearly.rounded(), code: summary.currency)).font(NX.Font.callout).monospacedDigit()
                    }
                    .padding(.horizontal, 8).frame(height: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain).hoverHighlight(radius: NX.Radius.small, selected: router.subscriptions.selection == s.id).padding(.horizontal, -8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func changes(_ subs: [Subscription]) -> some View {
        let all = subs.flatMap { s in
            let points = s.priceHistory.sorted { $0.date < $1.date }
            return zip(points, points.dropFirst()).filter { $0.amount != $1.amount && ($0.currency ?? s.currency) == ($1.currency ?? s.currency) }.map { Change(subscription: s, from: $0, to: $1) }
        }.sorted { $0.to.date > $1.to.date }
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                SectionTitle(title: L("Price Changes"))
                ForEach(all.prefix(12)) { c in
                    let code = c.to.currency ?? c.subscription.currency, up = c.to.amount > c.from.amount
                    HStack(spacing: 10) {
                        Image(systemName: up ? "arrow.up.right" : "arrow.down.right").font(.system(size: 11)).foregroundStyle(up ? NX.warning : NX.goodText).frame(width: 22)
                        Text(c.subscription.name).lineLimit(1)
                        Text("\(NXFormat.currency(c.from.amount, code: code)) → \(NXFormat.currency(c.to.amount, code: code))").foregroundStyle(NX.textSecondary)
                        if c.from.amount > 0 { Text(NXFormat.signedPercent(((c.to.amount - c.from.amount) / c.from.amount).doubleValue, digits: 0)).foregroundStyle(NX.textTertiary) }
                        Spacer()
                        Text(NXFormat.fullDay(c.to.date)).foregroundStyle(NX.textTertiary)
                    }
                    .font(NX.Font.callout).monospacedDigit().frame(height: 30)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// Eleven months back, this one and eleven ahead.
private struct SpendingChart: View {
    var months: [SubscriptionSummary.Month]
    var currency: String
    @Environment(AppContainer.self) private var container
    @State private var hovered: Date?

    var body: some View {
        let selected = hovered.flatMap { h in months.first { Calendar.current.isDate($0.month, equalTo: h, toGranularity: .month) } }
        let top = max(1, months.map(\.total.doubleValue).max() ?? 1)
        // Every other month, counted so that the current one has its name.
        let current = months.firstIndex { Calendar.current.isDate($0.month, equalTo: container.now, toGranularity: .month) } ?? 0
        let named = months.indices.filter { ($0 - current) % 2 == 0 }.map { months[$0].month }
        Chart {
            ForEach(months) { m in
                let paid = m.paid.doubleValue, total = m.total.doubleValue
                if paid > 0 {
                    BarMark(x: .value("Month", m.month, unit: .month), yStart: .value("From", 0), yEnd: .value("Paid", paid), width: .ratio(0.62))
                        .foregroundStyle(NX.data.opacity(selected == nil || selected == m ? 1 : 0.5))
                        .cornerRadius(total > paid ? 0 : 4)
                }
                if total > paid {
                    BarMark(x: .value("Month", m.month, unit: .month), yStart: .value("From", paid), yEnd: .value("Expected", total), width: .ratio(0.62))
                        .foregroundStyle(NX.dataSoft.opacity(selected == nil || selected == m ? 1 : 0.5))
                        .cornerRadius(4)
                }
            }
            if let selected {
                RuleMark(x: .value("Month", selected.month, unit: .month)).foregroundStyle(.clear)
                    .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) { tooltip(selected) }
            }
        }
        .chartYScale(domain: 0...(top * 1.12))
        .chartXSelection(value: $hovered)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
                AxisValueLabel { if let d = v.as(Double.self) { Text(NXFormat.compact(d)).font(.system(size: 10)).foregroundStyle(NX.textTertiary) } }
            }
        }
        .chartXAxis {
            AxisMarks(values: named.map { slotMiddle($0, .month) }) { v in
                AxisValueLabel(anchor: .top) {
                    if let d = v.as(Date.self) {
                        let now = Calendar.current.isDate(d, equalTo: container.now, toGranularity: .month)
                        let newYear = v.index == 0 || !Calendar.current.isDate(d, equalTo: named[v.index - 1], toGranularity: .year)
                        VStack(spacing: 1) {
                            Text(d.formatted(.nxDateTime.month(.abbreviated))).font(.system(size: 10, weight: now ? .semibold : .regular)).foregroundStyle(now ? NX.textPrimary : NX.textTertiary)
                            Text(newYear ? d.formatted(.nxDateTime.year()) : " ").font(.system(size: 10)).foregroundStyle(NX.textTertiary)
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                    guard case .active(let p) = phase, let frame = proxy.plotFrame else { hovered = nil; return }
                    hovered = proxy.value(atX: p.x - geo[frame].minX, as: Date.self)
                }
            }
        }
        .frame(height: 210)
        .accessibilityLabel(L("Month by Month"))
    }

    private func tooltip(_ m: SubscriptionSummary.Month) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(NXFormat.monthYear(m.month)).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
            if m.paid > 0 || m.expected == 0 { row(L("Paid"), m.paid) }
            if m.expected > 0 { row(L("Expected"), m.expected) }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(NX.raised, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous).strokeBorder(NX.hairlineStrong))
        .shadow(color: .black.opacity(0.1), radius: 6, y: 2)
    }

    private func row(_ label: String, _ amount: Decimal) -> some View {
        HStack(spacing: NX.Space.m) {
            Text(label).foregroundStyle(NX.textSecondary)
            Text(NXFormat.currency(amount.rounded(), code: currency)).monospacedDigit()
        }
        .font(NX.Font.callout)
    }
}
