import NexusCore
import SwiftUI

/// Data quality tab: how complete and trustworthy the index is, how it counts, and its maintenance.
struct UsageQuality: View {
  let store: LocalUsageStore
  @State private var confirmRebuild = false
  @State private var confirmErase = false
  @State private var tableWidth: CGFloat = 0

  var body: some View {
    let data = store.snapshot
    VStack(alignment: .leading, spacing: 32) {
      if !store.enabled { UsageAuthorizationCard(store: store) }
      HStack(alignment: .top, spacing: 40) {
        ForEach(LocalSource.allCases, id: \.self) { s in
          coverage(s, data.coverage[s] ?? SourceCoverage()).frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      modelTable(data)
      rules
      maintenance(data)
    }
    .frame(maxWidth: 860, alignment: .leading)
    .frame(maxWidth: .infinity)
    .alert(L("Rebuild the index?"), isPresented: $confirmRebuild) {
      Button(L("Cancel"), role: .cancel) {}
      Button(L("Rebuild")) { store.refresh(rebuild: true) }
    } message: {
      Text(L("Re-reads the logs that exist now. Live classification resets, and logs that were moved away drop out of the history."))
    }
    .alert(L("Delete the index and stop automatic collection?"), isPresented: $confirmErase) {
      Button(L("Cancel"), role: .cancel) {}
      Button(L("Delete"), role: .destructive) { Task { await store.erase() } }
    } message: {
      Text(L("Original logs, manual entries and prices are kept."))
    }
  }

  private func coverage(_ s: LocalSource, _ c: SourceCoverage) -> some View {
    let fraction = c.total > 0 ? Double(c.complete) / Double(c.total) : nil
    return VStack(alignment: .leading, spacing: NX.Space.m) {
      HStack(alignment: .center, spacing: NX.Space.l) {
        RingGauge(fraction: fraction, color: c.doubtful > 0 || c.errors > 0 ? NX.warning : NX.data, lineWidth: 7) {
          Text(NXFormat.percent(fraction, digits: (fraction ?? 1) < 1 ? 1 : 0)).font(NX.Font.bodyMedium).monospacedDigit()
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
        KeyValueRow(L("Parse errors"), NXFormat.integer(c.errors))
        KeyValueRow(L("Latest event"), NXFormat.relative(c.last))
      }
      .font(NX.Font.callout).monospacedDigit()
    }
  }

  /// Coverage per model across all indexed calls; launch sources are not told apart.
  private func modelTable(_ data: UsageSnapshot) -> some View {
    let rows = data.modelCoverage
    return VStack(alignment: .leading, spacing: NX.Space.m) {
      SectionTitle(title: L("Coverage by model"), detail: L("All indexed calls"))
      if rows.isEmpty {
        Text(L("No usage events found. Check access or wait for new records.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
      } else {
        ScrollView(.horizontal) {
          Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
            GridRow {
              Text(L("Model")).frame(maxWidth: .infinity, alignment: .leading)
              Text(L("Source"))
              Text(L("Requests")).gridColumnAlignment(.trailing)
              Text(L("Live event")).gridColumnAlignment(.trailing)
              Text(L("Catch-up")).gridColumnAlignment(.trailing)
              Text(L("High confidence")).gridColumnAlignment(.trailing)
              Text(L("Priced")).gridColumnAlignment(.trailing)
              Text(L("Uncertain")).gridColumnAlignment(.trailing)
            }
            .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            ForEach(rows) { r in
              GridRow {
                Text(r.model).font(NX.Font.mono).lineLimit(1).truncationMode(.middle).frame(minWidth: 130, alignment: .leading).help(r.model)
                HStack(spacing: 6) { SourceSwatch(source: r.source); Text(r.source.rawValue).fixedSize() }
                Text(NXFormat.integer(r.requests))
                Text(NXFormat.integer(r.live))
                Text(NXFormat.integer(r.requests - r.live))
                Text(NXFormat.percent(Double(r.complete) / Double(max(1, r.requests)), digits: r.complete < r.requests ? 1 : 0))
                Text(NXFormat.percent(Double(r.priced) / Double(max(1, r.requests)), digits: r.priced < r.requests ? 1 : 0))
                Text(NXFormat.integer(r.doubtful)).foregroundStyle(r.doubtful > 0 ? NX.warning : NX.textPrimary)
              }
            }
          }
          .font(NX.Font.callout).monospacedDigit().fixedSize(horizontal: false, vertical: true)
          .lineLimit(1)
          .frame(width: max(700, tableWidth), alignment: .leading)
        }
        .scrollIndicators(.never)
      }
    }
    .offeredWidth($tableWidth)
  }

  private var rules: some View {
    VStack(alignment: .leading, spacing: 10) {
      SectionTitle(title: L("How events are counted"))
      Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 10) {
        rule(L("Deduplication"), L("Claude by response ID, Codex by time and cumulative state. When one event has several snapshots, the certain one is kept."))
        rule(L("Resumed sessions"), L("A first record whose cumulative total already appeared in another log is a replay and is not counted."))
        rule(L("Forks and subagents"), L("Certain when the starting state can be found in the parent session; otherwise uncertain: listed, but kept out of totals and cost."))
        rule(L("Live event"), L("Triggered by a file change and indexed within 120 seconds of being written; everything else is catch-up. Rebuilding resets this."))
      }
      Text(L("Reads only JSONL in ~/.claude/projects/ and ~/.codex/sessions/. Excludes web activity, other devices and unlogged requests."))
        .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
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
      SectionTitle(title: L("Index maintenance"), detail: data.scanned.map { L("Last full pass %@", NXFormat.relative($0)) })
      if let error = store.error { Text(error).font(NX.Font.callout).foregroundStyle(NX.critical) }
      FlowLayout(spacing: NX.Space.s) {
        Button(L("Catch up now")) { store.refresh() }.disabled(!store.enabled || store.busy)
        Button(L("Rebuild index…")) { confirmRebuild = true }.disabled(!store.enabled || store.busy)
        Button(store.enabled ? L("Stop automatic collection") : L("Allow both folders and start")) { store.authorize(!store.enabled) }
        Button(L("Delete index…"), role: .destructive) { confirmErase = true }.disabled(store.busy)
      }
      .buttonStyle(.bordered)
    }
  }
}
