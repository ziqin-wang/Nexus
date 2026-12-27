import Foundation

/// The public price lists as downloaded, reduced to the vendors the app reads logs of.
///
/// A price for a new model is used at once. A price that differs from a known one has to earn it: both
/// lists state it, or the only list that knows the model has stated it for a week and the step is one a
/// price can take. Until then it is held back and the known price stays.
public struct OnlinePrices: Codable, Sendable {
  public var fetched: Date
  public var provider: String
  var entries: [PriceRegistry.Entry]
  /// Models on whose price both lists agree. Nil in files from before 1.6.0, which knew one list.
  var trusted: Set<String>?
  /// Prices nobody relies on yet, dated to the day they were first seen.
  var held: [PriceRegistry.Entry]?

  init(fetched: Date, provider: String, entries: [PriceRegistry.Entry]) {
    (self.fetched, self.provider, self.entries) = (fetched, provider, entries)
  }

  /// Days a price has to stand before it is believed without a second opinion.
  static let patience = 7
  /// Price changes remembered per model.
  static let memory = 24

  /// Whether a price may take the place of a known one.
  func believes(_ e: PriceRegistry.Entry, after known: PriceRegistry.Past) -> Bool {
    if trusted?.contains(e.key) == true { return true }
    if e.isImplausible(after: known) { return false }
    guard trusted != nil else { return true }
    guard let seen = e.effective.flatMap(PriceDay.date), let day = PriceDay.date(e.verified) else { return false }
    return day.timeIntervalSince(seen) >= Double(Self.patience) * 86_400
  }

  /// Puts two lists together. Where both know a model they have to agree on its price.
  func merged(with other: OnlinePrices) -> OnlinePrices {
    var rest = Dictionary(other.entries.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a }), agreed = Set<String>()
    var next = self, contradicted = [PriceRegistry.Entry]()
    next.provider = provider + " + " + other.provider
    next.entries = entries.compactMap { e in
      guard let twin = rest.removeValue(forKey: e.key) else { return e }
      guard let both = e.agreeing(with: twin) else {
        contradicted += [e, twin]
        return nil
      }
      agreed.insert(e.key)
      return both
    } + rest.values
    (next.trusted, next.held) = (agreed, contradicted)
    return next
  }

  /// Compares a new download with the last one. A price that changes is dated to the day it was first
  /// seen, and the old one is kept with it.
  func continuing(_ earlier: OnlinePrices?) -> OnlinePrices {
    func index(_ list: [PriceRegistry.Entry]?) -> [String: PriceRegistry.Entry] {
      Dictionary((list ?? []).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
    }
    let known = index(earlier?.entries), waiting = index(earlier?.held)
    var next = self, result = [String: PriceRegistry.Entry](), wait = [PriceRegistry.Entry]()
    next.trusted = trusted ?? []

    /// A price that has been waiting began on the day it was first seen, not on the day it is believed.
    func dated(_ e: PriceRegistry.Entry) -> PriceRegistry.Entry {
      guard let before = waiting[e.key], before.samePrice(as: e) else { return e }
      var e = e
      e.effective = before.effective
      return e
    }
    for e in entries {
      var e = dated(e)
      guard let old = known[e.key] else {
        result[e.key] = e
        continue
      }
      if e.samePrice(as: old) {
        (e.effective, e.past) = (old.effective, old.past)
        if earlier?.trusted?.contains(e.key) == true { next.trusted!.insert(e.key) }
      } else if next.believes(e, after: old.present) {
        var last = old.present
        last.until = e.effective ?? e.verified
        e.past = ((old.past ?? []) + [last]).suffix(Self.memory)
      } else {
        wait.append(e)
        continue
      }
      result[e.key] = e
    }
    for (key, pair) in Dictionary(grouping: held ?? [], by: \.key) {
      // One of the two is news. If neither list says what was known, the first one stands for both.
      wait.append(dated(pair.first { e in known[key].map { !e.samePrice(as: $0) } ?? true } ?? pair[0]))
    }
    // A model that left the lists, or whose new price nobody believes yet, keeps its last one: old
    // usage still needs it.
    for (key, old) in known where result[key] == nil {
      result[key] = old
      if earlier?.trusted?.contains(key) == true { next.trusted!.insert(key) }
    }
    next.entries = result.values.sorted { $0.key < $1.key }
    next.held = wait.isEmpty ? nil : wait.sorted { $0.key < $1.key }
    return next
  }
}

extension PriceRegistry.Entry {
  /// The same price in two lists, completed from both; nil when they contradict each other. Where a list
  /// leaves out the price of cached input, `Rates.completed` has filled in the full one.
  func agreeing(with other: Self) -> Self? {
    let (a, b) = (standard, other.standard)
    guard a.input == b.input, a.output == b.output else { return nil }
    guard a.cached == b.cached || a.cached == a.input || b.cached == b.input else { return nil }
    var both = a.cached == a.input ? other : self
    if both.threshold == nil {
      let more = a.cached == a.input ? self : other
      (both.threshold, both.extended) = (more.threshold, more.extended)
    }
    return both
  }
}

/// Reads the two public price lists the app knows: LiteLLM's model map (USD per token, one flat
/// dictionary) and models.dev (USD per million tokens, grouped by provider). Only first-party text
/// models of the three makers are kept; anything malformed or implausible is skipped.
enum PriceFeed {
  static func parse(_ data: Data, checked: Date) throws -> [PriceRegistry.Entry] {
    guard data.count < 40_000_000, let root = try? JSONSerialization.jsonObject(with: data) as? Fields else {
      throw UsageFailure.invalidPrices
    }
    let day = PriceDay.text(checked)
    let grouped = (root["anthropic"] as? Fields)?["models"] is Fields
    let entries = grouped ? modelsDev(root, day) : liteLLM(root, day)
    // A list without either big maker is not a price list, or its format has changed.
    guard [Vendor.anthropic, .openai].allSatisfy({ v in entries.contains { $0.provider == v } }) else {
      throw UsageFailure.invalidPrices
    }
    return entries.sorted { ($0.provider.rawValue, $0.model) < ($1.provider.rawValue, $1.model) }
  }

  // MARK: LiteLLM

  private static func liteLLM(_ root: Fields, _ day: String) -> [PriceRegistry.Entry] {
    root.compactMap { key, value in
      guard let o = value as? Fields, let vendor = vendor(o["litellm_provider"] as? String) else { return nil }
      let id = vendor == .google && key.hasPrefix("gemini/") ? String(key.dropFirst(7)) : key
      guard !id.contains("/"), !id.hasPrefix("ft:"), ["chat", "responses", nil].contains(o["mode"] as? String) else { return nil }
      func rate(_ key: String) -> Decimal? { decimal(o[key], scale: 1_000_000) }
      func rates(_ suffix: String) -> PriceRegistry.Rates? {
        guard let input = rate("input_cost_per_token" + suffix), let output = rate("output_cost_per_token" + suffix)
        else { return nil }
        return .completed(
          vendor, id, input: input, output: output, cached: rate("cache_read_input_token_cost" + suffix),
          shortWrite: rate("cache_creation_input_token_cost" + suffix),
          longWrite: rate("cache_creation_input_token_cost_above_1hr" + suffix))
      }
      let tier = o.keys.compactMap { key -> Int? in
        guard key.hasPrefix("input_cost_per_token_above_"), key.hasSuffix("k_tokens") else { return nil }
        return Int(key.dropFirst("input_cost_per_token_above_".count).dropLast("k_tokens".count))
      }.min()
      return entry(
        vendor, id, day, "https://github.com/BerriAI/litellm", standard: rates(""),
        tier: tier.flatMap { t in rates("_above_\(t)k_tokens").map { (t * 1000, $0) } })
    }
  }

  // MARK: models.dev

  private static func modelsDev(_ root: Fields, _ day: String) -> [PriceRegistry.Entry] {
    ["anthropic", "openai", "google"].flatMap { name -> [PriceRegistry.Entry] in
      guard let vendor = vendor(name), let models = (root[name] as? Fields)?["models"] as? Fields else { return [] }
      return models.compactMap { id, value in
        guard let cost = (value as? Fields)?["cost"] as? Fields else { return nil }
        func rates(_ o: Fields) -> PriceRegistry.Rates? {
          guard let input = decimal(o["input"]), let output = decimal(o["output"]) else { return nil }
          return .completed(
            vendor, id, input: input, output: output, cached: decimal(o["cache_read"]), shortWrite: decimal(o["cache_write"]))
        }
        var tiers = (cost["tiers"] as? [Fields] ?? []).compactMap { o -> (Int, PriceRegistry.Rates)? in
          guard let size = (o["tier"] as? Fields)?["size"] as? Int, size > 0, let r = rates(o) else { return nil }
          return (size, r)
        }
        if tiers.isEmpty, let over = cost["context_over_200k"] as? Fields, let r = rates(over) { tiers = [(200_000, r)] }
        return entry(vendor, id, day, "https://models.dev", standard: rates(cost), tier: tiers.min { $0.0 < $1.0 })
      }
    }
  }

  // MARK: Shared

  private static func vendor(_ provider: String?) -> Vendor? {
    switch provider {
    case "anthropic": .anthropic
    case "openai": .openai
    case "gemini", "google": .google
    default: nil
    }
  }

  private static func entry(
    _ vendor: Vendor, _ id: String, _ day: String, _ link: String, standard: PriceRegistry.Rates?,
    tier: (Int, PriceRegistry.Rates)?
  ) -> PriceRegistry.Entry? {
    // Free or absurd figures are gaps in the list, not prices.
    guard let standard, standard.input > 0, standard.output > 0, standard.input <= 1_000, standard.output <= 5_000,
      standard.cached <= standard.input, id.count < 80
    else { return nil }
    let long = tier.flatMap { $0.1.input >= standard.input && $0.1.output >= standard.output ? $0 : nil }
    return PriceRegistry.Entry(
      provider: vendor, model: id, displayName: id, source: link, effective: day, verified: day,
      conditions: "Public price list", unit: "USD/MTok", standard: standard, threshold: long?.0, extended: long?.1)
  }

  /// Rounded to six decimals: the lists carry binary fractions such as 4.0000000000000003e-06.
  private static func decimal(_ value: Any?, scale: Double = 1) -> Decimal? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    let v = n.doubleValue * scale
    guard v.isFinite, v >= 0, v < 1_000_000 else { return nil }
    var raw = Decimal(v), rounded = Decimal()
    NSDecimalRound(&rounded, &raw, 6, .plain)
    return rounded
  }
}
