import Foundation
import Testing
import os

@testable import NexusCore

private final class OfflineTrap: URLProtocol, @unchecked Sendable {
  static let requests = OSAllocatedUnfairLock(initialState: 0)
  override class func canInit(with request: URLRequest) -> Bool {
    requests.withLock { $0 += 1 }
    return true
  }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
  }
  override func stopLoading() {}
}
@Suite struct UsageTests {
  let line =
    #"{"timestamp":"2026-01-01T12:00:00.000Z","type":"assistant","message":{"model":"claude-opus-5-5","id":"id1","content":"PRIVATE_FIXTURE","usage":{"input_tokens":10,"output_tokens":4,"cache_read_input_tokens":20,"cache_creation_input_tokens":3,"cache_creation":{"ephemeral_5m_input_tokens":1,"ephemeral_1h_input_tokens":2}}}}"#
  let turn = #"{"type":"turn_context","payload":{"model":"gpt-6.2-sol"}}"#
  func event(_ n: Int) -> String {
    """
    {"timestamp":"2026-01-01T11:00:0\(n)Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(n*10),"cached_input_tokens":\(n*6),"cache_write_input_tokens":0,"output_tokens":\(n*5),"reasoning_output_tokens":\(n*2),"total_tokens":\(n*15)},"last_token_usage":{"input_tokens":10,"cached_input_tokens":6,"cache_write_input_tokens":0,"output_tokens":5,"reasoning_output_tokens":2,"total_tokens":15}}}}
    """
  }
  @Test func offlineAppendRotateAndRebuild() async throws {
    _ = URLProtocol.registerClass(OfflineTrap.self)
    defer { URLProtocol.unregisterClass(OfflineTrap.self) }
    let root = makeTempDirectory()
    let files = makeTempDirectory()
    let index = UsageIndex(directory: files, roots: [.claude: root])
    let url = root.appendingPathComponent("a.jsonl")
    let block =
      line + "\n" + line + "\n" + "{bad}\n" + line.replacingOccurrences(of: "id1", with: "id2")
    try Data(block.utf8).write(to: url)
    let first = try await index.scan()
    #expect(first.errors == 1 && first.buckets.first?.tokens == 37)
    #expect(first.buckets.first?.cost == Decimal(145) / 1_000_000)
    let f = try FileHandle(forWritingTo: url)
    try f.seekToEnd()
    try f.write(contentsOf: Data([10]))
    try f.close()
    let appended = try await index.scan()
    #expect(appended.buckets.first?.tokens == 74 && appended.bytesRead < block.utf8.count)
    let second = try await index.scan()
    #expect(second.bytesRead == 0 && second.buckets.first?.requests == 2)
    try FileManager.default.moveItem(at: url, to: root.appendingPathComponent("moved.jsonl"))
    try Data((line.replacingOccurrences(of: "id1", with: "id3") + "\n").utf8).write(to: url)
    #expect(try await index.scan().buckets.first?.requests == 3)
    #expect(try await index.scan(rebuild: true).buckets.first?.requests == 3)
    let database = try Data(contentsOf: files.appendingPathComponent("usage.sqlite"))
    #expect(database.range(of: Data("PRIVATE_FIXTURE".utf8)) == nil)
    #expect(OfflineTrap.requests.withLock { $0 } == 0)
  }
  @Test func cumulativeDuplicatesAndReasoning() async throws {
    let root = makeTempDirectory()
    let index = UsageIndex(directory: makeTempDirectory(), roots: [.codex: root])
    let content = [turn, event(1), event(1), event(2), ""].joined(separator: "\n")
    for name in ["parent", "child"] {
      try Data(content.utf8).write(to: root.appendingPathComponent(name + ".jsonl"))
    }
    let scan = try await index.scan()
    let row = try #require(scan.buckets.first)
    #expect(
      row.requests == 2 && row.input == 20 && row.output == 10 && row.reasoning == 4
        && row.cached == 12 && row.tokens == 30)
    #expect(row.cost == (Decimal(8) * 2 + Decimal(12) / 10 + Decimal(10) * 10) / 1_000_000)
    #expect(scan.version == "2026.12.27-standard")
  }
  @Test func unknownAndTiers() throws {
    let prices = try PriceBook.bundled()
    var e = UsageEvent(
      source: .codex, model: "gpt-6.3-astra", date: .now,
      counts: try Counts([
        "input_tokens": 272001, "output_tokens": 1, "cached_input_tokens": 1,
        "cache_write_input_tokens": 0,
      ]))
    #expect(prices.cost(e) == Decimal(43_520_608) / 10_000_000)
    e.model += "-preview"
    #expect(prices.cost(e) == nil)
    e.model = "gpt-6.2-sol"
    e.counts.cached = nil
    #expect(prices.cost(e) == nil)
    e.source = .claude
    e.model = "claude-opus-5-5"
    e.counts = try Counts(
      [
        "input_tokens": 2, "output_tokens": 1, "cache_read_input_tokens": 1,
        "cache_creation_input_tokens": 2,
      ], claude: true)
    #expect(prices.cost(e) == nil)
  }
  @Test func malformedAndCancellation() async throws {
    let root = makeTempDirectory()
    let index = UsageIndex(directory: makeTempDirectory(), roots: [.codex: root])
    let file = root.appendingPathComponent("a.jsonl")
    try Data((turn + "\n" + event(1) + "\n").utf8).write(to: file)
    _ = try await index.scan()
    try Data((turn + "\n" + event(2) + "\n").utf8).write(to: file)
    let t = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await index.scan(rebuild: true)
    }
    await #expect(throws: CancellationError.self) { _ = try await t.value }
    #expect(try await index.scan().buckets.first?.requests == 2)
    #expect(throws: (any Error).self) { _ = try PriceRegistry.decode(Data("{}".utf8)) }
  }
}

extension UsageTests {
  @MainActor @Test func interactiveStreamsAndCatchup() async throws {
    let files = makeTempDirectory()
    let claude = makeTempDirectory().resolvingSymlinksInPath()
    let codex = makeTempDirectory().resolvingSymlinksInPath()
    let index = UsageIndex(directory: files, roots: [.claude: claude, .codex: codex])
    let store = LocalUsageStore(directory: files, index: index)
    store.authorize(true)
    defer { store.stop() }
    for _ in 0..<40 where store.busy { try await Task.sleep(for: .milliseconds(50)) }
    #expect(store.watching)
    let now = Date().ISO8601Format()
    let assistant = line.replacingOccurrences(of: "2026-01-01T12:00:00.000Z", with: now)
      .replacingOccurrences(of: "\"type\":", with: "\"entrypoint\":\"cli\",\"type\":")
    let path = claude.appendingPathComponent("session.jsonl")
    try Data((assistant + "\n").utf8).write(to: path)
    let meta = #"{"type":"session_meta","payload":{"source":"cli","id":"test-only"}}"#
    let first = event(1).replacingOccurrences(of: "2026-01-01T11:00:01Z", with: now)
    let log = codex.appendingPathComponent("rollout.jsonl")
    try Data([meta, turn, first, ""].joined(separator: "\n").utf8).write(to: log)
    for _ in 0..<100 where store.snapshot.recent.count < 2 {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(store.snapshot.recent.count == 2)
    #expect(store.snapshot.recent.allSatisfy { $0.live && $0.origin == .cli && $0.reliable })
    #expect(store.snapshot.coverage[.codex]?.cli == 1)
    #expect(store.snapshot.coverage[.claude]?.cli == 1)
    let h = try FileHandle(forWritingTo: log)
    try h.seekToEnd()
    let next = event(2).replacingOccurrences(
      of: "2026-01-01T11:00:02Z", with: Date().ISO8601Format())
    try h.write(contentsOf: Data((first + "\n" + next + "\n").utf8))
    try h.close()
    for _ in 0..<100 where store.snapshot.recent.count < 3 {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(store.snapshot.coverage[.codex]?.live == 2)
    store.stop()
    let check = try await index.scan()
    #expect(check.recent.count == 3 && check.buckets.map(\.tokens).reduce(0, +) == 67)
    #expect(!store.watching)
  }
}

extension UsageTests {
  @Test func freshAndHistoricalShareIdentity() async throws {
    let root = makeTempDirectory()
    let files = makeTempDirectory()
    let index = UsageIndex(directory: files, roots: [.claude: root])
    let recent = RecentUsageFiles(roots: [root])
    let url = root.appendingPathComponent("session.jsonl")
    let active = line.replacingOccurrences(
      of: "2026-01-01T12:00:00.000Z", with: Date().ISO8601Format())
    try Data((active + "\n").utf8).write(to: url)
    _ = try await index.scan()
    _ = await recent.changes()
    let h = try FileHandle(forWritingTo: url)
    try h.seekToEnd()
    try h.write(
      contentsOf: Data(
        (active + "\n" + active.replacingOccurrences(of: "id1", with: "id2") + "\n").utf8))
    try h.close()
    let filesChanged = await recent.changes()
    #expect(filesChanged.count == 1)
    let live = try await index.update(filesChanged)
    #expect(live.coverage[.claude]?.live == 1 && live.coverage[.claude]?.total == 2)
    let after = try await UsageIndex(directory: files, roots: [.claude: root]).scan()
    #expect(after.coverage[.claude]?.total == 2 && after.coverage[.claude]?.live == 1)
    #expect(after.bytesRead == 0)
  }
  @Test func inheritedTotalsAndOrigin() throws {
    var cursor = Cursor()
    let meta: Fields = [
      "type": "session_meta", "payload": ["source": "cli", "id": "f", "forked_from_id": "parent"],
    ]
    _ = try CodexUsageProvider.parse(meta, cursor: &cursor)
    let raw = try #require(try JSONSerialization.jsonObject(with: Data(event(2).utf8)) as? Fields)
    let item = try #require(try CodexUsageProvider.parse(raw, cursor: &cursor)?.1)
    #expect(item.counts.total == 15 && item.uncertain && item.origin == .cli)
    #expect(try CodexUsageProvider.parse(raw, cursor: &cursor) == nil)
  }
}

extension UsageTests {
  @Test func originBreakdownAndInconsistentUsage() async throws {
    let dir = makeTempDirectory()
    let index = UsageIndex(directory: makeTempDirectory(), roots: [.codex: dir])
    let meta = #"{"type":"session_meta","payload":{"source":"cli","id":"interactive"}}"#
    let mismatch = event(2).replacingOccurrences(
      of: #""input_tokens":10"#, with: #""input_tokens":9"#
    )
    .replacingOccurrences(of: #""output_tokens":5"#, with: #""output_tokens":6"#)
    let agent = #"{"type":"session_meta","payload":{"source":{"subagent":{}},"id":"other"}}"#
    let content = [meta, turn, event(1), mismatch, agent, turn, event(3), ""].joined(
      separator: "\n")
    try Data(content.utf8).write(to: dir.appendingPathComponent("test.jsonl"))
    let snapshot = try await index.scan()
    let c = try #require(snapshot.coverage[.codex])
    #expect(c.origins[.cli]?.total == 2 && c.origins[.cli]?.complete == 1)
    // The subagent segment starts exactly at the state reached before it, so its one request is
    // certain (1.2.1); only the mismatched delta stays limited.
    #expect(c.origins[.agent]?.total == 1 && c.origins[.agent]?.complete == 1)
    #expect(c.total == 3 && c.complete == 2 && c.live == 0)
    #expect(snapshot.buckets.map(\.priced).reduce(0, +) == 2)  // buckets split by launch origin
    let bad = try UsageEvent(
      source: .codex, model: "gpt-6.2-sol", date: .now,
      counts: Counts([
        "input_tokens": 10, "output_tokens": 3, "reasoning_output_tokens": 5,
        "cached_input_tokens": 1, "cache_write_input_tokens": 0,
      ]))
    #expect(!bad.reliable)
    #expect(try PriceBook.bundled().cost(bad) == nil)
  }
}

// MARK: - Counting accuracy: replays, inherited totals, snapshot choice, frozen keys, launch labels

extension UsageTests {
  /// A Codex token_count with cumulative usage `n` × (10 in, 6 cached, 5 out, 2 reasoning, 15 total).
  func tokenCount(_ second: Int, _ n: Int, last: Bool = true) -> String {
    let stamp = String(format: "2026-01-01T11:01:%02dZ", second)
    let total =
      #""total_token_usage":{"input_tokens":\#(n*10),"cached_input_tokens":\#(n*6),"cache_write_input_tokens":0,"output_tokens":\#(n*5),"reasoning_output_tokens":\#(n*2),"total_tokens":\#(n*15)}"#
    let per =
      #","last_token_usage":{"input_tokens":10,"cached_input_tokens":6,"cache_write_input_tokens":0,"output_tokens":5,"reasoning_output_tokens":2,"total_tokens":15}"#
    return
      #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{\#(total)\#(last ? per : "")}}}"#
  }
  func meta(_ id: String, fork: String? = nil) -> String {
    let parent = fork.map { #","forked_from_id":"\#($0)""# } ?? ""
    return #"{"type":"session_meta","payload":{"source":"cli","id":"\#(id)"\#(parent)}}"#
  }
  func session(_ lines: String...) -> String { (lines + [""]).joined(separator: "\n") }

  /// A resumed rollout starts by replaying the previous file's last state under a new timestamp.
  @Test func resumedReplayIsCountedOnce() async throws {
    let parent = session(meta("a"), turn, tokenCount(1, 1), tokenCount(2, 2), tokenCount(3, 3))
    let resumed = session(meta("b"), turn, tokenCount(30, 3), tokenCount(31, 4))
    for parentFirst in [true, false] {
      let root = makeTempDirectory().resolvingSymlinksInPath()
      let index = UsageIndex(directory: makeTempDirectory(), roots: [.codex: root])
      let files = [("a.jsonl", parent), ("b.jsonl", resumed)]
      var first = true
      for (name, body) in parentFirst ? files : files.reversed() {
        let url = root.appendingPathComponent(name)
        try Data(body.utf8).write(to: url)
        _ = first ? try await index.scan() : try await index.update([url])
        first = false
      }
      for snapshot in [try await index.update([]), try await index.scan()] {
        let row = try #require(snapshot.buckets.first)
        #expect(row.requests == 4 && row.tokens == 60 && row.doubtful == 0 && row.priced == 4)
        #expect(snapshot.coverage[.codex]?.total == 4 && snapshot.coverage[.codex]?.complete == 4)
      }
    }
  }

  /// A fork whose starting state (cumulative minus this request) is a known parent state is a real request.
  @Test func forkWithKnownBaselineIsCertain() async throws {
    let parent = session(meta("a"), turn, tokenCount(1, 1), tokenCount(2, 2))
    let fork = session(meta("f", fork: "a"), turn, tokenCount(40, 3))
    for parentFirst in [true, false] {
      let root = makeTempDirectory().resolvingSymlinksInPath()
      let index = UsageIndex(directory: makeTempDirectory(), roots: [.codex: root])
      let files = [("a.jsonl", parent), ("f.jsonl", fork)]
      for (name, body) in parentFirst ? files : files.reversed() {
        try Data(body.utf8).write(to: root.appendingPathComponent(name))
        _ = try await index.scan()
      }
      let row = try #require(try await index.scan().buckets.first)
      #expect(row.requests == 3 && row.tokens == 45 && row.doubtful == 0 && row.priced == 3)
    }
    // Without the parent the inherited state cannot be explained: kept apart from totals and cost.
    let alone = makeTempDirectory()
    try Data(fork.utf8).write(to: alone.appendingPathComponent("f.jsonl"))
    let row = try #require(
      try await UsageIndex(directory: makeTempDirectory(), roots: [.codex: alone]).scan().buckets.first)
    #expect(row.requests == 1 && row.counted == 0 && row.tokens == 0 && row.priced == 0)
    #expect(row.doubtful == 1 && row.doubtfulTokens == 15)
  }

  /// The same line read with and without its predecessor must keep the certain delta, in either order.
  @Test func certainSnapshotWinsForSameKey() async throws {
    let orphan = session(meta("x"), turn, tokenCount(2, 2, last: false))
    let full = session(meta("y"), turn, tokenCount(1, 1), tokenCount(2, 2))
    for orphanFirst in [true, false] {
      let root = makeTempDirectory()
      let index = UsageIndex(directory: makeTempDirectory(), roots: [.codex: root])
      let files = [("x.jsonl", orphan), ("y.jsonl", full)]
      for (name, body) in orphanFirst ? files : files.reversed() {
        try Data(body.utf8).write(to: root.appendingPathComponent(name))
        _ = try await index.scan()
      }
      let row = try #require(try await index.scan().buckets.first)
      #expect(row.requests == 2 && row.tokens == 30 && row.doubtful == 0 && row.priced == 2)
    }
  }

  /// Persisted Codex keys use 1.2.0's spelling of `Counts`; it must never follow future field changes.
  @Test func codexKeySpellingIsFrozen() throws {
    let full = try Counts([
      "input_tokens": 10, "output_tokens": 5, "cached_input_tokens": 6,
      "cache_write_input_tokens": 0, "reasoning_output_tokens": 2, "total_tokens": 15,
    ])
    #expect(
      full.legacyKey
        == "Counts(input: Optional(10), output: Optional(5), cached: Optional(6), write: Optional(0), reasoning: Optional(2), total: Optional(15))"
    )
    let sparse = try Counts(["input_tokens": 3, "output_tokens": 1])
    #expect(
      sparse.legacyKey
        == "Counts(input: Optional(3), output: Optional(1), cached: nil, write: nil, reasoning: nil, total: Optional(4))"
    )
    // Same text 1.2.0 produced through string interpolation, so existing rows keep matching.
    #expect(full.legacyKey == String(describing: full) && sparse.legacyKey == String(describing: sparse))
  }

  @Test func launchLabels() async throws {
    let base = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? Fields)
    func claude(_ entry: String?) throws -> UsageEvent? {
      var root = base
      root["entrypoint"] = entry
      return try ClaudeCodeUsageProvider.parse(root)?.1
    }
    #expect(try claude("cli")?.origin == .cli && claude("claude-desktop")?.origin == .desktop)
    #expect(try claude("claude-vscode")?.origin == .desktop && claude("sdk-ts")?.origin == .automation)
    let odd = try claude("future-thing")
    #expect(odd?.origin == .unknown && odd?.rawOrigin == "future-thing")
    #expect(try claude("has space")?.rawOrigin == "other" && claude(nil)?.rawOrigin == nil)
    var cursor = Cursor()
    _ = try CodexUsageProvider.parse(
      ["type": "session_meta", "payload": ["source": "mcp", "id": "m"]], cursor: &cursor)
    #expect(cursor.origin == .automation)
    _ = try CodexUsageProvider.parse(
      ["type": "session_meta", "payload": ["source": "brand-new", "id": "n"]], cursor: &cursor)
    #expect(cursor.origin == .unknown && cursor.rawOrigin == "brand-new")

    let root = makeTempDirectory()
    let text = line.replacingOccurrences(of: "\"type\":", with: "\"entrypoint\":\"future-thing\",\"type\":")
    try Data((text + "\n").utf8).write(to: root.appendingPathComponent("s.jsonl"))
    let snapshot = try await UsageIndex(directory: makeTempDirectory(), roots: [.claude: root]).scan()
    #expect(snapshot.coverage[.claude]?.unknownLabels == ["future-thing": 1])
  }

  /// An index written by 1.2.0 (no lineage tables, cursors at end of file, one replay already stored)
  /// is repaired in place: the replay no longer counts and live classification survives.
  @Test func upgradesExistingIndexInPlace() async throws {
    let root = makeTempDirectory().resolvingSymlinksInPath()
    let dir = makeTempDirectory()
    let files = [
      ("a.jsonl", session(meta("a"), turn, tokenCount(1, 1), tokenCount(2, 2), tokenCount(3, 3))),
      ("b.jsonl", session(meta("b"), turn, tokenCount(30, 3), tokenCount(31, 4))),
    ]
    let db = try SQLiteConnection(path: dir.appendingPathComponent("usage.sqlite").path)
    try db.execute(
      "CREATE TABLE cursors(id TEXT PRIMARY KEY, data BLOB); CREATE TABLE events(id TEXT PRIMARY KEY, data BLOB, size INTEGER);"
    )
    let putCursor = try db.prepare("INSERT INTO cursors VALUES(?,?)")
    var stored = 0
    for (name, body) in files {
      let url = root.appendingPathComponent(name)
      try Data(body.utf8).write(to: url)
      let cursor = try OldIndex.store(body, in: db) { event in
        event.realtime = stored == 0
        stored += 1
      }
      var meta = stat()
      #expect(stat(url.path, &meta) == 0)
      try putCursor.bind([
        .text("\(LocalSource.codex.rawValue)/\(meta.st_dev)/\(meta.st_ino)"),
        .blob(try JSONEncoder().encode(cursor)),
      ]).run()
    }
    #expect(stored == 5)
    let snapshot = try await UsageIndex(directory: dir, roots: [.codex: root]).scan()
    let row = try #require(snapshot.buckets.first)
    #expect(row.requests == 4 && row.tokens == 60 && row.doubtful == 0)
    #expect(snapshot.coverage[.codex]?.live == 1)
    do {  // scoped so the statement releases its read lock before the next scan
      let version = try db.prepare("PRAGMA user_version")
      #expect(try version.step() && version.int(0) == 3)
    }
    // A second pass is a no-op.
    let again = try await UsageIndex(directory: dir, roots: [.codex: root]).scan()
    #expect(again.bytesRead == 0 && again.buckets.first?.tokens == 60 && again.coverage[.codex]?.live == 1)
  }
}

/// Index rows as versions 1.2 to 1.5 stored them. A copy on purpose: it must not follow the app.
enum OldIndex {
  /// The tables of 1.3 to 1.5.
  static let schema = """
    CREATE TABLE cursors(id TEXT PRIMARY KEY, data BLOB); CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
    CREATE TABLE events(id TEXT PRIMARY KEY, data BLOB, size INTEGER, certain INTEGER NOT NULL DEFAULT 1);
    CREATE TABLE codex_states(state TEXT PRIMARY KEY, event TEXT NOT NULL); PRAGMA user_version=2;
    """

  struct Event: Codable {
    var origin: UsageOrigin?
    var realtime: Bool?
    var source: LocalSource
    var model: String
    var date: Date
    var counts: Counts
    var shortWrite: Int?
    var longWrite: Int?
    var uncertain = false
    var rawOrigin: String?
  }

  /// Files every request of a Codex log and returns the state at its end.
  static func store(_ log: String, in db: SQLiteConnection, columns: Int = 3, _ change: (inout Event) -> Void) throws -> Cursor {
    let put = try db.prepare("INSERT INTO events VALUES(\(Array(repeating: "?", count: columns).joined(separator: ",")))")
    var cursor = Cursor()
    for text in log.split(separator: "\n") {
      let fields = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Fields)
      guard let (key, e, _) = try CodexUsageProvider.parse(fields, cursor: &cursor) else { continue }
      var event = Event(
        origin: e.origin, realtime: false, source: e.source, model: e.model, date: e.date, counts: e.counts, uncertain: e.uncertain,
        rawOrigin: e.rawOrigin)
      change(&event)
      try put.bind(
        Array(
          [.text(digest(Data(key.utf8))), .blob(try JSONEncoder().encode(event)), .int(Int64(e.counts.total ?? 0)), .int(e.uncertain ? 0 : 1)]
            .prefix(columns))
      ).run()
    }
    let data = Data(log.utf8)
    cursor.offset = UInt64(data.count)
    cursor.signature = digest(data.suffix(256))
    return cursor
  }
}
