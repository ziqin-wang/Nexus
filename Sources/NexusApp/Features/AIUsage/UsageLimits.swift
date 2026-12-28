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

/// What the providers said last about their limits, one line for each tool. Absent as long as no log
/// contains any.
struct UsageLimits: View {
  let snapshot: UsageSnapshot
  let source: LocalSource?

  var body: some View {
    TimelineView(.periodic(from: .now, by: 30)) { context in
      let limits = snapshot.limits(of: source, now: context.date)
      if !limits.isEmpty {
        Card {
          VStack(alignment: .leading, spacing: 20) {
            ForEach(LocalSource.allCases.filter { s in limits.contains { $0.source == s } }, id: \.self) { s in
              let own = limits.filter { $0.source == s }
              HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 5) {
                  Text(L("Official Limits")).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                  Text(name(s, own)).font(NX.Font.bodyMedium).frame(minHeight: 23)
                }
                .lineLimit(1).frame(width: 112, alignment: .leading)
                .help(L("As the provider last stated them in the logs. They include use on your other devices and are never worked out from tokens."))
                CardColumns(minimum: 150, spacing: 28, lineSpacing: 20, fillsLastRow: false) {
                  ForEach(own) { LimitCell(limit: $0, now: context.date) }
                }
              }
            }
          }
        }
      }
    }
  }

  /// "Codex Plus"
  private func name(_ s: LocalSource, _ limits: [UsageQuota]) -> String {
    let newest = limits.max { ($0.asOf ?? .distantPast) < ($1.asOf ?? .distantPast) }
    return [s.rawValue, newest?.plan?.capitalized].compactMap { $0 }.joined(separator: " ")
  }
}

/// One limit: how much is left and when it starts again. Click for its history.
private struct LimitCell: View {
  let limit: UsageQuota
  let now: Date
  @State private var showsHistory = false

  var body: some View {
    let reset = limit.hasReset(now), old = limit.isStale(now)
    let left = reset ? nil : limit.used.map { max(0, 1 - $0 / 100) }
    let age = L("As of %@", NXFormat.relative(limit.asOf, now: now))
    Button { showsHistory = true } label: {
      Reading(
        label: limit.title, value: limit.leftText(now) ?? "—", fraction: limit.isCredits ? nil : left ?? 0,
        color: old ? NX.unknown : Tone.load(left.map { 1 - $0 }),
        // How old the news is matters only once it may be wrong.
        detail: [reset ? L("Has started again since") : limit.resets.map { L("Resets %@", moment($0)) }, old ? age : nil].compactMap { $0 }.joined(separator: " · "),
        keepsBarSpace: true)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(age + "\n" + L("Click for its history"))
    .popover(isPresented: $showsHistory, arrowEdge: .bottom) { LimitHistory(limit: limit, now: now).panelSurface() }
  }

  /// The time alone within a day, otherwise with its date.
  private func moment(_ date: Date) -> String { date.timeIntervalSince(now) < 86_400 ? NXFormat.time(date) : NXFormat.day(date) + " " + NXFormat.time(date) }
}

/// How one limit was used over the last windows.
private struct LimitHistory: View {
  let limit: UsageQuota
  let now: Date
  @State private var pointer: Date?

  var body: some View {
    let days = min(90, max(7, (limit.window ?? 0) * 8 / 1_440))
    let start = now.addingTimeInterval(-Double(days) * 86_400)
    let spans = limit.history.filter { $0.until >= start }
    let points = points(spans, from: start), pointed = pointer.flatMap { stated(at: $0, points) }
    VStack(alignment: .leading, spacing: NX.Space.m) {
      VStack(alignment: .leading, spacing: 2) {
        Text(limit.source.rawValue + " · " + limit.title).font(NX.Font.cardTitle).lineLimit(1)
        Text((limit.isCredits ? L("Credits left") : L("Used, in percent")) + " · " + LP("Last %@ day", "Last %@ days", days)).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
      }
      Chart {
        // One line per window: between the last report of one and the first of the next nothing is known.
        ForEach(points) { p in
          AreaMark(x: .value(L("Time"), p.date), y: .value(L("Quota"), p.value), series: .value("", p.window), stacking: .unstacked)
            .foregroundStyle(NX.data.opacity(0.14)).interpolationMethod(.stepEnd)
          LineMark(x: .value(L("Time"), p.date), y: .value(L("Quota"), p.value), series: .value("", p.window))
            .foregroundStyle(NX.data).interpolationMethod(.stepEnd).lineStyle(StrokeStyle(lineWidth: 1.5))
        }
        if let pointed {
          RuleMark(x: .value(L("Time"), pointed.date)).foregroundStyle(NX.hairlineStrong).lineStyle(StrokeStyle(lineWidth: 1))
          PointMark(x: .value(L("Time"), pointed.date), y: .value(L("Quota"), pointed.value)).symbolSize(48).foregroundStyle(NX.data)
        }
      }
      .chartXScale(domain: start...now)
      .chartYScale(domain: 0...(limit.isCredits ? max(1, (spans.map(\.value).max() ?? 1) * 1.1) : 100))
      .chartYAxis {
        AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
          AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
          AxisValueLabel { if let x = v.as(Double.self) { Text(amount(x)).font(.system(size: 10)).foregroundStyle(NX.textTertiary) } }
        }
      }
      .chartXAxis {
        // Counted back from today, so that today always has its name.
        AxisMarks(values: stride(from: 0, to: days * 9 / 10, by: max(2, days / 4)).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: Calendar.current.startOfDay(for: now)) }) { v in
          AxisValueLabel(anchor: labelAnchor(v.as(Date.self), in: start...now)) {
            if let x = v.as(Date.self) { Text(Calendar.current.isDate(x, inSameDayAs: now) ? L("Today") : NXFormat.day(x)).font(.system(size: 10)).foregroundStyle(NX.textTertiary).fixedSize() }
          }
        }
      }
      .chartPointer($pointer, mark: pointed?.date) {
        ChartTip(title: pointed.map { NXFormat.dateTime($0.date) } ?? "", rows: [(limit.isCredits ? L("Credits left") : L("Used"), pointed.map { amount($0.value) } ?? "—", nil)], width: 120)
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
  private func amount(_ value: Double) -> String { limit.isCredits ? NXFormat.number(value, digits: 0) : "\(Int(value.rounded()))%" }

  /// What was stated at a moment, or closest to it: between two reports nothing is known.
  private func stated(at moment: Date, _ points: [Point]) -> (date: Date, value: Double)? {
    stride(from: 0, to: points.count, by: 2)
      .map { i in (date: min(max(moment, points[i].date), points[i + 1].date), value: points[i].value) }
      .min { abs($0.date.timeIntervalSince(moment)) < abs($1.date.timeIntervalSince(moment)) }
  }

  /// Two for each span, its start and its end.
  private func points(_ spans: [QuotaSpan], from start: Date) -> [Point] {
    spans.enumerated().flatMap { i, span in
      let window = span.resets.map { String(Int(($0.timeIntervalSince1970 / 600).rounded())) } ?? "-"
      // A value reported once still has to be visible.
      let end = max(span.until, span.since.addingTimeInterval(600))
      return [Point(id: i * 2, date: max(span.since, start), value: span.value, window: window), Point(id: i * 2 + 1, date: min(end, now), value: span.value, window: window)]
    }
  }
}
