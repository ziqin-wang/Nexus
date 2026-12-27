import Charts
import NexusCore
import SwiftUI

/// Overview tab: one period and tool filter drive the KPIs, chart, splits, model table and feed.
struct UsageOverview: View {
  let store: LocalUsageStore
  @Binding var range: UsageRange
  @Binding var source: LocalSource?
  var showCalls: () -> Void
  @Environment(AppContainer.self) private var container
  @State private var metric: UsageMetric = .cost
  @State private var selection: Date?
  @State private var hoveredModel: String?
  @State private var sort = [KeyPathComparator(\UsageModelRow.costSort, order: .reverse)]
  @State private var width: CGFloat = 1000

  var body: some View {
    let d = UsageDashboard(store.snapshot, range: range, source: source, now: container.now)
    VStack(alignment: .leading, spacing: NX.Space.xl) {
      controls(d)
      kpis(d)
      UsageLimits(snapshot: store.snapshot, source: source, used: d.sources.filter { d.bySource[$0] != nil })
      if wide {
        HStack(alignment: .top, spacing: 40) {
          chart(d)
          splits(d).frame(width: 264)
        }
      } else {
        chart(d)
        splits(d)
      }
      models(d)
      UsageFeed(store: store, source: source, showCalls: showCalls)
    }
    .onChange(of: range) { selection = nil }
    .offeredWidth($width)
  }

  /// Room for the ring beside the chart, and for every column of the table.
  private var wide: Bool { width >= 860 }

  // MARK: Controls

  private func controls(_ d: UsageDashboard) -> some View {
    // Full caption, then dates only, then two rows as the window narrows.
    FoldingRow {
      rangePicker
      sourcePicker
      ViewThatFits(in: .horizontal) {
        Text(L("%@ · API list prices, not a bill", period(d))).fixedSize()
        Text(period(d)).fixedSize()
      }
      .font(NX.Font.caption).foregroundStyle(NX.textSecondary).padding(.leading, NX.Space.m)
    }
    .labelsHidden()
  }

  private var rangePicker: some View {
    Picker(L("Range"), selection: $range) {
      ForEach(UsageRange.allCases) { Text($0.title).tag($0) }
    }
    .pickerStyle(.segmented).fixedSize()
  }

  private var sourcePicker: some View { SourcePicker(sources: store.snapshot.sources, source: $source) }

  private func period(_ d: UsageDashboard) -> String {
    d.range == .today ? NXFormat.day(d.last) : NXFormat.day(d.first) + " – " + NXFormat.day(d.last)
  }

  // MARK: KPIs

  /// The cost leads; the three figures behind it stand beside it, or below it in a narrow window.
  private func kpis(_ d: UsageDashboard) -> some View {
    let t = d.totals
    return ViewThatFits(in: .horizontal) {
      HStack(alignment: .top, spacing: 40) { hero(d, t); Spacer(minLength: 0); figures(d, t) }
      VStack(alignment: .leading, spacing: NX.Space.l) { hero(d, t); HStack(alignment: .top, spacing: 32) { figures(d, t) } }
    }
    .monospacedDigit()
  }

  private func hero(_ d: UsageDashboard, _ t: UsageTotals) -> some View {
    let coverage: String =
      t.requests == 0
      ? L("No requests in this period")
      : t.fullyPriced
        ? L("All %@ requests priced", NXFormat.integer(t.requests))
        : L("Partial: %@ of %@ priced", NXFormat.integer(t.priced - t.estimated), NXFormat.integer(t.requests))
    let estimated = t.estimated > 0 ? " · " + L("%@ by estimate", NXFormat.integer(t.estimated)) : ""
    let doubtful = t.doubtful > 0 ? " · " + L("%@ uncertain not counted", t.doubtful) : ""
    return VStack(alignment: .leading, spacing: 2) {
      Text(L("API-equivalent cost")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Text(NXFormat.cost(t)).font(NX.Font.hero).contentTransition(.numericText())
        if let text = d.costChangeText {
          Text(d.range == .today ? L("vs yesterday %@", text) : L("vs previous %@", text)).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            .help(d.range == .today ? L("Compares the finished hours of today with the same hours yesterday") : L("Compares finished days with as many days before; today is left out until it is over"))
        }
      }
      .lineLimit(1).fixedSize()
      HStack(spacing: 10) {
        if t.cost > 0, let money = UsageMoney(d, container.settings) {
          Text(L("Converts to %@", money.text)).help(money.explanation)
        }
        if let estimate = NXFormat.estimate(t) {
          Text(L("plus %@ estimated", estimate)).help(L("Requests without a published price of their own, estimated from the closest version or with an assumption. Not part of the cost."))
        }
      }
      .font(NX.Font.callout).foregroundStyle(NX.textSecondary).lineLimit(1).fixedSize()
      Text(coverage + estimated + doubtful).font(NX.Font.callout).lineLimit(1).fixedSize()
        .foregroundStyle(t.fullyPriced && t.doubtful == 0 ? NX.textSecondary : NX.warning)
    }
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private func figures(_ d: UsageDashboard, _ t: UsageTotals) -> some View {
    let splits = d.sources.compactMap { s in
      d.bySource[s].map { "\(s.rawValue) \(NXFormat.integer($0.requests))" }
    }
    let more = splits.count > 2 ? " · +\(splits.count - 2)" : ""
    figure(L("New tokens"), NXFormat.tokens(t.newTokens, atLeast: t.atLeast.new)) {
      VStack(alignment: .leading, spacing: 5) {
        TokenMixBar(parts: mix(t))
        mixLegend(t)
      }
      .fixedSize()
      .help(t.uncounted > 0 ? LP("The log of %@ request does not say how many tokens it took.", "The logs of %@ requests do not say how many tokens they took.", t.uncounted) : "")
    }
    figure(L("Cache reads"), NXFormat.tokens(t.cached, atLeast: t.atLeast.cached)) {
      Text(L("%@ of all tokens", NXFormat.percent(t.cacheShare))).help(L("%@ of all tokens, billed at cache rates", NXFormat.percent(t.cacheShare)))
    }
    figure(L("Requests"), NXFormat.integer(t.requests)) {
      Text(splits.isEmpty ? " " : splits.prefix(2).joined(separator: " · ") + more).help(splits.joined(separator: " · "))
    }
  }

  private func mix(_ t: UsageTotals) -> [(TokenKind, Int?)] {
    [(.fresh, t.fresh ?? t.atLeast.fresh), (.writes, t.writes ?? t.atLeast.writes), (.output, t.output ?? t.atLeast.output)]
  }

  private func mixLegend(_ t: UsageTotals) -> some View {
    let parts = mix(t), all = parts.compactMap(\.1).reduce(0, +)
    return HStack(spacing: 8) {
      ForEach(parts, id: \.0) { kind, value in
        HStack(spacing: 3) {
          Circle().fill(kind.color).frame(width: 6, height: 6)
          Text(kind.title + " " + (all > 0 ? NXFormat.percent(Double(value ?? 0) / Double(all)) : "—"))
        }
      }
    }
    .lineLimit(1)
  }

  private func figure<Detail: View>(_ title: String, _ value: String, @ViewBuilder detail: () -> Detail) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
      Text(value).font(NX.Font.metricM).contentTransition(.numericText())
      detail().font(NX.Font.caption).foregroundStyle(NX.textTertiary)
    }
    .lineLimit(1).fixedSize()
    .accessibilityElement(children: .combine)
  }

  // MARK: Chart

  private func chart(_ d: UsageDashboard) -> some View {
    let points = d.points(metric), guessed = points.contains(where: \.estimated)
    let unit: Calendar.Component = d.hourly ? .hour : .day
    // Hours count from midnight, days back from today, so that today always has its name.
    let step = d.hourly ? 4 : d.slots.count > 10 ? 5 : 1
    let named = d.slots.enumerated().filter { ($0.offset - (d.hourly ? 0 : d.slots.count - 1)) % step == 0 }.map(\.element)
    let selected = selection.flatMap { slot(for: $0, in: d, unit: unit) }
    let fmt: (Double) -> String = metric == .cost ? { NXFormat.usdShort($0) } : { NXFormat.compact($0) }
    return VStack(alignment: .leading, spacing: NX.Space.m) {
      // The legend moves below the title when it no longer fits beside the picker.
      FoldingRow(alignment: .firstTextBaseline, middle: .trailing) {
        SectionTitle(title: d.hourly ? L("Per hour") : L("Per day")).fixedSize().foregroundStyle(NX.textPrimary)
        FlowLayout(spacing: 12) { legend(d, guessed) }
        metricPicker
      }
      .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
      Chart {
        ForEach(points) { p in
          BarMark(
            x: .value(L("Time"), p.start, unit: unit), y: .value(metric.title, p.value), width: barWidth(d.slots.count)
          )
          .foregroundStyle(by: .value(L("Source"), p.source.rawValue))
          .opacity((selected == nil || p.start == selected ? 1 : 0.4) * (p.estimated ? 0.45 : 1))
          .cornerRadius(3)
        }
        if let selected {
          RuleMark(x: .value(L("Time"), selected, unit: unit)).foregroundStyle(.clear)
            .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) { tooltip(d, at: selected) }
        }
      }
      .chartForegroundStyleScale(
        domain: d.sources.map(\.rawValue), range: d.sources.map(\.color))
      .chartLegend(.hidden)
      .chartYAxis {
        AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
          AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
          AxisValueLabel { if let x = v.as(Double.self) { Text(fmt(x)).font(.system(size: 10)).foregroundStyle(NX.textTertiary) } }
        }
      }
      .chartXAxis {
        AxisMarks(values: named.map { slotMiddle($0, unit) }) { v in
          AxisValueLabel(anchor: .top) {
            if let x = v.as(Date.self) {
              // Wider than the last bar in some languages, which would shorten it to "To…".
              Text(d.hourly ? x.formatted(.nxDateTime.hour()) : Calendar.current.isDate(x, inSameDayAs: d.now) ? L("Today") : NXFormat.day(x))
                .font(.system(size: 10)).foregroundStyle(NX.textTertiary).fixedSize()
            }
          }
        }
      }
      .chartOverlay { proxy in
        GeometryReader { geo in
          Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
            guard case .active(let p) = phase, let frame = proxy.plotFrame else { selection = nil; return }
            selection = proxy.value(atX: p.x - geo[frame].minX, as: Date.self)
          }
        }
      }
      .frame(height: 230)
      .accessibilityLabel(L("Usage chart"))
    }
  }

  private var metricPicker: some View {
    Picker(L("Metric"), selection: $metric) {
      ForEach(UsageMetric.allCases) { Text($0.title).tag($0) }
    }
    .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
  }

  /// The tools that have a bar in this period.
  @ViewBuilder private func legend(_ d: UsageDashboard, _ guessed: Bool) -> some View {
    if source == nil {
      ForEach(d.sources.filter { d.bySource[$0] != nil }, id: \.self) { s in
        HStack(spacing: 5) { SourceSwatch(source: s); Text(s.rawValue) }.foregroundStyle(NX.textSecondary).fixedSize()
      }
    }
    if guessed { Text(L("Paler: estimated")).foregroundStyle(NX.textTertiary).fixedSize() }
  }

  /// Bars stay slim however few of them there are.
  private func barWidth(_ count: Int) -> MarkDimension {
    let slot = max(300, width - (wide ? 304 : 0) - 40) / CGFloat(max(1, count))
    return .fixed(min(34, max(4, slot * 0.56)))
  }

  /// The slot under the pointer, unless it lies in the future.
  private func slot(for date: Date, in d: UsageDashboard, unit: Calendar.Component) -> Date? {
    guard let start = Calendar.current.dateInterval(of: unit, for: date)?.start, d.slots.contains(start), start <= d.now else { return nil }
    return start
  }

  private func tooltip(_ d: UsageDashboard, at start: Date) -> some View {
    let totals = d.sources.filter { d.bySource[$0] != nil }.map { ($0, d.totals(at: start, $0)) }
    let values = totals.map { ($0.0, $0.1.value(metric)) }
    let estimate = metric == .cost ? totals.map(\.1.estimatedCost).reduce(0, +) : 0
    return VStack(alignment: .leading, spacing: 4) {
      Text(d.hourly ? NXFormat.dateTime(start) : NXFormat.longDay(start)).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
      ForEach(values, id: \.0) { s, v in tooltipRow(s.rawValue, v) { SourceSwatch(source: s) } }
      if values.count > 1 { tooltipRow(L("Total"), values.map(\.1).reduce(0, +)) { Color.clear.frame(width: 8, height: 8) } }
      if estimate > 0 { tooltipRow(L("Estimated in addition"), estimate.doubleValue) { Color.clear.frame(width: 8, height: 8) } }
    }
    .frame(width: 170)
    .padding(.horizontal, 10).padding(.vertical, 8)
    .background(NX.raised, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous).strokeBorder(NX.hairlineStrong))
    .shadow(color: .black.opacity(0.1), radius: 6, y: 2)
  }

  private func tooltipRow<Swatch: View>(_ name: String, _ value: Double, @ViewBuilder swatch: () -> Swatch) -> some View {
    HStack(spacing: 6) {
      swatch()
      Text(name).foregroundStyle(NX.textSecondary)
      Spacer(minLength: 8)
      Text(format(value)).fontWeight(.medium).monospacedDigit()
    }
    .font(NX.Font.callout)
  }

  private func format(_ v: Double) -> String {
    metric == .cost ? NXFormat.usd(Decimal(v)) : NXFormat.compact(v)
  }

  // MARK: Splits

  /// A slice of the ring and its line beside it.
  private struct Share: Identifiable { var id: String, name: String, hint: String, totals: UsageTotals, color: Color }

  /// The five dearest models by name and the others as one. A model of which only the estimated cost
  /// is known is as pale here as it is in the chart.
  private func shares(_ d: UsageDashboard) -> [Share] {
    let all = d.byModel.filter { $0.totals.spent > 0 }
    var parts = all.prefix(5).enumerated().map { i, m in
      Share(id: m.id, name: modelName(m.model), hint: m.model, totals: m.totals, color: NX.share(i).opacity(m.totals.onlyEstimated ? 0.45 : 1))
    }
    let others = all.dropFirst(5)
    if !others.isEmpty {
      var sum = UsageTotals()
      for m in others { sum.add(m.totals) }
      parts.append(Share(id: "rest", name: L("%@ more in the table below", others.count), hint: listed(others.map(\.model)), totals: sum, color: NX.share(5)))
    }
    return parts
  }

  /// Which model the money goes to.
  private func splits(_ d: UsageDashboard) -> some View {
    let total = max(d.totals.spent.doubleValue, 0.000_001)
    let parts = shares(d)
    let shown = parts.first { $0.id == hoveredModel }
    let ring = ShareRing(slices: parts.map { .init(id: $0.id, value: $0.totals.spent.doubleValue, color: $0.color) }, hovered: $hoveredModel) {
        VStack(spacing: 1) {
          Text(shown.map { NXFormat.percent($0.totals.spent.doubleValue / total) } ?? NXFormat.cost(d.totals)).font(NX.Font.metricS)
          Text(shown.map(\.name) ?? NXFormat.estimate(d.totals).map { "+ " + $0 } ?? L("Total")).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
      }
      .frame(width: 140)
    let list = VStack(spacing: 0) {
        ForEach(parts) { m in
          HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(m.color).frame(width: 10, height: 10)
            Text(m.name).lineLimit(1).truncationMode(.middle).help(m.hint)
            Spacer(minLength: 4)
            Text([NXFormat.cost(m.totals), NXFormat.estimate(m.totals)].compactMap { $0 }.joined(separator: " + ")).fontWeight(.medium)
          }
          .font(NX.Font.callout).monospacedDigit()
          .padding(.horizontal, 6).frame(height: 26)
          .background(hoveredModel == m.id ? NX.hover : .clear, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
          .contentShape(Rectangle())
          .onHover { hoveredModel = $0 ? m.id : nil }
        }
      }
    return VStack(alignment: .leading, spacing: NX.Space.m) {
      SectionTitle(title: L("By Model"))
      if wide {
        ring.frame(maxWidth: .infinity).padding(.vertical, 4)
        list
      } else {
        HStack(alignment: .center, spacing: 32) { ring; list }.padding(.vertical, 4)
      }
    }
  }

  // MARK: Models

  private func models(_ d: UsageDashboard) -> some View {
    let rows = d.models.sorted(using: sort)
    return VStack(alignment: .leading, spacing: NX.Space.s) {
      SectionTitle(title: L("Models")) {
        Text(L("Click a column to sort · new = new input + cache write + output")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
      }
      if rows.isEmpty {
        Text(L("No local events in this period")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
      } else {
        // A narrow window shows the kinds of tokens as one sum instead of pushing the cost out of sight.
        Group {
          if wide {
            Table(rows, sortOrder: $sort) { nameColumns; kindColumns; costAndMixColumns }
          } else {
            Table(rows, sortOrder: $sort) { nameColumns; sumColumns; costColumn }
          }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .monospacedDigit()
        .environment(\.defaultMinListRowHeight, 26)
        .frame(height: CGFloat(rows.count) * 26 + 34)
        .scrollDisabled(true)
      }
    }
  }

  private typealias Order = KeyPathComparator<UsageModelRow>

  @TableColumnBuilder<UsageModelRow, Order> private var nameColumns: some TableColumnContent<UsageModelRow, Order> {
    TableColumn(L("Model"), value: \.model) { r in
      Text(modelName(r.model)).font(NX.Font.mono).lineLimit(1).truncationMode(.middle).help(r.model)
    }
    .width(min: 110, ideal: 128)
    TableColumn(L("Source"), value: \.source.rawValue) { r in
      HStack(spacing: 6) { SourceSwatch(source: r.source); Text(r.source.rawValue) }
    }
    .width(min: 110, ideal: 112)
    TableColumn(L("Requests"), value: \.requests) { r in number(r.totals.requests) }.width(min: 48, ideal: 50)
  }

  @TableColumnBuilder<UsageModelRow, Order> private var kindColumns: some TableColumnContent<UsageModelRow, Order> {
    TableColumn(L("New input"), value: \.freshSort) { r in tokens(r.totals.fresh, r.totals.atLeast.fresh) }.width(min: 50, ideal: 56)
    TableColumn(L("Cache write"), value: \.writesSort) { r in tokens(r.totals.writes, r.totals.atLeast.writes) }.width(min: 50, ideal: 56)
    TableColumn(L("Output"), value: \.outputSort) { r in tokens(r.totals.output, r.totals.atLeast.output) }.width(min: 50, ideal: 56)
    TableColumn(L("Cache read"), value: \.cachedSort) { r in tokens(r.totals.cached, r.totals.atLeast.cached, muted: true) }.width(min: 52, ideal: 60)
  }

  @TableColumnBuilder<UsageModelRow, Order> private var sumColumns: some TableColumnContent<UsageModelRow, Order> {
    TableColumn(L("New tokens"), value: \.newSort) { r in tokens(r.totals.newTokens, r.totals.atLeast.new) }.width(min: 60, ideal: 66)
    TableColumn(L("Cache read"), value: \.cachedSort) { r in tokens(r.totals.cached, r.totals.atLeast.cached, muted: true) }.width(min: 58, ideal: 62)
  }

  @TableColumnBuilder<UsageModelRow, Order> private var costColumn: some TableColumnContent<UsageModelRow, Order> {
    TableColumn(L("Cost"), value: \.costSort) { r in
      Text((r.totals.isPartial && !r.totals.onlyEstimated ? "≥ " : "") + NXFormat.cost(r.totals))
        .fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .trailing)
        .help(L("Priced %@/%@", r.totals.priced - r.totals.estimated, r.totals.requests)
          + (r.totals.estimated > 0 ? " · " + L("%@ by estimate", NXFormat.integer(r.totals.estimated)) + " (≈ \(NXFormat.usd(r.totals.estimatedCost)))" : ""))
    }
    .width(min: 76, ideal: 80)
  }

  @TableColumnBuilder<UsageModelRow, Order> private var costAndMixColumns: some TableColumnContent<UsageModelRow, Order> {
    costColumn
    TableColumn(L("Mix")) { (r: UsageModelRow) in
      TokenMixBar(parts: mix(r.totals) + [(.cached, r.totals.cached ?? r.totals.atLeast.cached)])
        .help(L("Cache reads %@", NXFormat.percent(r.totals.cacheShare)))
    }
    .width(min: 48, ideal: 64)
  }

  private func number(_ v: Int) -> some View {
    Text(NXFormat.integer(v)).frame(maxWidth: .infinity, alignment: .trailing)
  }
  private func tokens(_ sum: Int?, _ atLeast: Int, muted: Bool = false) -> some View {
    Text(NXFormat.tokens(sum, atLeast: atLeast))
      .foregroundStyle(muted ? NX.textSecondary : NX.textPrimary)
      .frame(maxWidth: .infinity, alignment: .trailing)
  }
}

/// The most recent calls, newest first, with times that keep counting.
struct UsageFeed: View {
  let store: LocalUsageStore
  var source: LocalSource?
  var limit = 8
  var showCalls: (() -> Void)?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let rows = store.snapshot.recent.filter { source == nil || $0.source == source }.prefix(limit)
    VStack(alignment: .leading, spacing: 0) {
        SectionTitle(title: L("Latest calls")) {
          if let showCalls { Button(L("Show All"), action: showCalls).buttonStyle(.quiet) }
        }
        .help(store.watching ? L("New records appear here about half a second after they are written") : "")
        .padding(.bottom, NX.Space.xs)
        if rows.isEmpty {
          Text(L("No usage events found. Check access or wait for new records."))
            .font(NX.Font.callout).foregroundStyle(NX.textSecondary)
        }
        TimelineView(.periodic(from: .now, by: 1)) { context in
          VStack(spacing: 0) {
            ForEach(rows) { row in
              FeedRow(row: row, now: context.date)
                .transition(.opacity)
            }
          }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: rows.first?.id)
    }
  }
}

private struct FeedRow: View {
  let row: UsageDetail
  let now: Date

  var body: some View {
    HStack(spacing: 12) {
      Text(NXFormat.relative(row.time, now: now)).foregroundStyle(NX.textSecondary)
        .frame(width: 70, alignment: .leading).help(NXFormat.dateTime(row.time))
      HStack(spacing: 6) {
        SourceSwatch(source: row.source)
        Text(row.source.rawValue)
      }
      .frame(width: 112, alignment: .leading)
      Text(modelName(row.model)).font(NX.Font.monoSmall).lineLimit(1).frame(minWidth: 96, maxWidth: 240, alignment: .leading)
        .help(row.model).layoutPriority(1)
      Text(
        L(
          "New %@ · cache read %@", row.newTokens.map { NXFormat.compact(Double($0)) } ?? "—",
          row.cached.map { NXFormat.compact(Double($0)) } ?? "—")
      )
      .foregroundStyle(NX.textSecondary).frame(maxWidth: 200, alignment: .leading)
      Spacer(minLength: 0)
      Text(row.uncertain ? L("Not counted") : costText(NXFormat.usd(row.cost), estimated: row.estimated))
        .fontWeight(.semibold).frame(width: 78, alignment: .trailing)
      CaptureChip(detail: row).frame(width: 72, alignment: .trailing)
    }
    .font(NX.Font.callout).monospacedDigit().lineLimit(1)
    .padding(.horizontal, 8).frame(height: 32)
    .hoverHighlight(radius: NX.Radius.small)
    .padding(.horizontal, -8)
    .accessibilityElement(children: .combine)
  }
}
