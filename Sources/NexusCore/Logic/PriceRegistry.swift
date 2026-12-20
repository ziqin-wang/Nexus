import Foundation

public struct PriceRegistry: Codable, Sendable {
  struct Rates: Codable, Sendable {
    let input, output, cached, shortWrite, longWrite: Decimal
    var valid: Bool {
      [input, output, cached, shortWrite, longWrite].allSatisfy { $0 >= 0 && $0 < 1_000_000 }
    }
  }
  struct Entry: Codable, Sendable {
    let provider: LocalSource
    let model, displayName, source, effective, verified, conditions: String
    let unit: String
    let standard: Rates
    let threshold: Int?
    let extended: Rates?
  }
  public let version: String
  let entries: [Entry]

  public static func decode(_ data: Data) throws -> PriceRegistry {
    guard data.count < 2_000_000 else { throw UsageFailure.invalidPrices }
    let table = try JSONDecoder().decode(Self.self, from: data)
    guard !table.entries.isEmpty, !table.version.isEmpty, table.version.count < 80,
      Set(table.entries.map { $0.provider.rawValue + ":" + $0.model }).count == table.entries.count,
      table.entries.allSatisfy({ r in
        r.standard.valid && (r.extended?.valid ?? true)
          && (r.extended == nil) == (r.threshold == nil)
          && (r.threshold ?? 1) > 0 && !r.model.isEmpty && r.unit == "USD/MTok"
          && !r.verified.isEmpty
          && !r.effective.isEmpty && r.source.hasPrefix("https://") && !r.conditions.isEmpty
      })
    else { throw UsageFailure.invalidPrices }
    return table
  }

  public static func bundled() throws -> PriceRegistry {
    guard
      let url = Bundle.main.url(forResource: "Prices", withExtension: "json")
        ?? Bundle.module.url(forResource: "Prices", withExtension: "json")
    else { throw UsageFailure.invalidPrices }
    return try decode(Data(contentsOf: url))
  }

  func cost(_ event: UsageEvent) -> Decimal? {
    let c = event.counts
    guard event.reliable,
      let row = entries.first(where: { $0.provider == event.source && $0.model == event.model }),
      let input = c.input, let output = c.output, let read = c.cached,
      let total = c.total
    else { return nil }
    let write: Int
    if let w = c.write { write = w } else { return nil }
    let plain = event.source == .claude ? input : input - read - write
    let context = plain + read + write
    guard plain >= 0, total == context + output else { return nil }
    let rates: Rates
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
