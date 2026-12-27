import Foundation

/// Gemini CLI conversations: one JSON line per message, or one document per conversation before 0.39.
enum GeminiUsageProvider {
  static func readings(_ root: Fields, cursor: inout Cursor) throws -> [UsageReading] {
    if let session = root["sessionId"] as? String, !session.isEmpty {
      cursor.thread = CodexThread(id: tag(session))
      cursor.origin = root["kind"] as? String == "subagent" ? .agent : .cli
    }
    // A conversation may be written again as a whole, in a document or after an edit.
    let messages = root["messages"] as? [Fields] ?? (root["$set"] as? Fields)?["messages"] as? [Fields] ?? [root]
    return try messages.compactMap { try reading($0, cursor) }
  }

  private static func reading(_ message: Fields, _ c: Cursor) throws -> UsageReading? {
    guard message["type"] as? String == "gemini", let tokens = message["tokens"] as? Fields else { return nil }
    guard let id = message["id"] as? String, !id.isEmpty else { throw UsageFailure.malformed }
    func value(_ key: String) throws -> Int { try count(tokens, key) ?? 0 }
    let thoughts = try value("thoughts")
    // Tool results are sent as input, thinking is charged as output, and cached input is part of the input.
    let input = try value("input") + value("tool"), output = try value("output") + thoughts
    let counts = Counts(
      input: input, output: output, cached: try value("cached"), write: 0, reasoning: thoughts,
      total: try count(tokens, "total") ?? input + output)
    if counts.isEmpty { return nil }
    let ref = ModelRef.parse(message["model"])
    // Messages carry random ids; a short one is only unique within its conversation.
    let key = "google:" + (id.count >= 16 ? id : (c.thread?.id ?? "") + "|" + id)
    return UsageReading(
      key: key,
      event: UsageEvent(
        origin: c.origin ?? .cli, source: .gemini, model: ref?.id ?? "unknown", date: try timestamp(message), counts: counts,
        rawModel: ref.flatMap { $0.raw == $0.id ? nil : $0.raw }, seller: ref?.seller == .other ? .other : nil))
  }
}

/// Antigravity CLI transcripts: one JSON line per step. Not documented; versions differ in whether they
/// name tokens and the model. What is missing stays missing.
enum AntigravityUsageProvider {
  static func reading(_ root: Fields, conversation: String) throws -> UsageReading? {
    guard root["type"] as? String == "PLANNER_RESPONSE", root["input_tokens"] != nil || root["output_tokens"] != nil else { return nil }
    guard let step = try count(root, "step_index") else { throw UsageFailure.malformed }
    let input = try count(root, "input_tokens"), output = try count(root, "output_tokens")
    let cached = try count(root, "cache_read_tokens") ?? 0
    let counts = Counts(
      input: input, output: output, cached: cached, write: 0, reasoning: nil,
      total: input.flatMap { i in output.map { i + $0 + cached } })
    if counts.isEmpty && cached == 0 { return nil }
    let ref = ModelRef.parse(root["model"])
    return UsageReading(
      key: "antigravity:\(conversation)|\(step)",
      event: UsageEvent(
        origin: .cli, source: .antigravity, model: ref?.id ?? "unknown", date: try timestamp(root, "created_at"), counts: counts,
        rawModel: ref.flatMap { $0.raw == $0.id ? nil : $0.raw }))
  }
}
