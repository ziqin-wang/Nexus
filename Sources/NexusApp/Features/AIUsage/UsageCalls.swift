import NexusCore
import SwiftUI

extension UsageDetail {
  // Non-optional keys for table sorting; missing values sort first.
  var freshSort: Int { fresh ?? -1 }
  var writesSort: Int { writes ?? -1 }
  var outputSort: Int { output ?? -1 }
  var cachedSort: Int { cached ?? -1 }
  var costSort: Double { cost?.doubleValue ?? -1 }
  var originSort: String { origin.title }
}

/// Call details tab: the most recent indexed calls with filters.
struct UsageCalls: View {
  let store: LocalUsageStore
  @State private var source: LocalSource?
  @State private var origin: UsageOrigin?
  @State private var uncertainOnly = false
  @State private var query = ""
  @State private var sort = [KeyPathComparator(\UsageDetail.time, order: .reverse)]
  @State private var width: CGFloat = 1000

  var body: some View {
    let all = store.snapshot.recent
    let rows = all.filter {
      (source == nil || $0.source == source) && (origin == nil || $0.origin == origin)
        && (!uncertainOnly || $0.uncertain)
        && (query.isEmpty || $0.model.localizedCaseInsensitiveContains(query))
    }
    .sorted(using: sort)
    Card(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        FlowLayout(spacing: NX.Space.m) {
          Picker(L("Source"), selection: $source) {
            Text(L("All sources")).tag(LocalSource?.none)
            ForEach(LocalSource.allCases, id: \.self) { Text($0.rawValue).tag(LocalSource?.some($0)) }
          }
          .fixedSize()
          Picker(L("Launch source"), selection: $origin) {
            Text(L("All launch sources")).tag(UsageOrigin?.none)
            ForEach(UsageOrigin.allCases, id: \.self) { Text($0.title).tag(UsageOrigin?.some($0)) }
          }
          .fixedSize()
          Toggle(L("Uncertain only"), isOn: $uncertainOnly).fixedSize()
          TextField(L("Search model"), text: $query).textFieldStyle(.roundedBorder).frame(width: 180)
          Text(L("%@ of the latest %@ calls", rows.count, all.count))
            .font(NX.Font.caption).foregroundStyle(NX.textSecondary).fixedSize()
            .frame(height: 22)
        }
        .font(NX.Font.callout)
        .padding(NX.Space.l)
        Divider()
        if rows.isEmpty {
          Text(all.isEmpty ? L("No usage events found. Check access or wait for new records.") : L("No calls match these filters"))
            .font(NX.Font.callout).foregroundStyle(NX.textSecondary).padding(NX.Space.l)
        } else {
          ScrollView(.horizontal) {
          Table(rows, sortOrder: $sort) {
            TableColumn(L("Time"), value: \.time) { r in
              Text(shortTime(r.time)).help(NXFormat.dateTime(r.time))
            }
            .width(min: 72, ideal: 84)
            TableColumn(L("Source"), value: \.source.rawValue) { r in
              HStack(spacing: 6) { SourceSwatch(source: r.source); Text(r.source.rawValue) }
            }
            .width(min: 80, ideal: 88)
            TableColumn(L("Launch source"), value: \.originSort) { r in Text(r.origin.shortTitle) }.width(min: 56, ideal: 64)
            TableColumn(L("Model"), value: \.model) { r in Text(r.model).font(NX.Font.mono).help(r.model) }
              .width(min: 96, ideal: 110)
            TableColumn(L("New input"), value: \.freshSort) { r in count(r.fresh) }.width(min: 44, ideal: 48)
            TableColumn(L("Cache write"), value: \.writesSort) { r in count(r.writes) }.width(min: 44, ideal: 48)
            TableColumn(L("Output"), value: \.outputSort) { r in count(r.output) }.width(min: 44, ideal: 48)
            TableColumn(L("Cache read"), value: \.cachedSort) { r in count(r.cached, muted: true) }.width(min: 48, ideal: 52)
            TableColumn(L("Cost"), value: \.costSort) { r in
              Text(r.uncertain ? L("Not counted") : NXFormat.usd(r.cost)).fontWeight(.semibold)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 56, ideal: 60)
            TableColumn(L("Capture")) { r in CaptureChip(detail: r) }.width(min: 56, ideal: 60)
          }
          .monospacedDigit()
          .frame(width: max(820, width), height: CGFloat(rows.count) * 26 + 34)
          .scrollDisabled(true)
          }
        }
      }
    }
    .background(
      GeometryReader { g in
        Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { width = $1 }
      })
  }

  /// Time only for today, otherwise month, day and time.
  private func shortTime(_ date: Date) -> String {
    Calendar.current.isDateInToday(date)
      ? date.formatted(.nxDateTime.hour().minute().second())
      : date.formatted(.nxDateTime.month(.abbreviated).day().hour().minute())
  }

  private func count(_ v: Int?, muted: Bool = false) -> some View {
    Text(v.map { NXFormat.compact(Double($0)) } ?? "—")
      .foregroundStyle(muted ? NX.textSecondary : NX.textPrimary)
      .frame(maxWidth: .infinity, alignment: .trailing)
  }
}
