import Foundation
import Testing

@testable import NexusCore

/// Collecting, showing, pricing: each goes on when another one stops, and each finds its way back after
/// something broke.
@Suite struct UsageLifecycleTests {
  func log(_ ids: [String], model: String = "claude-opus-5-5") -> String {
    ids.map { claudeLine("msg_01\($0)AAAAAAAAAAAAAAAAAAA", model: model, request: "req_\($0)") + "\n" }.joined()
  }
  func write(_ text: String, _ url: URL) throws { try Data(text.utf8).write(to: url) }
  func append(_ text: String, _ url: URL) throws {
    let h = try FileHandle(forWritingTo: url)
    try h.seekToEnd()
    try h.write(contentsOf: Data(text.utf8))
    try h.close()
  }

  // MARK: Collecting is off

  @MainActor func settled(_ store: LocalUsageStore, _ done: () -> Bool) async throws {
    for _ in 0..<200 where store.busy || !done() { try await Task.sleep(for: .milliseconds(10)) }
    #expect(done())
  }

  /// Until 1.5 the history disappeared with a restart, and prices no longer changed.
  @MainActor @Test func theHistoryAndItsPricesNeedNoPermission() async throws {
    let folder = makeTempDirectory(), logs = makeTempDirectory().resolvingSymlinksInPath()
    let file = logs.appendingPathComponent("a.jsonl")
    try write(log(["1", "2"]), file)
    let first = LocalUsageStore(directory: folder, index: UsageIndex(directory: folder, roots: [.claude: logs]))
    first.authorize(true)
    try await settled(first) { !first.snapshot.buckets.isEmpty }
    first.authorize(false)
    try await settled(first) { !first.watching }
    #expect(first.snapshot.buckets.first?.requests == 2)
    first.stop()

    // The app is started again with collecting off, and something new was written meanwhile.
    try append(log(["3"]), file)
    let second = LocalUsageStore(directory: folder, index: UsageIndex(directory: folder, roots: [.claude: logs]))
    #expect(!second.enabled)
    second.refresh()
    try await settled(second) { !second.snapshot.buckets.isEmpty }
    #expect(second.snapshot.buckets.first?.requests == 2 && !second.watching && second.scanned == nil)
    let cost = try #require(second.snapshot.buckets.first?.cost)
    second.setPrice(CustomPrice(source: .claude, model: "claude-opus-5-5", input: 40, output: 200, cached: 0), sources: [.claude], model: "claude-opus-5-5")
    try await settled(second) { second.snapshot.buckets.first?.cost == cost * 10 }
    second.setPrice(nil, sources: [.claude], model: "claude-opus-5-5")
    try await settled(second) { second.snapshot.buckets.first?.cost == cost }
    // Allowed again, it goes on where it stopped.
    second.authorize(true)
    try await settled(second) { second.snapshot.buckets.first?.requests == 3 }
    second.stop()
  }

  /// Two tools with the same model at the same price are one line of the price list, and are changed together.
  @MainActor @Test func toolsShareThePriceLineOfAModel() async throws {
    let folder = makeTempDirectory(), code = makeTempDirectory().resolvingSymlinksInPath(), desktop = makeTempDirectory().resolvingSymlinksInPath()
    try write(log(["1"]), code.appendingPathComponent("a.jsonl"))
    let project = desktop.appendingPathComponent("a/b/c/.claude/projects/p")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try write(log(["2"]), project.appendingPathComponent("b.jsonl"))
    let store = LocalUsageStore(directory: folder, index: UsageIndex(directory: folder, roots: [.claude: code, .cowork: desktop]))
    let model = "claude-opus-5-5", both: [LocalSource] = [.claude, .cowork]
    store.authorize(true)
    try await settled(store) { store.snapshot.buckets.count == 2 }
    #expect(store.snapshot.prices.count == 2 && store.snapshot.priceLines.map { Set($0.map(\.source)) } == [Set(both)])
    store.setPrice(CustomPrice(source: .claude, model: model, input: 40, output: 200, cached: 0), sources: both, model: model)
    try await settled(store) { store.snapshot.prices.allSatisfy { $0.price?.origin == .custom } }
    #expect(store.snapshot.priceLines.count == 1 && Set(store.snapshot.buckets.map(\.cost)).count == 1)
    // From here on their prices differ, so each has a line of its own.
    store.setPrice(nil, sources: [.cowork], model: model)
    try await settled(store) { store.snapshot.priceLines.count == 2 }
    #expect(store.snapshot.priceLines.first { $0[0].source == .cowork }?.first?.price?.origin == .official)
    store.stop()
  }

  @MainActor @Test func nothingIsReadWhileTheMacSleeps() async throws {
    let folder = makeTempDirectory(), logs = makeTempDirectory().resolvingSymlinksInPath(), file = logs.appendingPathComponent("a.jsonl")
    try write(log(["1"]), file)
    let store = LocalUsageStore(directory: folder, index: UsageIndex(directory: folder, roots: [.claude: logs]))
    store.authorize(true)
    try await settled(store) { store.snapshot.buckets.first?.requests == 1 }
    store.sleep()
    let before = store.lastCatchUp
    store.catchUp()
    try await Task.sleep(for: .milliseconds(50))
    #expect(store.lastCatchUp == before)
    try append(log(["2"]), file)
    store.wake()
    try await settled(store) { store.snapshot.buckets.first?.requests == 2 }
    store.stop()
  }

  @MainActor @Test func erasingLeavesNothingBehind() async throws {
    let folder = makeTempDirectory(), logs = makeTempDirectory().resolvingSymlinksInPath()
    try write(log(["1"]), logs.appendingPathComponent("a.jsonl"))
    let store = LocalUsageStore(directory: folder, index: UsageIndex(directory: folder, roots: [.claude: logs]))
    store.authorize(true)
    try await settled(store) { !store.snapshot.buckets.isEmpty }
    // A damaged database that was set aside once holds the same history.
    try write("rows", folder.appendingPathComponent("usage-damaged.sqlite"))
    await store.erase()
    #expect(store.snapshot.buckets.isEmpty && !store.enabled && store.scanned == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("sqlite") }.isEmpty)
    #expect(FileManager.default.fileExists(atPath: logs.appendingPathComponent("a.jsonl").path))
  }

  // MARK: Prices that come later

  /// A model nobody lists yet: its usage is kept, and priced from its date on once a list knows it. The
  /// logs may be long gone by then.
  @Test func unknownModelsArePricedLaterWithoutTheirLogs() async throws {
    let folder = makeTempDirectory(), prices = makeTempDirectory(), logs = makeTempDirectory(), file = logs.appendingPathComponent("a.jsonl")
    try write(log(["1", "2"], model: "claude-saga-1"), file)
    let index = UsageIndex(directory: folder, prices: prices, folders: [LogFolder(source: .claude, url: logs)])
    var s = try await index.scan()
    #expect(s.buckets.first?.priced == 0 && s.buckets.first?.tokens == 30 && s.modelsWithoutPrice.map(\.model) == ["claude-saga-1"])
    try FileManager.default.removeItem(at: file)
    let list = PriceHistoryTests.list("2027-01-05", PriceHistoryTests.entry("claude-saga-1", 10, 100, on: "2027-01-05"))
    try JSONFileStore(directory: prices).write(try JSONFileStore(directory: prices).encode(list), PriceFile.online)
    s = try await UsageIndex(directory: folder, prices: prices, folders: []).load()
    let b = try #require(s.buckets.first)
    #expect(b.priced == 2 && b.estimated == 0 && s.bytesRead == 0 && s.modelsWithoutPrice.isEmpty)
    #expect(b.cost == Decimal(2 * (10 * 10 + 5 * 100)) / 1_000_000)
  }

  // MARK: Older versions

  /// 1.5 noted neither threads nor, for most rows, running totals. When the log a fork came from is gone,
  /// what the fork took over must still be recognized as the requests the old rows stand for.
  @Test(arguments: [true, false], [true, false]) func originalsKnownFromAnOlderVersionAreRecognized(parentFirst: Bool, numbered: Bool) async throws {
    let folder = makeTempDirectory(), logs = makeTempDirectory()
    var parent = Rollout(), copy = Rollout(), next = Rollout()
    parent.meta("p", at: 0)
    parent.turn(at: 1)
    for (i, output) in [50, 60, 70].enumerated() {
      parent.use(1000 + i * 300, i * 900, output, at: Double(10 + i * 10), response: numbered ? "resp_\(i)" : nil)
    }
    copy.meta("c", at: 100, fork: "p")
    copy.copy(parent, at: 100)
    copy.use(2000, 1500, 80, at: 110)
    next.meta("n", at: 200, fork: "p")
    next.inherit(parent)
    next.turn(at: 201)
    next.use(3000, 1500, 90, at: 210)
    do {
      let db = try SQLiteConnection(path: folder.appendingPathComponent("usage.sqlite").path)
      try db.execute(OldIndex.schema)
      // Only the first line read with a total had it noted.
      let put = try db.prepare("INSERT OR IGNORE INTO codex_states VALUES(?,?)")
      for log in parentFirst ? [parent, copy] : [copy, parent] {
        let lines = log.lines.filter { !$0.contains("token_usage_record") }  // which 1.5 did not read
        _ = try OldIndex.store(lines.joined(separator: "\n"), in: db, columns: 4) { _ in }
        var cursor = Cursor()
        for text in lines {
          let fields = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Fields)
          guard let r = try CodexUsageProvider.reading(fields, cursor: &cursor), let state = r.lineage?.state else { continue }
          try put.bind([.text(digest(Data(state.utf8))), .text(digest(Data(r.key.utf8)))]).run()
        }
      }
    }
    try write(copy.text, logs.appendingPathComponent("c.jsonl"))
    try write(next.text, logs.appendingPathComponent("n.jsonl"))
    let index = UsageIndex(directory: folder, roots: [.codex: logs])
    let t = Tally(try await index.scan())
    #expect(t.requests == 5 && t.tokens == 1050 + 1360 + 1670 + 2080 + 3090 && t.doubtful == 0, "\(t)")
    #expect(Tally(try await index.scan(rebuild: true)) == t)
    // The lost log is back.
    try write(parent.text, logs.appendingPathComponent("p.jsonl"))
    #expect(Tally(try await index.scan()) == t)
  }

  /// The conversion cannot be undone. What it started from stays as a file the older version can open.
  @Test func theDatabaseOfAnOlderVersionIsKept() async throws {
    let folder = makeTempDirectory(), logs = makeTempDirectory(), copy = folder.appendingPathComponent("usage-old.sqlite")
    func events(_ url: URL) throws -> [String?: Data?] {
      let db = try SQLiteConnection(path: url.path), version = try db.prepare("PRAGMA user_version"), rows = try db.prepare("SELECT id, data FROM events")
      #expect(try version.step() && version.int(0) == 2)
      var out = [String?: Data?]()
      while try rows.step() { out[rows.text(0)] = rows.blob(1) }
      return out
    }
    var thread = Rollout()
    thread.meta("p", at: 0)
    thread.turn(at: 1)
    for i in 0..<3 { thread.use(1000 + i * 300, i * 900, 50, at: Double(10 + i * 10)) }
    let url = folder.appendingPathComponent("usage.sqlite")
    do {
      let db = try SQLiteConnection(path: url.path)
      try db.execute(OldIndex.schema)
      _ = try OldIndex.store(thread.text, in: db, columns: 4) { _ in }
    }
    let before = try events(url), index = UsageIndex(directory: folder, roots: [.codex: logs])
    #expect(before.count == 3)
    #expect(Tally(try await index.scan()).requests == 3)  // from the old rows alone: the log is gone
    #expect(try events(copy) == before)
    #expect(try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int == 0o600)
    // Made once, and gone with the history.
    let made = try Data(contentsOf: copy)
    _ = try await index.scan(rebuild: true)
    #expect(try Data(contentsOf: copy) == made)
    try await index.clear()
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    // A new history has nothing to keep.
    _ = try await index.scan()
    #expect(!FileManager.default.fileExists(atPath: copy.path))
  }

  /// 1.6 and 1.7 recorded what Codex says about the limits of a plan. Nothing of that is kept, the
  /// requests are, and the table is still there for these versions.
  @Test func limitsRecordedByOlderVersionsAreForgotten() async throws {
    let folder = makeTempDirectory(), logs = makeTempDirectory(), url = folder.appendingPathComponent("usage.sqlite")
    try write(log(["1", "2"]), logs.appendingPathComponent("a.jsonl"))
    _ = try await UsageIndex(directory: folder, roots: [.claude: logs]).scan()
    do {
      try SQLiteConnection(path: url.path).execute(
        """
        CREATE TABLE quotas(
          key TEXT PRIMARY KEY, source TEXT NOT NULL, pool TEXT NOT NULL, name TEXT, span INTEGER NOT NULL,
          value REAL NOT NULL, resets REAL, plan TEXT, since REAL NOT NULL, until REAL NOT NULL);
        INSERT INTO quotas VALUES('Codex|OLD_LIMIT','Codex','OLD_LIMIT',NULL,300,12,NULL,'plus',1790000000,1790000600);
        """)
    }
    let s = try await UsageIndex(directory: folder, roots: [.claude: logs]).load()
    #expect(Tally(s).requests == 2)
    let rows = try SQLiteConnection(path: url.path).prepare("SELECT count(*) FROM quotas")
    #expect(try rows.step() && rows.int(0) == 0)
    // Not even in the pages the database has given back.
    for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
      #expect(try Data(contentsOf: folder.appendingPathComponent(name)).range(of: Data("OLD_LIMIT".utf8)) == nil, "\(name)")
    }
  }

  // MARK: Damage

  /// Requests whose log is gone can only come from the old database; the others are read again.
  @Test func aDamagedDatabaseIsReplacedAndItsRowsAreSaved() async throws {
    let folder = makeTempDirectory(), logs = makeTempDirectory()
    let old = logs.appendingPathComponent("old.jsonl"), new = logs.appendingPathComponent("new.jsonl"), url = folder.appendingPathComponent("usage.sqlite")
    try write(log((0..<400).map { "O\($0)" }), old)
    try write(log((0..<400).map { "N\($0)" }), new)
    let whole = Tally(try await UsageIndex(directory: folder, roots: [.claude: logs]).scan())
    #expect(whole.requests == 800)
    try FileManager.default.removeItem(at: old)
    // Garbage in the last third of the file.
    let size = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    let h = try FileHandle(forWritingTo: url)
    try h.seek(toOffset: UInt64(size * 2 / 3))
    try h.write(contentsOf: Data(repeating: 0xA7, count: size / 3))
    try h.close()
    let t = Tally(try await UsageIndex(directory: folder, roots: [.claude: logs]).scan())
    #expect(t.requests >= 400 && t.requests <= 800 && t.tokens == t.requests * 15 && t.doubtful == 0, "\(t)")
    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("usage-damaged.sqlite").path))
    // From here on everything is as usual.
    let again = try await UsageIndex(directory: folder, roots: [.claude: logs]).scan()
    #expect(Tally(again) == t && again.bytesRead == 0)
  }

  @Test func aFileThatIsNoDatabaseIsReplaced() async throws {
    let folder = makeTempDirectory(), logs = makeTempDirectory()
    try write(log(["1", "2"]), logs.appendingPathComponent("a.jsonl"))
    try write(String(repeating: "no database ", count: 2_000), folder.appendingPathComponent("usage.sqlite"))
    #expect(Tally(try await UsageIndex(directory: folder, roots: [.claude: logs]).scan()).requests == 2)
  }

  /// Someone went back to an older version of the app: it must not touch what it does not understand.
  @Test func aDatabaseOfANewerVersionIsNotTouched() async throws {
    let folder = makeTempDirectory(), logs = makeTempDirectory(), url = folder.appendingPathComponent("usage.sqlite")
    try write(log(["1"]), logs.appendingPathComponent("a.jsonl"))
    _ = try await UsageIndex(directory: folder, roots: [.claude: logs]).scan()
    do { try SQLiteConnection(path: url.path).execute("PRAGMA user_version=99") }
    let before = try Data(contentsOf: url)
    await #expect(throws: (any Error).self) { _ = try await UsageIndex(directory: folder, roots: [.claude: logs]).scan() }
    #expect(try Data(contentsOf: url) == before && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("usage-damaged.sqlite").path))
  }

  /// The app ends in the middle of a batch: nothing of it counts, and the next pass files it all.
  @Test func anInterruptedBatchIsReadAgain() async throws {
    let folder = makeTempDirectory(), logs = makeTempDirectory()
    try write(log(["1", "2", "3"]), logs.appendingPathComponent("a.jsonl"))
    do {
      let ledger = try UsageLedger(folder.appendingPathComponent("usage.sqlite"))
      try ledger.begin()
      let file = try #require(LogFolder(source: .claude, url: logs).list().files.first)
      _ = try LogReader.read(file, into: ledger, live: false)
      // No commit: the connection is lost with the process.
    }
    let s = try await UsageIndex(directory: folder, roots: [.claude: logs]).load()
    #expect(s.buckets.isEmpty)
    #expect(Tally(try await UsageIndex(directory: folder, roots: [.claude: logs]).scan()).requests == 3)
  }

  // MARK: Logs that change

  @Test func truncatedAndReplacedLogsAreReadFromTheStart() async throws {
    let logs = makeTempDirectory(), file = logs.appendingPathComponent("a.jsonl")
    let index = UsageIndex(directory: makeTempDirectory(), roots: [.claude: logs])
    try write(log(["1", "2", "3"]), file)
    _ = try await index.scan()
    // Emptied and written again under the same name, first shorter, then as long as before.
    try write(log(["4"]), file)
    #expect(Tally(try await index.scan()).requests == 4)
    try write(log(["5", "6", "7"]), file)
    #expect(Tally(try await index.scan()).requests == 7)
    // Replaced by another file, and one line that is never finished.
    try FileManager.default.removeItem(at: file)
    try write(log(["8"]) + #"{"timestamp":"2026-"#, file)
    let s = try await index.scan()
    #expect(Tally(s).requests == 8 && s.errors == 0)
  }

  /// Where a log ended is forgotten with the log; its requests are not. A folder that cannot be read at
  /// the moment is no proof that its logs are gone.
  @Test func onlyVanishedLogsAreForgotten() async throws {
    let folder = makeTempDirectory(), logs = makeTempDirectory(), codex = makeTempDirectory()
    for name in ["a", "b"] { try write(log([name]), logs.appendingPathComponent(name + ".jsonl")) }
    let locked = logs.appendingPathComponent("locked")
    try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
    try write(log(["c"]), locked.appendingPathComponent("c.jsonl"))
    let index = UsageIndex(directory: folder, roots: [.claude: logs, .codex: codex])
    #expect(try await index.scan().files == 3)
    try FileManager.default.removeItem(at: logs.appendingPathComponent("a.jsonl"))
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    var s = try await index.scan()
    #expect(s.files == 3 && s.unreadable == 1 && Tally(s).requests == 3)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
    s = try await index.scan()
    #expect(s.files == 2 && s.unreadable == 0 && Tally(s).requests == 3 && s.bytesRead == 0)
  }

  /// Several tools write at the same time while the index reads, also between two writes of one line.
  @Test func severalToolsWriteWhileTheIndexReads() async throws {
    let roots = Dictionary(uniqueKeysWithValues: [LocalSource.claude, .codex, .gemini].map { ($0, makeTempDirectory().resolvingSymlinksInPath()) })
    let index = UsageIndex(directory: makeTempDirectory(), roots: roots), rounds = 60
    let chats = roots[.gemini]!.appendingPathComponent("h/chats")
    try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
    var codex = Rollout()
    codex.meta("a", at: 0)
    codex.turn(at: 1)
    for i in 0..<rounds { codex.use(100, 0, 10, at: Double(10 + i * 10), response: "resp_\(i)") }
    let files: [(URL, String)] = [
      (roots[.claude]!.appendingPathComponent("a.jsonl"), log((0..<rounds).map { "A\($0)" })),
      (roots[.claude]!.appendingPathComponent("b.jsonl"), log((0..<rounds).map { "B\($0)" })), (roots[.codex]!.appendingPathComponent("a.jsonl"), codex.text),
      (chats.appendingPathComponent("session-1.jsonl"), UsageSourceTests.gemini(Dictionary(uniqueKeysWithValues: (0..<rounds).map { ("message-number-\($0)", (100, 0, 10, 0)) }))),
    ]
    try await withThrowingTaskGroup(of: Void.self) { group in
      for (url, text) in files {
        group.addTask {
          FileManager.default.createFile(atPath: url.path, contents: nil)
          let data = Data(text.utf8), h = try FileHandle(forWritingTo: url)
          for start in stride(from: 0, to: data.count, by: 777) {
            try h.write(contentsOf: data[start..<min(start + 777, data.count)])
            await Task.yield()
          }
          try h.close()
        }
      }
      let urls = Set(files.map(\.0))
      group.addTask { for _ in 0..<40 { _ = try await index.update(urls) } }
      group.addTask { for _ in 0..<5 { _ = try await index.scan() } }
      try await group.waitForAll()
    }
    let t = Tally(try await index.scan())
    #expect(t.requests == rounds * 4 && t.tokens == rounds * (15 * 2 + 110 * 2) && t.doubtful == 0, "\(t)")
  }
}
