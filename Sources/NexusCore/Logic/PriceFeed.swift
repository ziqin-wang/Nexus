import Foundation

/// Reads the two public price lists the app knows: LiteLLM's model map (USD per token, one flat
/// dictionary) and models.dev (USD per million tokens, grouped by provider). Only first-party Claude
/// and OpenAI text models are kept; anything malformed or implausible is skipped.
enum PriceFeed {
  static func parse(_ data: Data, checked: Date) throws -> [PriceRegistry.Entry] {
    guard data.count < 40_000_000, let root = try? JSONSerialization.jsonObject(with: data) as? Fields else {
      throw UsageFailure.invalidPrices
    }
    let day = checked.formatted(.iso8601.year().month().day())
    let grouped = (root["anthropic"] as? Fields)?["models"] is Fields
    let entries = grouped ? modelsDev(root, day) : liteLLM(root, day)
    // A list without either tool is not a price list, or its format has changed.
    guard LocalSource.allCases.allSatisfy({ s in entries.contains { $0.provider == s } }) else {
      throw UsageFailure.invalidPrices
    }
    return entries.sorted { ($0.provider.rawValue, $0.model) < ($1.provider.rawValue, $1.model) }
  }

  // MARK: LiteLLM

  private static func liteLLM(_ root: Fields, _ day: String) -> [PriceRegistry.Entry] {
    root.compactMap { id, value in
      guard let o = value as? Fields, let source = source(o["litellm_provider"] as? String), !id.contains("/"),
        !id.hasPrefix("ft:"), ["chat", "responses", nil].contains(o["mode"] as? String)
      else { return nil }
      func rate(_ key: String) -> Decimal? { decimal(o[key], scale: 1_000_000) }
      func rates(_ suffix: String) -> PriceRegistry.Rates? {
        guard let input = rate("input_cost_per_token" + suffix), let output = rate("output_cost_per_token" + suffix)
        else { return nil }
        return .completed(
          source, input: input, output: output, cached: rate("cache_read_input_token_cost" + suffix),
          shortWrite: rate("cache_creation_input_token_cost" + suffix),
          longWrite: rate("cache_creation_input_token_cost_above_1hr" + suffix))
      }
      let tier = o.keys.compactMap { key -> Int? in
        guard key.hasPrefix("input_cost_per_token_above_"), key.hasSuffix("k_tokens") else { return nil }
        return Int(key.dropFirst("input_cost_per_token_above_".count).dropLast("k_tokens".count))
      }.min()
      return entry(
        source, id, day, "https://github.com/BerriAI/litellm", standard: rates(""),
        tier: tier.flatMap { t in rates("_above_\(t)k_tokens").map { (t * 1000, $0) } })
    }
  }

  // MARK: models.dev

  private static func modelsDev(_ root: Fields, _ day: String) -> [PriceRegistry.Entry] {
    ["anthropic", "openai"].flatMap { name -> [PriceRegistry.Entry] in
      guard let source = source(name), let models = (root[name] as? Fields)?["models"] as? Fields else { return [] }
      return models.compactMap { id, value in
        guard let cost = (value as? Fields)?["cost"] as? Fields else { return nil }
        func rates(_ o: Fields) -> PriceRegistry.Rates? {
          guard let input = decimal(o["input"]), let output = decimal(o["output"]) else { return nil }
          return .completed(
            source, input: input, output: output, cached: decimal(o["cache_read"]), shortWrite: decimal(o["cache_write"]))
        }
        var tiers = (cost["tiers"] as? [Fields] ?? []).compactMap { o -> (Int, PriceRegistry.Rates)? in
          guard let size = (o["tier"] as? Fields)?["size"] as? Int, size > 0, let r = rates(o) else { return nil }
          return (size, r)
        }
        if tiers.isEmpty, let over = cost["context_over_200k"] as? Fields, let r = rates(over) { tiers = [(200_000, r)] }
        return entry(source, id, day, "https://models.dev", standard: rates(cost), tier: tiers.min { $0.0 < $1.0 })
      }
    }
  }

  // MARK: Shared

  private static func source(_ provider: String?) -> LocalSource? {
    switch provider {
    case "anthropic": .claude
    case "openai": .codex
    default: nil
    }
  }

  private static func entry(
    _ source: LocalSource, _ id: String, _ day: String, _ link: String, standard: PriceRegistry.Rates?,
    tier: (Int, PriceRegistry.Rates)?
  ) -> PriceRegistry.Entry? {
    // Free or absurd figures are gaps in the list, not prices.
    guard let standard, standard.input > 0, standard.output > 0, standard.input <= 1_000, standard.output <= 5_000,
      standard.cached <= standard.input, id.count < 80
    else { return nil }
    let long = tier.flatMap { $0.1.input >= standard.input && $0.1.output >= standard.output ? $0 : nil }
    return PriceRegistry.Entry(
      provider: source, model: id, displayName: id, source: link, effective: day, verified: day,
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
