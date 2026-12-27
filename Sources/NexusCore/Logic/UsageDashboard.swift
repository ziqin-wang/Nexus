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

/// Token counts of which none is missing.
public struct TokenSum: Sendable, Equatable {
  public var fresh = 0, writes = 0, output = 0, cached = 0

  /// Everything except cache reads.
  public var new: Int { fresh + writes + output }
  public var all: Int { new + cached }

  mutating func add(_ o: TokenSum) {
    fresh += o.fresh
    writes += o.writes
    output += o.output
    cached += o.cached
  }
}

/// Sums over a set of buckets. Token fields are nil when any contributing event lacked them; `atLeast`
/// then says what the others add up to, so that one incomplete record does not hide a whole month.
public struct UsageTotals: Sendable, Equatable {
  public var requests = 0, priced = 0, estimated = 0, doubtful = 0, doubtfulTokens = 0, counted = 0
  /// At known prices only.
  public var cost: Decimal = 0
  /// Requests priced after another model or with an assumption: shown beside the cost, never in it.
  public var estimatedCost: Decimal = 0
  public var fresh: Int? = 0, writes: Int? = 0, output: Int? = 0, cached: Int? = 0
  public var atLeast = TokenSum()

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
  /// Every listed event is in the cost (uncertain and estimated ones are not).
  public var fullyPriced: Bool { priced - estimated == requests }
  /// Neither in the cost nor in the estimate.
  public var unpriced: Int { requests - priced }
  /// There is no known price for any of it, only an estimate.
  public var onlyEstimated: Bool { estimated > 0 && estimated == priced }
  /// The figure `NXFormat.cost` shows leaves something out.
  public var isPartial: Bool { onlyEstimated ? unpriced > 0 : !fullyPriced }
  /// Known and estimated together, for shares and rankings. Never shown as one figure.
  public var spent: Decimal { cost + estimatedCost }
  public var cacheShare: Double? {
    guard let all = allTokens, let cached else { return atLeast.all > 0 ? Double(atLeast.cached) / Double(atLeast.all) : nil }
    return all > 0 ? Double(cached) / Double(all) : nil
  }
  /// Requests whose log does not say how many tokens they took.
  public var uncounted: Int { max(0, requests - doubtful - counted) }

  public func value(_ metric: UsageMetric) -> Double {
    switch metric {
    case .cost: cost.doubleValue
    case .newTokens: Double(newTokens ?? atLeast.new)
    case .allTokens: Double(allTokens ?? atLeast.all)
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
    estimatedCost += b.estimatedCost
    fresh = sum(fresh, b.fresh)
    writes = sum(writes, b.writes)
    output = sum(output, b.output)
    cached = sum(cached, b.cached)
    atLeast.add(b.atLeast)
  }

  public mutating func add(_ o: UsageTotals) {
    func sum(_ a: Int?, _ b: Int?) -> Int? { a.flatMap { a in b.map { a + $0 } } }
    requests += o.requests
    priced += o.priced
    estimated += o.estimated
    doubtful += o.doubtful
    doubtfulTokens += o.doubtfulTokens
    counted += o.counted
    cost += o.cost
    estimatedCost += o.estimatedCost
    fresh = sum(fresh, o.fresh)
    writes = sum(writes, o.writes)
    output = sum(output, o.output)
    cached = sum(cached, o.cached)
    atLeast.add(o.atLeast)
  }
}

/// One stacked segment of the chart: a period slot and a tool.
public struct UsagePoint: Identifiable, Sendable {
  public var start: Date
  public var source: LocalSource
  public var value: Double
  /// The slot lies after now (later hours of today).
  public var future: Bool
  /// The estimated cost of the slot, a segment of its own on top of the known one.
  public var estimated = false
  public var id: String { "\(start.timeIntervalSince1970)/\(source.rawValue)" + (estimated ? "/≈" : "") }
}

public struct UsageModelRow: Identifiable, Sendable {
  public var source: LocalSource
  public var model: String
  public var totals: UsageTotals
  public var id: String { source.rawValue + "/" + model }
  // Non-optional keys for table sorting: the figures the table shows.
  public var requests: Int { totals.requests }
  public var freshSort: Int { totals.fresh ?? totals.atLeast.fresh }
  public var writesSort: Int { totals.writes ?? totals.atLeast.writes }
  public var outputSort: Int { totals.output ?? totals.atLeast.output }
  public var cachedSort: Int { totals.cached ?? totals.atLeast.cached }
  public var newSort: Int { totals.newTokens ?? totals.atLeast.new }
  /// By everything the model probably cost; the row says how much of it is an estimate.
  public var costSort: Double { totals.spent.doubleValue }
}

/// One model, whatever tools it was used with.
public struct UsageModelShare: Identifiable, Sendable {
  public let model: String
  public let totals: UsageTotals
  public var id: String { model }
  public var costSort: Double { totals.spent.doubleValue }
}

/// Everything the AI usage page, dashboard card and menu bar show, for one period and source filter.
/// Pure: built from an index snapshot, so every number can be tested.
public struct UsageDashboard: Sendable {
  public let range: UsageRange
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
  /// Tools to show: the usual ones always, others when they were used in this period.
  public let sources: [LocalSource]
  private let slotTotals: [String: UsageTotals]
  /// Known cost per day, the days written as in the exchange tables.
  private let costs: [(day: Date, cost: Decimal)]
  private let here: Date
  private let snapshot: (exchange: ExchangeBook, valuation: PriceValuation)

  public init(
    _ snapshot: UsageSnapshot, range: UsageRange, source: LocalSource? = nil, now: Date = .now,
    calendar: Calendar = .current
  ) {
    self.init(snapshot, range: range, tools: source.map { [$0] }, now: now, calendar: calendar)
  }

  /// Only these tools, for instance all of one provider; nil for every tool.
  public init(
    _ snapshot: UsageSnapshot, range: UsageRange, tools: Set<LocalSource>?, now: Date = .now, calendar: Calendar = .current
  ) {
    self.range = range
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

    let included = { (b: UsageBucket) in tools?.contains(b.source) ?? true }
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
    self.models = models.values.sorted { ($0.costSort, $1.id) > ($1.costSort, $0.id) }
    self.slotTotals = slotTotals
    sources = LocalSource.allCases.filter { tools?.contains($0) ?? (LocalSource.standard.contains($0) || bySource[$0] != nil) }
    costs = Dictionary(grouping: daily.filter { $0.day >= first && $0.day <= today }, by: \.day).map { day, all in
      (PriceDay.here(day, calendar), all.map(\.cost).reduce(0, +))
    }
    here = PriceDay.here(now, calendar)
    self.snapshot = (snapshot.exchange, snapshot.valuation)
  }

  /// The models across tools, the dearest first.
  public var byModel: [UsageModelShare] {
    var sums = [String: UsageTotals]()
    for row in models { sums[row.model, default: UsageTotals()].add(row.totals) }
    return sums.map { UsageModelShare(model: $0.key, totals: $0.value) }.sorted { ($0.costSort, $1.model) > ($1.costSort, $0.model) }
  }

  /// The cost of the period in another currency: every day at its own rate, or all at the latest one
  /// when past usage is valued at current prices. Nil when a rate is missing.
  public func converted(to currency: String, own: ExchangeRates? = nil) -> (amount: Decimal, rate: ExchangeBook.Rate)? {
    guard let latest = snapshot.exchange.rate(to: currency, on: here, own: own) else { return nil }
    guard snapshot.valuation == .atUse else { return (totals.cost * latest.value, latest) }
    var sum: Decimal = 0
    for (day, cost) in costs {
      guard let rate = snapshot.exchange.rate(to: currency, on: day, own: own) else { return nil }
      sum += cost * rate.value
    }
    return (sum, latest)
  }

  /// Relative change of cost against the previous period, finished days or hours only; nil without a
  /// previous figure. Estimates count on both sides, or a new model would look like less usage.
  public var costChange: Double? {
    guard previous.spent > 0 else { return nil }
    return ((finished.spent - previous.spent) / previous.spent).doubleValue
  }
  /// "↑ 12%", or "↑ ≈ 12%" when estimates play a part.
  public var costChangeText: String? {
    NXFormat.change(costChange, approximate: finished.estimated + previous.estimated > 0)
  }

  /// Totals of one chart slot for one tool.
  public func totals(at start: Date, _ source: LocalSource) -> UsageTotals {
    slotTotals["\(start.timeIntervalSince1970)/\(source.rawValue)"] ?? UsageTotals()
  }

  /// One point per slot and included tool, zeros included so the time axis stays continuous, and one
  /// more where part of the cost is an estimate.
  public func points(_ metric: UsageMetric) -> [UsagePoint] {
    slots.flatMap { start in
      sources.flatMap { s in
        let t = totals(at: start, s)
        let known = UsagePoint(start: start, source: s, value: t.value(metric), future: start > now)
        guard metric == .cost, t.estimatedCost > 0 else { return [known] }
        return [known, UsagePoint(start: start, source: s, value: t.estimatedCost.doubleValue, future: false, estimated: true)]
      }
    }
  }
}

/// How completely one model's calls were captured, over the whole index.
public struct UsageModelCoverage: Identifiable, Sendable {
  public var source: LocalSource
  public var model: String
  /// `priced` includes the estimated ones.
  public var requests = 0, live = 0, complete = 0, doubtful = 0, priced = 0, estimated = 0
  public var id: String { source.rawValue + "/" + model }
}

extension UsageSnapshot {
  public var sources: [LocalSource] {
    let used = Set(buckets.map(\.source))
    return LocalSource.allCases.filter { LocalSource.standard.contains($0) || used.contains($0) }
  }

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
      row.estimated += b.estimated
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

  /// What usage cost at known prices. Where there is only an estimate, that one with "≈" in front.
  public static func cost(_ t: UsageTotals) -> String { t.onlyEstimated ? "≈ " + usd(t.estimatedCost) : usd(t.cost) }
  /// "≈ $0.56": the estimate that `cost` does not contain; nil when there is none.
  public static func estimate(_ t: UsageTotals) -> String? {
    t.estimated > 0 && !t.onlyEstimated ? "≈ " + usd(t.estimatedCost) : nil
  }

  /// Short axis label for a dollar amount, e.g. "$20" or "$2.5".
  public static func usdShort(_ value: Double) -> String {
    "$" + value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US")))
  }

  /// "↑ 12%" / "↓ 8%"; nil change gives nil.
  public static func change(_ fraction: Double?, approximate: Bool = false) -> String? {
    guard let fraction, fraction.isFinite else { return nil }
    return (fraction >= 0 ? "↑ " : "↓ ") + (approximate ? "≈ " : "") + percent(abs(fraction))
  }

  /// A token sum, or "≥" and what is known of it when some request lacks a count.
  public static func tokens(_ sum: Int?, atLeast: Int) -> String {
    sum.map { compact(Double($0)) } ?? (atLeast > 0 ? "≥ " + compact(Double(atLeast)) : "—")
  }

  /// A part of a whole that reads 100% only when nothing is missing.
  public static func share(_ part: Int, of whole: Int) -> String {
    guard whole > 0 else { return "—" }
    if part <= 0 || part >= whole { return percent(part <= 0 ? 0 : 1) }
    return percent((Double(part) / Double(whole) * 1_000).rounded(.down) / 1_000, digits: 1)
  }
}
