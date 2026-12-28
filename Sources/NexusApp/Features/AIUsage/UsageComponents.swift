import NexusCore
import SwiftUI

// Shared pieces of the AI usage page, dashboard card and menu bar.

extension UsageSnapshot {
  /// The colour of a model, the same wherever it is shown. Nil stands for the smaller ones together.
  func color(_ model: String?) -> Color { model.map { NX.model(hues[$0]) } ?? NX.others }
}

extension [UsagePoint] {
  /// Known costs and estimates side by side: only then are the estimates faded, to tell them apart.
  var mixed: Bool { contains(where: \.estimated) && contains { !$0.estimated && $0.value > 0 } }
}

extension UsagePart {
  var name: String { model.map(modelName) ?? L("%@ others", count) }
}

extension LocalSource {
  /// Where a tool is meant rather than a model: the first colour of its maker's models.
  var color: Color {
    switch self {
    case .claude: NX.series(1)
    case .codex: NX.series(0)
    case .cowork: NX.series(4)
    case .gemini: NX.series(5)
    case .antigravity: NX.series(7)
    }
  }
}

extension UsageTotals {
  /// A total in the metric of a chart. An estimate stands beside the known cost, never in it.
  func text(_ metric: UsageMetric) -> String {
    switch metric {
    case .cost: [NXFormat.cost(self), NXFormat.estimate(self)].compactMap { $0 }.joined(separator: " + ")
    case .newTokens: NXFormat.tokens(newTokens, atLeast: atLeast.new)
    case .allTokens: NXFormat.tokens(allTokens, atLeast: atLeast.all)
    }
  }
}

extension UsageDashboard {
  /// What each model used in the day or hour that is pointed at, and all of them together.
  @MainActor func tip(at start: Date, _ metric: UsageMetric, width: CGFloat = 220, color: (UsagePart) -> Color) -> ChartTip {
    let used = parts.map { ($0, totals(at: start, $0)) }.filter { $0.1.requests > 0 }
    var rows = used.map { (name: $0.0.name, value: $0.1.text(metric), color: Optional(color($0.0))) }
    if used.count != 1 {
      let known = used.map { $0.1.value(metric) }.reduce(0, +), estimate = metric == .cost ? used.map(\.1.estimatedCost).reduce(0, +) : 0
      let sums = [
        known > 0 || estimate == 0 ? metric == .cost ? NXFormat.usd(Decimal(known)) : NXFormat.compact(known) : nil,
        estimate > 0 ? "≈ " + NXFormat.usd(estimate) : nil,
      ]
      rows.append((L("Total"), sums.compactMap { $0 }.joined(separator: " + "), nil))
    }
    return ChartTip(title: hourly ? NXFormat.dateTime(start) : NXFormat.longDay(start), rows: rows, width: width)
  }
}

/// "A, B, C" with the reader's own comma.
func listed(_ names: [String]) -> String { names.dropFirst().reduce(names.first ?? "") { L("%@, %@", $0, $1) } }

/// The model as the tables name it.
func modelName(_ id: String) -> String { id == "unknown" ? L("Not recognized") : id }

/// A square of colour that stands inside a line of text.
func swatch(_ color: Color) -> Text { Text(Image(systemName: "square.fill")).font(.system(size: 8)).foregroundStyle(color).baselineOffset(1) + Text("  ") }

enum TokenKind: CaseIterable {
  case fresh, writes, output, cached
  var title: String {
    switch self {
    case .fresh: L("New input")
    case .writes: L("Cache write")
    case .output: L("Output")
    case .cached: L("Cache read")
    }
  }
  var color: Color {
    switch self {
    case .fresh: NX.tokenInput
    case .writes: NX.tokenWrite
    case .output: NX.tokenOutput
    case .cached: NX.unknown
    }
  }
  /// The sum, and what is known of it when some log leaves the count out.
  func count(in t: UsageTotals) -> (sum: Int?, atLeast: Int) {
    switch self {
    case .fresh: (t.fresh, t.atLeast.fresh)
    case .writes: (t.writes, t.atLeast.writes)
    case .output: (t.output, t.atLeast.output)
    case .cached: (t.cached, t.atLeast.cached)
    }
  }
}

/// Kinds of tokens with their amounts, each with a bar for its part of them all.
struct TokenMix: View {
  let totals: UsageTotals
  let kinds: [TokenKind]

  var body: some View {
    let parts = kinds.map { ($0, $0.count(in: totals)) }
    let all = parts.map { Double($0.1.sum ?? $0.1.atLeast) }.reduce(0, +)
    VStack(spacing: 11) {
      ForEach(parts, id: \.0) { kind, n in
        let share = all > 0 ? Double(n.sum ?? n.atLeast) / all : 0
        VStack(spacing: 5) {
          HStack(spacing: NX.Space.s) {
            Text(kind.title).foregroundStyle(NX.textSecondary)
            Spacer(minLength: NX.Space.s)
            Text(NXFormat.tokens(n.sum, atLeast: n.atLeast)).fontWeight(.medium)
            Text(NXFormat.percent(share)).foregroundStyle(NX.textTertiary).frame(width: 32, alignment: .trailing)
          }
          MeterBar(fraction: share > 0 ? share : nil, color: kind.color)
        }
        .accessibilityElement(children: .combine)
      }
    }
    .font(NX.Font.callout).monospacedDigit().lineLimit(1)
  }
}

/// What a tool used of everything, in the colours of its models.
struct ToolBar: View {
  let d: UsageDashboard
  let source: LocalSource
  var metric = UsageMetric.cost
  let color: (UsagePart) -> Color

  var body: some View {
    let amount: (UsageTotals) -> Double = { metric == .cost ? $0.spent.doubleValue : $0.value(metric) }
    SegmentBar(segments: d.split(source).map { .init(id: $0.part.id, value: amount($0.totals), color: color($0.part)) }.filter { $0.value > 0 }, total: amount(d.totals), height: 4)
  }
}

/// Small colored square used in legends.
struct SourceSwatch: View {
  var source: LocalSource
  var body: some View {
    RoundedRectangle(cornerRadius: 2).fill(source.color).frame(width: 8, height: 8)
      .accessibilityHidden(true)
  }
}

/// How fresh the figures are. What else there is to know about the collection is a hover or a click away.
struct UsagePulse: View {
  let store: LocalUsageStore
  let prices: PriceUpdater
  var open: () -> Void

  var body: some View {
    let data = store.snapshot
    let latest = data.coverage.values.compactMap(\.last).max()
    let total = data.coverage.values.map(\.total).reduce(0, +), complete = data.coverage.values.map(\.complete).reduce(0, +)
    let state = !store.enabled ? L("Collection paused") : store.watching ? L("Live log updates") : L("Incremental catch-up")
    let facts = [
      state, LP("%@ log file", "%@ log files", data.files),
      prices.updating ? L("Updating prices…") : data.pricesUpdated.map { L("Prices updated %@", NXFormat.relative($0)) } ?? L("Built-in prices"),
      total > 0 ? L("Reliable records %@", NXFormat.share(complete, of: total)) : nil,
    ].compactMap { $0 }
    Button(action: open) {
      HStack(spacing: 6) {
        StatusDot(tone: !store.enabled ? .paused : store.error != nil ? .critical : store.watching ? .good : .info, size: 7)
        TimelineView(.periodic(from: .now, by: 1)) { context in
          Text(latest.map { L("Latest event %@", NXFormat.relative($0, now: context.date)) } ?? state).monospacedDigit()
        }
      }
      .lineLimit(1).fixedSize()
    }
    .buttonStyle(.quiet).padding(.trailing, -7)
    .help(facts.joined(separator: "\n"))
  }
}

/// What keeps the figures from being complete, and offers that wait for an answer. Absent when there is
/// nothing of the kind.
struct UsageNotices: View {
  let store: LocalUsageStore
  let prices: PriceUpdater
  /// Of the period shown. Nil outside the overview, where only the collection itself matters.
  var totals: UsageTotals?
  var show: (UsageTab) -> Void
  @AppStorage("usage.furtherOfferClosed") private var offerClosed = false

  private struct Item: Identifiable {
    let id: String, symbol: String, color: Color, subject: String, sentence: String
    var actions: [(title: String, accent: Bool, run: () -> Void)]
  }

  var body: some View {
    let items = items
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: 2) {
        SectionTitle(title: L("Worth a Look"))
        ForEach(items) { item in
          AttentionRow(symbol: item.symbol, color: item.color, subject: item.subject, sentence: item.sentence) {
            ForEach(item.actions, id: \.title) { a in Button(a.title, action: a.run).buttonStyle(.quiet(a.accent ? NX.accent : NX.textSecondary)).fixedSize() }
          }
        }
      }
    }
  }

  private var items: [Item] {
    var items = [Item]()
    let data = store.snapshot
    if !store.enabled, store.hasStatistics {
      items.append(
        Item(
          id: "paused", symbol: "pause.circle", color: NX.paused, subject: L("Collection paused"), sentence: L("What is already recorded stays visible; new usage is not collected."),
          actions: [(L("Resume"), true, { store.authorize(true) })]))
    }
    if let error = store.error {
      items.append(Item(id: "error", symbol: "xmark.octagon", color: NX.critical, subject: error, sentence: "", actions: [(L("Catch up now"), true, { store.refresh() })]))
    }
    guard let t = totals else { return items }
    if data.errors + data.unreadable > 0 {
      items.append(
        Item(
          id: "unread", symbol: "exclamationmark.triangle", color: NX.warning, subject: L("Part of the logs could not be read"), sentence: L("The usage recorded there is missing here."),
          actions: [(L("Details"), false, { show(.quality) })]))
    }
    if t.doubtful > 0 {
      items.append(
        Item(
          id: "doubtful", symbol: "questionmark.circle", color: NX.warning, subject: L("%@ uncertain not counted", t.doubtful), sentence: L("Their figures cannot be verified yet."),
          actions: [(L("Details"), false, { show(.quality) })]))
    }
    let missing = data.modelsWithoutPrice
    if let first = missing.first, !prices.automatic {
      items.append(
        Item(
          id: "prices", symbol: "tag", color: NX.accent,
          subject: missing.count > 1 ? L("%@ models have no published price yet", missing.count) : first.price == nil ? L("No price known for %@", first.model) : L("%@ is priced by estimate", first.model),
          sentence: L("Turn on price updates once, and new models are priced without updating the app."),
          actions: [(L("Details"), false, { show(.prices) }), (L("Update Prices Automatically"), true, { prices.setAutomatic(true) })]))
    } else if t.unpriced > t.doubtful {
      items.append(
        Item(
          id: "unpriced", symbol: "tag", color: NX.warning, subject: LP("%@ request without a price", "%@ requests without a price", t.unpriced - t.doubtful), sentence: L("Not part of the cost."),
          actions: [(L("Details"), false, { show(.prices) })]))
    }
    if store.enabled, !store.readsFurther, !offerClosed {
      items.append(
        Item(
          id: "further", symbol: "square.stack.3d.up", color: NX.accent, subject: L("NEXUS can count more tools now"),
          sentence: L("Claude Desktop, Gemini CLI, Antigravity and archived Codex sessions. Their logs are read only if you allow it."),
          actions: [(L("Not Now"), false, { offerClosed = true }), (L("Allow"), true, { store.authorize(true, further: true) })]))
    }
    return items
  }
}

/// Shown instead of statistics until the user has allowed reading the logs. Names every folder first.
struct UsageAuthorizationCard: View {
  let store: LocalUsageStore

  var body: some View {
    Card {
      VStack(alignment: .leading, spacing: NX.Space.m) {
        CardHeader(L("Usage recorded on this Mac"), symbol: "internaldrive")
        Text(
          L(
            "NEXUS reads the logs these tools write anyway and keeps only token counts, models and times. No text is kept, nothing is sent, and the tools are left as they are."
          )
        )
        .font(NX.Font.callout).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
        Grid(alignment: .topLeading, horizontalSpacing: NX.Space.l, verticalSpacing: 6) {
          ForEach(LocalSource.allCases, id: \.self) { source in
            let places = store.places.filter { $0.source == source }.map(\.place)
            if !places.isEmpty {
              GridRow {
                HStack(spacing: 6) { SourceSwatch(source: source); Text(source.rawValue) }
                Text(places.joined(separator: "\n")).font(NX.Font.monoSmall).foregroundStyle(NX.textSecondary).textSelection(.enabled)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
          }
        }
        .font(NX.Font.callout)
        HStack(spacing: NX.Space.s) {
          Button(L("Allow and Start")) { store.authorize(true, further: true) }.buttonStyle(.borderedProminent)
          Button(L("Only Claude Code and Codex")) { store.authorize(true, further: false) }.buttonStyle(.quiet)
          if let error = store.error { Text(error).font(NX.Font.callout).foregroundStyle(NX.critical) }
        }
        .padding(.top, 2)
      }
    }
  }
}

/// A cost in the user's own currency beside the dollars it is really stated in.
@MainActor struct UsageMoney {
  let text: String
  let explanation: String

  /// In the currency subscriptions are added up in; without one, in yuan for the Chinese interface.
  /// Nil when that is the dollar or no rate is known.
  init?(_ d: UsageDashboard, _ settings: AppSettings, in currency: String? = nil) {
    let own = settings.exchangeRates
    let code = currency ?? (own.baseCurrency != "USD" ? own.baseCurrency : NXLocalization.shared.language == .simplifiedChinese ? "CNY" : "USD")
    guard code != "USD", let (amount, rate) = d.converted(to: code, own: own) else { return nil }
    text = NXFormat.currency(amount, code: code)
    let value = "1 USD = " + NXFormat.number(rate.value.doubleValue, digits: 4) + " " + code
    explanation = rate.day.map { L("The cost of each day at the rate published for it, or the last one before. Newest: %@ (%@)", value, NXFormat.statedDay($0)) }
      ?? L("At the exchange rate you entered: %@", value)
  }
}
