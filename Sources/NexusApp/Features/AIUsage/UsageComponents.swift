import NexusCore
import SwiftUI

// Shared pieces of the AI usage page, dashboard card and menu bar.

extension LocalSource {
  /// Assigned by entity, never by rank: Claude Code orange, Codex blue.
  var color: Color { self == .claude ? NX.series(1) : NX.series(0) }
}

extension UsageOrigin {
  var title: String {
    switch self {
    case .cli: "CLI"
    case .desktop: L("Desktop / IDE")
    case .automation: "SDK / Exec"
    case .agent: L("Subagent")
    case .unknown: L("Unknown")
    }
  }
  /// For narrow places such as the live feed.
  var shortTitle: String {
    switch self {
    case .desktop: L("Desktop app")
    case .automation: "SDK"
    default: title
    }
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
      .foregroundStyle(tone == .neutral ? NX.textSecondary : tone.color)
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .background((tone == .neutral ? NX.unknown : tone.color).opacity(0.13), in: Capsule())
      .help(help)
  }
}

/// One-line collection status at the top of the page: live state, latest event, files, prices and
/// a data quality pill that opens the quality tab.
struct UsageStatusBar: View {
  let store: LocalUsageStore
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
      }
      if let latest {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          Text(L("Latest event %@", NXFormat.relative(latest, now: context.date)))
        }
        .foregroundStyle(NX.textSecondary)
      }
      Text(L("%@ log files", data.files)).foregroundStyle(NX.textSecondary)
      if !data.version.isEmpty {
        Text(L("Prices %@", data.version)).foregroundStyle(NX.textSecondary).lineLimit(1)
      }
      Spacer(minLength: 8)
      if store.busy {
        ProgressView().controlSize(.small)
        Button(L("Cancel")) { store.cancel() }.controlSize(.small)
      }
      if total > 0 {
        let fraction = Double(complete) / Double(total)
        let qualityTone: Tone = doubtful > 0 || data.errors > 0 ? .warning : .good
        Button(action: openQuality) {
          HStack(spacing: 5) {
            Image(systemName: qualityTone.symbol).font(.system(size: 10, weight: .bold))
            Text(L("Data quality %@", NXFormat.percent(fraction, digits: fraction < 1 ? 1 : 0)))
          }
          .font(NX.Font.captionMedium)
          .foregroundStyle(qualityTone.color)
          .padding(.horizontal, 9)
          .padding(.vertical, 4)
          .background(qualityTone.color.opacity(0.13), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(L("Open the data quality tab"))
      }
    }
    .font(NX.Font.callout)
    .lineLimit(1)
    .padding(.horizontal, NX.Space.l)
    .padding(.vertical, 10)
    .background(NX.surface, in: RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous).strokeBorder(NX.hairline))
  }
}

/// Shown instead of statistics until the user allows reading the two log folders.
struct UsageAuthorizationCard: View {
  let store: LocalUsageStore

  var body: some View {
    Card {
      VStack(alignment: .leading, spacing: NX.Space.m) {
        CardHeader(L("Usage recorded on this Mac"), symbol: "internaldrive")
        Text(
          L(
            "Reads only JSONL in ~/.claude/projects/ and ~/.codex/sessions/. Excludes web activity, other devices and unlogged requests."
          )
        )
        .font(NX.Font.callout).foregroundStyle(NX.textSecondary)
        HStack {
          Button(L("Allow both folders and start")) { store.authorize(true) }
            .buttonStyle(.borderedProminent)
          if let error = store.error { Text(error).font(NX.Font.callout).foregroundStyle(NX.critical) }
        }
      }
    }
  }
}
