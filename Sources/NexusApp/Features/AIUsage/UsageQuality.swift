import NexusCore
import SwiftUI

/// Data quality tab: how trustworthy the records are, where they come from, how they are counted, and
/// the maintenance of the index.
struct UsageQuality: View {
  let store: LocalUsageStore
  @State private var confirmRebuild = false
  @State private var confirmErase = false
  @State private var width: CGFloat = 932

  var body: some View {
    let data = store.snapshot
    VStack(alignment: .leading, spacing: 28) {
      if !store.enabled { UsageAuthorizationCard(store: store) }
      headline(data)
      sources(data)
      modelTable(data)
      places(data)
      maintenance(data)
      Fold(title: L("How events are counted")) { rules }
    }
    .offeredWidth($width)
    .alert(L("Rebuild the index?"), isPresented: $confirmRebuild) {
      Button(L("Cancel"), role: .cancel) {}
      Button(L("Rebuild")) { store.refresh(rebuild: true) }
    } message: {
      Text(L("Reads every log again from its start. Requests whose logs are gone stay in the history."))
    }
    .alert(L("Delete the index and stop automatic collection?"), isPresented: $confirmErase) {
      Button(L("Cancel"), role: .cancel) {}
      Button(L("Delete"), role: .destructive) { Task { await store.erase() } }
    } message: {
      Text(L("Original logs, manual entries and prices are kept."))
    }
  }

  /// How far the records can be trusted.
  private func headline(_ data: UsageSnapshot) -> some View {
    let all = data.coverage.values
    let total = all.map(\.total).reduce(0, +), complete = all.map(\.complete).reduce(0, +), live = all.map(\.live).reduce(0, +)
    return Headline(
      label: L("Reliable records"), value: NXFormat.share(complete, of: total),
      notes: [
        (
          L("%@ of %@ records", NXFormat.integer(complete), NXFormat.integer(total)),
          L("Shares of the records read so far, not of everything you did: use that no log mentions cannot be known here.")
        )
      ]
    ) {
      MetricBlock(label: L("Live captures"), value: NXFormat.integer(live)).fixedSize().help(L("Captured within 120 seconds of being written"))
      MetricBlock(label: L("Catch-up"), value: NXFormat.integer(total - live)).fixedSize().help(L("Read by a catch-up pass or after a restart"))
      MetricBlock(label: L("Uncertain, not counted"), value: NXFormat.integer(all.map(\.doubtful).reduce(0, +))).fixedSize()
        .help(L("Figures that contradict each other, or a starting point nobody can verify: listed, but kept out of totals and cost until a later record settles it."))
    }
  }

  /// One fact about every tool. Nothing to report is written paler than what counts.
  private struct Fact: Identifiable {
    let id: String
    let value: (LocalSource, SourceCoverage) -> (text: String, plain: Bool)
  }

  /// The same questions for every tool, each asked once.
  private func sources(_ data: UsageSnapshot) -> some View {
    func count(_ title: String, _ value: @escaping (SourceCoverage) -> Int) -> Fact {
      Fact(id: title) { _, c in (NXFormat.integer(value(c)), value(c) == 0) }
    }
    let tools = data.sources.filter { (data.coverage[$0]?.total ?? 0) > 0 }
    // With one tool these are the figures above.
    let totals = tools.count > 1
      ? [
        Fact(id: L("High confidence")) { _, c in (NXFormat.integer(c.complete) + " / " + NXFormat.integer(c.total), c.total == 0) },
        count(L("Live captures"), \.live), count(L("Catch-up")) { $0.total - $0.live }, count(L("Uncertain, not counted"), \.doubtful),
      ] : []
    let facts = totals + [
      count(L("Repetitions removed"), \.repeats), count(L("Parse errors"), \.errors), count(L("Log files"), \.files),
      Fact(id: L("Latest event")) { _, c in (NXFormat.relative(c.last), false) },
      Fact(id: L("Official Limits")) { s, _ in
        data.quotas.filter { $0.source == s }.compactMap(\.asOf).max().map { (NXFormat.relative($0), false) } ?? (L("Not in the logs"), true)
      },
    ]
    return VStack(alignment: .leading, spacing: NX.Space.xs) {
      SectionTitle(title: L("By Tool"))
      if tools.isEmpty {
        Text(L("No usage events found. Check access or wait for new records.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
      } else {
        // The tools share the width evenly, which keeps their figures near the names on the left.
        QuietTable(
          facts,
          columns: [.name("") { Text($0.id).foregroundStyle(NX.textSecondary) }]
            + tools.map { s in
              .figure(s.rawValue, width: min(250, (width - 150) / CGFloat(tools.count) - NX.Space.m)) { fact in
                let v = fact.value(s, data.coverage[s] ?? SourceCoverage())
                return Text(v.text).foregroundStyle(v.plain ? NX.textTertiary : NX.textPrimary)
              }
            })
      }
    }
  }

  /// How the calls of each model were captured and priced.
  private func modelTable(_ data: UsageSnapshot) -> some View {
    let rows = data.modelCoverage, several = Set(rows.map(\.source)).count > 1
    func count(_ title: String, _ value: @escaping (UsageModelCoverage) -> Int, warns: Bool = false) -> QuietColumn<UsageModelCoverage> {
      .figure(title, width: 62, order: { Double(value($0)) }) { r in
        Text(NXFormat.integer(value(r))).foregroundStyle(value(r) == 0 ? NX.textTertiary : warns ? NX.warning : NX.textPrimary)
      }
    }
    func share(_ title: String, _ part: @escaping (UsageModelCoverage) -> Int, help: @escaping (UsageModelCoverage) -> String = { _ in "" }) -> QuietColumn<UsageModelCoverage> {
      .figure(title, width: 62, order: { $0.requests > 0 ? Double(part($0)) / Double($0.requests) : 0 }, help: help) { Text(NXFormat.share(part($0), of: $0.requests)) }
    }
    return VStack(alignment: .leading, spacing: NX.Space.xs) {
      if !rows.isEmpty {
        SectionTitle(title: L("Records by model"))
        QuietTable(
          rows,
          columns: [
            .name(L("Model"), order: { $0.model }, help: { $0.model }) { r in
              Text(modelName(r.model)).font(NX.Font.mono) + Text(several ? "  " + r.source.rawValue : "").font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            },
            count(L("Requests"), \.requests),
          ] + (width >= 760 ? [count(L("Live event"), \.live), count(L("Catch-up")) { $0.requests - $0.live }] : [])
            + [
              share(L("Reliable"), \.complete),
              share(L("Priced"), { $0.priced - $0.estimated }, help: { $0.estimated > 0 ? L("%@ by estimate", NXFormat.integer($0.estimated)) : "" }),
              count(L("Uncertain"), \.doubtful, warns: true),
            ], sortedBy: L("Requests"))
      }
    }
  }

  /// Every place that is read, what was found there, and what is not counted at all.
  private func places(_ data: UsageSnapshot) -> some View {
    let found = Dictionary(data.folders.map { ($0.id, $0) }) { a, _ in a }
    return VStack(alignment: .leading, spacing: NX.Space.xs) {
      SectionTitle(title: L("Where records come from")) {
        if store.enabled {
          Toggle(L("Further tools"), isOn: Binding(get: { store.readsFurther }, set: { store.authorize(true, further: $0) }))
            .toggleStyle(.switch).controlSize(.mini).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            .help(L("Claude Desktop, Gemini CLI, Antigravity and archived Codex sessions. Their logs are read only if you allow it."))
        }
      }
      QuietTable(
        store.places.map { found[$0.id] ?? $0 },
        columns: [
          .name(L("Source"), width: 116) { Text($0.source.rawValue) },
          .name(L("Folder"), help: \.place) { Text($0.place).font(NX.Font.monoSmall).foregroundStyle(NX.textSecondary) },
          .figure(L("Found"), width: 150, help: { state($0).help }) { Text(state($0).text).foregroundStyle(state($0).color) },
        ])
      Text(L("Not counted: websites, ChatGPT chats and other devices, which leave no counts on this Mac, and Copilot CLI, Qwen Code and OpenCode, whose records are not dependable or not separate from the conversations."))
        .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
        .padding(.top, NX.Space.xs)
    }
  }

  private func state(_ p: UsageFolder) -> (text: String, color: Color, help: String) {
    switch p.state {
    case .ready:
      (
        LP("%@ log file", "%@ log files", p.files) + (p.skipped > 0 ? " · " + L("%@ left out", NXFormat.integer(p.skipped)) : ""), NX.textPrimary,
        p.skipped > 0 ? L("Linked files, and files that are only in the cloud at the moment, are not read.") : ""
      )
    case .missing: (L("Not used here"), NX.textTertiary, "")
    case .unreadable: (L("Cannot be read"), NX.warning, "")
    case .refused: (L("Not on this disk"), NX.warning, L("A link, or a folder on another or a network volume. It is not read."))
    case .notAllowed: (store.enabled ? L("Not allowed") : L("Not read"), NX.textTertiary, "")
    }
  }

  private var rules: some View {
    Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 10) {
      rule(L("Deduplication"), L("By the provider's response or request ID, otherwise by time and running total. Of several versions of a request the finished one counts."))
      rule(L("Copied history"), L("Forked and resumed sessions copy earlier requests. A copy is taken out only once its original is found; equal figures alone prove nothing."))
      rule(L("Uncertain"), L("Figures that contradict each other, or a starting point nobody can verify: listed, but kept out of totals and cost until a later record settles it."))
      rule(L("Live event"), L("Triggered by a file change and indexed within 120 seconds of being written; everything else is catch-up."))
    }
  }

  private func rule(_ title: String, _ text: String) -> some View {
    GridRow {
      Text(title).fontWeight(.medium).gridColumnAlignment(.leading)
      Text(text).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .font(NX.Font.callout)
  }

  private func maintenance(_ data: UsageSnapshot) -> some View {
    VStack(alignment: .leading, spacing: NX.Space.xs) {
      SectionTitle(title: L("Index maintenance"), detail: store.scanned.map { L("Last updated %@", NXFormat.relative($0)) })
      if let error = store.error { Text(error).font(NX.Font.callout).foregroundStyle(NX.critical) }
      FlowLayout(spacing: NX.Space.s) {
        Button(L("Catch up now")) { store.refresh() }.disabled(!store.enabled || store.busy)
        Button(L("Rebuild index…")) { confirmRebuild = true }.disabled(!store.enabled || store.busy)
        if store.enabled { Button(L("Stop automatic collection")) { store.authorize(false) } }
        Button(L("Delete index…"), role: .destructive) { confirmErase = true }.buttonStyle(.quiet(NX.critical)).disabled(store.busy)
      }
      .buttonStyle(.quiet).padding(.horizontal, -7)
    }
  }
}
