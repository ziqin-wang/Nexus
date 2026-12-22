import Foundation

/// Periods offered by the AI usage page. Every figure on the page follows the selected one.
public enum UsageRange: String, CaseIterable, Sendable, Identifiable {
  case today, week, days30, month
  public var id: String { rawValue }
  public var title: String {
    switch self {
    case .today: L("Today")
    case .week: L("Last 7 days")
    case .days30: L("Last 30 days")
    case .month: L("This month")
    }
  }
}

public enum UsageMetric: String, CaseIterable, Sendable, Identifiable {
  case cost, newTokens, allTokens
  public var id: String { rawValue }
  public var title: String {
    switch self {
    case .cost: L("Cost")
    case .newTokens: L("New tokens")
    case .allTokens: L("Incl. cache reads")
    }
  }
}

/// Sums over a set of buckets. Token fields are nil when any contributing event lacked them.
public struct UsageTotals: Sendable, Equatable {
  public var requests = 0, priced = 0, estimated = 0, doubtful = 0, doubtfulTokens = 0, counted = 0
  public var cost: Decimal = 0
  public var fresh: Int? = 0, writes: Int? = 0, output: Int? = 0, cached: Int? = 0

  public init() {}

  /// New input plus cache writes plus output: everything except cache reads.
  public var newTokens: Int? {
    guard let fresh, let writes, let output else { return nil }
    return fresh + writes + output
  }
  public var allTokens: Int? {
    guard let newTokens, let cached else { return nil }
    return newTokens + cached
  }
  /// Every listed event has a price (uncertain ones count as unpriced).
  public var fullyPriced: Bool { priced == requests }
  public var cacheShare: Double? {
    guard let all = allTokens, all > 0, let cached else { return nil }
    return Double(cached) / Double(all)
  }

  public func value(_ metric: UsageMetric) -> Double {
    switch metric {
    case .cost: cost.doubleValue
    case .newTokens: Double(newTokens ?? 0)
    case .allTokens: Double(allTokens ?? 0)
    }
  }

  mutating func add(_ b: UsageBucket) {
    func sum(_ a: Int?, _ b: Int?) -> Int? {
      guard let a, let b else { return nil }
      return a + b
    }
    requests += b.requests
    priced += b.priced
    estimated += b.estimated
    doubtful += b.doubtful
    doubtfulTokens += b.doubtfulTokens
    counted += b.counted
    cost += b.cost
    fresh = sum(fresh, b.fresh)
    writes = sum(writes, b.writes)
    output = sum(output, b.output)
    cached = sum(cached, b.cached)
  }
}

/// One stacked segment of the chart: a period slot and a tool.
public struct UsagePoint: Identifiable, Sendable {
  public var start: Date
  public var source: LocalSource
  public var value: Double
  /// The slot lies after now (later hours of today).
  public var future: Bool
  public var id: String { "\(start.timeIntervalSince1970)/\(source.rawValue)" }
}

public struct UsageModelRow: Identifiable, Sendable {
  public var source: LocalSource
  public var model: String
  public var totals: UsageTotals
  public var id: String { source.rawValue + "/" + model }
  // Non-optional keys for table sorting; missing counts sort as -1.
  public var requests: Int { totals.requests }
  public var freshSort: Int { totals.fresh ?? -1 }
  public var writesSort: Int { totals.writes ?? -1 }
  public var outputSort: Int { totals.output ?? -1 }
  public var cachedSort: Int { totals.cached ?? -1 }
  public var costSort: Double { totals.cost.doubleValue }
}

/// Everything the AI usage page, dashboard card and menu bar show, for one period and source filter.
/// Pure: built from an index snapshot, so every number can be tested.
public struct UsageDashboard: Sendable {
  public let range: UsageRange
  public let source: LocalSource?
  public let now: Date
  /// First and last day of the period (start of day), or today for `.today`.
  public let first: Date, last: Date
  public let totals: UsageTotals
  /// The finished part of the period: whole days, or whole hours of today. The running day or hour
  /// would always look low against a complete one.
  public let finished: UsageTotals
  /// The same number of days or hours in the period before.
  public let previous: UsageTotals
  public let bySource: [LocalSource: UsageTotals]
  public let byOrigin: [UsageOrigin: Int]
  public let models: [UsageModelRow]
  /// Chart slot starts: hours of today for `.today`, otherwise days.
  public let slots: [Date]
  public var hourly: Bool { range == .today }
  private let slotTotals: [String: UsageTotals]

  public init(
    _ snapshot: UsageSnapshot, range: UsageRange, source: LocalSource? = nil, now: Date = .now,
    calendar: Calendar = .current
  ) {
    self.range = range
    self.source = source
    self.now = now
    let today = calendar.startOfDay(for: now)
    func day(_ offset: Int, from base: Date = today) -> Date {
      calendar.date(byAdding: .day, value: offset, to: base)!
    }
    let first: Date
    /// First day of the period before, and how many days are held against each other.
    var before: Date?, days = 0
    switch range {
    case .today:
      first = today
    case .week:
      first = day(-6)
      (before, days) = (day(-13), 6)
    case .days30:
      first = day(-29)
      (before, days) = (day(-59), 29)
    case .month:
      first = calendar.dateInterval(of: .month, for: today)!.start
      let earlier = calendar.date(byAdding: .month, value: -1, to: first)!
      let elapsed = calendar.dateComponents([.day], from: first, to: today).day ?? 0
      // The month before may be shorter.
      (before, days) = (earlier, min(elapsed, calendar.dateComponents([.day], from: earlier, to: first).day ?? 0))
    }
    self.first = first
    last = today

    let included = { (b: UsageBucket) in source == nil || b.source == source }
    let daily = snapshot.buckets.filter(included)
    var totals = UsageTotals(), previous = UsageTotals(), finished = UsageTotals()
    let finishedEnd = day(days, from: first), beforeEnd = before.map { day(days, from: $0) }
    var bySource = [LocalSource: UsageTotals](), byOrigin = [UsageOrigin: Int]()
    var models = [String: UsageModelRow]()
    for b in daily {
      if b.day >= first && b.day <= today {
        totals.add(b)
        if before != nil, b.day < finishedEnd { finished.add(b) }
        bySource[b.source, default: UsageTotals()].add(b)
        byOrigin[b.origin, default: 0] += b.requests
        let key = b.source.rawValue + "/" + b.model
        models[key, default: UsageModelRow(source: b.source, model: b.model, totals: UsageTotals())]
          .totals.add(b)
      } else if let before, let beforeEnd, b.day >= before && b.day < beforeEnd {
        previous.add(b)
      }
    }
    var slotTotals = [String: UsageTotals]()
    func slotKey(_ start: Date, _ source: LocalSource) -> String {
      "\(start.timeIntervalSince1970)/\(source.rawValue)"
    }
    if range == .today {
      // Yesterday up to the same hour, from hourly buckets.
      let yesterday = day(-1)
      let hour = calendar.dateInterval(of: .hour, for: now)!.start
      let cutoff = calendar.date(byAdding: .day, value: -1, to: hour)!
      for b in snapshot.hourly.filter(included) {
        if b.day >= today {
          slotTotals[slotKey(b.day, b.source), default: UsageTotals()].add(b)
          if b.day < hour { finished.add(b) }
        } else if b.day >= yesterday && b.day < cutoff {
          previous.add(b)
        }
      }
      slots = (0..<24).map { calendar.date(byAdding: .hour, value: $0, to: today)! }
    } else {
      for b in daily where b.day >= first && b.day <= today {
        slotTotals[slotKey(b.day, b.source), default: UsageTotals()].add(b)
      }
      let count = (calendar.dateComponents([.day], from: first, to: today).day ?? 0) + 1
      slots = (0..<count).map { day($0, from: first) }
    }
    self.totals = totals
    self.previous = previous
    self.finished = finished
    self.bySource = bySource
    self.byOrigin = byOrigin
    self.models = models.values.sorted { $0.totals.cost > $1.totals.cost }
    self.slotTotals = slotTotals
  }

  public var sources: [LocalSource] { source.map { [$0] } ?? LocalSource.allCases }

  /// Relative change of cost against the previous period, finished days or hours only; nil without a
  /// previous figure.
  public var costChange: Double? {
    guard previous.cost > 0 else { return nil }
    return ((finished.cost - previous.cost) / previous.cost).doubleValue
  }

  /// Totals of one chart slot for one tool.
  public func totals(at start: Date, _ source: LocalSource) -> UsageTotals {
    slotTotals["\(start.timeIntervalSince1970)/\(source.rawValue)"] ?? UsageTotals()
  }

  /// One point per slot and included tool, zeros included so the time axis stays continuous.
  public func points(_ metric: UsageMetric) -> [UsagePoint] {
    slots.flatMap { start in
      sources.map { s in
        UsagePoint(
          start: start, source: s, value: totals(at: start, s).value(metric), future: start > now)
      }
    }
  }
}

/// How completely one model's calls were captured, over the whole index.
public struct UsageModelCoverage: Identifiable, Sendable {
  public var source: LocalSource
  public var model: String
  public var requests = 0, live = 0, complete = 0, doubtful = 0, priced = 0
  public var id: String { source.rawValue + "/" + model }
}

extension UsageSnapshot {
  /// Coverage per tool and model, launch origins merged, most requests first.
  public var modelCoverage: [UsageModelCoverage] {
    var rows = [String: UsageModelCoverage]()
    for b in buckets {
      let key = b.source.rawValue + "/" + b.model
      var row = rows[key] ?? UsageModelCoverage(source: b.source, model: b.model)
      row.requests += b.requests
      row.live += b.live
      row.complete += b.complete
      row.doubtful += b.doubtful
      row.priced += b.priced
      rows[key] = row
    }
    return rows.values.sorted { ($0.requests, $1.model) > ($1.requests, $0.model) }
  }
}

extension NXFormat {
  /// US dollars with two decimals, "<$0.01" for tiny positive amounts. API prices are in USD.
  public static func usd(_ amount: Decimal?) -> String {
    guard let amount else { return "—" }
    if amount > 0 && amount < Decimal(string: "0.01")! { return "<$0.01" }
    return "$"
      + amount.formatted(
        .number.precision(.fractionLength(2)).grouping(.automatic).locale(Locale(identifier: "en_US")))
  }

  /// Short axis label for a dollar amount, e.g. "$20" or "$2.5".
  public static func usdShort(_ value: Double) -> String {
    "$" + value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US")))
  }

  /// "↑ 12%" / "↓ 8%"; nil change gives nil.
  public static func change(_ fraction: Double?) -> String? {
    guard let fraction, fraction.isFinite else { return nil }
    return (fraction >= 0 ? "↑ " : "↓ ") + percent(abs(fraction))
  }
}
