import Foundation

/// Where a model's price comes from.
public enum PriceOrigin: String, Codable, Sendable {
  /// Checked against the provider's page: shipped with the app, or in a signed update.
  case official
  case online, imported, custom
  /// Borrowed from a similar model, or from the maker's list for a model served by someone else.
  case estimated
}

/// Which price counts for usage in the past.
public enum PriceValuation: String, Codable, Sendable, CaseIterable, Identifiable {
  case atUse, current
  public var id: String { rawValue }
}

/// The price in use for one model, in USD per million tokens.
public struct ModelPrice: Sendable, Equatable {
  /// Another price the model had, or will have.
  public struct Change: Sendable, Equatable {
    /// The day that price ended, or the day it will begin, "yyyy-MM-dd".
    public let day: String
    public let input, output, cached: Decimal
  }
  public let vendor: Vendor
  public let input, output, cached, shortWrite, longWrite: Decimal
  /// Requests with a longer prompt cost more; nil when one price covers every length.
  public let threshold: Int?
  public let origin: PriceOrigin
  /// The model an estimate follows.
  public let basis: String?
  /// Day the price was checked, "yyyy-MM-dd".
  public let checked: String
  /// First day the price is known to apply; nil when nobody has published it.
  public let effective: String?
  /// Earlier prices, oldest first.
  public let changes: [Change]
  /// A price that has been announced.
  public let next: Change?
}

/// A price typed in by the user. Cache writes follow the provider's usual multiples of the input price.
public struct CustomPrice: Codable, Sendable, Equatable {
  public var source: LocalSource
  public var model: String
  public var input, output, cached: Decimal

  public init(source: LocalSource, model: String, input: Decimal, output: Decimal, cached: Decimal) {
    self.source = source
    self.model = model
    self.input = input
    self.output = output
    self.cached = cached
  }

  var valid: Bool { !model.isEmpty && [input, output, cached].allSatisfy { $0 >= 0 && $0 < 100_000 } }
}

/// All known prices in one place. For each model the newest price wins, the user's own always.
/// A model nobody lists yet is estimated from the closest version of its line; estimates are marked
/// and added up separately.
struct PriceBook: Sendable {
  /// Rates by prompt length, the shortest prompts first.
  struct Steps: Sendable {
    let first: PriceRegistry.Rates
    var more: [PriceRegistry.Tier] = []

    init(_ standard: PriceRegistry.Rates, _ threshold: Int?, _ extended: PriceRegistry.Rates?, _ tiers: [PriceRegistry.Tier]? = nil) {
      first = standard
      if let threshold, let extended { more.append(.init(over: threshold, rates: extended)) }
      more = (more + (tiers ?? [])).sorted { $0.over < $1.over }
    }
    func rates(_ prompt: Int) -> PriceRegistry.Rates { more.last { prompt > $0.over }?.rates ?? first }
  }

  /// What a model costs until `end`; the last period has none.
  struct Period: Sendable {
    let from, until: String?
    let end: Date
    let steps: Steps
    let modes: [String: PriceRegistry.Mode]?
    let assumed: Bool
  }

  struct Row: Sendable {
    let entry: PriceRegistry.Entry
    var origin: PriceOrigin
    var basis: String?
    /// Oldest first, never empty.
    private(set) var periods: [Period]

    init(_ entry: PriceRegistry.Entry, _ origin: PriceOrigin, earlier: [PriceRegistry.Past] = []) {
      self.entry = entry
      self.origin = origin
      let past = ((entry.past ?? []) + earlier).compactMap { p in
        PriceDay.date(p.until).map {
          Period(
            from: p.from, until: p.until, end: $0, steps: Steps(p.standard, p.threshold, p.extended), modes: p.modes ?? entry.modes,
            assumed: p.assumed == true)
        }
      }
      periods = past.sorted { $0.end < $1.end } + [
        Period(
          from: entry.effective, until: nil, end: .distantFuture, steps: Steps(entry.standard, entry.threshold, entry.extended, entry.tiers),
          modes: entry.modes, assumed: false)
      ]
    }
    func period(_ date: Date) -> Period { periods.first { date < $0.end } ?? periods[periods.count - 1] }
  }

  /// What one request cost, and whether that figure is only an estimate.
  struct Quote: Sendable, Equatable {
    var amount: Decimal
    var estimated: Bool
  }

  private struct Key: Hashable {
    var vendor: Vendor
    var model: String
  }
  /// A model as one tool names it.
  private struct Name: Hashable {
    var source: LocalSource
    var model: String
    var raw: String?
    var seller: Vendor?
  }

  let version: String
  /// When an announced price comes into force and this book has to be made anew.
  let expires: Date
  let updated: Date?
  let hasImported: Bool
  let valuation: PriceValuation
  /// The moment that counts as the present.
  private let now: Date
  /// Models for which the public lists state another price that is not believed (yet).
  let withheld: [String]
  private let rows: [Key: Row]
  private let own: [String: Row]
  private let memo = LockedValue<[Name: Row?]>([:])

  init(
    bundled: PriceRegistry, official: PriceRegistry? = nil, imported: PriceRegistry? = nil, online: OnlinePrices? = nil,
    custom: [CustomPrice] = [], valuation: PriceValuation = .atUse, now: Date = .now
  ) {
    var rows = [Key: Row](), withheld = [String]()
    // A clock set back does not make a downloaded price one of the future.
    let now = max(now, online?.fetched ?? now)
    for e in bundled.entries { rows[Key(vendor: e.provider, model: e.model)] = Row(e, .official) }
    for e in official?.entries ?? [] {
      let key = Key(vendor: e.provider, model: e.model)
      if let known = rows[key] {
        if known.entry.verified > e.verified { continue }
        if e.isImplausible(after: known.entry.present) {
          withheld.append(e.model)
          continue
        }
      }
      rows[key] = Row(e, .official)
    }
    for e in imported?.entries ?? [] {
      let key = Key(vendor: e.provider, model: e.model)
      if let known = rows[key], known.entry.verified > e.verified { continue }
      rows[key] = Row(e, .imported)
    }
    for e in online?.entries ?? [] {
      let key = Key(vendor: e.provider, model: e.model)
      guard let known = rows[key] else {
        rows[key] = Row(e, .online)
        continue
      }
      let k = known.entry, history = k.periods
      // What the checked table says for the day the list was fetched.
      let there = history.first { e.verified < $0.until } ?? k.present
      // Same prices: the checked row stays, it also knows the long-prompt and cache-write rates.
      if e.standard.isSame(as: there.standard) { continue }
      // The list has said so since before the check or before an announced change: it is behind.
      let seen = e.effective ?? e.verified
      if max(k.verified, there.from ?? "") >= seen { continue }
      // A price the model used to have is old news as well, however many lists still state it.
      let stale = { (r: PriceRegistry.Rates) in history.contains { $0.standard.isSame(as: r) } }
      if stale(e.standard) || online?.believes(e, after: there) != true {
        withheld.append(e.model)
        continue
      }
      var next = e
      next.modes = e.modes ?? k.modes
      next.calls = e.calls ?? k.calls
      next.aliases = k.aliases
      // Until the check the checked row knows better; the list's own history only tells what came after.
      next.past = (e.past ?? []).filter { ($0.from ?? "") > k.verified && !stale($0.standard) }
      let since = next.past?.first?.from ?? seen
      var earlier = history.filter { $0.until < since }
      if var cut = history.first(where: { $0.until >= since }) {
        cut.until = since
        earlier.append(cut)
      }
      rows[key] = Row(next, .online, earlier: earlier)
    }
    for (key, row) in rows {
      for alias in row.entry.aliases ?? [] where rows[Key(vendor: key.vendor, model: alias)] == nil {
        rows[Key(vendor: key.vendor, model: alias)] = row
      }
    }
    self.rows = rows
    self.withheld = Set(withheld + (online?.held ?? []).map(\.model)).sorted()
    self.valuation = valuation
    self.now = now
    let ends = Set(rows.values.flatMap { $0.periods.map(\.end) })
    expires = ends.filter { $0 > now }.min() ?? .distantFuture
    var own = [String: Row]()
    for c in custom where c.valid {
      let vendor = c.source.vendor(of: c.model)
      let entry = PriceRegistry.Entry(
        provider: vendor, model: c.model, displayName: c.model, source: "", verified: "", conditions: "", unit: "USD/MTok",
        standard: .completed(vendor, c.model, input: c.input, output: c.output, cached: c.cached), threshold: nil, extended: nil)
      own[c.source.rawValue + "/" + c.model] = Row(entry, .custom)
    }
    self.own = own
    updated = online?.fetched
    hasImported = imported != nil
    var parts = [bundled.version]
    if let official { parts.append(official.version) }
    if let imported { parts.append(imported.version) }
    if let online { parts.append("online-\(Int(online.fetched.timeIntervalSince1970))") }
    if !custom.isEmpty {
      let text = custom.map { "\($0.source.rawValue)/\($0.model)/\($0.input)/\($0.output)/\($0.cached)" }.sorted()
      parts.append("custom-" + digest(Data(text.joined(separator: "|").utf8)).prefix(12))
    }
    if valuation == .current { parts.append("current") }
    // An announced price has come into force since the table was written.
    if let last = ends.filter({ $0 <= now }).max().map(PriceDay.text), last > bundled.entries.map(\.verified).max()! { parts.append(last) }
    version = parts.joined(separator: "+")
  }

  static func bundled() throws -> PriceBook { PriceBook(bundled: try .bundled()) }

  // MARK: Finding a price

  /// The user's own price, the model itself under any of its names, the maker's list when someone else
  /// served it, or an estimate from the closest version.
  func row(_ source: LocalSource, _ model: String, raw: String? = nil, seller: Vendor? = nil) -> Row? {
    let name = Name(source: source, model: model, raw: raw, seller: seller)
    if let known = memo.withLock({ $0[name] }) { return known }
    let found = find(source, model, raw, seller)
    memo.withLock { $0[name] = .some(found) }
    return found
  }

  private func find(_ source: LocalSource, _ model: String, _ raw: String?, _ seller: Vendor?) -> Row? {
    if let mine = own[source.rawValue + "/" + model] ?? raw.flatMap({ own[source.rawValue + "/" + $0] }) { return mine }
    let vendor = seller ?? source.vendor(of: model)
    var names = [raw?.lowercased(), model, ModelName.undated(model)].compactMap { $0 }
    // Antigravity adds the thinking level to the model's name; the price per token is the same.
    if source == .antigravity, let r = model.range(of: "-(minimal|low|medium|high|xhigh|max|thinking)$", options: .regularExpression) {
      names.append(String(model[..<r.lowerBound]))
    }
    for name in names { if let exact = rows[Key(vendor: vendor, model: name)] { return exact } }
    if let maker = Vendor.maker(of: model), maker != vendor, seller != nil || vendor == .other {
      let target = ModelName(names.last!)
      let same = names.lazy.compactMap { rows[Key(vendor: maker, model: $0)] }.first
        ?? line(maker, target.line).last { !target.version.isEmpty && $0.name.version == target.version }?.row
      guard var listed = same ?? estimate(maker, names.last!) else { return nil }
      listed.origin = .estimated
      listed.basis = listed.basis ?? listed.entry.model
      return listed
    }
    return estimate(vendor, names.last!)
  }

  private func estimate(_ vendor: Vendor, _ model: String) -> Row? {
    let target = ModelName(model)
    guard !target.version.isEmpty else { return nil }
    let known = line(vendor, target.line)
    // The release before it, or the oldest one when it predates everything known.
    guard var nearest = (known.last { !target.version.lexicographicallyPrecedes($0.name.version) } ?? known.first)?.row else { return nil }
    nearest.origin = .estimated
    nearest.basis = nearest.entry.model
    return nearest
  }

  /// All versions of one line, the oldest first. The preview of a model stands in for it, not the other
  /// way round, and comes before it.
  private func line(_ vendor: Vendor, _ line: String) -> [(name: ModelName, row: Row)] {
    rows.values.filter { $0.entry.provider == vendor }
      .map { (ModelName($0.entry.model), $0) }
      .filter { ($0.0.line == line || $0.0.line == line + "-preview") && !$0.0.version.isEmpty }
      .sorted { a, b in
        if a.0.version != b.0.version { return a.0.version.lexicographicallyPrecedes(b.0.version) }
        let (x, y) = (a.1.entry.model, b.1.entry.model)
        return x.count == y.count ? x < y : x.count > y.count
      }
  }

  func price(_ source: LocalSource, _ model: String, raw: String? = nil, seller: Vendor? = nil) -> ModelPrice? {
    row(source, model, raw: raw, seller: seller).map { row in
      let present = row.period(now), r = present.steps.first
      func change(_ p: Period, _ day: String?) -> ModelPrice.Change? {
        day.map { .init(day: $0, input: p.steps.first.input, output: p.steps.first.output, cached: p.steps.first.cached) }
      }
      /// Only what a reader would notice: some periods differ in service levels alone.
      func differs(_ a: Period, _ b: Period) -> Bool {
        let (a, b) = (a.steps.first, b.steps.first)
        return a.input != b.input || a.output != b.output || a.cached != b.cached
      }
      let pairs = zip(row.periods, row.periods.dropFirst()).filter { differs($0, $1) }
      return ModelPrice(
        vendor: row.entry.provider, input: r.input, output: r.output, cached: r.cached, shortWrite: r.shortWrite, longWrite: r.longWrite,
        threshold: present.steps.more.first?.over, origin: row.origin, basis: row.basis, checked: row.entry.verified,
        effective: present.from, changes: pairs.filter { $0.0.end <= now }.compactMap { change($0.0, $0.0.until) },
        next: pairs.first { $0.0.end > now }.flatMap { change($0.1, $0.0.until) })
    }
  }

  // MARK: Pricing a request

  func cost(_ event: UsageEvent) -> Decimal? { quote(event)?.amount }
  func isEstimated(_ event: UsageEvent) -> Bool { quote(event)?.estimated == true }

  func quote(_ e: UsageEvent) -> Quote? {
    guard e.reliable, let input = e.counts.input, let output = e.counts.output, let read = e.counts.cached else { return nil }
    if e.modes.contains(.free) { return Quote(amount: 0, estimated: false) }
    guard let row = row(e.source, e.model, raw: e.rawModel, seller: e.seller) else { return nil }
    let write = e.counts.write ?? 0
    let plain = e.source.inputIncludesCache ? input - read - write : input
    guard plain >= 0 else { return nil }
    let prompt = e.context ?? (plain + read + write)
    let period = row.period(valuation == .current ? now : e.date)
    var rates = period.steps.rates(prompt), factor = Decimal(1), estimated = row.origin == .estimated || period.assumed
    if !e.modes.isEmpty && row.origin != .custom {
      for (mode, name) in UsageModes.priced where e.modes.contains(mode) {
        guard let level = period.modes?[name] else {
          estimated = true  // charged differently, but nobody has said how
          continue
        }
        if let own = level.rates { rates = own }
        if let f = level.factor { factor *= f }
      }
      if e.modes.contains(.other) { estimated = true }
    }
    var price = Decimal(plain) * rates.input + Decimal(read) * rates.cached
    if let thinking = rates.reasoning, let n = e.counts.reasoning {
      price += Decimal(output - n) * rates.output + Decimal(n) * thinking
    } else {
      price += Decimal(output) * rates.output
    }
    if write > 0 {
      guard let s = e.shortWrite, let l = e.longWrite, s + l == write else { return nil }
      price += Decimal(s) * rates.shortWrite + Decimal(l) * rates.longWrite
    } else if e.counts.write == nil, rates.shortWrite > rates.input, row.origin != .custom {
      estimated = true  // older logs do not say how much of the input was written to the cache
    }
    price *= factor
    if let n = e.searches, n > 0, row.origin != .custom {
      if let each = row.entry.calls?["webSearch"] { price += Decimal(n) * each * 1_000_000 } else { estimated = true }
    }
    return Quote(amount: price / 1_000_000, estimated: estimated)
  }
}

extension PriceRegistry.Entry {
  /// A jump of more than ten times, or to nothing, is a slip in the list or another unit.
  func isImplausible(after known: PriceRegistry.Past) -> Bool {
    func jump(_ a: Decimal, _ b: Decimal) -> Bool { b > 0 && (a <= 0 || a >= b * 10 || a * 10 <= b) }
    return jump(standard.input, known.standard.input) || jump(standard.output, known.standard.output)
  }
}
