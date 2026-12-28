import Foundation

/// Usage summed per period (a day, or an hour in `UsageSnapshot.hourly`), tool, model and launch origin.
public struct UsageBucket: Sendable, Identifiable {
  public var day: Date
  public var source: LocalSource
  public var model: String
  public var origin: UsageOrigin = .unknown
  public var id: String { "\(day.timeIntervalSince1970)/\(source.rawValue)/\(model)/\(origin.rawValue)" }
  public var requests = 0, priced = 0, counted = 0
  /// Priced after another model or with an assumption (part of `priced`).
  public var estimated = 0
  /// Captured live (see `UsageEvent.realtime`) and high-confidence (`UsageEvent.reliable`) events.
  public var live = 0, complete = 0
  public var input: Int? = 0, output: Int? = 0, cached: Int? = 0, writes: Int? = 0, reasoning: Int? = 0
  /// Input that is neither read from nor written to the cache (Codex reports input including both).
  public var fresh: Int? = 0
  public var tokens = 0
  /// The counts that are there, also where a request lacks others.
  public var atLeast = TokenSum()
  /// At known prices only.
  public var cost: Decimal = 0
  /// What the estimated requests would cost. Never part of `cost`.
  public var estimatedCost: Decimal = 0
  /// Events whose usage cannot be trusted: listed in `requests`, kept out of token sums and cost.
  public var doubtful = 0, doubtfulTokens = 0

  mutating func add(_ e: UsageEvent, prices: PriceBook) {
    let c = e.counts
    requests += 1
    if e.realtime == true { live += 1 }
    if e.reliable { complete += 1 }
    if e.uncertain {
      doubtful += 1
      doubtfulTokens += c.total ?? 0
      return
    }
    if let n = c.total {
      tokens += n
      counted += 1
    }
    input = sum(input, c.input)
    output = sum(output, c.output)
    cached = sum(cached, c.cached)
    // Tools that never write to a cache leave the field out.
    writes = sum(writes, c.write ?? 0)
    reasoning = sum(reasoning, c.reasoning)
    fresh = sum(fresh, e.freshInput)
    atLeast.add(TokenSum(fresh: e.freshInput ?? 0, writes: c.write ?? 0, output: c.output ?? 0, cached: c.cached ?? 0))
    if let quote = prices.quote(e) {
      priced += 1
      if quote.estimated {
        estimated += 1
        estimatedCost += quote.amount
      } else {
        cost += quote.amount
      }
    }
  }

  mutating func add(_ b: UsageBucket) {
    requests += b.requests
    priced += b.priced
    counted += b.counted
    estimated += b.estimated
    live += b.live
    complete += b.complete
    input = sum(input, b.input)
    output = sum(output, b.output)
    cached = sum(cached, b.cached)
    writes = sum(writes, b.writes)
    reasoning = sum(reasoning, b.reasoning)
    fresh = sum(fresh, b.fresh)
    tokens += b.tokens
    atLeast.add(b.atLeast)
    cost += b.cost
    estimatedCost += b.estimatedCost
    doubtful += b.doubtful
    doubtfulTokens += b.doubtfulTokens
  }
}

/// A part that one event leaves out makes the sum unknown.
private func sum(_ a: Int?, _ b: Int?) -> Int? {
  guard let a, let b else { return nil }
  return a + b
}

public struct UsageDetail: Identifiable, Sendable {
  public var id: String
  public var source: LocalSource
  public var model: String
  public var time: Date
  public var origin: UsageOrigin
  public var tokens: Int?
  public var input: Int?
  public var output: Int?
  public var live: Bool
  public var reliable: Bool
  public var fresh: Int?
  public var cached: Int?
  public var writes: Int?
  /// API-equivalent cost; nil when the event cannot be priced.
  public var cost: Decimal?
  /// The cost is an estimate (see `UsageBucket.estimatedCost`).
  public var estimated = false
  /// Listed but kept out of totals and cost (see `UsageBucket.doubtful`).
  public var uncertain = false
  /// Input that is not a cache read: new input plus cache writes plus output.
  public var newTokens: Int? {
    guard let fresh, let output else { return nil }
    return fresh + (writes ?? 0) + output
  }
}

public struct OriginCoverage: Sendable, Equatable {
  public internal(set) var total = 0, live = 0, complete = 0, doubtful = 0
}

public struct SourceCoverage: Sendable, Equatable {
  public internal(set) var origins = [UsageOrigin: OriginCoverage]()
  public init() {}
  public var total = 0, live = 0, complete = 0, cli = 0
  public var files = 0, errors = 0, cliLive = 0, doubtful = 0
  /// Records recognized as repetitions of others. Counted nowhere else.
  public var repeats = 0
  public var last: Date?
  /// Launch labels that map to no known origin, with event counts. "—" means the label was missing.
  public internal(set) var unknownLabels = [String: Int]()

  mutating func add(_ e: UsageEvent) {
    let reliable = e.reliable, live = e.realtime == true, origin = e.origin ?? .unknown
    total += 1
    if e.uncertain { doubtful += 1 }
    if live { self.live += 1 }
    if reliable { complete += 1 }
    if origin == .cli {
      cli += 1
      if live { cliLive += 1 }
    }
    if origin == .unknown { unknownLabels[e.rawOrigin ?? "—", default: 0] += 1 }
    var detail = origins[origin] ?? OriginCoverage()
    detail.total += 1
    if live { detail.live += 1 }
    if reliable { detail.complete += 1 }
    if e.uncertain { detail.doubtful += 1 }
    origins[origin] = detail
    last = max(last ?? .distantPast, e.date)
  }

  mutating func add(_ c: SourceCoverage) {
    total += c.total
    live += c.live
    complete += c.complete
    cli += c.cli
    cliLive += c.cliLive
    doubtful += c.doubtful
    repeats += c.repeats
    if let last = c.last { self.last = max(self.last ?? .distantPast, last) }
    unknownLabels.merge(c.unknownLabels, uniquingKeysWith: +)
    for (origin, o) in c.origins {
      var sum = origins[origin] ?? OriginCoverage()
      sum.total += o.total
      sum.live += o.live
      sum.complete += o.complete
      sum.doubtful += o.doubtful
      origins[origin] = sum
    }
  }
}

/// One model seen in the logs and the price in use for it, nil when none is known.
public struct UsageModelPrice: Identifiable, Sendable {
  public let source: LocalSource
  public let model: String
  /// Set when someone other than the usual vendor served it.
  public let seller: Vendor?
  public let requests: Int
  public let price: ModelPrice?
  public var id: String { source.rawValue + "/" + model + (seller.map { "/" + $0.rawValue } ?? "") }
}

extension UsageSnapshot {
  /// The price list, one line per model: tools that use it at the same price share the line.
  public var priceLines: [[UsageModelPrice]] {
    prices.reduce(into: []) { lines, p in
      let same = lines.firstIndex { $0[0].model == p.model && $0[0].seller == p.seller && $0[0].price == p.price }
      if let same { lines[same].append(p) } else { lines.append([p]) }
    }
  }
}

/// A place where a tool keeps logs, and what was found there.
public struct UsageFolder: Identifiable, Sendable, Equatable {
  public enum State: Sendable, Equatable {
    case ready
    /// The tool is not installed, or has not been used.
    case missing
    case unreadable
    /// A link, or on a network volume.
    case refused
    /// Found out only after the permission for further tools.
    case notAllowed
  }
  public let source: LocalSource
  /// "~/.codex/sessions"
  public let place: String
  public let further: Bool
  public var state: State
  /// Logs found, and logs left out because they are linked or not on this Mac at the moment.
  public var files = 0, skipped = 0
  public var id: String { place }
}

public struct UsageSnapshot: Sendable {
  public var coverage: [LocalSource: SourceCoverage] = [:]
  public var recent: [UsageDetail] = []
  public var buckets: [UsageBucket] = []
  /// Per-hour buckets for events since the start of yesterday (as of the last pass).
  public var hourly: [UsageBucket] = []
  /// Folders and logs that could not be read in the last complete pass.
  public var files = 0, errors = 0, unreadable = 0
  public var folders: [UsageFolder] = []
  /// When the logs were last looked through; nil as long as only the stored history is shown.
  public var scanned: Date?
  /// Changes with everything above except `scanned`.
  public var revision = 0
  /// Identifies the prices behind every cost in this snapshot.
  public var version = ""
  /// When the public price list was last downloaded.
  public var pricesUpdated: Date?
  public var hasImportedPrices = false
  public var valuation = PriceValuation.atUse
  /// Models for which the public lists state another price that is not believed (yet).
  public var withheldPrices: [String] = []
  /// Every model in the index with its price, most requests first.
  public var prices: [UsageModelPrice] = []
  /// Models without a price of their own: estimated, or not priced at all.
  public var modelsWithoutPrice: [UsageModelPrice] { prices.filter { $0.price == nil || $0.price?.origin == .estimated } }
  public var exchange = ExchangeBook([])
  /// The colour of every model in the index.
  public var hues: [String: ModelHue] = [:]
  public var bytesRead = 0

  public init() {}
}

/// Sums over the index, kept per day and for yesterday and today per hour, so that a new record only
/// needs its own hour or day to be added up again.
struct UsageSummary: Sendable {
  struct Key: Hashable, Sendable {
    var source: LocalSource, model: String, origin: UsageOrigin
  }
  struct Part: Sendable {
    var buckets = [Key: UsageBucket]()
    var coverage = [LocalSource: SourceCoverage]()
    /// Requests per row of the model table.
    var models = [Int64: Int]()

    mutating func add(_ row: UsageLedger.Row, start: Date, prices: PriceBook) {
      let e = row.event
      if row.verdict == .replay {
        coverage[e.source, default: SourceCoverage()].repeats += 1
        return
      }
      let key = Key(source: e.source, model: e.model, origin: e.origin ?? .unknown)
      buckets[key, default: UsageBucket(day: start, source: e.source, model: e.model, origin: key.origin)].add(e, prices: prices)
      coverage[e.source, default: SourceCoverage()].add(e)
      models[row.model, default: 0] += 1
    }
    mutating func add(_ part: Part, start: Date) {
      for (key, b) in part.buckets {
        buckets[key, default: UsageBucket(day: start, source: b.source, model: b.model, origin: b.origin)].add(b)
      }
      for (source, c) in part.coverage { coverage[source, default: SourceCoverage()].add(c) }
      models.merge(part.models, uniquingKeysWith: +)
    }
  }

  let calendar: Calendar
  /// Start of yesterday when the sums were last complete; hours are kept from here on.
  private(set) var recent: Date
  private(set) var days = [Date: Part](), hours = [Date: Part]()

  init(calendar: Calendar, now: Date) {
    self.calendar = calendar
    recent = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))!
  }

  /// After midnight the day before yesterday is only kept as a whole.
  mutating func advance(to now: Date) {
    let start = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))!
    guard start > recent else { return }
    recent = start
    hours = hours.filter { $0.key >= start }
  }

  /// Everything from the start.
  mutating func fill(_ ledger: UsageLedger, _ prices: PriceBook) throws {
    (days, hours) = ([:], [:])
    // Neighboring rows mostly belong together, and looking up a day is slow.
    var starts = [Int: Date](), last: (start: Date, hourly: Bool, part: Part)?
    func put(_ p: (start: Date, hourly: Bool, part: Part)?) {
      guard let p else { return }
      if p.hourly { hours[p.start] = p.part } else { days[p.start] = p.part }
    }
    try ledger.each { row in
      let slot = Int((row.event.date.timeIntervalSince1970 / 900).rounded(.down)), hourly = row.event.date >= recent
      let start = starts[slot] ?? self.start(of: row.event.date, hourly: hourly)
      starts[slot] = start
      if last?.start != start || last?.hourly != hourly {
        put(last)
        last = (start, hourly, (hourly ? hours[start] : days[start]) ?? Part())
        // Not kept twice while it is being changed, or every change would copy it.
        if hourly { hours[start] = nil } else { days[start] = nil }
      }
      last!.part.add(row, start: start, prices: prices)
    }
    put(last)
    for day in Set(hours.keys.map(calendar.startOfDay)) { join(day) }
  }

  /// Only what changed: `slots` are quarter hours.
  mutating func refresh(_ slots: Set<Int>, _ ledger: UsageLedger, _ prices: PriceBook) throws {
    var parts = [Date: Bool]()
    for slot in slots {
      let date = Date(timeIntervalSince1970: Double(slot) * 900), hourly = date >= recent
      parts[start(of: date, hourly: hourly)] = hourly
    }
    var joined = Set<Date>()
    for (start, hourly) in parts {
      var part = Part()
      try ledger.each(from: start, to: calendar.date(byAdding: hourly ? .hour : .day, value: 1, to: start)!) {
        part.add($0, start: start, prices: prices)
      }
      if hourly {
        hours[start] = part.models.isEmpty && part.coverage.isEmpty ? nil : part
        joined.insert(calendar.startOfDay(for: start))
      } else {
        days[start] = part.models.isEmpty && part.coverage.isEmpty ? nil : part
      }
    }
    for day in joined { join(day) }
  }

  private func start(of date: Date, hourly: Bool) -> Date {
    hourly ? calendar.dateInterval(of: .hour, for: date)!.start : calendar.startOfDay(for: date)
  }
  /// A recent day is the sum of its hours.
  private mutating func join(_ day: Date) {
    let end = calendar.date(byAdding: .day, value: 1, to: day)!
    var part = Part()
    for (start, hour) in hours where start >= day && start < end { part.add(hour, start: day) }
    days[day] = part.models.isEmpty && part.coverage.isEmpty ? nil : part
  }
}
