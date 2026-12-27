import Foundation

/// One Codex conversation as its log introduces it. Ids are tags, never the ids themselves.
struct CodexThread: Codable, Sendable, Equatable {
  var id: String
  /// The thread this one was forked or spawned from.
  var parent: String?
  var begun: Date?
}

/// Half of a request: Codex writes a record per response and, separately, a usage event.
struct CodexRecord: Codable, Sendable, Equatable {
  var key: String
  var step: String?
  var input, output: Int?
}

/// How a Codex event relates to the running totals of its own and of other threads.
struct CodexLineage: Sendable, Equatable {
  struct Role: OptionSet, Sendable, Hashable {
    let rawValue: Int
    /// The total starts above this request, and nothing earlier in the file explains it.
    static let inherited = Role(rawValue: 1)
    /// Written in the moment a declared fork began: history taken over from its ancestors.
    static let copied = Role(rawValue: 2)
  }
  var thread: String?
  /// The running total after this request, and before it when the file itself does not show it.
  var state: String?
  var base: String?
  var role: Role = []
  /// The row of the response record this event completes.
  var replaces: String?
  /// Usage between two totals that no line describes.
  var gap: Counts?
}

enum CodexUsageProvider {
  /// History copied into a fork carries the moment of the fork; a model needs longer than this to answer.
  static let copyWindow: TimeInterval = 2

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
    try reading(root, cursor: &cursor).map { ($0.key, $0.event, $0.lineage) }
  }

  static func reading(_ root: Fields, cursor: inout Cursor) throws -> UsageReading? {
    guard let p = root["payload"] as? Fields else { return nil }
    switch root["type"] as? String {
    case "session_meta": begin(p, root, &cursor)
    case "turn_context": cursor.use(p["model"])
    case "token_usage_record": return try record(p, root, &cursor)
    case "event_msg":
      switch p["type"] as? String {
      case "token_count": return try usage(p, root, &cursor)
      case "thread_settings_applied":
        guard let settings = p["thread_settings"] as? Fields else { break }
        switch settings["service_tier"] as? String {
        case nil, "", "default"?, "standard"?: cursor.modes = 0
        case "priority"?, "fast"?: cursor.modes = UsageModes.fast.rawValue
        case "ultrafast"?: cursor.modes = UsageModes.ultrafast.rawValue
        default: cursor.modes = UsageModes.other.rawValue
        }
      default: break
      }
    default: break
    }
    return nil
  }

  // MARK: Threads

  private static func begin(_ p: Fields, _ root: Fields, _ c: inout Cursor) {
    let begun = (try? timestamp(root)) ?? (try? timestamp(p))
    if let id = p["id"] as? String, !id.isEmpty {
      let new = CodexThread(id: tag(id), parent: parent(p).map(tag), begun: begun)
      if let own = c.thread, own.id != new.id {
        // A fork may carry the lines of its ancestors, their introductions included. The file still
        // belongs to the thread that introduced itself first.
        if Set([own.parent] + c.ancestors.map(\.parent)).contains(new.id) {
          c.ancestors.append(CodexThread(id: new.id, parent: new.parent, begun: try? timestamp(p)))
          return
        }
        c.previous = nil
        c.use(nil)
        (c.open, c.loose, c.ancestors, c.modes) = ([], [], [], 0)
      }
      if let own = c.thread, own.id == new.id {
        c.thread = CodexThread(id: own.id, parent: own.parent ?? new.parent, begun: own.begun ?? new.begun)
      } else {
        c.thread = new
      }
    }
    c.origin = origin(source: p["source"], originator: p["originator"])
    c.rawOrigin = c.origin == .unknown ? launchLabel(p["originator"] ?? p["source"]) : nil
    let provider = p["model_provider"] as? String ?? ""
    c.seller = provider.isEmpty || provider == "openai" ? nil : .other
  }

  private static func parent(_ p: Fields) -> String? {
    let spawn = ((p["source"] as? Fields)?["subagent"] as? Fields)?["thread_spawn"] as? Fields
    return [
      p["forked_from_id"], p["forked_from"], p["parent_thread_id"], (p["history_base"] as? Fields)?["thread_id"],
      spawn?["parent_thread_id"],
    ].lazy.compactMap { $0 as? String }.first { !$0.isEmpty && $0 != p["id"] as? String }
  }

  /// Whether a line belongs to the history a declared fork starts with.
  static func isCopied(_ date: Date, _ c: Cursor) -> Bool {
    guard let thread = c.thread, thread.parent != nil, let begun = thread.begun else { return false }
    return date <= begun.addingTimeInterval(copyWindow)
  }

  // MARK: Requests

  private static func event(_ counts: Counts, _ model: Any?, _ date: Date, _ c: Cursor) -> UsageEvent {
    var e = UsageEvent(
      origin: c.origin, source: .codex, model: c.model, date: date, counts: counts, rawOrigin: c.rawOrigin,
      rawModel: c.rawModel, seller: c.seller, modes: UsageModes(rawValue: c.modes))
    if model != nil {
      let ref = ModelRef.parse(model)
      e.model = ref?.id ?? "unknown"
      e.rawModel = ref.flatMap { $0.raw == $0.id ? nil : $0.raw }
    }
    // Codex cannot ask for the twelve-hour cache, so what it writes is kept for thirty minutes.
    if let write = counts.write, write > 0 { (e.shortWrite, e.longWrite) = (write, 0) }
    return e
  }

  /// A finished response. Written before its usage event; compaction has no other trace. Filed at once,
  /// and replaced by the event when that follows.
  private static func record(_ p: Fields, _ root: Fields, _ c: inout Cursor) throws -> UsageReading? {
    guard let response = p["response_id"] as? String, !response.isEmpty, let u = p["usage"] as? Fields else { return nil }
    let counts = try Counts(u)
    guard !counts.isEmpty else { return nil }
    if let i = c.loose.lastIndex(where: { $0.input == counts.input && $0.output == counts.output }) {
      c.loose.remove(at: i)
      return nil
    }
    let half = CodexRecord(key: "openai:" + tag(response), step: tag(response), input: counts.input, output: counts.output)
    c.open = c.open.suffix(15) + [half]
    let date = try timestamp(root)
    return UsageReading(
      key: half.key, step: half.step, event: event(counts, p["model"], date, c),
      lineage: CodexLineage(thread: c.thread?.id, role: isCopied(date, c) ? .copied : []))
  }

  private static func usage(_ p: Fields, _ root: Fields, _ c: inout Cursor) throws -> UsageReading? {
    guard let info = p["info"] as? Fields else { return nil }  // a rate limit alone
    let date = try timestamp(root)
    let last = try (info["last_token_usage"] as? Fields).map { try Counts($0) }
    let total = try (info["total_token_usage"] as? Fields).map { try Counts($0) }
    var lineage = CodexLineage(thread: c.thread?.id)
    var sure = true
    let delta: Counts
    if let total {
      let prior = c.previous
      // The same total again: only a rate limit changed.
      if let prior, !total.conflicts(with: prior) { return nil }
      c.previous = total
      // The context window is full: a marker, and the total starts again.
      if total.isEmpty { return nil }
      lineage.state = total.state
      if let last, last.total != nil, !last.conflicts(with: total) {
        delta = last  // the total starts, or starts again, with this request
      } else if let prior, let difference = try? total.delta(prior) {
        delta = settle(difference, last, &lineage, &sure, &c)
      } else if let last {
        delta = last
        let base = try? total.delta(last)
        if base?.isEmpty != true {  // more than the marker of a full window
          lineage.role.insert(.inherited)
          lineage.base = base?.state
        }
      } else {
        // No single request to go by. A fork's first total is mostly its parent's.
        guard prior == nil, c.thread?.parent == nil else { throw UsageFailure.malformed }
        delta = total
        sure = false
        lineage.role.insert(.inherited)
      }
    } else if let last {
      delta = last
    } else {
      throw UsageFailure.malformed
    }
    if delta.isEmpty || delta.total == 0 { return nil }
    if isCopied(date, c) { lineage.role.insert(.copied) }
    var step: String?
    if let i = c.open.lastIndex(where: { $0.input == delta.input && $0.output == delta.output }) {
      let half = c.open.remove(at: i)
      (step, lineage.replaces) = (half.step, half.key)
    } else {
      c.loose = c.loose.suffix(3) + [CodexRecord(key: "", input: delta.input, output: delta.output)]
    }
    var e = event(delta, p["model"], date, c)
    e.uncertain = !sure || lineage.role.contains(.inherited)
    return UsageReading(key: key(date.timeIntervalSince1970, total ?? delta), step: step, event: e, lineage: total == nil ? nil : lineage)
  }

  /// Copied lines that keep their time have the same key as the original. Spelling frozen in 1.2.0.
  static func key(_ date: Double, _ total: Counts) -> String { "openai|" + date.description + "|" + total.legacyKey }

  /// The request between two totals of one file. Both figures normally agree. When the total grew by
  /// more than the last request, a line is missing: the request described counts, the rest is a gap.
  private static func settle(
    _ difference: Counts, _ last: Counts?, _ lineage: inout CodexLineage, _ sure: inout Bool, _ c: inout Cursor
  ) -> Counts {
    guard let last, last.conflicts(with: difference) else { return difference }
    guard var rest = try? difference.delta(last), !last.isEmpty else {
      sure = false
      return difference
    }
    // Responses known from their record are filed already; the newest match is this very request.
    let own = c.open.lastIndex { $0.input == last.input && $0.output == last.output }
    var open = [CodexRecord]()
    for (i, half) in c.open.enumerated() {
      if i != own, let input = half.input, let output = half.output, let a = rest.input, let b = rest.output, a >= input, b >= output {
        (rest.input, rest.output, rest.total) = (a - input, b - output, a - input + b - output)
        (rest.cached, rest.write, rest.reasoning) = (nil, nil, nil)
      } else {
        open.append(half)
      }
    }
    c.open = open
    if !rest.isEmpty { lineage.gap = rest }
    return last
  }

  // MARK: Limits

  /// The limits a usage event carries. They describe the whole account, not this request.
  static func quotas(_ root: Fields, cursor: Cursor) -> [QuotaReading] {
    guard root["type"] as? String == "event_msg", let p = root["payload"] as? Fields, p["type"] as? String == "token_count",
      let limits = p["rate_limits"] as? Fields, let date = try? timestamp(root), !isCopied(date, cursor)
    else { return [] }
    let id = limits["limit_id"] as? String
    let pool = id == nil || id == "codex" ? "" : launchLabel(id) ?? "other"
    let name = (limits["limit_name"] as? String).flatMap { $0.isEmpty || $0.count > 60 ? nil : $0 }
    let plan = launchLabel(limits["plan_type"])
    var result = [QuotaReading]()
    for (slot, key) in ["primary", "secondary"].enumerated() {
      guard let o = limits[key] as? Fields, let used = number(o["used_percent"]), (0...1_000).contains(used) else { continue }
      var resets = number(o["resets_at"]).map { Date(timeIntervalSince1970: $0) }
      if resets == nil, let left = number(o["resets_in_seconds"]) { resets = date.addingTimeInterval(left) }
      // Far outside of any window: a unit that is not understood.
      if let r = resets, abs(r.timeIntervalSince(date)) > 400 * 86_400 { resets = nil }
      let window = number(o["window_minutes"]).flatMap { (1...600_000).contains($0) ? Int($0) : nil }
      result.append(
        QuotaReading(
          source: .codex, pool: pool, name: name, window: window ?? -(slot + 1), value: used, resets: resets, plan: plan, date: date))
    }
    if let credits = limits["credits"] as? Fields, credits["has_credits"] as? Bool == true {
      let balance = number(credits["balance"]) ?? (credits["balance"] as? String).flatMap { Double($0) }
      if let balance, balance.isFinite, balance >= 0, credits["unlimited"] as? Bool != true {
        result.append(
          QuotaReading(source: .codex, pool: "credits", name: nil, window: 0, value: balance, resets: nil, plan: plan, date: date))
      }
    }
    return result
  }

  private static func number(_ value: Any?) -> Double? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
    return n.doubleValue
  }
}
