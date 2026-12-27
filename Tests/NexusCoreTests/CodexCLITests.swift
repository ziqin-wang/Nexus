import Foundation
import Testing

@testable import NexusCore

// Regressions from the 2026-12-20 real terminal acceptance (NX21, NX22). Synthetic fixtures only.
extension UsageTests {
  func codexMeta(source: String = "vscode", originator: String? = "codex-tui", id: String) -> String {
    let o = originator.map { #","originator":"\#($0)""# } ?? ""
    return #"{"type":"session_meta","payload":{"source":"\#(source)"\#(o),"id":"\#(id)"}}"#
  }

  /// NX21: Codex CLI 0.179 writes terminal sessions as source "vscode", originator "codex-tui".
  @Test func originatorDecidesCodexLaunchSource() throws {
    func origin(_ source: Any?, _ originator: String?) throws -> (UsageOrigin?, String?) {
      var payload: Fields = ["id": UUID().uuidString]
      if let source { payload["source"] = source }
      if let originator { payload["originator"] = originator }
      var cursor = Cursor()
      _ = try CodexUsageProvider.parse(["type": "session_meta", "payload": payload], cursor: &cursor)
      return (cursor.origin, cursor.rawOrigin)
    }
    #expect(try origin("vscode", "codex-tui").0 == .cli)
    #expect(try origin("vscode", "codex_cli_rs").0 == .cli)
    #expect(try origin("cli", "Codex Desktop").0 == .desktop)
    #expect(try origin("cli", "codex_vscode").0 == .desktop)
    #expect(try origin("vscode", "codex_exec").0 == .automation)
    #expect(try origin(["subagent": ["parent": "x"]], "codex-tui").0 == .agent)  // subagent wins
    // Without an originator the source rules apply as before.
    #expect(try origin("cli", nil).0 == .cli && origin("vscode", nil).0 == .desktop)
    #expect(try origin("exec", nil).0 == .automation && origin("mcp", nil).0 == .automation)
    let odd = try origin("vscode", "future-client")
    #expect(odd.0 == .unknown && odd.1 == "future-client")
    #expect(try origin("vscode", "has space").1 == "other")
    #expect(try origin("vscode", "codex-tui").1 == nil)
  }

  /// NX21: rows stored with the old rule take the right origin from their logs, keeping live flags and
  /// counts, and an incremental update leaves the job open until a full scan has re-read every Codex log.
  @Test func relabelsStoredCodexOriginsOnce() async throws {
    let root = makeTempDirectory().resolvingSymlinksInPath()
    let dir = makeTempDirectory()
    let a = root.appendingPathComponent("a.jsonl"), b = root.appendingPathComponent("b.jsonl")
    let logs = [
      session(codexMeta(id: "a"), turn, tokenCount(1, 1), tokenCount(2, 2)), session(codexMeta(id: "b"), turn, tokenCount(11, 1)),
    ]
    // The state 1.3.0 left: schema 1, every session desktop, one row live, every log read to its end.
    let db = try SQLiteConnection(path: dir.appendingPathComponent("usage.sqlite").path)
    try db.execute(
      """
      CREATE TABLE cursors(id TEXT PRIMARY KEY, data BLOB);
      CREATE TABLE events(id TEXT PRIMARY KEY, data BLOB, size INTEGER, certain INTEGER NOT NULL DEFAULT 1);
      CREATE TABLE codex_states(state TEXT PRIMARY KEY, event TEXT NOT NULL);
      CREATE TABLE codex_inherited(event TEXT PRIMARY KEY, state TEXT NOT NULL, base TEXT, date REAL NOT NULL);
      PRAGMA user_version=1;
      """)
    var stored = 0
    for (url, body) in zip([a, b], logs) {
      try Data(body.utf8).write(to: url)
      let cursor = try OldIndex.store(body, in: db, columns: 4) { event in
        event.origin = .desktop
        event.realtime = stored == 0
        stored += 1
      }
      var meta = stat()
      #expect(stat(url.path, &meta) == 0)
      try db.prepare("INSERT INTO cursors VALUES(?,?)").bind([
        .text("\(LocalSource.codex.rawValue)/\(meta.st_dev)/\(meta.st_ino)"), .blob(try JSONEncoder().encode(cursor)),
      ]).run()
    }
    #expect(stored == 3)
    /// Rows whose log has not been read again yet.
    func open() throws -> Bool {
      let s = try db.prepare("SELECT 1 FROM requests WHERE current=0")
      return try s.step()
    }
    let index = UsageIndex(directory: dir, roots: [.codex: root])
    // An incremental update migrates, relabels the file it reads, and leaves the job open.
    let partial = try await index.update([a])
    let p = try #require(partial.coverage[.codex])
    #expect(p.origins[.cli]?.total == 2 && p.origins[.desktop]?.total == 1 && p.live == 1)
    #expect(try open())
    // The next full scan re-reads the rest and closes it.
    let full = try await index.scan()
    let c = try #require(full.coverage[.codex])
    #expect(c.origins[.cli]?.total == 3 && c.origins[.desktop] == nil && c.live == 1)
    #expect(full.buckets.map(\.tokens).reduce(0, +) == 45 && full.buckets.map(\.priced).reduce(0, +) == 3)
    #expect(try !open())
    do {
      let version = try db.prepare("PRAGMA user_version")
      #expect(try version.step() && version.int(0) == 3)
    }
    let again = try await UsageIndex(directory: dir, roots: [.codex: root]).scan()
    #expect(again.bytesRead == 0 && again.coverage[.codex]?.origins[.cli]?.total == 3 && again.coverage[.codex]?.live == 1)
  }

  /// NX22: a file reported by a directory event is polled from then on, not after the next discovery.
  @Test func reportedFilesJoinPolling() async throws {
    let root = makeTempDirectory().resolvingSymlinksInPath()
    let recent = RecentUsageFiles(roots: [root])
    _ = await recent.changes()  // discovery happens now; the next one is due in 15 seconds
    let url = root.appendingPathComponent("new.jsonl")
    try Data("{}\n".utf8).write(to: url)
    #expect(await recent.changes().isEmpty)
    await recent.track([url])
    #expect(await recent.isTracked(url))
    let h = try FileHandle(forWritingTo: url)
    try h.seekToEnd()
    try h.write(contentsOf: Data("{}\n".utf8))
    try h.close()
    #expect(await recent.changes() == [url])
    #expect(RecentUsageFiles.discoveryInterval == 15)
  }

  /// NX22: the store hands files from the directory stream to the poller.
  @MainActor @Test func watcherHandsNewFilesToPolling() async throws {
    let files = makeTempDirectory()
    let codex = makeTempDirectory().resolvingSymlinksInPath()
    let store = LocalUsageStore(directory: files, index: UsageIndex(directory: files, roots: [.codex: codex]))
    store.authorize(true)
    defer { store.stop() }
    for _ in 0..<40 where store.busy { try await Task.sleep(for: .milliseconds(50)) }
    try await Task.sleep(for: .milliseconds(400))  // first discovery has run on the empty folder
    let url = codex.appendingPathComponent("rollout.jsonl")
    try Data((codexMeta(id: "w") + "\n").utf8).write(to: url)
    var tracked = false
    for _ in 0..<60 where !tracked {
      try await Task.sleep(for: .milliseconds(50))
      tracked = await store.recentFiles?.isTracked(url) == true
    }
    #expect(tracked)
  }
}
