import NexusCore
import SwiftUI

extension UsageDetail {
  // Non-optional keys for table sorting; missing values sort first.
  var freshSort: Int { fresh ?? -1 }
  var writesSort: Int { writes ?? -1 }
  var outputSort: Int { output ?? -1 }
  var cachedSort: Int { cached ?? -1 }
  var newSort: Int { newTokens ?? -1 }
  var costSort: Double { cost?.doubleValue ?? -1 }
}

/// Call details tab: the most recent indexed calls with filters.
struct UsageCalls: View {
  let store: LocalUsageStore
  @State private var source: LocalSource?
  @State private var uncertainOnly = false
  @State private var query = ""
  @State private var sort = [KeyPathComparator(\UsageDetail.time, order: .reverse)]
  @State private var width: CGFloat = 1000

  var body: some View {
    let all = store.snapshot.recent
    let rows = all.filter {
      (source == nil || $0.source == source) && (!uncertainOnly || $0.uncertain)
        && (query.isEmpty || $0.model.localizedCaseInsensitiveContains(query))
    }
    .sorted(using: sort)
    VStack(alignment: .leading, spacing: NX.Space.m) {
        FlowLayout(spacing: NX.Space.m) {
          Picker(L("Source"), selection: $source) {
            Text(L("All sources")).tag(LocalSource?.none)
            ForEach(store.snapshot.sources, id: \.self) { Text($0.rawValue).tag(LocalSource?.some($0)) }
          }
          .fixedSize()
          Toggle(L("Uncertain only"), isOn: $uncertainOnly).fixedSize()
          TextField(L("Search model"), text: $query).textFieldStyle(.roundedBorder).frame(width: 180)
          Text(L("%@ of the latest %@ calls", rows.count, all.count))
            .font(NX.Font.caption).foregroundStyle(NX.textSecondary).fixedSize()
            .frame(height: 22)
        }
        .font(NX.Font.callout)
        if rows.isEmpty {
          Text(all.isEmpty ? L("No usage events found. Check access or wait for new records.") : L("No calls match these filters"))
            .font(NX.Font.callout).foregroundStyle(NX.textSecondary)
        } else {
          // A narrow window shows the kinds of tokens as one sum, so that the cost stays in sight.
          Group {
            if width >= 860 {
              Table(rows, sortOrder: $sort) { nameColumns; kindColumns; costAndCaptureColumns }
            } else {
              Table(rows, sortOrder: $sort) { nameColumns; sumColumns; costColumn }
            }
          }
          .tableStyle(.inset(alternatesRowBackgrounds: false))
          .scrollContentBackground(.hidden)
          .monospacedDigit()
          .frame(height: CGFloat(rows.count) * 26 + 34)
          .scrollDisabled(true)
        }
    }
    .offeredWidth($width)
  }

  private typealias Order = KeyPathComparator<UsageDetail>

  @TableColumnBuilder<UsageDetail, Order> private var nameColumns: some TableColumnContent<UsageDetail, Order> {
    TableColumn(L("Time"), value: \.time) { r in Text(shortTime(r.time)).help(NXFormat.dateTime(r.time)) }
      .width(min: 90, ideal: 106)
    TableColumn(L("Source"), value: \.source.rawValue) { r in
      HStack(spacing: 6) { SourceSwatch(source: r.source); Text(r.source.rawValue) }
    }
    .width(min: 96, ideal: 100)
    TableColumn(L("Model"), value: \.model) { r in
      Text(modelName(r.model)).font(NX.Font.mono).truncationMode(.middle).help(r.model)
    }
    .width(min: 110, ideal: 128)
  }

  @TableColumnBuilder<UsageDetail, Order> private var kindColumns: some TableColumnContent<UsageDetail, Order> {
    TableColumn(L("New input"), value: \.freshSort) { r in count(r.fresh) }.width(min: 44, ideal: 48)
    TableColumn(L("Cache write"), value: \.writesSort) { r in count(r.writes) }.width(min: 44, ideal: 48)
    TableColumn(L("Output"), value: \.outputSort) { r in count(r.output) }.width(min: 44, ideal: 48)
    TableColumn(L("Cache read"), value: \.cachedSort) { r in count(r.cached, muted: true) }.width(min: 48, ideal: 52)
  }

  @TableColumnBuilder<UsageDetail, Order> private var sumColumns: some TableColumnContent<UsageDetail, Order> {
    TableColumn(L("New tokens"), value: \.newSort) { r in count(r.newTokens) }.width(min: 60, ideal: 66)
    TableColumn(L("Cache read"), value: \.cachedSort) { r in count(r.cached, muted: true) }.width(min: 48, ideal: 52)
  }

  @TableColumnBuilder<UsageDetail, Order> private var costColumn: some TableColumnContent<UsageDetail, Order> {
    TableColumn(L("Cost"), value: \.costSort) { r in
      Text(r.uncertain ? L("Not counted") : costText(NXFormat.usd(r.cost), estimated: r.estimated)).fontWeight(.semibold)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .width(min: 60, ideal: 66)
  }

  @TableColumnBuilder<UsageDetail, Order> private var costAndCaptureColumns: some TableColumnContent<UsageDetail, Order> {
    costColumn
    TableColumn(L("Capture")) { (r: UsageDetail) in CaptureChip(detail: r) }.width(min: 64, ideal: 68)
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
