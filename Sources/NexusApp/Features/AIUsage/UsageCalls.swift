import NexusCore
import SwiftUI

extension UsageDetail {
  /// When exactly, and how the call got into the index.
  var captured: String {
    let how =
      uncertain
      ? L("Its starting state could not be verified. Listed, not counted.")
      : live ? L("Captured within 120 seconds of being written") : L("Read by a catch-up pass or after a restart")
    return NXFormat.dateTime(time) + "\n" + how
  }
}

/// The columns every list of calls is made of.
@MainActor enum CallColumn {
  /// With a colour for the tool where there are several.
  static func model(marked: Bool) -> QuietColumn<UsageDetail> {
    .name(L("Model"), order: { $0.model }, help: { $0.model }) { r in
      let label = Text(modelName(r.model)).font(NX.Font.mono) + Text("  " + r.source.rawValue).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
      return marked ? swatch(r.source.color) + label : label
    }
  }
  static var new: QuietColumn<UsageDetail> { count(L("New tokens"), \.newTokens) }
  static var cacheRead: QuietColumn<UsageDetail> { count(L("Cache read"), \.cached, muted: true) }
  static var kinds: [QuietColumn<UsageDetail>] { [count(L("New input"), \.fresh), count(L("Cache write"), \.writes), count(L("Output"), \.output)] }
  static var cost: QuietColumn<UsageDetail> {
    .figure(L("Cost"), width: 84, order: { $0.cost?.doubleValue ?? -1 }) { r in
      r.uncertain ? Text(L("Not counted")).foregroundStyle(NX.warning) : Text(costText(NXFormat.usd(r.cost), estimated: r.estimated)).fontWeight(.semibold)
    }
  }

  /// Missing counts are sorted below every other.
  private static func count(_ title: String, _ value: @escaping (UsageDetail) -> Int?, muted: Bool = false) -> QuietColumn<UsageDetail> {
    .figure(title, width: 70, order: { Double(value($0) ?? -1) }) { r in
      Text(value(r).map { NXFormat.compact(Double($0)) } ?? "—").foregroundStyle(muted ? NX.textSecondary : NX.textPrimary)
    }
  }
}

/// Calls tab: the most recent calls, with filters.
struct UsageCalls: View {
  let store: LocalUsageStore
  @State private var source: LocalSource?
  @State private var uncertainOnly = false
  @State private var query = ""
  @State private var width: CGFloat = 932

  var body: some View {
    let all = store.snapshot.recent, tools = LocalSource.allCases.filter { s in all.contains { $0.source == s } }
    let rows = all.filter {
      (source == nil || $0.source == source) && (!uncertainOnly || $0.uncertain) && (query.isEmpty || $0.model.localizedCaseInsensitiveContains(query))
    }
    VStack(alignment: .leading, spacing: NX.Space.s) {
      SectionTitle(title: L("Latest calls"), detail: rows.count == all.count ? "\(all.count)" : L("%@ of the latest %@ calls", rows.count, all.count)) {
        HStack(spacing: NX.Space.l) {
          if uncertainOnly || all.contains(where: \.uncertain) {
            QuietMenu(title: L("Uncertain"), selection: $uncertainOnly, options: [(false, L("All calls")), (true, L("Uncertain only"))])
          }
          if tools.count > 1 { QuietMenu(title: L("Source"), selection: $source, options: [(nil, L("All sources"))] + tools.map { ($0, $0.rawValue) }) }
          QuietSearch(prompt: L("Search model"), text: $query)
        }
      }
      if rows.isEmpty {
        Text(all.isEmpty ? L("No usage events found. Check access or wait for new records.") : L("No calls match these filters"))
          .font(NX.Font.callout).foregroundStyle(NX.textSecondary)
      } else {
        // A narrow window shows the kinds of tokens as one sum, so that the cost stays in sight.
        QuietTable(
          rows,
          columns: [time, CallColumn.model(marked: tools.count > 1)] + (width >= 760 ? CallColumn.kinds : [CallColumn.new]) + [CallColumn.cacheRead, CallColumn.cost],
          sortedBy: L("Time"))
      }
    }
    .offeredWidth($width)
  }

  /// The newest first, unlike other names.
  private var time: QuietColumn<UsageDetail> {
    QuietColumn(title: L("Time"), width: 104, trailing: false, order: .figure { $0.time.timeIntervalSince1970 }, help: \.captured) { r in
      Text(Calendar.current.isDateInToday(r.time) ? r.time.formatted(.nxDateTime.hour().minute().second()) : r.time.formatted(.nxDateTime.month(.abbreviated).day().hour().minute()))
        .foregroundStyle(NX.textSecondary)
    }
  }
}
