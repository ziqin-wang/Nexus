import Charts
import NexusCore
import SwiftUI

/// Overview tab: what the usage would cost, what is left of the official limits, when it happened and on
/// which models. One period and one tool drive every figure, and no figure appears twice.
struct UsageOverview: View {
  let store: LocalUsageStore
  let prices: PriceUpdater
  @Binding var range: UsageRange
  @Binding var source: LocalSource?
  var show: (UsageTab) -> Void
  @Environment(AppContainer.self) private var container
  @State private var metric: UsageMetric = .cost
  @State private var selection: Date?
  /// The part of the ring that is pointed at, on the ring or in the table.
  @State private var pointed: String?
  @State private var width: CGFloat = 932

  var body: some View {
    let d = UsageDashboard(store.snapshot, range: range, source: source, now: container.now)
    VStack(alignment: .leading, spacing: 28) {
      VStack(alignment: .leading, spacing: 20) {
        controls
        headline(d)
      }
      UsageLimits(snapshot: store.snapshot, source: source)
      UsageNotices(store: store, prices: prices, totals: d.totals, show: show)
      if wide {
        HStack(alignment: .top, spacing: 36) {
          chart(d)
          aside(d).frame(width: Self.asideWidth)
        }
      } else {
        chart(d)
        aside(d)
      }
      models(d)
      UsageFeed(store: store, source: source) { show(.calls) }
      footnote(d)
    }
    .onChange(of: range) { selection = nil }
    .offeredWidth($width)
  }

  /// Room for figures beside the chart, and for every column of the table.
  private var wide: Bool { width >= 760 }
  private static let asideWidth: CGFloat = 212

  // MARK: Controls

  private var controls: some View {
    let used = store.snapshot.sources.filter { (store.snapshot.coverage[$0]?.total ?? 0) > 0 }
    return HStack(spacing: NX.Space.xl) {
      QuietTabs(title: L("Range"), selection: $range, options: UsageRange.allCases.map { ($0, $0.title) })
      if used.count > 1 {
        QuietMenu(title: L("Source"), selection: $source, options: [(nil, L("All sources"))] + used.map { ($0, $0.rawValue) })
      }
      Spacer(minLength: 0)
      UsagePulse(store: store, prices: prices) { show(.quality) }
    }
  }

  private func period(_ d: UsageDashboard) -> String {
    d.range == .today ? NXFormat.day(d.last) : NXFormat.day(d.first) + " – " + NXFormat.day(d.last)
  }

  // MARK: Figures

  private func headline(_ d: UsageDashboard) -> some View {
    let t = d.totals
    let tools = d.sources.compactMap { s in d.bySource[s].map { "\(s.rawValue) \(NXFormat.integer($0.requests))" } }
    return Headline(label: L("API-equivalent cost") + " · " + period(d), value: NXFormat.cost(t), notes: notes(d)) {
      MetricBlock(label: L("New tokens"), value: NXFormat.tokens(t.newTokens, atLeast: t.atLeast.new)).fixedSize()
        .help(L("New input, cache writes and output")
          + (t.uncounted > 0 ? "\n" + LP("The log of %@ request does not say how many tokens it took.", "The logs of %@ requests do not say how many tokens they took.", t.uncounted) : ""))
      MetricBlock(label: L("Cache reads"), value: NXFormat.tokens(t.cached, atLeast: t.atLeast.cached), unit: t.cacheShare.map { L("%@ of all", NXFormat.percent($0)) }).fixedSize()
        .help(L("%@ of all tokens, billed at cache rates", NXFormat.percent(t.cacheShare)))
      MetricBlock(label: L("Requests"), value: NXFormat.integer(t.requests)).fixedSize()
        .help(tools.joined(separator: "\n"))
    }
  }

  private func notes(_ d: UsageDashboard) -> [(text: String, help: String)] {
    let t = d.totals
    guard t.requests > 0 else { return [(L("No requests in this period"), "")] }
    let estimates = L("Requests without a published price of their own, estimated from the closest version or with an assumption. Not part of the cost.")
    var notes = [(text: String, help: String)]()
    if t.cost > 0, let money = UsageMoney(d, container.settings) { notes.append((L("Converts to %@", money.text), money.explanation)) }
    if t.onlyEstimated { notes.append((L("estimated, no published price yet"), estimates)) }
    if let change = d.costChangeText {
      notes.append(
        d.range == .today
          ? (L("vs yesterday %@", change), L("Compares the finished hours of today with the same hours yesterday"))
          : (L("vs previous %@", change), L("Compares finished days with as many days before; today is left out until it is over")))
    }
    if let estimate = NXFormat.estimate(t) {
      notes.append((L("plus %@ estimated", estimate), estimates + "\n" + L("%@ of %@ requests", NXFormat.integer(t.estimated), NXFormat.integer(t.requests))))
    }
    return notes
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
    let highest = Dictionary(grouping: points, by: \.start).values.map { $0.map(\.value).reduce(0, +) }.max() ?? 0
    return VStack(alignment: .leading, spacing: NX.Space.m) {
      SectionTitle(title: d.hourly ? L("Per hour") : L("Per day"), detail: guessed ? L("Paler: estimated") : nil) {
        QuietTabs(title: L("Metric"), selection: $metric, options: UsageMetric.allCases.map { ($0, $0.title) })
      }
      Chart {
        ForEach(points) { p in
          BarMark(
            x: .value(L("Time"), p.start, unit: unit), y: .value(metric.title, p.value), width: .fixed(barWidth(d.slots.count))
          )
          .foregroundStyle(by: .value(L("Source"), p.source.rawValue))
          .opacity((selected == nil || p.start == selected ? 1 : 0.4) * (p.estimated ? 0.45 : 1))
          .cornerRadius(3)
        }
      }
      .chartForegroundStyleScale(domain: d.sources.map(\.rawValue), range: d.sources.map { color($0, in: d) })
      .chartLegend(.hidden)
      .chartYScale(domain: 0...(highest > 0 ? highest * 1.06 : 1))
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
      .chartPointer($selection, mark: selected.map { slotMiddle($0, unit) }, gap: barWidth(d.slots.count) / 2 + 8) {
        d.tip(at: selected ?? d.now, metric, tools: tools(d)) { color($0, in: d) }
      }
      .frame(height: 220)
      .accessibilityLabel(L("Usage chart"))
    }
  }

  private func tools(_ d: UsageDashboard) -> [LocalSource] { d.sources.filter { d.bySource[$0] != nil } }

  /// Tools have colours only to be told apart. One that is alone is drawn like any other quantity, unless
  /// it was picked from several and should stay the one it was.
  private func color(_ s: LocalSource, in d: UsageDashboard) -> Color { tools(d).count > 1 || source != nil ? s.color : NX.data }

  /// Bars stay slim however few of them there are.
  private func barWidth(_ count: Int) -> CGFloat {
    let slot = max(300, width - (wide ? Self.asideWidth + 36 : 0) - 40) / CGFloat(max(1, count))
    return min(34, max(4, slot * 0.56))
  }

  /// The slot under the pointer, unless it lies in the future.
  private func slot(for date: Date, in d: UsageDashboard, unit: Calendar.Component) -> Date? {
    guard let start = Calendar.current.dateInterval(of: unit, for: date)?.start, d.slots.contains(start), start <= d.now else { return nil }
    return start
  }

  // MARK: Beside the chart

  /// Whose bars these are, and what the new tokens consist of.
  private func aside(_ d: UsageDashboard) -> some View {
    let tools = tools(d)
    let layout = wide ? AnyLayout(VStackLayout(alignment: .leading, spacing: 22)) : AnyLayout(HStackLayout(alignment: .top, spacing: 36))
    return layout {
      if tools.count > 1 {
        VStack(alignment: .leading, spacing: 8) {
          SectionTitle(title: L("By Tool")).frame(minHeight: 24)
          ForEach(tools, id: \.self) { s in
            HStack(spacing: 7) {
              SourceSwatch(source: s)
              Text(s.rawValue).foregroundStyle(NX.textSecondary)
              Spacer(minLength: 8)
              Text((d.bySource[s] ?? UsageTotals()).text(metric)).fontWeight(.medium)
            }
          }
        }
      }
      VStack(alignment: .leading, spacing: 8) {
        SectionTitle(title: L("New Tokens by Kind")).frame(minHeight: 24)
        TokenMix(totals: d.totals, kinds: [.fresh, .writes, .output])
      }
    }
    .font(NX.Font.callout).monospacedDigit().lineLimit(1)
  }

  // MARK: Models

  /// A slice of the ring. Its colour marks the same models in the table.
  private struct Share: Identifiable { var id: String, name: String, value: Double, color: Color }

  /// The five dearest models by name and the others as one, the dearest the darkest.
  private func shares(_ d: UsageDashboard) -> [Share] {
    let all = d.byModel.filter { $0.totals.spent > 0 }
    var parts = all.prefix(5).enumerated().map { i, m in Share(id: m.id, name: modelName(m.model), value: m.costSort, color: NX.share(i)) }
    let others = all.dropFirst(5)
    if !others.isEmpty { parts.append(Share(id: Self.rest, name: L("%@ others", others.count), value: others.map(\.costSort).reduce(0, +), color: NX.share(5))) }
    return parts
  }
  private static let rest = "rest"

  private func models(_ d: UsageDashboard) -> some View {
    let parts = shares(d)
    func part(_ r: UsageModelRow) -> Share? { parts.first { $0.id == r.model } ?? (r.costSort > 0 ? parts.first { $0.id == Self.rest } : nil) }
    let total = max(parts.map(\.value).reduce(0, +), 0.000_001)
    let shown = parts.first { $0.id == pointed } ?? parts.first
    let table = QuietTable(
      d.models, columns: columns(d, marks: parts.count > 1) { part($0)?.color ?? NX.track }, sortedBy: L("Cost"),
      lit: { r in pointed != nil && part(r)?.id == pointed }, point: { pointed = $0.flatMap { part($0)?.id } }
    ) { ModelDetail(row: $0) }
    return VStack(alignment: .leading, spacing: NX.Space.xs) {
      // One model alone is the whole; its share would say nothing.
      if let shown, parts.count > 1 {
        if wide {
          SectionTitle(title: L("By Model"))
          HStack(alignment: .top, spacing: 36) {
            ShareRing(slices: parts.map { .init(id: $0.id, value: $0.value, color: $0.color) }, lineWidth: 17, hovered: $pointed) {
              VStack(spacing: 1) {
                Text(NXFormat.percent(shown.value / total)).font(NX.Font.metricM)
                Text(shown.name).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
              }
              .lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: 148).padding(.top, 14)
            table
          }
        } else {
          SectionTitle(title: L("By Model"), detail: NXFormat.percent(shown.value / total) + " " + shown.name).lineLimit(1)
          bar(parts, total).padding(.top, NX.Space.xs)
          table
        }
      } else {
        SectionTitle(title: L("By Model"))
        if d.models.isEmpty { Text(L("No local events in this period")).font(NX.Font.callout).foregroundStyle(NX.textSecondary) } else { table }
      }
    }
  }

  /// The ring laid out straight, where the window is too narrow for a ring beside the table.
  private func bar(_ parts: [Share], _ total: Double) -> some View {
    GeometryReader { geo in
      let room = max(0, geo.size.width - CGFloat(parts.count - 1) * 2)
      HStack(spacing: 2) {
        ForEach(parts) { p in
          RoundedRectangle(cornerRadius: 3).fill(p.color).opacity(pointed == nil || pointed == p.id ? 1 : 0.35)
            .frame(width: room * p.value / total)
            .onHover { pointed = $0 ? p.id : nil }
        }
      }
    }
    .frame(height: 12)
    .accessibilityHidden(true)
  }

  private func columns(_ d: UsageDashboard, marks: Bool, color: @escaping (UsageModelRow) -> Color) -> [QuietColumn<UsageModelRow>] {
    let several = tools(d).count > 1
    func tokens(_ title: String, _ sum: @escaping (UsageTotals) -> (Int?, Int), muted: Bool = false) -> QuietColumn<UsageModelRow> {
      .figure(title, width: 70, order: { r in let s = sum(r.totals); return Double(s.0 ?? s.1) }) { r in
        let s = sum(r.totals)
        return Text(NXFormat.tokens(s.0, atLeast: s.1)).foregroundStyle(muted ? NX.textSecondary : NX.textPrimary)
      }
    }
    let name = QuietColumn<UsageModelRow>.name(L("Model"), order: { $0.model }, help: { $0.model }) { r in
      let label = Text(modelName(r.model)).font(NX.Font.mono) + Text(several ? "  " + r.source.rawValue : "").font(NX.Font.caption).foregroundStyle(NX.textTertiary)
      return marks ? swatch(color(r)) + label : label
    }
    let requests = QuietColumn<UsageModelRow>.figure(L("Requests"), width: 56, order: { Double($0.requests) }) { Text(NXFormat.integer($0.totals.requests)) }
    let kinds =
      wide
      ? [tokens(L("New input"), { ($0.fresh, $0.atLeast.fresh) }), tokens(L("Cache write"), { ($0.writes, $0.atLeast.writes) }), tokens(L("Output"), { ($0.output, $0.atLeast.output) })]
      : [tokens(L("New tokens"), { ($0.newTokens, $0.atLeast.new) })]
    let cached = tokens(L("Cache read"), { ($0.cached, $0.atLeast.cached) }, muted: true)
    let cost = QuietColumn<UsageModelRow>.figure(L("Cost"), width: 84, order: { $0.costSort }) { r in
      Text((r.totals.isPartial && !r.totals.onlyEstimated ? "≥ " : "") + NXFormat.cost(r.totals)).fontWeight(.semibold)
    }
    return [name, requests] + kinds + [cached, cost]
  }

  /// What the figures are, said once at the end of the page.
  private func footnote(_ d: UsageDashboard) -> some View {
    let limited = Set(store.snapshot.limits(of: source, now: container.now).map(\.source)), silent = tools(d).filter { !limited.contains($0) }
    return Text(
      L("API list prices, not a bill or remaining quota.")
        + (limited.isEmpty || silent.isEmpty ? "" : " " + L("The logs of %@ do not state any limits.", listed(silent.map(\.rawValue)))))
      .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
  }
}

/// One model in full: the kinds of tokens in proportion, and how much of it has a price.
private struct ModelDetail: View {
  let row: UsageModelRow

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 2) {
        Text(modelName(row.model)).font(NX.Font.cardTitle).textSelection(.enabled)
        Text(row.source.rawValue + " · " + (row.totals.requests == 1 ? L("%@ request", 1) : L("%@ requests", NXFormat.integer(row.totals.requests)))).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
      }
      TokenMix(totals: row.totals, kinds: TokenKind.allCases)
      Text(pricing).font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
    }
    .font(NX.Font.callout).monospacedDigit()
    .padding(NX.Space.l).frame(width: 280)
  }

  private var pricing: String {
    let t = row.totals
    var parts = [L("Priced %@/%@", NXFormat.integer(t.priced - t.estimated), NXFormat.integer(t.requests))]
    if t.estimated > 0 { parts.append(L("%@ by estimate", NXFormat.integer(t.estimated)) + " (≈ \(NXFormat.usd(t.estimatedCost)))") }
    if t.doubtful > 0 { parts.append(L("%@ uncertain not counted", t.doubtful)) }
    return parts.joined(separator: " · ")
  }
}

/// The most recent calls, newest first, with times that keep counting.
struct UsageFeed: View {
  let store: LocalUsageStore
  var source: LocalSource?
  var limit = 5
  var showAll: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let rows = Array(store.snapshot.recent.lazy.filter { source == nil || $0.source == source }.prefix(limit))
    let several = store.snapshot.coverage.values.filter { $0.total > 0 }.count > 1
    VStack(alignment: .leading, spacing: NX.Space.xs) {
      SectionTitle(title: L("Latest calls")) { Button(L("Show All"), action: showAll).buttonStyle(.quiet).padding(.trailing, -7) }
        .help(store.watching ? L("New records appear here about half a second after they are written") : "")
      if rows.isEmpty {
        Text(L("No usage events found. Check access or wait for new records.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
      } else {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          QuietTable(
            rows,
            columns: [
              .name(L("Time"), width: 84, help: \.captured) { Text(NXFormat.relative($0.time, now: context.date)).foregroundStyle(NX.textSecondary) },
              CallColumn.model(marked: several), CallColumn.new, CallColumn.cacheRead, CallColumn.cost,
            ])
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: rows.first?.id)
      }
    }
  }
}
