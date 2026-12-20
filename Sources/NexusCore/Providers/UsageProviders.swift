import CryptoKit
import Foundation

enum UsageFailure: Error { case malformed, source, invalidPrices }

func digest(_ value: Data) -> String {
  Data(SHA256.hash(data: value)).base64EncodedString()
}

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

  /// Digest of one cumulative Codex state, used to recognize the same state in another file.
  var state: String {
    digest(
      Data(
        [input, cached, write, output, reasoning, total].map { $0.map(String.init) ?? "-" }
          .joined(separator: ",").utf8))
  }

  /// Missing optional breakdowns are not evidence of disagreement.
  func conflicts(with other: Counts) -> Bool {
    let fields: [KeyPath<Counts, Int?>] = [
      \.input, \.output, \.total, \.cached, \.write, \.reasoning,
    ]
    return fields.contains { key in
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
}

public enum LocalSource: String, Codable, CaseIterable, Sendable {
  case claude = "Claude Code"
  case codex = "Codex"
  public var folder: String { self == .claude ? ".claude/projects" : ".codex/sessions" }
}

public enum UsageOrigin: String, Codable, Sendable, CaseIterable {
  case cli = "CLI"
  case desktop = "Desktop"
  case automation = "SDK / Exec"
  case agent = "Agent"
  case unknown = "?"
}

struct UsageEvent: Codable, Sendable {
  var origin: UsageOrigin?
  var realtime: Bool?
  var source: LocalSource
  var model: String
  var date: Date
  var counts: Counts
  var shortWrite: Int?
  var longWrite: Int?
  var uncertain = false
  /// Launch label as written by the tool, kept only when it maps to `.unknown` (sanitized, ≤ 40 chars).
  var rawOrigin: String?

  var reliable: Bool {
    guard !uncertain, model != "unknown", let input = counts.input, let output = counts.output,
      let total = counts.total, (counts.reasoning ?? 0) <= output
    else { return false }
    let cache = (counts.cached ?? 0) + (counts.write ?? 0)
    if source == .claude {
      guard counts.cached != nil, counts.write != nil else { return false }
      return total == input + output + cache
    }
    return cache <= input && total == input + output
  }

  /// Input that is neither a cache read nor a cache write. Claude reports it directly; Codex input
  /// includes both, so they are subtracted. Nil when the parts needed are missing or inconsistent.
  var freshInput: Int? {
    guard let input = counts.input else { return nil }
    if source == .claude { return input }
    guard let cached = counts.cached, input >= cached + (counts.write ?? 0) else { return nil }
    return input - cached - (counts.write ?? 0)
  }
}

struct Cursor: Codable, Sendable {
  var origin: UsageOrigin?
  var rawOrigin: String?
  var offset: UInt64 = 0
  var signature = ""
  var model = "unknown"
  var previous: Counts?
  var session = ""
  var fork = false
  var errors = 0
}

private func modelID(_ raw: Any?) -> String {
  guard let id = raw as? String, id.count <= 100,
    id.range(of: "^[A-Za-z0-9._:-]+$", options: .regularExpression) != nil
  else { return "unknown" }
  return id
}
/// A tool-written label such as an entrypoint, safe to keep: short identifier characters only.
private func launchLabel(_ raw: Any?) -> String? {
  guard let label = raw as? String else { return nil }
  return label.count <= 40 && label.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
    ? label : "other"
}
private func timestamp(_ root: Fields) throws -> Date {
  guard let s = root["timestamp"] as? String,
    let date = (try? Date(s, strategy: .iso8601.time(includingFractionalSeconds: true)))
      ?? (try? Date(s, strategy: .iso8601))
  else { throw UsageFailure.malformed }
  return date
}

enum ClaudeCodeUsageProvider {
  static func parse(_ root: Fields) throws -> (String, UsageEvent)? {
    guard root["type"] as? String == "assistant", let message = root["message"] as? Fields,
      let u = message["usage"] as? Fields
    else { return nil }
    guard let id = (message["id"] ?? root["requestId"]) as? String, !id.isEmpty else {
      throw UsageFailure.malformed
    }
    if message["model"] as? String == "<synthetic>" { return nil }
    let cache = u["cache_creation"] as? Fields ?? [:]
    let entry = root["entrypoint"] as? String
    let origin = Self.origin(entry, sidechain: root["isSidechain"] as? Bool == true)
    let event = try UsageEvent(
      origin: origin,
      source: .claude, model: modelID(message["model"]), date: timestamp(root),
      counts: Counts(u, claude: true), shortWrite: count(cache, "ephemeral_5m_input_tokens"),
      longWrite: count(cache, "ephemeral_1h_input_tokens"),
      rawOrigin: origin == .unknown ? launchLabel(entry) : nil)
    return ("anthropic:" + id, event)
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

/// How a Codex event relates to cumulative states seen elsewhere. `inherited` marks the first usage of a
/// file whose totals start above this request (a fork, a resume or a replay of another file's state).
struct CodexLineage: Sendable {
  var state: String
  var base: String?
  var inherited: Bool
}

enum CodexUsageProvider {
  /// The launching client. Codex CLI 0.179 records terminal sessions as source "vscode" with
  /// originator "codex-tui", so a known originator decides; a subagent (source object) wins over both,
  /// and without an originator the source decides. An unknown originator stays unknown.
  static func origin(source: Any?, originator: Any?) -> UsageOrigin {
    if source is Fields { return .agent }
    if let originator = originator as? String {
      let lower = originator.lowercased()
      if originator == "codex-tui" || originator == "codex_cli_rs" { return .cli }
      if originator == "Codex Desktop" || lower.contains("vscode") { return .desktop }
      if lower.contains("exec") { return .automation }
      return .unknown
    }
    switch source as? String {
    case "cli": return .cli
    case "vscode", "desktop": return .desktop
    case "exec", "mcp": return .automation
    default: return .unknown
    }
  }

  static func parse(_ root: Fields, cursor: inout Cursor) throws -> (String, UsageEvent, CodexLineage?)? {
    guard let p = root["payload"] as? Fields else { return nil }
    switch root["type"] as? String {
    case "session_meta":
      cursor.origin = origin(source: p["source"], originator: p["originator"])
      cursor.rawOrigin =
        cursor.origin == .unknown ? launchLabel(p["originator"] ?? p["source"]) : nil
      if let id = p["id"] as? String {
        let newID = digest(Data(id.utf8))
        if !cursor.session.isEmpty && cursor.session != newID {
          cursor.previous = nil
          cursor.model = "unknown"
        }
        cursor.session = newID
      }
      cursor.fork = p["forked_from_id"] is String || p["forked_from"] is String
      return nil
    case "turn_context":
      cursor.model = modelID(p["model"])
      return nil
    case "event_msg": break
    default: return nil
    }
    guard p["type"] as? String == "token_count", let info = p["info"] as? Fields else { return nil }
    let date = try timestamp(root)
    let last = try (info["last_token_usage"] as? Fields).map { try Counts($0) }
    let total = try (info["total_token_usage"] as? Fields).map { try Counts($0) }
    var uncertain = false
    var lineage: CodexLineage?
    let delta: Counts
    if let total {
      let prior = cursor.previous
      cursor.previous = total
      lineage = CodexLineage(state: total.state, base: nil, inherited: false)
      if let prior {
        if prior == total || (total.total != nil && prior.total == total.total) { return nil }
        if let difference = try? total.delta(prior) {
          delta = difference
          uncertain = last?.conflicts(with: delta) == true
        } else if let last {
          delta = last
          uncertain = true
        } else {
          throw UsageFailure.malformed
        }
      } else if let last {
        delta = last
        uncertain = last.conflicts(with: total) || last.total == nil
        // Totals above this request: resolved against other files by UsageIndex.
        lineage?.inherited = uncertain
        lineage?.base = uncertain ? (try? total.delta(last))?.state : nil
      } else {
        guard !cursor.fork else { throw UsageFailure.malformed }
        delta = total
        uncertain = true
        lineage?.inherited = true
      }
    } else if let last {
      delta = last
    } else {
      throw UsageFailure.malformed
    }
    if delta.total == 0 { return nil }
    let model = p["model"] != nil ? modelID(p["model"]) : cursor.model
    // Replayed parent events keep the same timestamp and cumulative counts. Spelling frozen in 1.2.0.
    let key = "openai|" + date.timeIntervalSince1970.description + "|" + (total ?? delta).legacyKey
    return (
      key,
      UsageEvent(
        origin: cursor.origin, source: .codex, model: model, date: date, counts: delta,
        uncertain: uncertain, rawOrigin: cursor.rawOrigin),
      lineage
    )
  }
}
