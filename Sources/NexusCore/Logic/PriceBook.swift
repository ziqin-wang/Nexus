import Foundation

/// Where a model's price comes from.
public enum PriceOrigin: String, Codable, Sendable {
  /// Checked against the provider's page and shipped with the app.
  case official
  case online, imported, custom
  /// Borrowed from the closest version of the same model line until the real price is known.
  case estimated
}

/// The price in use for one model, in USD per million tokens.
public struct ModelPrice: Sendable, Equatable {
  public let input, output, cached, shortWrite, longWrite: Decimal
  /// Requests with a longer prompt cost more; nil when one price covers every length.
  public let threshold: Int?
  public let origin: PriceOrigin
  /// The model an estimate follows.
  public let basis: String?
  /// Day the price was checked, "yyyy-MM-dd".
  public let checked: String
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

/// A public price list as downloaded: only the models of the two tools, already in the app's format.
public struct OnlinePrices: Codable, Sendable {
  public var fetched: Date
  public var provider: String
  var entries: [PriceRegistry.Entry]
}

/// All known prices in one place. For each model the newest price wins, the user's own always.
/// A model nobody lists yet is estimated from the closest version of its line, so a release never
/// leaves a hole in the totals.
struct PriceBook: Sendable {
  struct Row: Sendable {
    let entry: PriceRegistry.Entry
    let origin: PriceOrigin
    var basis: String?
  }

  let version: String
  let updated: Date?
  let hasImported: Bool
  private let rows: [String: Row]
  private let memo = LockedValue<[String: Row?]>([:])

  init(
    bundled: PriceRegistry, imported: PriceRegistry? = nil, online: OnlinePrices? = nil,
    custom: [CustomPrice] = []
  ) {
    var rows = [String: Row]()
    for e in bundled.entries { rows[Self.key(e.provider, e.model)] = Row(entry: e, origin: .official) }
    for e in imported?.entries ?? [] {
      let key = Self.key(e.provider, e.model)
      if let known = rows[key], known.entry.verified > e.verified { continue }
      rows[key] = Row(entry: e, origin: .imported)
    }
    for e in online?.entries ?? [] {
      let key = Self.key(e.provider, e.model)
      if let known = rows[key] {
        // Same prices: the checked row stays, it also knows the long-prompt and cache-write rates.
        let a = known.entry.standard, b = e.standard
        if a.input == b.input && a.output == b.output && a.cached == b.cached { continue }
        if known.entry.verified > e.verified { continue }
      }
      rows[key] = Row(entry: e, origin: .online)
    }
    for c in custom where c.valid {
      let entry = PriceRegistry.Entry(
        provider: c.source, model: c.model, displayName: c.model, source: "", effective: "", verified: "",
        conditions: "", unit: "USD/MTok",
        standard: .completed(c.source, input: c.input, output: c.output, cached: c.cached), threshold: nil,
        extended: nil)
      rows[Self.key(c.source, c.model)] = Row(entry: entry, origin: .custom)
    }
    self.rows = rows
    updated = online?.fetched
    hasImported = imported != nil
    var parts = [bundled.version]
    if let imported { parts.append(imported.version) }
    if let online { parts.append("online-\(Int(online.fetched.timeIntervalSince1970))") }
    if !custom.isEmpty {
      let text = custom.map { "\($0.source.rawValue)/\($0.model)/\($0.input)/\($0.output)/\($0.cached)" }.sorted()
      parts.append("custom-" + digest(Data(text.joined(separator: "|").utf8)).prefix(12))
    }
    version = parts.joined(separator: "+")
  }

  static func bundled() throws -> PriceBook { PriceBook(bundled: try .bundled()) }

  private static func key(_ source: LocalSource, _ model: String) -> String { source.rawValue + ":" + model }

  /// The exact model, the same model without its release date, or an estimate.
  func row(_ source: LocalSource, _ model: String) -> Row? {
    let key = Self.key(source, model)
    if let exact = rows[key] { return exact }
    if let known = memo.withLock({ $0[key] }) { return known }
    let found = rows[Self.key(source, ModelName.undated(model))] ?? estimate(source, model)
    memo.withLock { $0[key] = .some(found) }
    return found
  }

  private func estimate(_ source: LocalSource, _ model: String) -> Row? {
    let target = ModelName(model)
    guard !target.version.isEmpty else { return nil }
    let line = rows.values.filter { $0.entry.provider == source }
      .map { (ModelName($0.entry.model), $0) }
      .filter { $0.0.line == target.line && !$0.0.version.isEmpty }
      .sorted { $0.0.version.lexicographicallyPrecedes($1.0.version) }
    // The release before it, or the oldest one when it predates everything known.
    guard let nearest = line.last(where: { !target.version.lexicographicallyPrecedes($0.0.version) }) ?? line.first
    else { return nil }
    return Row(entry: nearest.1.entry, origin: .estimated, basis: nearest.1.entry.model)
  }

  func price(_ source: LocalSource, _ model: String) -> ModelPrice? {
    row(source, model).map { row in
      let r = row.entry.standard
      return ModelPrice(
        input: r.input, output: r.output, cached: r.cached, shortWrite: r.shortWrite, longWrite: r.longWrite,
        threshold: row.entry.threshold, origin: row.origin, basis: row.basis, checked: row.entry.verified)
    }
  }

  func isEstimated(_ event: UsageEvent) -> Bool { row(event.source, event.model)?.origin == .estimated }

  func cost(_ event: UsageEvent) -> Decimal? {
    let c = event.counts
    guard event.reliable, let row = row(event.source, event.model)?.entry,
      let input = c.input, let output = c.output, let read = c.cached, let write = c.write,
      let total = c.total
    else { return nil }
    let plain = event.source == .claude ? input : input - read - write
    let context = plain + read + write
    guard plain >= 0, total == context + output else { return nil }
    let rates: PriceRegistry.Rates
    if let limit = row.threshold, context > limit {
      guard let extended = row.extended else { return nil }
      rates = extended
    } else {
      rates = row.standard
    }
    var price =
      Decimal(plain) * rates.input + Decimal(read) * rates.cached + Decimal(output) * rates.output
    if write > 0 {
      guard let s = event.shortWrite, let l = event.longWrite, s + l == write else { return nil }
      price += Decimal(s) * rates.shortWrite + Decimal(l) * rates.longWrite
    }
    return price / 1_000_000
  }
}

/// A model ID split into its line ("claude-opus") and version ([5, 6]).
struct ModelName: Equatable {
  var line: String
  var version: [Int]

  init(_ id: String) {
    var words = [String](), numbers = [Int]()
    for part in Self.undated(id.lowercased()).split(separator: "-") {
      let pieces = part.split(separator: ".", omittingEmptySubsequences: false)
      let values = pieces.compactMap { Int($0) }
      if values.count == pieces.count { numbers += values } else if part != "latest" { words.append(String(part)) }
    }
    line = words.joined(separator: "-")
    version = numbers
  }

  /// Without a release date ("-20260805", "-2026-08-05") or a context note ("[1m]").
  static func undated(_ id: String) -> String {
    id.replacingOccurrences(of: #"\[[^\]]*\]$"#, with: "", options: .regularExpression)
      .replacingOccurrences(of: #"-(20\d{6}|20\d{2}-\d{2}-\d{2})$"#, with: "", options: .regularExpression)
  }
}

extension PriceRegistry.Rates {
  /// Fills in what a list leaves out: cache writes at the provider's usual multiples of the input
  /// price, and cache reads at the full input price, which can only overstate the cost.
  static func completed(
    _ source: LocalSource, input: Decimal, output: Decimal, cached: Decimal?, shortWrite: Decimal? = nil,
    longWrite: Decimal? = nil
  ) -> Self {
    /// Lists do contain slips; a write price outside any plausible multiple is replaced as well.
    func plausible(_ v: Decimal?) -> Decimal? { v.flatMap { $0 >= input && $0 <= input * 4 ? $0 : nil } }
    return Self(
      input: input, output: output, cached: cached ?? input,
      shortWrite: plausible(shortWrite) ?? input * Decimal(string: "1.25")!,
      longWrite: plausible(longWrite) ?? input * (source == .claude ? 2 : Decimal(string: "2.5")!))
  }
}
