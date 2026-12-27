import CryptoKit
import Foundation

enum UsageFailure: Error { case malformed, source, invalidPrices }

func digest(_ value: Data) -> String {
  Data(SHA256.hash(data: value)).base64EncodedString()
}
/// A shorter digest for ids that only have to be compared: threads, responses, requests.
func tag(_ id: String) -> String { String(digest(Data(id.utf8)).prefix(22)) }

typealias Fields = [String: Any]
func count(_ o: Fields, _ key: String) throws -> Int? {
  guard let raw = o[key], !(raw is NSNull) else { return nil }
  guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
    let value = raw as? Int, (0...1_000_000_000_000).contains(value)
  else { throw UsageFailure.malformed }
  return value
}

struct Counts: Codable, Sendable, Equatable {
  var input, output, cached, write, reasoning, total: Int?
  init(_ o: Fields, claude: Bool = false) throws {
    input = try count(o, "input_tokens")
    output = try count(o, "output_tokens")
    cached = try count(o, claude ? "cache_read_input_tokens" : "cached_input_tokens")
    write = try count(o, claude ? "cache_creation_input_tokens" : "cache_write_input_tokens")
    reasoning = try count(o, "reasoning_output_tokens")
    total = try count(o, "total_tokens")
    if total == nil, let input, let output {
      if !claude {
        total = input + output
      } else if let cached, let write {
        total = input + output + cached + write
      }
    }
    guard total != nil || input != nil || output != nil else { throw UsageFailure.malformed }
  }

  /// 1.2.0 built Codex event keys from `"\(counts)"`. This spells out exactly that text so stored keys
  /// keep matching even if `Counts` gains fields or a description. Never change it.
  var legacyKey: String {
    func f(_ v: Int?) -> String { v.map { "Optional(\($0))" } ?? "nil" }
    return
      "Counts(input: \(f(input)), output: \(f(output)), cached: \(f(cached)), write: \(f(write)), reasoning: \(f(reasoning)), total: \(f(total)))"
  }

  /// One running total of a Codex thread as text, used to recognize the same point in another file.
  var state: String {
    [input, cached, write, output, reasoning, total].map { $0.map(String.init) ?? "-" }.joined(separator: ",")
  }
  init?(state: String) {
    let parts = state.split(separator: ",", omittingEmptySubsequences: false)
    guard parts.count == 6, parts.allSatisfy({ $0 == "-" || Int($0) != nil }) else { return nil }
    let v = parts.map { Int($0) }
    self.init(input: v[0], output: v[3], cached: v[1], write: v[2], reasoning: v[4], total: v[5])
  }

  private static let parts: [KeyPath<Counts, Int?> & Sendable] = [\.input, \.output, \.total, \.cached, \.write, \.reasoning]

  /// Missing optional breakdowns are not evidence of disagreement.
  func conflicts(with other: Counts) -> Bool {
    Self.parts.contains { key in
      guard let a = self[keyPath: key], let b = other[keyPath: key] else { return false }
      return a != b
    }
  }

  func delta(_ prior: Counts) throws -> Counts {
    func diff(_ a: Int?, _ b: Int?) throws -> Int? {
      guard let a, let b else { return nil }
      guard a >= b else { throw UsageFailure.malformed }
      return a - b
    }
    var d = self
    d.input = try diff(input, prior.input)
    d.output = try diff(output, prior.output)
    d.cached = try diff(cached, prior.cached)
    d.write = try diff(write, prior.write)
    d.reasoning = try diff(reasoning, prior.reasoning)
    d.total = try diff(total, prior.total)
    return d
  }

  /// Neither read nor written by a model: a request without input and output is none.
  var isEmpty: Bool { input == 0 && output == 0 }
}

/// A tool whose local logs state token counts.
public enum LocalSource: String, Codable, CaseIterable, Sendable {
  case claude = "Claude Code"
  case codex = "Codex"
  case cowork = "Claude Desktop"
  case gemini = "Gemini CLI"
  case antigravity = "Antigravity"

  /// Shown even before they have any data; the others appear once they do.
  public static let standard: [LocalSource] = [.claude, .codex]

  /// Codex and Gemini count cached input as part of the input; the others report it beside it.
  var inputIncludesCache: Bool { self == .codex || self == .gemini }

  /// Who sells the model when nothing in the log says otherwise.
  func vendor(of model: String) -> Vendor {
    switch self {
    case .codex: .openai
    case .gemini: .google
    case .claude, .cowork, .antigravity: Vendor.maker(of: model) ?? .other
    }
  }
}

public enum UsageOrigin: String, Codable, Sendable, CaseIterable {
  case cli = "CLI"
  case desktop = "Desktop"
  case automation = "SDK / Exec"
  case agent = "Agent"
  case unknown = "?"
}

/// What made a request cost something other than the standard price.
struct UsageModes: OptionSet, Hashable, Sendable {
  let rawValue: Int
  static let fast = UsageModes(rawValue: 1), batch = UsageModes(rawValue: 2)
  /// Processed in the United States only, which some vendors charge extra for.
  static let usOnly = UsageModes(rawValue: 4)
  /// A service level this version does not know.
  static let other = UsageModes(rawValue: 8)
  /// Declined before any output, for a reason that is not billed.
  static let free = UsageModes(rawValue: 16)
  static let ultrafast = UsageModes(rawValue: 32)

  /// The names price tables use for them.
  static let priced: [(UsageModes, String)] = [(.fast, "fast"), (.ultrafast, "ultrafast"), (.batch, "batch"), (.usOnly, "us")]
}

struct UsageEvent: Sendable {
  var origin: UsageOrigin?
  var realtime: Bool?
  var source: LocalSource
  /// The model as price lists call it (see `ModelRef.id`).
  var model: String
  var date: Date
  var counts: Counts
  var shortWrite: Int?
  var longWrite: Int?
  var uncertain = false
  /// Launch label as written by the tool, kept only when it maps to `.unknown` (sanitized, ≤ 40 chars).
  var rawOrigin: String?
  /// The model as logged, when that is spelled differently.
  var rawModel: String?
  /// Set only when the log shows that someone other than the usual vendor served the request.
  var seller: Vendor?
  /// The longest single prompt, when the counts add up several calls of one response.
  var context: Int?
  /// Web searches run by the provider, charged per search.
  var searches: Int?
  var modes: UsageModes = []

  var vendor: Vendor { seller ?? source.vendor(of: model) }

  var reliable: Bool {
    guard !uncertain, model != "unknown", let input = counts.input, let output = counts.output,
      let total = counts.total, (counts.reasoning ?? 0) <= output
    else { return false }
    let cache = (counts.cached ?? 0) + (counts.write ?? 0)
    if source.inputIncludesCache { return cache <= input && total == input + output }
    guard counts.cached != nil, counts.write != nil else { return false }
    return total == input + output + cache
  }

  /// Input that is neither a cache read nor a cache write. Some tools report it directly; where the
  /// input includes both, they are subtracted. Nil when the parts needed are missing or inconsistent.
  var freshInput: Int? {
    guard let input = counts.input else { return nil }
    if !source.inputIncludesCache { return input }
    guard let cached = counts.cached, input >= cached + (counts.write ?? 0) else { return nil }
    return input - cached - (counts.write ?? 0)
  }
}

/// What one log line adds: the usage, what identifies it, and for Codex how it relates to other threads.
struct UsageReading: Sendable {
  /// Identity of the request, stored only as a digest.
  var key: String
  /// The provider's own request or response id (a tag). Two different ones are never the same request.
  var step: String?
  /// The key may also belong to another request; only the step tells them apart.
  var isWeak = false
  var event: UsageEvent
  var lineage: CodexLineage?
}

/// Where reading of one log stopped, and what has to be remembered for the next line.
struct Cursor: Codable, Sendable {
  var offset: UInt64 = 0
  var signature = ""
  var errors = 0
  var origin: UsageOrigin?
  var rawOrigin: String?
  // Codex and Gemini name the model on a line of its own.
  var model = "unknown"
  var rawModel: String?
  var seller: Vendor?
  var modes = 0
  // Codex running totals and threads.
  var previous: Counts?
  var thread: CodexThread?
  /// Relations read from history copied into this file.
  var ancestors: [CodexThread] = []
  /// Response records whose usage event has not come yet, newest last.
  var open: [CodexRecord] = []
  /// Usage events that no record has matched, newest last.
  var loose: [CodexRecord] = []

  mutating func use(_ value: Any?) {
    let ref = ModelRef.parse(value)
    model = ref?.id ?? "unknown"
    rawModel = ref.flatMap { $0.raw == $0.id ? nil : $0.raw }
  }
}

/// A tool-written label such as an entrypoint, safe to keep: short identifier characters only.
func launchLabel(_ raw: Any?) -> String? {
  guard let label = raw as? String else { return nil }
  return label.count <= 40 && label.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
    ? label : "other"
}

func timestamp(_ root: Fields, _ key: String = "timestamp") throws -> Date {
  guard let s = root[key] as? String,
    let date = (try? Date(s, strategy: .iso8601.time(includingFractionalSeconds: true)))
      ?? (try? Date(s, strategy: .iso8601))
  else { throw UsageFailure.malformed }
  return date
}
