import NexusCore
import SwiftUI

/// Data quality tab: how trustworthy the records are, where they come from, how they are counted, and
/// the maintenance of the index.
struct UsageQuality: View {
  let store: LocalUsageStore
  @State private var confirmRebuild = false
  @State private var confirmErase = false

  var body: some View {
    let data = store.snapshot
    VStack(alignment: .leading, spacing: 32) {
      if !store.enabled { UsageAuthorizationCard(store: store) }
      VStack(alignment: .leading, spacing: NX.Space.m) {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 40, alignment: .top)], alignment: .leading, spacing: 28) {
          ForEach(data.sources, id: \.self) { s in
            coverage(s, data.coverage[s] ?? SourceCoverage(), limits: data.quotas.filter { $0.source == s }.compactMap(\.asOf).max())
          }
        }
        Text(L("Shares of the records read so far, not of everything you did: use that no log mentions cannot be known here."))
          .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
      }
      modelTable(data)
      places(data)
      rules
      maintenance(data)
    }
    .frame(maxWidth: 860, alignment: .leading)
    .frame(maxWidth: .infinity)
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

  private func coverage(_ s: LocalSource, _ c: SourceCoverage, limits: Date?) -> some View {
    let fraction = c.total > 0 ? Double(c.complete) / Double(c.total) : nil
    return VStack(alignment: .leading, spacing: NX.Space.m) {
      HStack(alignment: .center, spacing: NX.Space.l) {
        RingGauge(fraction: fraction, color: c.doubtful > 0 || c.errors > 0 ? NX.warning : NX.data, lineWidth: 7) {
          Text(NXFormat.share(c.complete, of: c.total)).font(NX.Font.bodyMedium).monospacedDigit()
        }
        .frame(width: 72, height: 72)
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) { SourceSwatch(source: s); Text(s.rawValue).font(NX.Font.sectionTitle) }
          Text(L("High confidence %@ / %@", NXFormat.integer(c.complete), NXFormat.integer(c.total)))
          Text(LP("%@ log file", "%@ log files", c.files)).foregroundStyle(NX.textTertiary)
        }
        .font(NX.Font.callout).foregroundStyle(NX.textSecondary)
      }
      VStack(spacing: 6) {
        KeyValueRow(L("Live captures"), NXFormat.integer(c.live))
        KeyValueRow(L("Catch-up"), NXFormat.integer(c.total - c.live))
        KeyValueRow(L("Uncertain, not counted"), NXFormat.integer(c.doubtful))
        KeyValueRow(L("Repetitions removed"), NXFormat.integer(c.repeats))
        KeyValueRow(L("Parse errors"), NXFormat.integer(c.errors))
        KeyValueRow(L("Latest event"), NXFormat.relative(c.last))
        KeyValueRow(L("Official Limits"), limits.map { NXFormat.relative($0) } ?? L("Unavailable, not in the logs"))
      }
      .font(NX.Font.callout).monospacedDigit()
    }
  }

  /// How the calls of each model were captured and priced. The model's name gives way in a narrow
  /// window, so that every column stays in sight.
  private func modelTable(_ data: UsageSnapshot) -> some View {
    let rows = data.modelCoverage
    return VStack(alignment: .leading, spacing: NX.Space.m) {
      SectionTitle(title: L("Records by model"), detail: L("All indexed calls"))
      if rows.isEmpty {
        Text(L("No usage events found. Check access or wait for new records.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
      } else {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
          GridRow {
            Text(L("Model")).frame(maxWidth: .infinity, alignment: .leading)
            Text(L("Source"))
            Text(L("Requests")).gridColumnAlignment(.trailing)
            Text(L("Live event")).gridColumnAlignment(.trailing)
            Text(L("Catch-up")).gridColumnAlignment(.trailing)
            Text(L("Reliable")).gridColumnAlignment(.trailing)
            Text(L("Priced")).gridColumnAlignment(.trailing)
            Text(L("Uncertain")).gridColumnAlignment(.trailing)
          }
          .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
          ForEach(rows) { r in
            GridRow {
              Text(modelName(r.model)).font(NX.Font.mono).truncationMode(.middle).frame(minWidth: 60, maxWidth: .infinity, alignment: .leading).help(r.model)
              HStack(spacing: 6) { SourceSwatch(source: r.source); Text(r.source.rawValue) }.fixedSize()
              Text(NXFormat.integer(r.requests)).fixedSize()
              Text(NXFormat.integer(r.live)).fixedSize()
              Text(NXFormat.integer(r.requests - r.live)).fixedSize()
              share(r.complete, of: r.requests)
              share(r.priced - r.estimated, of: r.requests)
                .help(r.estimated > 0 ? L("%@ by estimate", NXFormat.integer(r.estimated)) : "")
              Text(NXFormat.integer(r.doubtful)).foregroundStyle(r.doubtful > 0 ? NX.warning : NX.textPrimary).fixedSize()
            }
          }
        }
        .font(NX.Font.callout).monospacedDigit().lineLimit(1)
      }
    }
  }

  private func share(_ part: Int, of all: Int) -> some View {
    Text(NXFormat.share(part, of: all)).fixedSize()
  }

  /// Every place that is read, what was found there, and what is not counted at all.
  private func places(_ data: UsageSnapshot) -> some View {
    let found = Dictionary(data.folders.map { ($0.id, $0) }) { a, _ in a }
    let places = store.places.map { found[$0.id] ?? $0 }
    return VStack(alignment: .leading, spacing: NX.Space.m) {
      SectionTitle(title: L("Where records come from")) {
        if store.enabled {
          Toggle(L("Further tools"), isOn: Binding(get: { store.readsFurther }, set: { store.authorize(true, further: $0) }))
            .toggleStyle(.switch).controlSize(.mini).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            .help(L("Claude Desktop, Gemini CLI, Antigravity and archived Codex sessions. Their logs are read only if you allow it."))
        }
      }
      Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
        ForEach(places) { p in
          GridRow {
            HStack(spacing: 6) { SourceSwatch(source: p.source); Text(p.source.rawValue) }.fixedSize()
            Text(p.place).font(NX.Font.monoSmall).foregroundStyle(NX.textSecondary).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).help(p.place)
            state(p).fixedSize().gridColumnAlignment(.trailing)
          }
        }
      }
      .font(NX.Font.callout).monospacedDigit().lineLimit(1)
      Text(L("Not counted: websites, ChatGPT chats and other devices, which leave no counts on this Mac, and Copilot CLI, Qwen Code and OpenCode, whose records are not dependable or not separate from the conversations."))
        .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private func state(_ p: UsageFolder) -> some View {
    switch p.state {
    case .ready:
      Text(LP("%@ log file", "%@ log files", p.files) + (p.skipped > 0 ? " · " + L("%@ left out", NXFormat.integer(p.skipped)) : ""))
        .help(p.skipped > 0 ? L("Linked files, and files that are only in the cloud at the moment, are not read.") : "")
    case .missing: Text(L("Not used here")).foregroundStyle(NX.textTertiary)
    case .unreadable: Text(L("Cannot be read")).foregroundStyle(NX.warning)
    case .refused: Text(L("Not on this disk")).foregroundStyle(NX.warning).help(L("A link, or a folder on another or a network volume. It is not read."))
    case .notAllowed: Text(store.enabled ? L("Not allowed") : L("Not read")).foregroundStyle(NX.textTertiary)
    }
  }

  private var rules: some View {
    VStack(alignment: .leading, spacing: 10) {
      SectionTitle(title: L("How events are counted"))
      Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 10) {
        rule(L("Deduplication"), L("By the provider's response or request ID, otherwise by time and running total. Of several versions of a request the finished one counts."))
        rule(L("Copied history"), L("Forked and resumed sessions copy earlier requests. A copy is taken out only once its original is found; equal figures alone prove nothing."))
        rule(L("Uncertain"), L("Figures that contradict each other, or a starting point nobody can verify: listed, but kept out of totals and cost until a later record settles it."))
        rule(L("Live event"), L("Triggered by a file change and indexed within 120 seconds of being written; everything else is catch-up."))
      }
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
    VStack(alignment: .leading, spacing: 10) {
      SectionTitle(title: L("Index maintenance"), detail: store.scanned.map { L("Last updated %@", NXFormat.relative($0)) })
      if let error = store.error { Text(error).font(NX.Font.callout).foregroundStyle(NX.critical) }
      FlowLayout(spacing: NX.Space.s) {
        Button(L("Catch up now")) { store.refresh() }.disabled(!store.enabled || store.busy)
        Button(L("Rebuild index…")) { confirmRebuild = true }.disabled(!store.enabled || store.busy)
        if store.enabled { Button(L("Stop automatic collection")) { store.authorize(false) } }
        Button(L("Delete index…"), role: .destructive) { confirmErase = true }.disabled(store.busy)
      }
      .buttonStyle(.bordered)
    }
  }
}
