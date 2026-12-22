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

  /// Room for the ring beside the chart.
  private var wide: Bool { width >= 860 }

  // MARK: Controls

  private func controls(_ d: UsageDashboard) -> some View {
    // Full caption, then dates only, then two rows as the window narrows.
    ViewThatFits(in: .horizontal) {
      HStack(spacing: NX.Space.m) { rangePicker; sourcePicker; Spacer(minLength: 8); caption(L("%@ · API list prices, not a bill", period(d))) }
      HStack(spacing: NX.Space.m) { rangePicker; sourcePicker; Spacer(minLength: 8); caption(period(d)) }
      VStack(alignment: .leading, spacing: NX.Space.s) {
        HStack { rangePicker; Spacer(minLength: 8); caption(period(d)) }
        sourcePicker
      }
    }
    .labelsHidden()
  }

  private func caption(_ text: String) -> some View {
    Text(text).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
  }

  private var rangePicker: some View {
    Picker(L("Range"), selection: $range) {
      ForEach(UsageRange.allCases) { Text($0.title).tag($0) }
    }
    .pickerStyle(.segmented).fixedSize()
  }

  private var sourcePicker: some View {
    Picker(L("Source"), selection: $source) {
      Text(L("All sources")).tag(LocalSource?.none)
      ForEach(LocalSource.allCases, id: \.self) { Text($0.rawValue).tag(LocalSource?.some($0)) }
    }
    .pickerStyle(.segmented).fixedSize()
  }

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
        : L("Partial: %@ of %@ priced", NXFormat.integer(t.priced), NXFormat.integer(t.requests))
    let estimated = t.estimated > 0 ? " · " + L("%@ by estimate", NXFormat.integer(t.estimated)) : ""
    let doubtful = t.doubtful > 0 ? " · " + L("%@ uncertain not counted", t.doubtful) : ""
    return VStack(alignment: .leading, spacing: 2) {
      Text(L("API-equivalent cost")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Text(NXFormat.usd(t.cost)).font(NX.Font.hero).contentTransition(.numericText())
        if let change = d.costChange, let text = NXFormat.change(change) {
          Text(d.range == .today ? L("vs yesterday %@", text) : L("vs previous %@", text)).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            .help(d.range == .today ? L("Compares the finished hours of today with the same hours yesterday") : L("Compares finished days with as many days before; today is left out until it is over"))
        }
      }
      .lineLimit(1).fixedSize()
      Text(coverage + estimated + doubtful).font(NX.Font.callout).lineLimit(1).fixedSize()
        .foregroundStyle(t.fullyPriced && t.doubtful == 0 ? NX.textSecondary : NX.warning)
    }
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private func figures(_ d: UsageDashboard, _ t: UsageTotals) -> some View {
    let splits = d.sources.compactMap { s in
      d.bySource[s].map { "\(s.rawValue) \(NXFormat.integer($0.requests))" }
    }
    figure(L("New tokens"), t.newTokens.map { NXFormat.compact(Double($0)) } ?? "—") {
      VStack(alignment: .leading, spacing: 5) {
        TokenMixBar(parts: [(.fresh, t.fresh), (.writes, t.writes), (.output, t.output)])
        mixLegend(t, shares: true)
      }
      .fixedSize()
      .help(mix(t).map { $0.title + " " + share($1, of: t.newTokens) }.joined(separator: " · "))
    }
    figure(L("Cache reads"), t.cached.map { NXFormat.compact(Double($0)) } ?? "—") {
      Text(L("%@ of all tokens", NXFormat.percent(t.cacheShare))).help(L("%@ of all tokens, billed at cache rates", NXFormat.percent(t.cacheShare)))
    }
    figure(L("Requests"), NXFormat.integer(t.requests)) {
      Text(splits.isEmpty ? " " : splits.joined(separator: " · "))
    }
  }

  private func mix(_ t: UsageTotals) -> [(TokenKind, Int?)] { [(.fresh, t.fresh), (.writes, t.writes), (.output, t.output)] }

  private func mixLegend(_ t: UsageTotals, shares: Bool) -> some View {
    HStack(spacing: 8) {
      ForEach(mix(t), id: \.0) { kind, value in
        HStack(spacing: 3) {
          Circle().fill(kind.color).frame(width: 6, height: 6)
          Text(shares ? kind.title + " " + share(value, of: t.newTokens) : kind.title)
        }
      }
    }
    .lineLimit(1)
  }

  private func share(_ value: Int?, of total: Int?) -> String {
    guard let value, let total, total > 0 else { return "—" }
    return NXFormat.percent(Double(value) / Double(total))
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
    let points = d.points(metric)
    let unit: Calendar.Component = d.hourly ? .hour : .day
    // Hours count from midnight, days back from today, so that today always has its name.
    let step = d.hourly ? 4 : d.slots.count > 10 ? 5 : 1
    let named = d.slots.enumerated().filter { ($0.offset - (d.hourly ? 0 : d.slots.count - 1)) % step == 0 }.map(\.element)
    let selected = selection.flatMap { slot(for: $0, in: d, unit: unit) }
    let fmt: (Double) -> String = metric == .cost ? { NXFormat.usdShort($0) } : { NXFormat.compact($0) }
    return VStack(alignment: .leading, spacing: NX.Space.m) {
      SectionTitle(title: d.hourly ? L("Per hour") : L("Per day")) {
        HStack(spacing: 12) {
          if d.sources.count > 1 {
            ForEach(d.sources, id: \.self) { s in HStack(spacing: 5) { SourceSwatch(source: s); Text(s.rawValue).fixedSize() } }
          }
          Picker(L("Metric"), selection: $metric) {
            ForEach(UsageMetric.allCases) { Text($0.title).tag($0) }
          }
          .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
        }
        .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
      }
      Chart {
        ForEach(points) { p in
          BarMark(
            x: .value(L("Time"), p.start, unit: unit), y: .value(metric.title, p.value), width: barWidth(d.slots.count)
          )
          .foregroundStyle(by: .value(L("Source"), p.source.rawValue))
          .opacity(selected == nil || p.start == selected ? 1 : 0.4)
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
              Text(d.hourly ? x.formatted(.nxDateTime.hour()) : Calendar.current.isDate(x, inSameDayAs: d.now) ? L("Today") : NXFormat.day(x))
                .font(.system(size: 10)).foregroundStyle(NX.textTertiary)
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
    let values = d.sources.map { ($0, d.totals(at: start, $0).value(metric)) }
    return VStack(alignment: .leading, spacing: 4) {
      Text(d.hourly ? NXFormat.dateTime(start) : NXFormat.longDay(start)).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
      ForEach(values, id: \.0) { s, v in tooltipRow(s.rawValue, v) { SourceSwatch(source: s) } }
      if values.count > 1 { tooltipRow(L("Total"), values.map(\.1).reduce(0, +)) { Color.clear.frame(width: 8, height: 8) } }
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

  /// Which model the money goes to; the five largest by name.
  private func splits(_ d: UsageDashboard) -> some View {
    let total = d.totals.cost.doubleValue
    let top = d.models.filter { $0.totals.cost > 0 }.prefix(5)
    let rest = total - top.map(\.totals.cost.doubleValue).reduce(0, +)
    let shown = top.first { $0.id == hoveredModel }
    let ring = ShareRing(
        slices: top.enumerated().map { .init(id: $1.id, value: $1.totals.cost.doubleValue, color: NX.share($0)) }
          + (rest > total * 0.001 ? [.init(id: "rest", value: rest, color: NX.share(9))] : []),
        hovered: $hoveredModel
      ) {
        VStack(spacing: 1) {
          Text(shown.map { NXFormat.percent($0.totals.cost.doubleValue / max(total, 0.000_001)) } ?? NXFormat.usd(d.totals.cost)).font(NX.Font.metricS)
          Text(shown?.model ?? L("Total")).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
      }
      .frame(width: 140)
    let list = VStack(spacing: 0) {
        ForEach(Array(top.enumerated()), id: \.element.id) { i, m in
          HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(NX.share(i)).frame(width: 10, height: 10)
            Text(m.model).lineLimit(1).truncationMode(.middle).help(m.model)
            Spacer(minLength: 4)
            Text(costText(NXFormat.usd(m.totals.cost), estimated: m.totals.estimated > 0)).fontWeight(.medium)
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
          // Scrolls sideways in narrow windows; fills the card otherwise.
          ScrollView(.horizontal) {
          Table(rows, sortOrder: $sort) {
            TableColumn(L("Model"), value: \.model) { r in
              Text(r.model).font(NX.Font.mono).lineLimit(1).help(r.model)
            }
            .width(min: 116, ideal: 150)
            TableColumn(L("Source"), value: \.source.rawValue) { r in
              HStack(spacing: 6) { SourceSwatch(source: r.source); Text(r.source.rawValue) }
            }
            .width(min: 80, ideal: 92)
            TableColumn(L("Requests"), value: \.requests) { r in number(r.totals.requests) }.width(min: 44, ideal: 52)
            TableColumn(L("New input"), value: \.freshSort) { r in tokens(r.totals.fresh) }.width(min: 50, ideal: 56)
            TableColumn(L("Cache write"), value: \.writesSort) { r in tokens(r.totals.writes) }.width(min: 50, ideal: 56)
            TableColumn(L("Output"), value: \.outputSort) { r in tokens(r.totals.output) }.width(min: 50, ideal: 56)
            TableColumn(L("Cache read"), value: \.cachedSort) { r in tokens(r.totals.cached, muted: true) }.width(min: 52, ideal: 60)
            TableColumn(L("Cost"), value: \.costSort) { r in
              Text((r.totals.fullyPriced ? "" : L("Partial ")) + costText(NXFormat.usd(r.totals.cost), estimated: r.totals.estimated > 0))
                .fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .trailing)
                .help(L("Priced %@/%@", r.totals.priced, r.totals.requests) + (r.totals.estimated > 0 ? " · " + L("Priced like the closest version of the same model") : ""))
            }
            .width(min: 62, ideal: 70)
            TableColumn(L("Mix")) { r in
              TokenMixBar(parts: [(.fresh, r.totals.fresh), (.writes, r.totals.writes), (.output, r.totals.output), (.cached, r.totals.cached)])
                .help(L("Cache reads %@", NXFormat.percent(r.totals.cacheShare)))
            }
            .width(min: 48, ideal: 64)
          }
          .tableStyle(.inset(alternatesRowBackgrounds: false))
          .scrollContentBackground(.hidden)
          .monospacedDigit()
          .frame(width: max(800, width), height: CGFloat(rows.count) * 26 + 34)
          .scrollDisabled(true)
          }
        }
    }
  }

  private func number(_ v: Int) -> some View {
    Text(NXFormat.integer(v)).frame(maxWidth: .infinity, alignment: .trailing)
  }
  private func tokens(_ v: Int?, muted: Bool = false) -> some View {
    Text(v.map { NXFormat.compact(Double($0)) } ?? "—")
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
      Text(row.model).font(NX.Font.monoSmall).lineLimit(1).frame(minWidth: 96, maxWidth: 240, alignment: .leading)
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
