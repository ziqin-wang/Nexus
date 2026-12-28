import Foundation
import Testing

@testable import NexusCore

/// Writes synthetic Codex rollouts line by line, keeping the running total the way Codex does.
struct Rollout {
  private(set) var lines = [String]()
  /// input, cached, write, output, reasoning
  private(set) var sum = [0, 0, 0, 0, 0]
  /// Without the cache write field, as Codex logged before it existed.
  var logsWrites = true
  /// What a full context window has added to the total alone.
  private var filled = 0

  static let start = Date(timeIntervalSince1970: 1_790_000_000)
  static func stamp(_ seconds: Double) -> String {
    start.addingTimeInterval(seconds).formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
  }
  var text: String { lines.joined(separator: "\n") + "\n" }

  mutating func add(_ line: String) { lines.append(line) }
  mutating func event(_ type: String, _ payload: String, at t: Double) {
    lines.append(#"{"timestamp":"\#(Self.stamp(t))","type":"\#(type)","payload":\#(payload)}"#)
  }
  mutating func meta(_ id: String, at t: Double, fork: String? = nil, agentOf: String? = nil, provider: String = "openai") {
    var fields = [#""id":"\#(id)""#, #""originator":"codex-tui""#, #""model_provider":"\#(provider)""#]
    if let fork { fields.append(#""forked_from_id":"\#(fork)""#) }
    if let agentOf {
      fields.append(#""source":{"subagent":{"thread_spawn":{"parent_thread_id":"\#(agentOf)","depth":1}}}"#)
    } else {
      fields.append(#""source":"cli""#)
    }
    event("session_meta", "{" + fields.joined(separator: ",") + "}", at: t)
  }
  mutating func turn(_ model: String = "gpt-6.2-sol", at t: Double) {
    event("turn_context", #"{"model":"\#(model)","turn_id":"turn-\#(Int(t * 1000))"}"#, at: t)
  }
  private func usage(_ v: [Int], total: Int? = nil) -> String {
    let write = logsWrites ? #""cache_write_input_tokens":\#(v[2]),"# : ""
    return #"{"input_tokens":\#(v[0]),"cached_input_tokens":\#(v[1]),\#(write)"output_tokens":\#(v[3]),"reasoning_output_tokens":\#(v[4]),"total_tokens":\#(total ?? (v[0] + v[3]))}"#
  }
  private mutating func count(_ last: [Int], at t: Double, limits: String = "null") {
    event("event_msg", #"{"type":"token_count","info":{"total_token_usage":\#(usage(sum, total: sum[0] + sum[3] + filled)),"last_token_usage":\#(usage(last)),"model_context_window":258400},"rate_limits":\#(limits)}"#, at: t)
  }
  /// One finished request; with `response` also the record line newer versions write first.
  mutating func use(_ input: Int, _ cached: Int, _ output: Int, write: Int = 0, reasoning: Int = 0, at t: Double, response: String? = nil) {
    let last = [input, cached, write, output, reasoning]
    if let response { record(response, last, at: t) }
    sum = zip(sum, last).map(+)
    count(last, at: t)
  }
  mutating func record(_ response: String, _ v: [Int], at t: Double) {
    event("token_usage_record", #"{"response_id":"\#(response)","usage":\#(usage(v)),"turn_token_usage":\#(usage(v))}"#, at: t)
  }
  /// The last usage again, as sent with a changed rate limit.
  mutating func repeatLast(_ last: [Int], at t: Double, limits: String = "null") { count(last, at: t, limits: limits) }
  /// Only a rate limit, no usage at all.
  mutating func limits(_ limits: String, at t: Double) {
    event("event_msg", #"{"type":"token_count","info":null,"rate_limits":\#(limits)}"#, at: t)
  }
  /// A full context window: every count zero, the total set to the window. Later requests add to that.
  mutating func overflow(at t: Double, continues: Bool = true) {
    (sum, filled) = ([0, 0, 0, 0, 0], continues ? 258_400 : 0)
    let full = usage([0, 0, 0, 0, 0], total: 258_400)
    event("event_msg", #"{"type":"token_count","info":{"total_token_usage":\#(full),"last_token_usage":\#(usage([0, 0, 0, 0, 0], total: 1_200)),"model_context_window":258400},"rate_limits":null}"#, at: t)
  }
  /// Everything another rollout holds, written again at one moment (how older versions fork).
  mutating func copy(_ other: Rollout, at t: Double) {
    for line in other.lines {
      let rest = line.drop { $0 != "," }
      lines.append(#"{"timestamp":"\#(Self.stamp(t))""# + rest)
    }
    inherit(other)
  }
  /// Starts from another thread's running total without copying any line (how newer versions fork).
  mutating func inherit(_ other: Rollout) { (sum, filled) = (other.sum, other.filled) }
}

/// One Claude response line.
func claudeLine(
  _ id: String, model: String = "claude-opus-5-5", input: Int = 10, output: Int = 5, read: Int? = 0, write: (Int, Int)? = (0, 0),
  at t: Double = 0, request: String? = nil, session: String? = nil, extra: String = "", message: String = ""
) -> String {
  var usage = [#""input_tokens":\#(input)"#, #""output_tokens":\#(output)"#]
  if let read { usage.append(#""cache_read_input_tokens":\#(read)"#) }
  if let write {
    usage.append(#""cache_creation_input_tokens":\#(write.0 + write.1)"#)
    usage.append(#""cache_creation":{"ephemeral_5m_input_tokens":\#(write.0),"ephemeral_1h_input_tokens":\#(write.1)}"#)
  }
  let top = [request.map { #""requestId":"\#($0)","# }, session.map { #""sessionId":"\#($0)","# }].compactMap { $0 }.joined()
  return #"{"timestamp":"\#(Rollout.stamp(t))","type":"assistant","entrypoint":"cli",\#(top)"message":{"id":"\#(id)","role":"assistant","model":"\#(model)",\#(message)"content":[{"type":"text","text":"PRIVATE_TEXT"}],"usage":{\#(usage.joined(separator: ","))\#(extra)}}}"#
}

struct Tally: Equatable {
  var requests = 0, tokens = 0, doubtful = 0, priced = 0
  var cost: Decimal = 0
  init(_ s: UsageSnapshot) {
    for b in s.buckets {
      requests += b.requests
      tokens += b.tokens
      doubtful += b.doubtful
      priced += b.priced
      cost += b.cost
    }
  }
}

/// How usage is counted: which lines are one request, which are copies, and what stays in doubt.
@Suite struct UsageAccountingTests {
  /// Reads the files in the given order, one pass each, then everything once more.
  func read(_ source: LocalSource, _ files: [(String, String)], order: [Int]? = nil) async throws -> UsageSnapshot {
    let root = makeTempDirectory().resolvingSymlinksInPath()
    let index = UsageIndex(directory: makeTempDirectory(), roots: [source: root])
    _ = try await index.scan()
    for i in order ?? Array(files.indices) {
      let url = root.appendingPathComponent(files[i].0)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(files[i].1.utf8).write(to: url)
      _ = try await index.update([url])
    }
    return try await index.scan()
  }

  /// The parent's requests, copied into a fork under new timestamps, are not used up a second time.
  @Test func copiedHistoryOfAForkIsNotCountedAgain() async throws {
    var parent = Rollout()
    parent.meta("parent", at: 0)
    parent.turn(at: 1)
    parent.use(1000, 0, 50, at: 10)
    parent.use(1200, 1000, 70, at: 20)
    parent.use(1400, 1200, 30, at: 30)
    var fork = Rollout()
    fork.meta("fork", at: 100, fork: "parent")
    fork.copy(parent, at: 100.02)
    fork.turn(at: 101)
    fork.use(1600, 1400, 90, at: 110)
    for order in [[0, 1], [1, 0]] {
      let s = try await read(.codex, [("a.jsonl", parent.text), ("b.jsonl", fork.text)], order: order)
      let t = Tally(s)
      #expect(t.requests == 4 && t.doubtful == 0 && t.priced == 4, "order \(order): \(t)")
      #expect(t.tokens == 1050 + 1270 + 1430 + 1690, "order \(order)")
    }
  }

  /// Two agents started from one conversation may use exactly the same number of tokens.
  @Test func equalUsageOfTwoAgentsIsTwoRequests() async throws {
    var parent = Rollout()
    parent.meta("parent", at: 0)
    parent.turn(at: 1)
    parent.use(1000, 0, 50, at: 10)
    func agent(_ name: String, _ t: Double) -> Rollout {
      var a = Rollout()
      a.meta(name, at: t, agentOf: "parent")
      a.inherit(parent)
      a.turn(at: t + 1)
      a.use(1100, 1000, 20, at: t + 9)
      return a
    }
    let files = [("p.jsonl", parent.text), ("a.jsonl", agent("agent-a", 20).text), ("b.jsonl", agent("agent-b", 21).text)]
    for order in [[0, 1, 2], [2, 1, 0], [1, 0, 2]] {
      let t = Tally(try await read(.codex, files, order: order))
      #expect(t.requests == 3 && t.doubtful == 0 && t.tokens == 1050 + 1120 * 2, "order \(order): \(t)")
    }
  }

  /// Compaction calls the model too, but only its record line says so.
  @Test func compactionIsCounted() async throws {
    var r = Rollout()
    r.meta("a", at: 0)
    r.turn(at: 1)
    r.use(1000, 0, 50, at: 10, response: "resp_1")
    r.record("resp_compact", [1050, 1000, 0, 400, 0], at: 20)
    r.event("compacted", #"{"message":""}"#, at: 21)
    r.repeatLast([1000, 0, 0, 50, 0], at: 21.1)
    r.use(500, 0, 60, at: 30, response: "resp_2")
    let t = Tally(try await read(.codex, [("a.jsonl", r.text)]))
    #expect(t.requests == 3 && t.doubtful == 0 && t.tokens == 1050 + 1450 + 560, "\(t)")
  }

  /// Codex also writes a line when only the limits of the plan have changed. It is neither a request nor
  /// an error, and nothing of it is kept.
  @Test func aLimitAloneIsNoRequest() async throws {
    let limits = #"{"limit_id":"codex","primary":{"used_percent":12,"window_minutes":300,"resets_at":1790009000},"plan_type":"plus"}"#
    var r = Rollout()
    r.meta("a", at: 0)
    r.turn(at: 1)
    r.limits(limits, at: 2)
    let none = try await read(.codex, [("a.jsonl", r.text)])
    #expect(none.buckets.isEmpty && none.recent.isEmpty && none.errors == 0 && none.coverage[.codex]?.total ?? 0 == 0)
    r.use(1000, 0, 50, at: 10)
    r.limits(limits, at: 11)
    r.repeatLast([1000, 0, 0, 50, 0], at: 12, limits: limits)
    let one = Tally(try await read(.codex, [("a.jsonl", r.text)]))
    #expect(one.requests == 1 && one.tokens == 1050 && one.doubtful == 0)
  }

  /// A full context window is reported like usage without being any.
  @Test func aFullContextWindowIsNotARequest() async throws {
    for continues in [true, false] {
      var r = Rollout()
      r.meta("a", at: 0)
      r.turn(at: 1)
      r.use(1000, 0, 50, at: 10)
      r.overflow(at: 20, continues: continues)
      r.use(700, 0, 40, at: 30)
      let t = Tally(try await read(.codex, [("a.jsonl", r.text)]))
      #expect(t.requests == 2 && t.doubtful == 0 && t.tokens == 1050 + 740, "\(t)")
    }
  }

  /// The running total may start again within one file; the first request after that is a normal one.
  @Test func aCounterThatStartsAgainLosesNothing() async throws {
    var r = Rollout()
    r.meta("a", at: 0)
    r.turn(at: 1)
    r.use(1000, 0, 50, at: 10)
    r.use(1100, 1000, 50, at: 20)
    var again = Rollout()
    again.use(300, 0, 20, at: 30)
    r.add(again.lines[0])
    let t = Tally(try await read(.codex, [("a.jsonl", r.text)]))
    #expect(t.requests == 3 && t.doubtful == 0 && t.tokens == 1050 + 1150 + 320, "\(t)")
  }

  /// One lost line: the request that is described is counted, only the unexplained rest is in doubt.
  @Test func aGapLeavesOnlyTheRestInDoubt() async throws {
    var r = Rollout()
    r.meta("a", at: 0)
    r.turn(at: 1)
    r.use(1000, 0, 50, at: 10)
    r.use(400, 0, 10, at: 15)
    r.use(1100, 1000, 50, at: 20)
    let text = r.lines.enumerated().filter { $0.offset != 3 }.map(\.element).joined(separator: "\n") + "\n"
    let s = try await read(.codex, [("a.jsonl", text)])
    let t = Tally(s)
    #expect(t.requests == 3 && t.doubtful == 1 && t.tokens == 1050 + 1150 && t.priced == 2, "\(t)")
    #expect(s.buckets.map(\.doubtfulTokens).reduce(0, +) == 410)
  }

  /// Cached and written input are parts of the input, and a written part has its own price.
  @Test func codexCacheWritesArePriced() async throws {
    var r = Rollout()
    r.meta("a", at: 0)
    r.turn(at: 1)
    r.use(1_000_000, 600_000, 100_000, write: 300_000, reasoning: 50_000, at: 10)
    let t = Tally(try await read(.codex, [("a.jsonl", r.text)]))
    // 0.1 M new × $2 + 0.6 M cached × $0.1 + 0.3 M written × $2.5 + 0.1 M output × $10, twice the
    // input and one and a half times the output beyond 272,000 input tokens.
    #expect(t.cost == Decimal(string: "3.52")!, "\(t)")
  }

  /// A gateway may guess the prompt size first and correct it in the last line.
  @Test func theFinalLineOfAResponseCounts() async throws {
    let id = "msg_01AAAAAAAAAAAAAAAAAAAAAA"
    let text = [
      claudeLine(id, input: 5000, output: 1, at: 0), claudeLine(id, input: 4000, output: 300, at: 2),
      claudeLine(id, input: 4000, output: 300, at: 2.1),
    ].joined(separator: "\n") + "\n"
    let t = Tally(try await read(.claude, [("a.jsonl", text)]))
    #expect(t.requests == 1 && t.tokens == 4300, "\(t)")
  }

  /// Endpoints without prompt caching leave the cache fields out or null.
  @Test func missingCacheFieldsMeanNoCache() async throws {
    let text = claudeLine("msg_01AAAAAAAAAAAAAAAAAAAAAA", input: 100, output: 10, read: nil, write: nil) + "\n"
    let t = Tally(try await read(.claude, [("a.jsonl", text)]))
    #expect(t.priced == 1 && t.tokens == 110, "\(t)")
  }

  /// Some compatible endpoints number their responses from one in every conversation.
  @Test func weakResponseIdsDoNotMergeRequests() async throws {
    let text = [
      claudeLine("msg_1", input: 100, output: 10, at: 0, request: "req_a"),
      claudeLine("msg_1", input: 100, output: 20, at: 1, request: "req_a"),
      claudeLine("msg_1", input: 900, output: 30, at: 9, request: "req_b"),
    ].joined(separator: "\n") + "\n"
    let t = Tally(try await read(.claude, [("a.jsonl", text)]))
    #expect(t.requests == 2 && t.tokens == 120 + 930, "\(t)")
  }

  /// An advisor is another model called within the response and billed at its own price.
  @Test func modelsCalledWithinAResponseAreCounted() async throws {
    let iterations =
      #","iterations":[{"type":"message","input_tokens":100,"output_tokens":10,"cache_read_input_tokens":0,"cache_creation_input_tokens":0},{"type":"advisor_message","model":"claude-opus-5","input_tokens":2000,"output_tokens":300,"cache_read_input_tokens":0,"cache_creation_input_tokens":0},{"type":"message","input_tokens":400,"output_tokens":20,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}]"#
    let text = claudeLine("msg_01AAAAAAAAAAAAAAAAAAAAAA", model: "claude-sonnet-5-5", input: 500, output: 30, extra: iterations) + "\n"
    let s = try await read(.claude, [("a.jsonl", text)])
    let models = Dictionary(uniqueKeysWithValues: s.buckets.map { ($0.model, $0.tokens) })
    #expect(models == ["claude-sonnet-5-5": 530, "claude-opus-5": 2300])
  }

  /// A missing folder is a tool that is not installed, and a log that is gone does not take its usage along.
  @Test func rebuildingKeepsWhatOnlyTheIndexKnows() async throws {
    let root = makeTempDirectory(), missing = makeTempDirectory().appendingPathComponent("none")
    let index = UsageIndex(directory: makeTempDirectory(), roots: [.claude: root, .codex: missing])
    let a = root.appendingPathComponent("a.jsonl"), b = root.appendingPathComponent("b.jsonl")
    try Data((claudeLine("msg_01AAAAAAAAAAAAAAAAAAAAAA") + "\n").utf8).write(to: a)
    try Data((claudeLine("msg_01BBBBBBBBBBBBBBBBBBBBBB") + "\n").utf8).write(to: b)
    _ = try await index.scan()
    try FileManager.default.removeItem(at: a)
    let t = Tally(try await index.scan(rebuild: true))
    #expect(t.requests == 2 && t.tokens == 30, "\(t)")
  }
}
