import NexusCore
import SwiftUI

/// Data quality tab: how complete and trustworthy the index is, how it counts, and its maintenance.
struct UsageQuality: View {
  let store: LocalUsageStore
  @State private var confirmRebuild = false
  @State private var confirmErase = false

  var body: some View {
    let data = store.snapshot
    VStack(alignment: .leading, spacing: NX.Space.l) {
      if !store.enabled { UsageAuthorizationCard(store: store) }
      HStack(alignment: .top, spacing: NX.Space.m) {
        ForEach(LocalSource.allCases, id: \.self) { s in
          sourceCard(s, data.coverage[s] ?? SourceCoverage())
        }
      }
      modelTable(data)
      HStack(alignment: .top, spacing: NX.Space.m) {
        rules.frame(maxWidth: .infinity)
        maintenance(data).frame(width: 280)
      }
    }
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

  private func sourceCard(_ s: LocalSource, _ c: SourceCoverage) -> some View {
    let fraction = c.total > 0 ? Double(c.complete) / Double(c.total) : nil
    return Card(fillHeight: true) {
      VStack(alignment: .leading, spacing: NX.Space.m) {
        HStack(spacing: 8) {
          SourceSwatch(source: s)
          Text(s.rawValue).font(NX.Font.cardTitle)
          Spacer()
          Text(L("%@ log files", c.files)).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
        }
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(NXFormat.percent(fraction, digits: (fraction ?? 1) < 1 ? 1 : 0)).font(NX.Font.metricL)
          Text(L("High confidence %@ / %@", NXFormat.integer(c.complete), NXFormat.integer(c.total)))
            .font(NX.Font.callout).foregroundStyle(NX.textSecondary)
        }
        MeterBar(fraction: fraction, color: c.doubtful > 0 || c.errors > 0 ? NX.warning : NX.good, height: 6)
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
  }

  /// Coverage per model across all indexed calls; launch sources are not told apart.
  private func modelTable(_ data: UsageSnapshot) -> some View {
    let rows = data.modelCoverage
    return Card {
      VStack(alignment: .leading, spacing: NX.Space.m) {
        CardHeader(L("Coverage by model"), symbol: "cpu", subtitle: L("All indexed calls"))
        if rows.isEmpty {
          Text(L("No usage events found. Check access or wait for new records.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
        } else {
          Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
            GridRow {
              Text(L("Model"))
              Text(L("Source"))
              Text(L("Requests")).gridColumnAlignment(.trailing)
              Text(L("Live event")).gridColumnAlignment(.trailing)
              Text(L("Catch-up")).gridColumnAlignment(.trailing)
              Text(L("High confidence")).gridColumnAlignment(.trailing)
              Text(L("Priced")).gridColumnAlignment(.trailing)
              Text(L("Uncertain")).gridColumnAlignment(.trailing)
            }
            .font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
            ForEach(rows) { r in
              GridRow {
                Text(r.model).font(NX.Font.mono).lineLimit(1).help(r.model)
                HStack(spacing: 6) { SourceSwatch(source: r.source); Text(r.source.rawValue) }
                Text(NXFormat.integer(r.requests))
                Text(NXFormat.integer(r.live))
                Text(NXFormat.integer(r.requests - r.live))
                Text(NXFormat.percent(Double(r.complete) / Double(max(1, r.requests)), digits: r.complete < r.requests ? 1 : 0))
                Text(NXFormat.percent(Double(r.priced) / Double(max(1, r.requests)), digits: r.priced < r.requests ? 1 : 0))
                Text(NXFormat.integer(r.doubtful)).foregroundStyle(r.doubtful > 0 ? NX.warning : NX.textPrimary)
              }
            }
          }
          .font(NX.Font.callout).monospacedDigit()
        }
      }
    }
  }

  private var rules: some View {
    Card(fillHeight: true) {
      VStack(alignment: .leading, spacing: 10) {
        CardHeader(L("How events are counted"), symbol: "checklist")
        rule(L("Deduplication"), L("Claude by response ID, Codex by time and cumulative state. When one event has several snapshots, the certain one is kept."))
        rule(L("Resumed sessions"), L("A first record whose cumulative total already appeared in another log is a replay and is not counted."))
        rule(L("Forks and subagents"), L("Certain when the starting state can be found in the parent session; otherwise uncertain: listed, but kept out of totals and cost."))
        rule(L("Live event"), L("Triggered by a file change and indexed within 120 seconds of being written; everything else is catch-up. Rebuilding resets this."))
        Text(L("Reads only JSONL in ~/.claude/projects/ and ~/.codex/sessions/. Excludes web activity, other devices and unlogged requests."))
          .font(NX.Font.caption).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func rule(_ title: String, _ text: String) -> some View {
    (Text(title).fontWeight(.semibold) + Text("  ") + Text(text).foregroundStyle(NX.textSecondary))
      .font(NX.Font.callout).fixedSize(horizontal: false, vertical: true)
  }

  private func maintenance(_ data: UsageSnapshot) -> some View {
    Card(fillHeight: true) {
      VStack(alignment: .leading, spacing: 8) {
        CardHeader(L("Index maintenance"), symbol: "wrench.and.screwdriver")
        if let scanned = data.scanned {
          Text(L("Last full pass %@", NXFormat.relative(scanned))).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
        }
        if let error = store.error { Text(error).font(NX.Font.callout).foregroundStyle(NX.critical) }
        Group {
          Button { store.refresh() } label: { Label(L("Catch up now"), systemImage: "arrow.clockwise") }
            .disabled(!store.enabled || store.busy)
          Button {
            if let url = FilePanels.chooseFile(title: L("Choose local pricing file"), allowedExtensions: ["json"]) {
              store.refresh(priceFile: url)
            }
          } label: { Label(L("Import prices…"), systemImage: "tag") }
          .disabled(!store.enabled || store.busy)
          Button { confirmRebuild = true } label: { Label(L("Rebuild index…"), systemImage: "hammer") }
            .disabled(!store.enabled || store.busy)
          Button { store.authorize(!store.enabled) } label: {
            Label(store.enabled ? L("Stop automatic collection") : L("Allow both folders and start"),
                  systemImage: store.enabled ? "pause.circle" : "play.circle")
          }
          Button(role: .destructive) { confirmErase = true } label: { Label(L("Delete index…"), systemImage: "trash") }
            .disabled(store.busy)
        }
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}
