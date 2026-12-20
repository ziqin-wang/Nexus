import Charts
import NexusCore
import SwiftUI

struct OfflineUsageView: View {
  @Environment(AppContainer.self) private var container
  @Environment(Router.self) private var router
  @State private var range = 3
  @State private var provider = ""
  @State private var model = ""
  @State private var from = Date.now.addingTimeInterval(-86400 * 30)
  @State private var through = Date()
  @State private var byCost = false
  @State private var erase = false
  private var store: LocalUsageStore { container.usage }
  private var data: UsageSnapshot { store.snapshot }
  private let cal = Calendar.current
  private var today: Date { cal.startOfDay(for: .now) }
  private var month: Date { cal.dateInterval(of: .month, for: today)!.start }
  private var week: Date { cal.dateInterval(of: .weekOfYear, for: today)!.start }
  private var bounds: ClosedRange<Date> {
    let start = [
      today, cal.date(byAdding: .day, value: -6, to: today)!,
      cal.date(byAdding: .day, value: -29, to: today)!, month, cal.startOfDay(for: from),
    ][range]
    return start...max(start, range == 4 ? cal.startOfDay(for: through) : today)
  }

  var body: some View {
    let sourceRows = data.buckets.filter { provider.isEmpty || $0.source.rawValue == provider }
    let all = sourceRows.filter { model.isEmpty || $0.model == model }
    let period = bounds
    let rows = all.filter { period.contains($0.day) }
    VStack(alignment: .leading, spacing: NX.Space.l) {
      controls
      if data.scanned != nil {
        UsageCoverageView(data: data, watching: store.watching, enabled: store.enabled)
      }
      if !data.buckets.isEmpty {
        filters(sourceRows)
        HStack {
          summary(L("Today"), all.filter { $0.day == today })
          summary(L("This week"), all.filter { $0.day >= week && $0.day <= today })
          summary(L("This month"), all.filter { $0.day >= month && $0.day <= today })
        }
        if rows.isEmpty {
          Text(L("No local events in this period")).foregroundStyle(.secondary)
        } else {
          HStack {
            Card {
              VStack(alignment: .leading) {
                Text(L("Daily tokens by source")).font(NX.Font.cardTitle)
                Chart(rows) { row in
                  BarMark(x: .value(L("Date"), row.day, unit: .day), y: .value("Token", row.tokens))
                    .foregroundStyle(by: .value(L("Source"), row.source.rawValue))
                }.chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) }.frame(height: 174)
              }
            }
            share(rows).frame(width: 220)
          }
          ranking(rows)
        }
      }
    }
    .onChange(of: router.refreshRequest) { store.refresh() }
    .alert(L("Delete the index and stop automatic collection?"), isPresented: $erase) {
      Button(L("Cancel"), role: .cancel) {}
      Button(L("Delete"), role: .destructive) { Task { await store.erase() } }
    } message: {
      Text(L("Original logs, manual entries and prices are kept."))
    }
  }

  private var controls: some View {
    Card {
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Label(L("Usage recorded on this Mac"), systemImage: "internaldrive").font(
            NX.Font.cardTitle)
          Spacer()
          if store.busy {
            ProgressView().controlSize(.small)
            Button(L("Cancel")) { store.cancel() }
          } else if store.enabled {
            Button(L("Refresh")) { store.refresh() }
            Menu(L("Manage index")) {
              Button(L("Rebuild index")) { store.refresh(rebuild: true) }
              Button(L("Import prices…")) {
                if let url = FilePanels.chooseFile(
                  title: L("Choose local pricing file"), allowedExtensions: ["json"])
                {
                  store.refresh(priceFile: url)
                }
              }
              Button(L("Stop automatic collection")) { store.authorize(false) }
              Button(L("Delete index…"), role: .destructive) { erase = true }
            }
          } else {
            Button(L("Allow both folders and start")) { store.authorize(true) }.buttonStyle(
              .borderedProminent)
            Button(L("Delete index…")) { erase = true }
          }
        }
        Text(
          L(
            "Reads only JSONL in ~/.claude/projects/ and ~/.codex/sessions/. Excludes web activity, other devices and unlogged requests."
          ))
        if let scanned = data.scanned {
          Text(
            L(
              "%@ · %@ · %@ files · %@ parse errors · %@ unreadable · %@ unknown models",
              store.enabled ? L("Offline collection") : L("Collection paused"), scanned.formatted(),
              data.files, data.errors, data.unreadable, data.unknown))
          if let first = data.buckets.first, let last = data.buckets.last {
            Text(
              L(
                "%@ – %@   /   API estimate · %@ · excludes bills and quotas",
                first.day.formatted(date: .numeric, time: .omitted),
                last.day.formatted(date: .numeric, time: .omitted), data.version))
          } else {
            Text(L("No usage events found. Check access or wait for new records."))
          }
        }
        if let error = store.error { Text(error).foregroundStyle(NX.critical) }
      }.font(NX.Font.callout).foregroundStyle(.secondary)
    }
  }

  private func filters(_ rows: [UsageBucket]) -> some View {
    VStack(alignment: .leading) {
      HStack {
        Picker(L("Range"), selection: $range) {
          ForEach(
            Array(
              [L("Today"), L("Last 7 days"), L("Last 30 days"), L("This month"), L("Custom")]
                .enumerated()), id: \.offset
          ) { i, t in Text(t).tag(i) }
        }.pickerStyle(.segmented)
        Picker(L("Source"), selection: $provider) {
          Text(L("All sources")).tag("")
          ForEach(LocalSource.allCases, id: \.self) { s in Text(s.rawValue).tag(s.rawValue) }
        }.frame(width: 130).onChange(of: provider) { model = "" }
        Picker(L("Model"), selection: $model) {
          Text(L("All models")).tag("")
          ForEach(Set(rows.map(\.model)).sorted(), id: \.self) { Text($0).tag($0) }
        }.frame(width: 190)
      }.labelsHidden()
      if range == 4 {
        HStack {
          DatePicker(L("From"), selection: $from, in: ...through, displayedComponents: .date)
          DatePicker(L("To"), selection: $through, in: from..., displayedComponents: .date)
        }
      }
    }
  }

  private func total(_ rows: [UsageBucket], _ key: KeyPath<UsageBucket, Int?>) -> String {
    let values = rows.compactMap { $0[keyPath: key] }
    return values.count == rows.count ? values.reduce(0, +).formatted() : "—"
  }
  private func price(_ rows: [UsageBucket]) -> String {
    let priced = rows.map(\.priced).reduce(0, +)
    guard priced > 0 else { return L("Unknown") }
    let amount = rows.map(\.cost).reduce(0, +)
    return (priced == rows.map(\.requests).reduce(0, +) ? "" : L("Partial "))
      + amount.formatted(.currency(code: "USD").precision(.fractionLength(2...6)))
  }
  private func summary(_ title: String, _ rows: [UsageBucket]) -> some View {
    Card {
      VStack(alignment: .leading, spacing: 6) {
        Text(title + " Token").foregroundStyle(.secondary)
        Text(
          rows.map(\.counted).reduce(0, +) == 0 ? "—" : rows.map(\.tokens).reduce(0, +).formatted()
        ).font(NX.Font.metricL).minimumScaleFactor(0.6).lineLimit(1)
        Text("API ≈ " + price(rows)).font(NX.Font.callout)
      }.monospacedDigit()
    }
  }
  private func share(_ rows: [UsageBucket]) -> some View {
    let groups = Dictionary(grouping: rows, by: \.source)
    let values = groups.keys.sorted { $0.rawValue < $1.rawValue }
    return Card {
      VStack(alignment: .leading) {
        Text(L("Source share")).font(NX.Font.cardTitle)
        Chart(values, id: \.self) { source in
          SectorMark(
            angle: .value("Token", groups[source, default: []].map(\.tokens).reduce(0, +)),
            innerRadius: .ratio(0.7), angularInset: 1
          )
          .foregroundStyle(by: .value(L("Source"), source.rawValue))
        }.frame(height: 174)
      }
    }
  }
  private func ranking(_ rows: [UsageBucket]) -> some View {
    let groups = Dictionary(grouping: rows) { $0.source.rawValue + " · " + $0.model }
    let keys = groups.keys.sorted { a, b in
      let left = groups[a]!
      let right = groups[b]!
      return byCost
        ? left.map(\.cost).reduce(0, +) > right.map(\.cost).reduce(0, +)
        : left.map(\.tokens).reduce(0, +) > right.map(\.tokens).reduce(0, +)
    }
    return Card {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text(L("Model ranking")).font(NX.Font.cardTitle)
          Spacer()
          Picker(L("Sort"), selection: $byCost) {
            Text("Token").tag(false)
            Text(L("API cost")).tag(true)
          }.pickerStyle(.segmented).frame(width: 210)
        }
        ForEach(keys, id: \.self) { key in
          let list = groups[key]!
          Divider()
          HStack {
            Text(key).font(NX.Font.bodyMedium)
            Spacer()
            Text(
              (list.map(\.counted).reduce(0, +) == 0
                ? "—" : list.map(\.tokens).reduce(0, +).formatted()) + " Token  ·  " + price(list)
            ).monospacedDigit()
          }
          Text(
            L(
              "Input %@   Output %@   Cache read %@   Write %@   Reasoning %@   Priced %@/%@",
              total(list, \.input), total(list, \.output), total(list, \.cached),
              total(list, \.writes), total(list, \.reasoning), list.map(\.priced).reduce(0, +),
              list.map(\.requests).reduce(0, +))
          )
          .font(NX.Font.caption).foregroundStyle(.secondary)
          let doubtful = list.map(\.doubtful).reduce(0, +)
          if doubtful > 0 {
            Text(
              L(
                "%@ uncertain events not counted · %@ tokens", doubtful,
                list.map(\.doubtfulTokens).reduce(0, +).formatted())
            ).font(NX.Font.caption).foregroundStyle(NX.warning)
          }
          let input = list.compactMap(\.input).reduce(0, +)
          let output = list.compactMap(\.output).reduce(0, +)
          if list.allSatisfy({ $0.input != nil && $0.output != nil }) && input + output > 0 {
            ProgressView(value: Double(input), total: Double(input + output)).help(
              L("Input share of input and output"))
          }
        }
        Text(
          L(
            "Codex input includes cached tokens. Claude reports them separately. Output includes reasoning. A dash means missing data."
          )
        ).font(NX.Font.caption).foregroundStyle(.secondary)
      }
    }
  }
}

private struct UsageCoverageView: View {
  let data: UsageSnapshot
  let watching: Bool
  let enabled: Bool
  /// Raw launch labels behind "Unknown", most frequent first, so new client values can be mapped.
  private func labels(_ counts: [String: Int]) -> String {
    let text = counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
      .map { "\($0.key) ×\($0.value)" }.joined(separator: ", ")
    return text.isEmpty ? "" : L("Launch labels: %@", text)
  }
  private func originTitle(_ origin: UsageOrigin) -> String {
    switch origin {
    case .cli, .automation: return origin.rawValue
    case .desktop: return L("Desktop / IDE")
    case .agent: return L("Subagent")
    case .unknown: return L("Unknown")
    }
  }
  var body: some View {
    Card {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Label(
            enabled
              ? (watching ? L("Live log updates") : L("Incremental catch-up"))
              : L("Collection paused"), systemImage: "waveform.path.ecg"
          )
          .font(NX.Font.cardTitle)
          Spacer()
          Text(L("Coverage of indexed events only")).font(NX.Font.caption).foregroundStyle(
            .secondary)
        }
        ForEach(LocalSource.allCases, id: \.self) { tool in
          let c = data.coverage[tool] ?? SourceCoverage()
          HStack(spacing: 10) {
            Text(tool.rawValue).help(L("CLI events recorded live · %@", c.cliLive)).font(
              NX.Font.bodyMedium
            ).frame(width: 100, alignment: .leading)
            if c.total > 0 {
              let ratio = Double(c.complete) / Double(c.total)
              ProgressView(value: ratio).frame(width: 85)
              Text(ratio.formatted(.percent.precision(.fractionLength(1)))).monospacedDigit()
              Text(
                L(
                  "%@ of %@ complete · CLI %@ · live %@ · catch-up %@ · errors %@", c.complete,
                  c.total, c.cli, c.live, c.total - c.live, c.errors)
              )
              .font(NX.Font.callout).foregroundStyle(.secondary)
            } else {
              Text(L("No usage events found. Check access or wait for new records."))
                .foregroundStyle(.secondary)
            }
          }
        }
        Text(
          L(
            "High confidence requires model, counts and consistent deltas. CLI labels describe the launch source, not proof of human interaction."
          )
        ).font(NX.Font.caption).foregroundStyle(.secondary)
        if !data.coverage.values.allSatisfy({ $0.origins.isEmpty }) {
          DisclosureGroup(L("Coverage by launch source")) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
              GridRow {
                Text(L("Source"))
                Text(L("Launch source"))
                Text(L("Live event"))
                Text(L("Catch-up"))
                Text(L("High confidence"))
                Text(L("Limited"))
              }.foregroundStyle(.secondary)
              ForEach(LocalSource.allCases, id: \.self) { tool in
                ForEach(UsageOrigin.allCases, id: \.self) { origin in
                  if let item = data.coverage[tool]?.origins[origin], item.total > 0 {
                    GridRow {
                      Text(tool.rawValue)
                      Text(originTitle(origin)).help(
                        origin == .unknown ? labels(data.coverage[tool]?.unknownLabels ?? [:]) : "")
                      Text(item.live.formatted())
                      Text((item.total - item.live).formatted())
                      Text(
                        (Double(item.complete) / Double(item.total)).formatted(
                          .percent.precision(.fractionLength(1)))
                          + " (\(item.complete)/\(item.total))")
                      Text((item.total - item.complete).formatted())
                    }
                  }
                }
              }
            }.font(NX.Font.caption).monospacedDigit().frame(
              maxWidth: .infinity, alignment: .leading
            ).padding(.top, 8)
          }
        }
        if !data.recent.isEmpty {
          Divider()
          DisclosureGroup(L("Latest calls · all sources")) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
              ForEach(data.recent.prefix(12)) { row in
                GridRow {
                  Text(row.time.formatted(date: .numeric, time: .standard)).monospacedDigit()
                  Text(row.source.rawValue + " · " + originTitle(row.origin))
                  Text(row.model).lineLimit(1).help(row.model)
                  Text((row.tokens?.formatted() ?? "—") + " Token").monospacedDigit()
                  Text(row.live ? L("Live event") : L("Catch-up"))
                  Text(row.reliable ? L("High") : L("Limited")).foregroundStyle(
                    row.reliable ? NX.good : NX.warning)
                }.help(
                  L(
                    "Input %@ · Output %@", row.input?.formatted() ?? "—",
                    row.output?.formatted() ?? "—"))
              }
            }.font(NX.Font.caption).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
          }
        }
      }
    }
  }
}
