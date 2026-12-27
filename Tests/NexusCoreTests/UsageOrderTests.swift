import Foundation
import Testing

@testable import NexusCore

/// Always the same numbers for the same seed.
struct Dice: RandomNumberGenerator {
  var state: UInt64
  init(_ seed: Int) { state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 | 1 }
  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
}

/// Whatever order logs are read in, in whatever pieces, by one process or several: the index must end
/// up with the same rows and the same verdicts as one pass over the finished logs.
@Suite struct UsageOrderTests {
  static let rounds = 40

  /// What really happened, known only to the generator.
  struct Truth: Equatable {
    var requests = 0, tokens = 0
    mutating func add(_ tokens: Int) { (requests, self.tokens) = (requests + 1, self.tokens + tokens) }
  }

  /// A family of Codex threads: forks that copy history, forks that only continue the total, agents,
  /// compaction, full windows, with and without response records. Unless `clean`, also restarted
  /// totals, lost lines and lost logs.
  static func codexLogs(_ dice: inout Dice, clean: Bool = false) -> (files: [String: String], truth: Truth) {
    var threads = [(id: String, log: Rollout, end: Double)](), files = [String: String]()
    var response = 0, truth = Truth()
    func lines(_ r: inout Rollout, from t: Double, _ dice: inout Dice) -> Double {
      var t = t
      let records = Bool.random(using: &dice)
      for _ in 0..<Int.random(in: 1...5, using: &dice) {
        t += Double.random(in: 4...40, using: &dice)
        switch Int.random(in: 0..<20, using: &dice) {
        case 0 where records:
          response += 1
          let input = Int.random(in: 1...4, using: &dice) * 100
          truth.add(input + 30)
          r.record("resp_\(response)", [input, 0, 0, 30, 0], at: t)
          r.event("compacted", #"{"message":""}"#, at: t + 0.5)
        case 1: r.overflow(at: t, continues: clean || Bool.random(using: &dice))
        case 2 where !clean:
          // A line that never reached the disk.
          var lost = r
          lost.use(500, 0, 10, at: t)
          r.inherit(lost)
        case 3: r.limits(#"{"limit_id":"codex","primary":{"used_percent":\#(Int.random(in: 1...90, using: &dice)),"window_minutes":300,"resets_at":\#(Int(Rollout.start.timeIntervalSince1970) + 9000)},"secondary":null}"#, at: t)
        default:
          response += 1
          // Few different sizes, so that equal requests are common.
          let input = Int.random(in: 1...3, using: &dice) * 100, output = Int.random(in: 1...2, using: &dice) * 10
          truth.add(input + output)
          r.use(input, 0, output, at: t, response: records ? "resp_\(response)" : nil)
        }
      }
      return t
    }
    for i in 0..<Int.random(in: 2...6, using: &dice) {
      var r = Rollout()
      let id = "thread-\(i)"
      if i > 0, Int.random(in: 0..<4, using: &dice) > 0, let parent = threads.randomElement(using: &dice) {
        // Started while the parent was still going on, or after its end.
        let start = parent.end + Double.random(in: 3...60, using: &dice)
        switch Int.random(in: 0..<3, using: &dice) {
        case 0:
          r.meta(id, at: start, fork: parent.id)
          r.copy(parent.log, at: start + 0.01)
        case 1:
          r.meta(id, at: start, fork: parent.id)
          r.inherit(parent.log)
        default:
          r.meta(id, at: start, agentOf: parent.id)
          r.inherit(parent.log)
        }
        r.turn(at: start + 2.5)
        threads.append((id, r, lines(&r, from: start + 3, &dice)))
        threads[threads.count - 1].log = r
      } else {
        let start = Double(i) * 7
        r.meta(id, at: start)
        r.turn(at: start + 1)
        let end = lines(&r, from: start + 1, &dice)
        threads.append((id, r, end))
      }
    }
    // Sometimes a log is gone, and its descendants are all there is.
    for t in threads where clean || threads.count < 3 || Int.random(in: 0..<6, using: &dice) > 0 { files["\(t.id).jsonl"] = t.log.text }
    return (files, truth)
  }

  /// Streamed responses, conversations continued in a new file, agents, ids that are not unique.
  static func claudeLogs(_ dice: inout Dice) -> (files: [String: String], truth: Truth) {
    var files = [String: String](), history = [String](), truth = Truth()
    for i in 0..<Int.random(in: 1...4, using: &dice) {
      var lines = Bool.random(using: &dice) ? history : []
      for j in 0..<Int.random(in: 1...6, using: &dice) {
        let weak = Int.random(in: 0..<5, using: &dice) == 0
        let id = weak ? "msg_\(j)" : "msg_01\(i)\(j)AAAAAAAAAAAAAAAAAAAA", request = "req_\(i)_\(j)"
        let input = Int.random(in: 1...9, using: &dice) * 100, t = Double(i * 1000 + j * 10)
        // The size of the prompt is a guess until the last line, which may only repeat the output.
        var output = 1, guess = input + 7
        let count = Int.random(in: 1...4, using: &dice)
        for k in 0..<count {
          if k == count - 1 { (guess, output) = (input, output + 1) }
          lines.append(claudeLine(id, input: guess, output: output, read: 50, write: (20, 10), at: t + Double(k), request: request))
          if k < count - 1 { output += Int.random(in: 0...40, using: &dice) }
        }
        truth.add(input + 80 + output)
        if weak {
          lines.append(claudeLine(id, input: 11, output: 900, at: t + 5, request: request + "_other"))
          truth.add(911)
        }
      }
      history = lines
      files["session-\(i).jsonl"] = lines.joined(separator: "\n") + "\n"
    }
    return (files, truth)
  }

  /// All that is known about each request, except how it was captured and internal numbers.
  func rows(_ folder: URL) throws -> [String] {
    let db = try SQLiteConnection(path: folder.appendingPathComponent("usage.sqlite").path)
    let s = try db.prepare(
      """
      SELECT r.id, m.source, m.id, r.date, r.input, r.output, r.cached, r.write, r.reasoning, r.total, r.short, r.long, r.context, r.modes,
        r.origin, r.label, r.sure, r.verdict, r.step, r.state, r.base, r.role, t.id
      FROM requests r JOIN models m ON m.n = r.model LEFT JOIN threads t ON t.n = r.thread ORDER BY r.id
      """)
    var out = [String]()
    while try s.step() { out.append((0..<23).map { s.text($0) ?? "-" }.joined(separator: " ")) }
    return out
  }

  /// One folder per tool below `root`.
  func roots(_ root: URL) throws -> [LocalSource: URL] {
    let all = [LocalSource.codex: root.appendingPathComponent("codex"), .claude: root.appendingPathComponent("claude")]
    for url in all.values { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    return all
  }
  func reference(_ logs: [String: String]) async throws -> [String] {
    let root = makeTempDirectory(), folder = makeTempDirectory(), tools = try roots(root)
    for (name, text) in logs { try Data(text.utf8).write(to: root.appendingPathComponent(name)) }
    _ = try await UsageIndex(directory: folder, roots: tools).scan()
    return try rows(folder)
  }

  /// Each tool alone, and both in one index.
  @Test(arguments: [[LocalSource.codex], [.claude], [.codex, .claude]]) func everyWayOfReadingGivesTheSameRows(_ used: [LocalSource]) async throws {
    for seed in 1...Self.rounds {
      var dice = Dice(seed), logs = [String: String]()
      for (name, text) in used.contains(.codex) ? Self.codexLogs(&dice).files : [:] { logs["codex/" + name] = text }
      for (name, text) in used.contains(.claude) ? Self.claudeLogs(&dice).files : [:] { logs["claude/" + name] = text }
      let expected = try await reference(logs)
      let root = makeTempDirectory().resolvingSymlinksInPath(), folder = makeTempDirectory(), tools = try roots(root)
      var index = UsageIndex(directory: folder, roots: tools)
      // Every log grows in pieces that end anywhere, also within a line.
      var rest = logs.mapValues { Data($0.utf8) }, names = Dictionary(uniqueKeysWithValues: logs.keys.map { ($0, $0) })
      while let name = rest.keys.sorted().randomElement(using: &dice) {
        let url = root.appendingPathComponent(names[name]!), data = rest[name]!
        let piece = Bool.random(using: &dice) ? data.count : Int.random(in: 1...data.count, using: &dice)
        if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: data.prefix(piece))
        try h.close()
        rest[name] = piece == data.count ? nil : data.dropFirst(piece)
        switch Int.random(in: 0..<8, using: &dice) {
        case 0: break  // not noticed yet
        case 1: _ = try await index.scan()
        case 2:
          index = UsageIndex(directory: folder, roots: tools)  // the app was restarted
          _ = try await index.update([url])
        case 3:
          let moved = name.replacingOccurrences(of: "/", with: "/moved-")
          if names[name] == name { try FileManager.default.moveItem(at: url, to: root.appendingPathComponent(moved)) }
          names[name] = moved
          _ = try await index.update([root.appendingPathComponent(moved)])
        case 4:
          _ = try await index.update([url])
          _ = try await index.update([url])
        case 5: _ = try await index.scan(rebuild: true)
        default: _ = try await index.update([url])
        }
      }
      let last = try await index.scan()
      let difference = Set(try rows(folder)).symmetricDifference(expected).sorted()
      #expect(difference.isEmpty, "seed \(seed): \(difference.joined(separator: "\n"))")
      // What is shown was added up piece by piece and must equal the sum of everything.
      let whole = try await UsageIndex(directory: folder, roots: tools).load()
      #expect(Tally(last) == Tally(whole) && last.coverage.mapValues(\.total) == whole.coverage.mapValues(\.total), "seed \(seed)")
      #expect(last.coverage.mapValues(\.repeats) == whole.coverage.mapValues(\.repeats) && last.buckets.count == whole.buckets.count, "seed \(seed)")
    }
  }

  /// A Codex row that gave way to a better one leaves its number to the next row, here one of Claude Code.
  @Test func rowsOfOneToolDoNotJudgeAnother() async throws {
    let root = makeTempDirectory(), tools = try roots(root)
    var r = Rollout()
    r.meta("a", at: 0)
    r.turn(at: 1)
    r.use(100, 0, 10, at: 10, response: "resp_1")
    let codex = root.appendingPathComponent("codex/a.jsonl"), claude = root.appendingPathComponent("claude/a.jsonl")
    try Data(r.text.utf8).write(to: codex)
    let index = UsageIndex(directory: makeTempDirectory(), roots: tools)
    #expect(Tally(try await index.scan()).requests == 1)
    try Data((claudeLine("msg_01AAAAAAAAAAAAAAAAAAAAAA", request: "req_1") + "\n").utf8).write(to: claude)
    // Read after the Codex log, in the same batch.
    try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-900)], ofItemAtPath: claude.path)
    let s = try await index.scan(rebuild: true)
    #expect(Tally(s).requests == 2 && s.coverage[.claude]?.repeats == 0, "\(Tally(s))")
  }

  /// Where nothing is missing, exactly what happened is counted, and nothing is in doubt.
  @Test(arguments: [LocalSource.codex, .claude]) func whatHappenedIsWhatIsCounted(_ source: LocalSource) async throws {
    for seed in 1...Self.rounds {
      var dice = Dice(seed)
      let (logs, truth) = source == .codex ? Self.codexLogs(&dice, clean: true) : Self.claudeLogs(&dice)
      let root = makeTempDirectory()
      for (name, text) in logs { try Data(text.utf8).write(to: root.appendingPathComponent(name)) }
      let t = Tally(try await UsageIndex(directory: makeTempDirectory(), roots: [source: root]).scan())
      #expect(Truth(requests: t.requests, tokens: t.tokens) == truth && t.doubtful == 0, "seed \(seed): \(t)")
    }
  }
}
