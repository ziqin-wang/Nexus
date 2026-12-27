import Foundation

/// Published exchange rates of one day: what one unit of each currency is worth in `base`.
public struct ExchangeTable: Codable, Sendable, Equatable {
  let date: String
  let base: String
  let source: String
  let values: [String: Decimal]
  /// Two sources may publish on the same day.
  var key: String { date + base }

  var valid: Bool {
    PriceDay.date(date) != nil && base.count == 3 && source.hasPrefix("https://") && !values.isEmpty && values.count < 200
      && values.allSatisfy { $0.key.count == 3 && $0.value > 0 && $0.value < 1_000_000 }
  }

  func value(_ currency: String) -> Decimal? { currency == base ? 1 : values[currency] }
}

/// Converts API costs, which are always in US dollars. Rates the user entered come first; otherwise the
/// published table of that day, or the last one before it, applies.
public struct ExchangeBook: Sendable {
  public struct Rate: Sendable, Equatable {
    /// Units of the target currency for one US dollar.
    public let value: Decimal
    /// The day the rate was published; nil for the user's own.
    public let day: Date?
    public let source: String?
    public var isOwn: Bool { source == nil }
  }

  private let tables: [(day: Date, table: ExchangeTable)]

  public init(_ tables: [ExchangeTable]) {
    self.tables = tables.filter(\.valid).compactMap { t in PriceDay.date(t.date).map { ($0, t) } }.sorted { $0.0 < $1.0 }
  }

  /// `date` is a day as the tables write it, see `PriceDay.here`.
  public func rate(to currency: String, on date: Date = .now, own: ExchangeRates? = nil) -> Rate? {
    if currency == "USD" { return Rate(value: 1, day: nil, source: nil) }
    if let own, let dollar = own.rate(for: "USD"), let target = own.rate(for: currency), dollar > 0, target > 0 {
      return Rate(value: dollar / target, day: nil, source: nil)
    }
    let known = tables.filter { $0.table.value("USD") != nil && $0.table.value(currency) != nil }
    // Before the first table nothing older is known; the first one is closest.
    guard let hit = known.last(where: { $0.day <= date }) ?? known.first,
      let dollar = hit.table.value("USD"), let target = hit.table.value(currency)
    else { return nil }
    return Rate(value: dollar / target, day: hit.day, source: hit.table.source)
  }
}
