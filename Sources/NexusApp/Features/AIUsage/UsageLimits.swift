import Charts
import NexusCore
import SwiftUI

extension UsageQuota {
  /// "5-hour window", named after the length the provider states; no plan's windows are built in.
  var title: String {
    let length = window.flatMap { stated -> String? in
      // Some versions round down to 299 or 10,079 minutes.
      let minutes = stated < 60 ? stated : Int((Double(stated) / 5).rounded()) * 5
      if minutes <= 0 { return nil }
      if minutes % 1_440 == 0 { return L("%@-day window", minutes / 1_440) }
      return minutes % 60 == 0 ? L("%@-hour window", minutes / 60) : L("%@-minute window", minutes)
    }
    if isCredits { return L("Credits left") }
    let own = pool.isEmpty ? nil : name ?? pool
    return [own, length].compactMap { $0 }.joined(separator: " · ").ifEmpty(L("Quota"))
  }
  /// "42% left", or the credits that are left; nil when only the past is known.
  func leftText(_ now: Date) -> String? {
    isCredits ? used.map { NXFormat.number($0, digits: 2) } : left(now).map { L("%@ left", NXFormat.percent($0 / 100)) }
  }
}

private extension String {
  func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}

/// What the providers said last about their limits. Absent as long as no log contains any.
struct UsageLimits: View {
  let snapshot: UsageSnapshot
  let source: LocalSource?
  /// Tools used in the period shown.
  let used: [LocalSource]

  var body: some View {
    TimelineView(.periodic(from: .now, by: 30)) { context in
      let limits = snapshot.limits(of: source, now: context.date)
      if !limits.isEmpty {
        let tools = LocalSource.allCases.filter { s in limits.contains { $0.source == s } }
        let silent = used.filter { !tools.contains($0) }
        VStack(alignment: .leading, spacing: NX.Space.m) {
          SectionTitle(title: L("Official Limits"), detail: tools.count == 1 ? plan(limits) : nil) {
            if !silent.isEmpty {
              Text(L("Not stated in the logs of %@", listed(silent.map(\.rawValue)))).font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
            }
          }
          .help(L("As the provider last stated them in the logs. They include use on your other devices and are never worked out from tokens."))
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: NX.Space.l)], alignment: .leading, spacing: NX.Space.l) {
            ForEach(limits) { LimitTile(limit: $0, now: context.date, namesTool: tools.count > 1) }
          }
        }
      }
    }
  }

  private func plan(_ limits: [UsageQuota]) -> String {
    let newest = limits.max { ($0.asOf ?? .distantPast) < ($1.asOf ?? .distantPast) }
    return [newest?.source.rawValue, newest?.plan?.capitalized].compactMap { $0 }.joined(separator: " · ")
  }
}

/// One limit: how much is left, when it starts again, how old the news is. Click for its history.
private struct LimitTile: View {
  let limit: UsageQuota
  let now: Date
  let namesTool: Bool
  @State private var showsHistory = false

  var body: some View {
    let reset = limit.hasReset(now), old = limit.isStale(now)
    let share = reset ? nil : limit.used.map { $0 / 100 }
    Button { showsHistory = true } label: {
      VStack(alignment: .leading, spacing: 7) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          if namesTool { SourceSwatch(source: limit.source) }
          Text(limit.title).font(NX.Font.callout).foregroundStyle(NX.textSecondary).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 4)
          Text(limit.leftText(now) ?? "—").font(NX.Font.bodyMedium).foregroundStyle(old || reset ? NX.textSecondary : NX.textPrimary)
        }
        // Runs empty like the figure above it.
        if !limit.isCredits { MeterBar(fraction: share.map { 1 - $0 }, color: old ? NX.unknown : Tone.load(share), height: 6) }
        HStack(spacing: 6) {
          if reset {
            Text(L("Has started again since"))
          } else if let date = limit.resets {
            Text(L("Resets %@", moment(date)))
          }
          Spacer(minLength: 4)
          HStack(spacing: 3) {
            if old { Image(systemName: "clock").font(.system(size: 9)).foregroundStyle(NX.warning) }
            Text(L("As of %@", NXFormat.relative(limit.asOf, now: now)))
          }
        }
        .font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
      }
      .monospacedDigit()
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .popover(isPresented: $showsHistory, arrowEdge: .bottom) { LimitHistory(limit: limit, now: now).panelSurface() }
    .accessibilityElement(children: .combine)
  }

  /// The time alone within a day, otherwise with its date.
  private func moment(_ date: Date) -> String { date.timeIntervalSince(now) < 86_400 ? NXFormat.time(date) : NXFormat.day(date) + " " + NXFormat.time(date) }
}

/// How one limit was used over the last windows.
private struct LimitHistory: View {
  let limit: UsageQuota
  let now: Date

  var body: some View {
    let days = min(90, max(7, (limit.window ?? 0) * 8 / 1_440))
    let start = now.addingTimeInterval(-Double(days) * 86_400)
    let spans = limit.history.filter { $0.until >= start }
    VStack(alignment: .leading, spacing: NX.Space.m) {
      VStack(alignment: .leading, spacing: 2) {
        Text(limit.source.rawValue + " · " + limit.title).font(NX.Font.cardTitle).lineLimit(1)
        Text((limit.isCredits ? L("Credits left") : L("Used, in percent")) + " · " + LP("Last %@ day", "Last %@ days", days)).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
      }
      Chart {
        // One line per window: between the last report of one and the first of the next nothing is known.
        ForEach(points(spans, from: start)) { p in
          AreaMark(x: .value(L("Time"), p.date), y: .value(L("Quota"), p.value), series: .value("", p.window), stacking: .unstacked)
            .foregroundStyle(NX.data.opacity(0.14)).interpolationMethod(.stepEnd)
          LineMark(x: .value(L("Time"), p.date), y: .value(L("Quota"), p.value), series: .value("", p.window))
            .foregroundStyle(NX.data).interpolationMethod(.stepEnd).lineStyle(StrokeStyle(lineWidth: 1.5))
        }
      }
      .chartXScale(domain: start...now)
      .chartYScale(domain: 0...(limit.isCredits ? max(1, (spans.map(\.value).max() ?? 1) * 1.1) : 100))
      .chartYAxis {
        AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
          AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
          AxisValueLabel { if let x = v.as(Double.self) { Text(limit.isCredits ? NXFormat.number(x, digits: 0) : "\(Int(x))%").font(.system(size: 10)).foregroundStyle(NX.textTertiary) } }
        }
      }
      .chartXAxis {
        AxisMarks(values: .automatic(desiredCount: 4)) { v in
          AxisValueLabel { if let x = v.as(Date.self) { Text(NXFormat.day(x)).font(.system(size: 10)).foregroundStyle(NX.textTertiary) } }
        }
      }
      .frame(height: 120)
      Text(L("As the provider last stated them in the logs. They include use on your other devices and are never worked out from tokens."))
        .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
    }
    .padding(NX.Space.l)
    .frame(width: 340)
  }

  private struct Point: Identifiable {
    let id: Int, date: Date, value: Double, window: String
  }
  private func points(_ spans: [QuotaSpan], from start: Date) -> [Point] {
    spans.enumerated().flatMap { i, span in
      let window = span.resets.map { String(Int(($0.timeIntervalSince1970 / 600).rounded())) } ?? "-"
      // A value reported once still has to be visible.
      let end = max(span.until, span.since.addingTimeInterval(600))
      return [Point(id: i * 2, date: max(span.since, start), value: span.value, window: window), Point(id: i * 2 + 1, date: min(end, now), value: span.value, window: window)]
    }
  }
}
