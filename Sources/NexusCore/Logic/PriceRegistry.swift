import Foundation

/// One price table: the file shipped with the app, an update of it, or one the user imported.
/// Fields a version does not know are ignored, so the format can grow.
public struct PriceRegistry: Codable, Sendable {
  /// USD per million tokens.
  struct Rates: Codable, Sendable, Equatable {
    let input, output, cached, shortWrite, longWrite: Decimal
    /// Only where thinking has a price of its own; otherwise it is part of the output.
    var reasoning: Decimal?
    var valid: Bool {
      [input, output, cached, shortWrite, longWrite, reasoning ?? 0].allSatisfy { $0 >= 0 && $0 < 1_000_000 }
    }
    /// In what every price list states. Cache writes are often left out.
    func isSame(as other: Rates) -> Bool { input == other.input && output == other.output && cached == other.cached }
  }

  /// Rates for prompts longer than `over` tokens. They apply to the whole request.
  struct Tier: Codable, Sendable, Equatable {
    let over: Int
    let rates: Rates
  }

  /// What a service level changes: every rate by a factor, or rates of its own.
  struct Mode: Codable, Sendable, Equatable {
    var factor: Decimal?
    var rates: Rates?
    var valid: Bool { (factor.map { $0 > 0 && $0 <= 20 } ?? (rates != nil)) && rates?.valid != false }
  }

  /// A price that applies up to but not including the day `until`. Usually an earlier one; with a day
  /// in the future it is the present price of a model whose next price has been announced.
  struct Past: Codable, Sendable, Equatable {
    var from: String?
    var until: String
    let standard: Rates
    var threshold: Int?
    var extended: Rates?
    /// Service levels of that time, where they differed from today's.
    var modes: [String: Mode]?
    /// Nobody has published when exactly this price ended: what falls into this period is an estimate.
    var assumed: Bool?
    var valid: Bool {
      standard.valid && extended?.valid != false && (extended == nil) == (threshold == nil) && PriceDay.date(until) != nil
        && (modes ?? [:]).values.allSatisfy(\.valid)
    }
  }

  struct Entry: Codable, Sendable, Equatable {
    let provider: Vendor
    let model, displayName, source: String
    /// First day of the present price, if known.
    var effective: String?
    /// Day the price was last compared with its source.
    let verified, conditions: String
    let unit: String
    let standard: Rates
    var threshold: Int?
    var extended: Rates?
    /// Further price steps beyond `threshold`, for models with more than two.
    var tiers: [Tier]?
    /// Other names of the same model.
    var aliases: [String]?
    /// "fast", "ultrafast", "batch", "us"
    var modes: [String: Mode]?
    /// USD per call: "webSearch"
    var calls: [String: Decimal]?
    /// Oldest first.
    var past: [Past]?

    var key: String { provider.rawValue + ":" + model }

    func samePrice(as other: Entry) -> Bool { standard.isSame(as: other.standard) }

    /// The last known price as a period without an end.
    var present: Past {
      Past(from: effective, until: Self.open, standard: standard, threshold: threshold, extended: extended, modes: modes)
    }
    private static let open = "9999-12-31"
    /// Every price the model has had or will have, oldest first.
    var periods: [Past] { (past ?? []).sorted { $0.until < $1.until } + [present] }

    var valid: Bool {
      standard.valid && extended?.valid != false && (extended == nil) == (threshold == nil) && (threshold ?? 1) > 0
        && !model.isEmpty && model.count <= 100 && unit == "USD/MTok" && !provider.rawValue.isEmpty
        && !verified.isEmpty && effective != "" && source.hasPrefix("https://") && !conditions.isEmpty
        && (tiers ?? []).allSatisfy { $0.over > 0 && $0.rates.valid } && (modes ?? [:]).values.allSatisfy(\.valid)
        && (calls ?? [:]).values.allSatisfy { $0 >= 0 && $0 < 1_000 } && (past ?? []).allSatisfy(\.valid)
    }
  }

  public let version: String
  private(set) var entries: [Entry]
  /// Exchange rates published together with the prices, one table per day.
  private(set) var exchange: [ExchangeTable]?
  /// Only in published packages: when it was built, in Unix seconds. Always grows.
  private(set) var serial: Int?

  init(version: String, entries: [Entry], exchange: [ExchangeTable]? = nil, serial: Int? = nil) {
    (self.version, self.entries, self.exchange, self.serial) = (version, entries, exchange, serial)
  }

  /// Keeps what an earlier package knew and this one leaves out: retired models, rates of past days.
  func continuing(_ earlier: PriceRegistry?) -> PriceRegistry {
    guard let earlier else { return self }
    var next = self
    let models = Set(entries.map(\.key)), days = Set((exchange ?? []).map(\.key))
    next.entries += earlier.entries.filter { !models.contains($0.key) }
    let rates = (exchange ?? []) + (earlier.exchange ?? []).filter { !days.contains($0.key) }
    next.exchange = rates.isEmpty ? nil : rates.sorted { $0.key < $1.key }
    return next
  }

  public static func decode(_ data: Data) throws -> PriceRegistry {
    guard data.count < 2_000_000 else { throw UsageFailure.invalidPrices }
    let table = try JSONDecoder().decode(Self.self, from: data)
    guard !table.entries.isEmpty, !table.version.isEmpty, table.version.count < 80,
      Set(table.entries.map(\.key)).count == table.entries.count,
      table.entries.allSatisfy(\.valid), (table.exchange ?? []).allSatisfy(\.valid)
    else { throw UsageFailure.invalidPrices }
    return table
  }

  public static func bundled() throws -> PriceRegistry {
    if let known = shipped.value { return known }
    guard
      let url = Bundle.main.url(forResource: "Prices", withExtension: "json")
        ?? Bundle.module.url(forResource: "Prices", withExtension: "json")
    else { throw UsageFailure.invalidPrices }
    let table = try decode(Data(contentsOf: url))
    shipped.withLock { $0 = table }
    return table
  }
  /// The shipped file never changes while the app runs.
  private static let shipped = LockedValue<PriceRegistry?>(nil)
}

/// Days in price tables are written "yyyy-MM-dd" and begin at midnight UTC.
enum PriceDay {
  static func date(_ day: String) -> Date? {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
    return utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
  }
  static func text(_ date: Date) -> String { date.formatted(.iso8601.year().month().day()) }
  /// The day it is where the user is, written like the days of the tables.
  static func here(_ date: Date, _ calendar: Calendar) -> Date {
    utc.date(from: calendar.dateComponents([.year, .month, .day], from: date)) ?? date
  }
  private static let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
  }()
}

extension NXFormat {
  /// A day as a price list or a bank states it: the same one in every time zone.
  public static func statedDay(_ day: Date) -> String {
    var style = Date.FormatStyle(locale: locale).year().month(.abbreviated).day()
    style.timeZone = TimeZone(identifier: "UTC")!
    return day.formatted(style)
  }
  public static func statedDay(_ text: String) -> String { PriceDay.date(text).map(statedDay) ?? text }
}

extension PriceRegistry.Rates {
  /// Fills in what a list leaves out: cache writes at the provider's usual multiples of the input
  /// price, and cache reads at the full input price, which can only overstate the cost.
  static func completed(
    _ vendor: Vendor, _ model: String, input: Decimal, output: Decimal, cached: Decimal?, shortWrite: Decimal? = nil,
    longWrite: Decimal? = nil
  ) -> Self {
    /// Lists do contain slips; a write price outside any plausible multiple is replaced as well.
    func plausible(_ v: Decimal?) -> Decimal? { v.flatMap { $0 >= input && $0 <= input * 4 ? $0 : nil } }
    let usual: (Decimal, Decimal) =
      switch vendor {
      case .google: (1, 1)  // filling the cache costs nothing extra
      case .anthropic: (Decimal(string: "1.25")!, 2)
      // OpenAI has charged for cache writes since GPT-5.6. Older models, and logs of that time, know none.
      case .openai where ModelName(model).version.lexicographicallyPrecedes([5, 6]): (1, 1)
      default: (Decimal(string: "1.25")!, Decimal(string: "2.5")!)
      }
    return Self(
      input: input, output: output, cached: cached ?? input, shortWrite: plausible(shortWrite) ?? input * usual.0,
      longWrite: plausible(longWrite) ?? input * usual.1)
  }
}
