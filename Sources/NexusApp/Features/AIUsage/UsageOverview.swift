import Charts
import NexusCore
import SwiftUI

/// Overview tab: one period and tool filter drive the KPIs, chart, splits, model table and feed.
struct UsageOverview: View {
  let store: LocalUsageStore
  @Binding var range: UsageRange
  @Binding var source: LocalSource?
  var showCalls: () -> Void
  @State private var metric: UsageMetric = .cost
  @State private var selection: Date?
  @State private var sort = [KeyPathComparator(\UsageModelRow.costSort, order: .reverse)]
  @State private var width: CGFloat = 1000

  var body: some View {
    let d = UsageDashboard(store.snapshot, range: range, source: source)
    VStack(alignment: .leading, spacing: NX.Space.l) {
      controls(d)
      kpis(d)
      HStack(alignment: .top, spacing: NX.Space.m) {
        chart(d).frame(minWidth: 400)
        splits(d).frame(width: 268)
      }
      models(d)
      UsageFeed(store: store, source: source, showCalls: showCalls)
    }
    .onChange(of: range) { selection = nil }
    .background(
      GeometryReader { g in
        Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { width = $1 }
      })
  }

  // MARK: Controls

  private func controls(_ d: UsageDashboard) -> some View {
    HStack(spacing: NX.Space.m) {
      Picker(L("Range"), selection: $range) {
        ForEach(UsageRange.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented).fixedSize()
      Picker(L("Source"), selection: $source) {
        Text(L("All sources")).tag(LocalSource?.none)
        ForEach(LocalSource.allCases, id: \.self) { Text($0.rawValue).tag(LocalSource?.some($0)) }
      }
      .pickerStyle(.segmented).fixedSize()
      Spacer(minLength: 8)
      // Full caption, then dates only, then nothing as the window narrows.
      ViewThatFits(in: .horizontal) {
        Text(L("%@ · API list prices, not a bill", period(d)))
        Text(period(d))
        Color.clear.frame(width: 0, height: 0)
      }
      .font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
    }
    .labelsHidden()
  }

  private func period(_ d: UsageDashboard) -> String {
    d.range == .today ? NXFormat.day(d.last) : NXFormat.day(d.first) + " – " + NXFormat.day(d.last)
  }

  // MARK: KPIs

  /// Four cards in a row when there is room, otherwise two by two.
  private func kpis(_ d: UsageDashboard) -> some View {
    let cards = kpiViews(d, d.totals)
    return Grid(horizontalSpacing: NX.Space.m, verticalSpacing: NX.Space.m) {
      if width >= 820 {
        GridRow { cards[0]; cards[1]; cards[2]; cards[3] }
      } else {
        GridRow { cards[0]; cards[1] }
        GridRow { cards[2]; cards[3] }
      }
    }
  }

  private func kpiViews(_ d: UsageDashboard, _ t: UsageTotals) -> [AnyView] {
    let coverage: String =
      t.requests == 0
      ? L("No requests in this period")
      : t.fullyPriced
        ? L("All %@ requests priced", NXFormat.integer(t.requests))
        : L("Partial: %@ of %@ priced", NXFormat.integer(t.priced), NXFormat.integer(t.requests))
    let doubtful = t.doubtful > 0 ? " · " + L("%@ uncertain not counted", t.doubtful) : ""
    let splits = d.sources.compactMap { s in
      d.bySource[s].map { "\(s.rawValue) \(NXFormat.integer($0.requests))" }
    }
    return [
      AnyView(
        kpi(L("API-equivalent cost"), NXFormat.usd(t.cost), badge: NXFormat.change(d.costChange).map { L("vs previous %@", $0) }) {
          Text(coverage + doubtful).foregroundStyle(t.fullyPriced && t.doubtful == 0 ? NX.textSecondary : NX.warning)
        }),
      AnyView(
        kpi(L("New tokens"), t.newTokens.map { NXFormat.compact(Double($0)) } ?? "—", badge: nil) {
          VStack(alignment: .leading, spacing: 5) {
            TokenMixBar(parts: [(.fresh, t.fresh), (.writes, t.writes), (.output, t.output)])
            HStack(spacing: 8) {
              ForEach([(TokenKind.fresh, t.fresh), (.writes, t.writes), (.output, t.output)], id: \.0) { kind, value in
                HStack(spacing: 3) {
                  Circle().fill(kind.color).frame(width: 6, height: 6)
                  Text(kind.title + " " + share(value, of: t.newTokens))
                }
              }
            }
            .lineLimit(1).minimumScaleFactor(0.85)
          }
        }),
      AnyView(
        kpi(L("Cache reads"), t.cached.map { NXFormat.compact(Double($0)) } ?? "—", badge: nil) {
          Text(L("%@ of all tokens, billed at cache rates", NXFormat.percent(t.cacheShare)))
        }),
      AnyView(
        kpi(L("Requests"), NXFormat.integer(t.requests), badge: nil) {
          Text(splits.isEmpty ? " " : splits.joined(separator: " · "))
        }),
    ]
  }

  private func share(_ value: Int?, of total: Int?) -> String {
    guard let value, let total, total > 0 else { return "—" }
    return NXFormat.percent(Double(value) / Double(total))
  }

  private func kpi<Detail: View>(
    _ title: String, _ value: String, badge: String?, @ViewBuilder detail: () -> Detail
  ) -> some View {
    Card(fillHeight: true) {
      VStack(alignment: .leading, spacing: 6) {
        Text(title).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(value).font(NX.Font.metricL).lineLimit(1).minimumScaleFactor(0.6)
          if let badge {
            Text(badge).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
              .padding(.horizontal, 7).padding(.vertical, 2).background(NX.track, in: Capsule())
              .lineLimit(1).fixedSize()
          }
        }
        detail().font(NX.Font.caption).foregroundStyle(NX.textSecondary)
      }
      .monospacedDigit()
    }
    .accessibilityElement(children: .combine)
  }

  // MARK: Chart

  private func chart(_ d: UsageDashboard) -> some View {
    let points = d.points(metric)
    let unit: Calendar.Component = d.hourly ? .hour : .day
    let selected = slot(for: selection, in: d, unit: unit)
    let fmt: (Double) -> String = metric == .cost ? { NXFormat.usdShort($0) } : { NXFormat.compact($0) }
    return Card {
      VStack(alignment: .leading, spacing: NX.Space.m) {
        CardHeader(d.hourly ? L("Per hour · %@", metric.title) : L("Per day · %@", metric.title), symbol: "chart.bar.fill") {
          Picker(L("Metric"), selection: $metric) {
            ForEach(UsageMetric.allCases) { Text($0.title).tag($0) }
          }
          .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
        }
        readout(d, at: selected)
        Chart(points) { p in
          BarMark(
            x: .value(L("Time"), p.start, unit: unit), y: .value(metric.title, p.value)
          )
          .foregroundStyle(by: .value(L("Source"), p.source.rawValue))
          .opacity(p.start == selected ? 1 : (selection == nil ? 0.92 : 0.45))
          .cornerRadius(2)
        }
        .chartForegroundStyleScale(
          domain: d.sources.map(\.rawValue), range: d.sources.map(\.color))
        .chartLegend(.hidden)
        .chartXSelection(value: $selection)
        .chartYAxis {
          AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
            AxisValueLabel { if let x = v.as(Double.self) { Text(fmt(x)).font(.system(size: 10)) } }
          }
        }
        .chartXAxis {
          AxisMarks(values: .automatic(desiredCount: d.hourly ? 6 : 7)) { _ in
            AxisValueLabel(format: d.hourly ? .nxDateTime.hour() : .nxDateTime.month(.abbreviated).day())
              .font(.system(size: 10))
          }
        }
        .frame(height: 200)
        .accessibilityLabel(L("Usage chart"))
        HStack(spacing: 12) {
          ForEach(d.sources, id: \.self) { s in
            HStack(spacing: 5) { SourceSwatch(source: s); Text(s.rawValue) }
          }
          Text(L("Hover a bar for that period's details")).foregroundStyle(NX.textTertiary)
        }
        .font(NX.Font.caption)
      }
    }
  }

  /// The chart slot under the pointer, else the latest slot that is not in the future.
  private func slot(for date: Date?, in d: UsageDashboard, unit: Calendar.Component) -> Date? {
    if let date, let start = Calendar.current.dateInterval(of: unit, for: date)?.start,
      d.slots.contains(start)
    {
      return start
    }
    return d.slots.last { $0 <= d.now }
  }

  private func readout(_ d: UsageDashboard, at start: Date?) -> some View {
    var parts = [String]()
    if let start {
      parts.append(d.hourly ? NXFormat.dateTime(start) : NXFormat.longDay(start))
      var sum = 0.0
      for s in d.sources {
        let v = d.totals(at: start, s).value(metric)
        sum += v
        parts.append("\(s.rawValue) \(format(v))")
      }
      if d.sources.count > 1 { parts.append(L("Total %@", format(sum))) }
    }
    return Text(parts.joined(separator: " · "))
      .font(NX.Font.callout).monospacedDigit()
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 10).padding(.vertical, 6)
      .background(NX.surfaceRaised, in: RoundedRectangle(cornerRadius: NX.Radius.small))
      .overlay(RoundedRectangle(cornerRadius: NX.Radius.small).strokeBorder(NX.hairline))
      .accessibilityAddTraits(.updatesFrequently)
  }

  private func format(_ v: Double) -> String {
    metric == .cost ? NXFormat.usd(Decimal(v)) : NXFormat.compact(v)
  }

  // MARK: Splits

  private func splits(_ d: UsageDashboard) -> some View {
    let total = d.totals.cost.doubleValue
    let requests = max(1, d.totals.requests)
    return Card {
      VStack(alignment: .leading, spacing: NX.Space.m) {
        CardHeader(L("Share by tool"), symbol: "chart.pie", subtitle: L("By cost"))
        GeometryReader { geo in
          HStack(spacing: 2) {
            ForEach(d.sources, id: \.self) { s in
              let v = d.bySource[s]?.cost.doubleValue ?? 0
              Rectangle().fill(s.color)
                .frame(width: total > 0 ? max(0, geo.size.width - 2) * v / total : geo.size.width / CGFloat(d.sources.count))
                .opacity(total > 0 ? 1 : 0.25)
            }
          }
        }
        .frame(height: 10).clipShape(Capsule()).accessibilityHidden(true)
        ForEach(d.sources, id: \.self) { s in
          let v = d.bySource[s]?.cost ?? 0
          HStack(spacing: 8) {
            SourceSwatch(source: s)
            Text(s.rawValue)
            Spacer()
            Text(total > 0 ? NXFormat.percent(v.doubleValue / total) : "—").foregroundStyle(NX.textSecondary)
            Text(NXFormat.usd(v)).font(NX.Font.bodyMedium).frame(width: 74, alignment: .trailing)
          }
          .font(NX.Font.callout).monospacedDigit()
        }
        Divider()
        Text(L("Launch source")).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
        ForEach(UsageOrigin.allCases, id: \.self) { o in
          if let n = d.byOrigin[o], n > 0 {
            HStack(spacing: 8) {
              Text(o.title).frame(width: 86, alignment: .leading).lineLimit(1)
              MeterBar(fraction: Double(n) / Double(requests), color: NX.accent, height: 5)
              Text(NXFormat.percent(Double(n) / Double(requests))).foregroundStyle(NX.textSecondary)
                .frame(width: 38, alignment: .trailing)
            }
            .font(NX.Font.caption).monospacedDigit()
          }
        }
        Text(L("CLI labels describe the launch source, not proof of human interaction."))
          .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  // MARK: Models

  private func models(_ d: UsageDashboard) -> some View {
    let rows = d.models.sorted(using: sort)
    return Card(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        CardHeader(
          L("Models"), symbol: "list.bullet.rectangle",
          subtitle: L("Click a column to sort · new = new input + cache write + output")
        )
        .padding(NX.Space.l)
        if rows.isEmpty {
          Text(L("No local events in this period")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            .padding([.horizontal, .bottom], NX.Space.l)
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
              Text((r.totals.fullyPriced ? "" : L("Partial ")) + NXFormat.usd(r.totals.cost))
                .fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .trailing)
                .help(L("Priced %@/%@", r.totals.priced, r.totals.requests))
            }
            .width(min: 62, ideal: 70)
            TableColumn(L("Mix")) { r in
              TokenMixBar(parts: [(.fresh, r.totals.fresh), (.writes, r.totals.writes), (.output, r.totals.output), (.cached, r.totals.cached)])
                .help(L("Cache reads %@", NXFormat.percent(r.totals.cacheShare)))
            }
            .width(min: 48, ideal: 64)
          }
          .monospacedDigit()
          .frame(width: max(800, width), height: CGFloat(rows.count) * 26 + 34)
          .scrollDisabled(true)
          }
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
    Card(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        CardHeader(L("Latest calls"), symbol: "waveform.path.ecg", subtitle: store.watching ? L("New records appear here about half a second after they are written") : nil) {
          if let showCalls { Button(L("All calls →"), action: showCalls).buttonStyle(.link) }
        }
        .padding(NX.Space.l)
        if rows.isEmpty {
          Text(L("No usage events found. Check access or wait for new records."))
            .font(NX.Font.callout).foregroundStyle(NX.textSecondary).padding([.horizontal, .bottom], NX.Space.l)
        }
        TimelineView(.periodic(from: .now, by: 1)) { context in
          VStack(spacing: 0) {
            ForEach(rows) { row in
              Divider()
              FeedRow(row: row, now: context.date)
                .transition(.opacity)
            }
          }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: rows.first?.id)
      }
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
        Text("· " + row.origin.shortTitle).foregroundStyle(NX.textSecondary)
      }
      .frame(width: 170, alignment: .leading)
      Text(row.model).font(NX.Font.monoSmall).lineLimit(1).frame(minWidth: 96, maxWidth: 240, alignment: .leading)
        .help(row.model).layoutPriority(1)
      Text(
        L(
          "New %@ · cache read %@", row.newTokens.map { NXFormat.compact(Double($0)) } ?? "—",
          row.cached.map { NXFormat.compact(Double($0)) } ?? "—")
      )
      .foregroundStyle(NX.textSecondary).frame(maxWidth: 200, alignment: .leading)
      Spacer(minLength: 0)
      Text(row.uncertain ? L("Not counted") : NXFormat.usd(row.cost))
        .fontWeight(.semibold).frame(width: 70, alignment: .trailing)
      CaptureChip(detail: row).frame(width: 64)
    }
    .font(NX.Font.callout).monospacedDigit().lineLimit(1)
    .padding(.horizontal, NX.Space.l).padding(.vertical, 8)
    .accessibilityElement(children: .combine)
  }
}
