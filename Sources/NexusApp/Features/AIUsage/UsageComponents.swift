import NexusCore
import SwiftUI

// Shared pieces of the AI usage page, dashboard card and menu bar.

extension LocalSource {
  /// Assigned by entity, never by rank.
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

/// "A, B, C" with the reader's own comma.
func listed(_ names: [String]) -> String { names.dropFirst().reduce(names.first ?? "") { L("%@, %@", $0, $1) } }

/// The model as the tables name it.
func modelName(_ id: String) -> String { id == "unknown" ? L("Not recognized") : id }

/// Which tool to look at: side by side while they are few, a menu once they are many.
struct SourcePicker: View {
  let sources: [LocalSource]
  @Binding var source: LocalSource?

  var body: some View {
    let picker = Picker(L("Source"), selection: $source) {
      Text(L("All sources")).tag(LocalSource?.none)
      ForEach(sources, id: \.self) { Text($0.rawValue).tag(LocalSource?.some($0)) }
    }
    .labelsHidden().fixedSize()
    if sources.count > 3 { picker.pickerStyle(.menu) } else { picker.pickerStyle(.segmented) }
  }
}

/// Three parts in one row: the first and the last at its ends, the middle one next to either of them.
/// Where they do not fit side by side, the middle part moves to lines of its own below.
///
/// Each part exists once. `ViewThatFits` builds all of them again for every arrangement it tries. With a
/// system control among them, aligned by its text, every layout pass then asks for another one, until macOS
/// ends the app.
struct FoldingRow: Layout {
  var alignment: VerticalAlignment = .center
  /// Where the middle part stands while there is only one row.
  var middle: HorizontalEdge = .leading
  var spacing = NX.Space.m
  var lineSpacing = NX.Space.s

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    plan(proposal.width, subviews).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (part, frame) in zip(subviews, plan(bounds.width, subviews).frames) {
      part.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
    }
  }

  private func plan(_ offered: CGFloat?, _ parts: Subviews) -> (size: CGSize, frames: [CGRect]) {
    guard parts.count == 3 else { return (.zero, []) }
    let first = parts[0].dimensions(in: .unspecified), between = parts[1].dimensions(in: .unspecified)
    let besides = first.width + spacing + (between.width > 0 ? between.width + spacing : 0)
    let shortest = parts[2].sizeThatFits(ProposedViewSize(width: 0, height: nil)).width
    let width = offered ?? besides + parts[2].sizeThatFits(.unspecified).width
    let folded = between.width > 0 && besides + shortest > width
    let last = parts[2].dimensions(in: ProposedViewSize(width: folded ? shortest : max(shortest, width - besides), height: nil))

    let row = folded ? [first, last] : [first, between, last]
    let ascent = row.map { $0[alignment] }.max() ?? 0, height = ascent + (row.map { $0.height - $0[alignment] }.max() ?? 0)
    func frame(_ part: ViewDimensions, at x: CGFloat) -> CGRect { CGRect(x: x, y: ascent - part[alignment], width: part.width, height: part.height) }

    let start = frame(first, at: 0), end = frame(last, at: width - last.width)
    if folded {
      let size = parts[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
      let below = CGRect(origin: CGPoint(x: 0, y: height + lineSpacing), size: size)
      return (CGSize(width: width, height: below.maxY), [start, below, end])
    }
    var beside = frame(between, at: middle == .leading ? first.width + spacing : end.minX - spacing - between.width)
    beside.size.width += 1  // a rounding error must not wrap the last word
    return (CGSize(width: width, height: height), [start, beside, end])
  }
}

/// An offer in one line: what there is, what it needs, and one button to accept it.
struct UsageOffer<Extra: View>: View {
  let symbol: String, title: String, message: String, accept: String
  var action: () -> Void
  @ViewBuilder var extra: Extra

  var body: some View {
    HStack(alignment: .center, spacing: NX.Space.m) {
      Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(NX.accent)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(NX.Font.bodyMedium)
        Text(message).font(NX.Font.callout).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      extra
      Button(accept, action: action).buttonStyle(.borderedProminent)
    }
    .padding(.horizontal, NX.Space.l).padding(.vertical, NX.Space.m)
    .background(NX.selection, in: RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous))
  }
}

/// Colors of the token kinds. Cache reads are muted so new usage stands out.
enum TokenKind: CaseIterable {
  case fresh, writes, output, cached
  var color: Color {
    switch self {
    case .fresh: NX.series(6)
    case .writes: NX.series(3)
    case .output: NX.series(2)
    case .cached: NX.unknown.opacity(0.45)
    }
  }
  var title: String {
    switch self {
    case .fresh: L("New input")
    case .writes: L("Cache write")
    case .output: L("Output")
    case .cached: L("Cache read")
    }
  }
}

/// Horizontal bar of token kinds in proportion; kinds with no value are skipped.
struct TokenMixBar: View {
  var parts: [(TokenKind, Int?)]
  var height: CGFloat = 6

  var body: some View {
    let values = parts.compactMap { kind, value in value.map { (kind, max(0, $0)) } }
    let total = values.map(\.1).reduce(0, +)
    GeometryReader { geo in
      HStack(spacing: total > 0 ? 1 : 0) {
        if total == 0 {
          Rectangle().fill(NX.track)
        } else {
          ForEach(values.filter { $0.1 > 0 }, id: \.0) { kind, value in
            Rectangle().fill(kind.color)
              .frame(width: max(1, (geo.size.width - CGFloat(values.count - 1)) * CGFloat(value) / CGFloat(total)))
          }
        }
      }
    }
    .frame(height: height)
    .clipShape(Capsule())
    .accessibilityElement()
    .accessibilityLabel(
      values.map { "\($0.0.title) \(NXFormat.compact(Double($0.1)))" }.joined(separator: ", "))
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

/// Live / catch-up / uncertain chip of one recorded call.
struct CaptureChip: View {
  var detail: UsageDetail
  var body: some View {
    let (text, tone, help): (String, Tone, String) =
      detail.uncertain
      ? (L("Uncertain"), .warning, L("Its starting state could not be verified. Listed, not counted."))
      : detail.live
        ? (L("Live event"), .good, L("Captured within 120 seconds of being written"))
        : (L("Catch-up"), .neutral, L("Read by a catch-up pass or after a restart"))
    Text(text)
      .font(NX.Font.captionMedium)
      .foregroundStyle(tone == .neutral ? NX.textTertiary : tone.color)
      .lineLimit(1)
      .padding(.horizontal, tone == .neutral ? 0 : 7)
      .padding(.vertical, 2)
      .background(tone == .neutral ? .clear : tone.color.opacity(0.13), in: Capsule())  // only what is worth noticing gets a pill
      .help(help)
  }
}

/// One-line collection status at the top of the page: live state, latest event, files, prices and
/// a data quality pill that opens the quality tab.
struct UsageStatusBar: View {
  let store: LocalUsageStore
  let prices: PriceUpdater
  var openPrices: () -> Void
  var openQuality: () -> Void

  var body: some View {
    let data = store.snapshot
    let total = data.coverage.values.map(\.total).reduce(0, +)
    let complete = data.coverage.values.map(\.complete).reduce(0, +)
    let doubtful = data.coverage.values.map(\.doubtful).reduce(0, +)
    let latest = data.coverage.values.compactMap(\.last).max()
    let tone: Tone =
      !store.enabled ? .paused : (store.error != nil ? .critical : (store.watching ? .good : .info))
    HStack(spacing: 14) {
      HStack(spacing: 8) {
        StatusDot(tone: tone)
        Text(
          !store.enabled
            ? L("Collection paused") : (store.watching ? L("Live log updates") : L("Incremental catch-up"))
        )
        .font(NX.Font.bodyMedium)
        if !store.enabled {
          Button(L("Resume")) { store.authorize(true) }.buttonStyle(.quiet(NX.accent))
            .help(L("What is already recorded stays visible; new usage is not collected."))
        }
      }
      if let latest {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          Text(L("Latest event %@", NXFormat.relative(latest, now: context.date)))
        }
        .foregroundStyle(NX.textSecondary)
      }
      Text(LP("%@ log file", "%@ log files", data.files)).foregroundStyle(NX.textSecondary)
      if !data.version.isEmpty {
        Button(action: openPrices) {
          Text(prices.updating ? L("Updating prices…") : data.pricesUpdated.map { L("Prices updated %@", NXFormat.relative($0)) } ?? L("Built-in prices"))
            .foregroundStyle(NX.textSecondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(L("Open the prices tab"))
      }
      Spacer(minLength: 8)
      if store.busy {
        ProgressView().controlSize(.small)
        Button(L("Cancel")) { store.cancel() }.controlSize(.small)
      }
      if total > 0 {
        let qualityTone: Tone = doubtful > 0 || data.errors > 0 ? .warning : .good
        Button(action: openQuality) {
          HStack(spacing: 5) {
            Image(systemName: qualityTone.symbol).font(.system(size: 11)).foregroundStyle(qualityTone.color)
            Text(L("Reliable records %@", NXFormat.share(complete, of: total)))
          }
          .foregroundStyle(qualityTone == .good ? NX.textSecondary : qualityTone.color)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("Share of the records read so far. Use that no log mentions is not part of it."))
      }
    }
    .font(NX.Font.callout)
    .lineLimit(1)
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
            "NEXUS reads the logs these tools write anyway and keeps only token counts, models, times and limits. No text is kept, nothing is sent, and the tools are left as they are."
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

/// Offered once to whoever allowed Claude Code and Codex before other tools were supported.
struct FurtherToolsOffer: View {
  let store: LocalUsageStore
  @AppStorage("usage.furtherOfferClosed") private var closed = false

  var body: some View {
    if store.enabled, !store.readsFurther, !closed {
      UsageOffer(
        symbol: "square.stack.3d.up", title: L("NEXUS can count more tools now"),
        message: L("Claude Desktop, Gemini CLI, Antigravity and archived Codex sessions. Their logs are read only if you allow it."),
        accept: L("Allow"), action: { store.authorize(true, further: true) }
      ) {
        Button(L("Not Now")) { closed = true }.buttonStyle(.quiet)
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
