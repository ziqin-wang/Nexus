import Foundation

/// Who sells a model. The same model can cost something else at another vendor, so a price always
/// belongs to one. Open-ended: a price list may bring vendors this version has never heard of.
public struct Vendor: RawRepresentable, Hashable, Codable, Sendable {
  public let rawValue: String

  /// Price tables written before 1.6.0 named the tool instead of the vendor.
  public init(rawValue: String) {
    switch rawValue {
    case "Claude Code": self.rawValue = "anthropic"
    case "Codex": self.rawValue = "openai"
    default: self.rawValue = rawValue
    }
  }

  public static let anthropic = Vendor(rawValue: "anthropic")
  public static let openai = Vendor(rawValue: "openai")
  public static let google = Vendor(rawValue: "google")
  /// Cloud platforms that resell models of other makers.
  public static let bedrock = Vendor(rawValue: "bedrock"), vertex = Vendor(rawValue: "vertex")
  /// A gateway, a custom provider or a model run locally: no public price list applies.
  public static let other = Vendor(rawValue: "other")

  /// The maker a model name gives away, nil when it does not.
  static func maker(of id: String) -> Vendor? {
    if id.hasPrefix("claude") { return .anthropic }
    if id.hasPrefix("gemini") { return .google }
    // The open models are run by anyone; OpenAI does not sell them.
    if id.hasPrefix("gpt-oss") { return nil }
    if id.hasPrefix("gpt-") || id.hasPrefix("chatgpt-") || id.hasPrefix("codex-") { return .openai }
    if id.first == "o", id.dropFirst().first?.isNumber == true { return .openai }
    return nil
  }
}

/// A model name as a tool logged it, taken apart. Purely by form: nothing here knows which models exist.
struct ModelRef: Hashable, Sendable {
  /// What a price list calls it: lower case, without path, region, release date or context note.
  var id: String
  /// The name as logged, reduced to its last part. Resource names carry account and project numbers
  /// and a local model can be a file path; neither is kept.
  var raw: String
  /// Set only when the name itself shows a reseller or gateway.
  var seller: Vendor?

  private static let memo = LockedValue<[String: ModelRef?]>([:])

  static func parse(_ value: Any?) -> ModelRef? {
    guard let text = value as? String else { return nil }
    if let known = memo.withLock({ $0[text] }) { return known }
    let ref = ModelRef(text)
    memo.withLock {
      if $0.count > 500 { $0.removeAll() }
      $0[text] = .some(ref)
    }
    return ref
  }

  private init?(_ text: String) {
    var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.utf8.count <= 300, !name.hasPrefix("<") else { return nil }
    if name.hasPrefix("arn:") {
      seller = .bedrock
    } else if name.contains("publishers/") {
      seller = name.contains("publishers/google/") ? .google : .vertex
    } else if name.hasPrefix("models/") {
      seller = .google
    } else if name.contains("/") || name.contains("\\") {
      seller = .other
    }
    if let cut = name.lastIndex(where: { $0 == "/" || $0 == "\\" }) { name = String(name[name.index(after: cut)...]) }
    guard name.count <= 100, name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:@+\[\]-]*$"#, options: .regularExpression) != nil,
      name != "unknown"
    else { return nil }
    raw = name
    id = name.lowercased()
    if let note = id.firstIndex(of: "[") { id = String(id[..<note]) }
    // Bedrock: "us.anthropic.claude-opus-5-6-20260805-v1:0"
    if let prefix = id.range(of: #"^([a-z]{2,7}\.)?anthropic\."#, options: .regularExpression) {
      seller = .bedrock
      id.removeSubrange(prefix)
      id = id.replacingOccurrences(of: #"(-v\d+)?(:\d+k?)*$"#, with: "", options: .regularExpression)
    }
    // Vertex AI: "claude-opus-5-6@20260805"
    if let at = id.firstIndex(of: "@") {
      if seller == nil, id.hasPrefix("claude") { seller = .vertex }
      id = String(id[..<at])
    }
    id = ModelName.undated(id)
    if id.isEmpty { return nil }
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
    guard id.last == "]" || id.last?.isNumber == true else { return id }
    return id.replacingOccurrences(of: #"\[[^\]]*\]$"#, with: "", options: .regularExpression)
      .replacingOccurrences(of: #"-(20\d{6}|20\d{2}-\d{2}-\d{2})$"#, with: "", options: .regularExpression)
  }
}
