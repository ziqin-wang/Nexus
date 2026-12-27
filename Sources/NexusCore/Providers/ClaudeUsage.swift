import Foundation

/// Claude Code transcripts, also written by the desktop app's local tasks: one JSON line per content
/// block, each repeating the usage of the whole response as far as it was known at that moment.
enum ClaudeCodeUsageProvider {
  static func parse(_ root: Fields) throws -> (String, UsageEvent)? {
    try readings(root).first.map { ($0.key, $0.event) }
  }

  /// The response itself, and one more reading for every other model that was called within it.
  static func readings(_ root: Fields, source: LocalSource = .claude) throws -> [UsageReading] {
    guard root["type"] as? String == "assistant", let message = root["message"] as? Fields,
      let u = message["usage"] as? Fields
    else { return [] }
    let request = (root["requestId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    guard let id = message["id"] as? String ?? request, !id.isEmpty else { throw UsageFailure.malformed }
    if message["model"] as? String == "<synthetic>" { return [] }
    let ref = ModelRef.parse(message["model"])
    let entry = root["entrypoint"] as? String
    let origin = Self.origin(entry, sidechain: root["isSidechain"] as? Bool == true)
    let top = try Part(u)
    var event = UsageEvent(
      origin: origin, source: source, model: ref?.id ?? "unknown", date: try timestamp(root), counts: top.counts,
      shortWrite: top.short, longWrite: top.long, rawOrigin: origin == .unknown ? launchLabel(entry) : nil,
      rawModel: ref.flatMap { $0.raw == $0.id ? nil : $0.raw }, seller: seller(id) ?? ref?.seller,
      searches: try (u["server_tool_use"] as? Fields).flatMap { try count($0, "web_search_requests") }.flatMap { $0 > 0 ? $0 : nil })
    if u["speed"] as? String == "fast" { event.modes.insert(.fast) }
    switch u["service_tier"] as? String {
    case nil, "", "standard"?: break
    case "batch"?: event.modes.insert(.batch)
    default: event.modes.insert(.other)
    }
    switch u["inference_geo"] as? String {
    case nil, "", "global"?, "not_available"?: break
    case "us"?: event.modes.insert(.usOnly)
    default: event.modes.insert(.other)
    }
    if message["stop_reason"] as? String == "refusal", top.counts.output == 0,
      !billed((message["stop_details"] as? Fields)?["category"])
    {
      event.modes.insert(.free)
    }
    // An endpoint that numbers its responses from one does so in every conversation.
    let weak = id.count < 16
    let step = (request ?? (weak ? root["sessionId"] as? String : nil)).map(tag), key = "anthropic:" + id
    var result = [UsageReading(key: key, step: step, isWeak: weak, event: event)]

    // A response can be several calls: the model itself between tool runs, an advisor, a compaction, or
    // an attempt that was declined and taken over by a fallback. The top level leaves some of them out.
    let calls = (u["iterations"] as? [Fields] ?? []).compactMap { o in (try? Part(o)).map { (ModelRef.parse(o["model"]), $0) } }
    guard !calls.isEmpty else { return result }
    let own = calls.filter { $0.0 == nil || $0.0?.id == event.model }.map(\.1)
    if let sum = Part.sum(own), sum.covers(top) {
      result[0].event.counts = sum.counts
      result[0].event.shortWrite = sum.short
      result[0].event.longWrite = sum.long
      if own.count > 1 { result[0].event.context = own.map(\.prompt).max() }
    }
    let declined = (message["content"] as? [Fields])?.first { $0["type"] as? String == "fallback" }
    for (ref, parts) in Dictionary(grouping: calls.filter { $0.0 != nil && $0.0?.id != event.model }, by: { $0.0! }) {
      guard let sum = Part.sum(parts.map(\.1)), !sum.counts.isEmpty || sum.prompt > 0 else { continue }
      var other = event
      other.model = ref.id
      other.rawModel = ref.raw == ref.id ? nil : ref.raw
      other.counts = sum.counts
      (other.shortWrite, other.longWrite) = (sum.short, sum.long)
      other.context = parts.count > 1 ? parts.map(\.1.prompt).max() : nil
      other.searches = nil
      other.modes.remove(.free)
      if sum.counts.output == 0, let declined, !billed((declined["trigger"] as? Fields)?["category"]) { other.modes.insert(.free) }
      result.append(UsageReading(key: key + "|" + ref.id, step: step, isWeak: weak, event: other))
    }
    return result
  }

  /// The token counts of one call. Endpoints without prompt caching leave the cache fields out.
  private struct Part {
    var counts: Counts
    var short: Int?, long: Int?

    init(_ u: Fields) throws {
      counts = try Counts(u, claude: true)
      counts.cached = counts.cached ?? 0
      counts.write = counts.write ?? 0
      if counts.total == nil, let input = counts.input, let output = counts.output {
        counts.total = input + output + counts.cached! + counts.write!
      }
      let cache = u["cache_creation"] as? Fields ?? [:]
      short = try count(cache, "ephemeral_5m_input_tokens")
      long = try count(cache, "ephemeral_1h_input_tokens")
    }

    var prompt: Int { (counts.input ?? 0) + (counts.cached ?? 0) + (counts.write ?? 0) }

    func covers(_ other: Part) -> Bool { prompt >= other.prompt && (counts.output ?? 0) >= (other.counts.output ?? 0) }

    static func sum(_ parts: [Part]) -> Part? {
      guard var all = parts.first else { return nil }
      func add(_ a: Int?, _ b: Int?) -> Int? { a.flatMap { a in b.map { a + $0 } } }
      for p in parts.dropFirst() {
        for key in [\Counts.input, \.output, \.cached, \.write, \.total] { all.counts[keyPath: key] = add(all.counts[keyPath: key], p.counts[keyPath: key]) }
        (all.short, all.long) = (add(all.short, p.short), add(all.long, p.long))
      }
      return all
    }
  }

  /// Bedrock and Vertex AI mark the response ids they hand out.
  private static func seller(_ id: String) -> Vendor? {
    id.hasPrefix("msg_bdrk_") ? .bedrock : id.hasPrefix("msg_vrtx_") ? .vertex : nil
  }

  /// A request declined before any output is billed only for these reasons.
  private static func billed(_ category: Any?) -> Bool {
    ["bio", "frontier_llm", "reasoning_extraction"].contains(category as? String)
  }

  /// `claude-*` entrypoints are desktop apps and editor extensions, `sdk-*` are programmatic hosts.
  static func origin(_ entry: String?, sidechain: Bool) -> UsageOrigin {
    if sidechain { return .agent }
    guard let entry else { return .unknown }
    switch entry {
    case "cli": return .cli
    case "claude-desktop": return .desktop
    case "sdk-cli", "sdk", "cli-non-interactive": return .automation
    default:
      if entry.hasPrefix("sdk-") { return .automation }
      if entry.hasPrefix("claude-") { return .desktop }
      return .unknown
    }
  }
}
