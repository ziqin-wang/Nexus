import Darwin
import Foundation

/// Usage summed per period (a day, or an hour in `UsageSnapshot.hourly`), tool, model and launch origin.
public struct UsageBucket: Sendable, Identifiable {
  public var day: Date
  public var source: LocalSource
  public var model: String
  public var origin: UsageOrigin = .unknown
  public var id: String {
    "\(day.timeIntervalSince1970)/\(source.rawValue)/\(model)/\(origin.rawValue)"
  }
  public var requests = 0, priced = 0, counted = 0
  /// Priced after the closest known model (part of `priced`).
  public var estimated = 0
  /// Captured live (see `UsageEvent.realtime`) and high-confidence (`UsageEvent.reliable`) events.
  public var live = 0, complete = 0
  public var input: Int? = 0, output: Int? = 0, cached: Int? = 0, writes: Int? = 0,
    reasoning: Int? = 0
  /// Input that is neither read from nor written to the cache (Codex reports input including both).
  public var fresh: Int? = 0
  public var tokens = 0
  public var cost: Decimal = 0
  /// Events whose delta cannot be trusted: listed in `requests`, kept out of token sums and cost.
  public var doubtful = 0, doubtfulTokens = 0
  mutating func add(_ e: UsageEvent, prices: PriceBook) {
    func sum(_ a: Int?, _ b: Int?) -> Int? {
      guard let a, let b else { return nil }
      return a + b
    }
    let c = e.counts
    requests += 1
    if e.realtime == true { live += 1 }
    if e.reliable { complete += 1 }
    if e.uncertain {
      doubtful += 1
      doubtfulTokens += c.total ?? 0
      return
    }
    if let n = c.total {
      tokens += n
      counted += 1
    }
    input = sum(input, c.input)
    output = sum(output, c.output)
    cached = sum(cached, c.cached)
    writes = sum(writes, c.write)
    reasoning = sum(reasoning, c.reasoning)
    fresh = sum(fresh, e.freshInput)
    if let amount = prices.cost(e) {
      cost += amount
      priced += 1
      if prices.isEstimated(e) { estimated += 1 }
    }
  }
}

public struct UsageDetail: Identifiable, Sendable {
  public var id: String
  public var source: LocalSource
  public var model: String
  public var time: Date
  public var origin: UsageOrigin
  public var tokens: Int?
  public var input: Int?
  public var output: Int?
  public var live: Bool
  public var reliable: Bool
  public var fresh: Int?
  public var cached: Int?
  public var writes: Int?
  /// API-equivalent cost; nil when the event cannot be priced.
  public var cost: Decimal?
  /// The cost follows the closest known model.
  public var estimated = false
  /// Listed but kept out of totals and cost (see `UsageBucket.doubtful`).
  public var uncertain = false
  /// Input that is not a cache read: new input plus cache writes plus output.
  public var newTokens: Int? {
    guard let fresh, let output else { return nil }
    return fresh + (writes ?? 0) + output
  }
}
public struct OriginCoverage: Sendable {
  public internal(set) var total = 0, live = 0, complete = 0, doubtful = 0
}

public struct SourceCoverage: Sendable {
  public internal(set) var origins = [UsageOrigin: OriginCoverage]()
  public init() {}
  public var total = 0, live = 0, complete = 0, cli = 0
  public var files = 0, errors = 0, cliLive = 0, doubtful = 0
  public var last: Date?
  /// Launch labels that map to no known origin, with event counts. "—" means the label was missing.
  public internal(set) var unknownLabels = [String: Int]()
}
/// One model seen in the logs and the price in use for it, nil when none is known.
public struct UsageModelPrice: Identifiable, Sendable {
  public let source: LocalSource
  public let model: String
  public let requests: Int
  public let price: ModelPrice?
  public var id: String { source.rawValue + "/" + model }
}
public struct UsageSnapshot: Sendable {
  public var coverage: [LocalSource: SourceCoverage] = [:]
  public var recent: [UsageDetail] = []
  fileprivate var seenFiles = Set<String>()
  fileprivate var errorsByFile = [String: Int]()
  public var buckets: [UsageBucket] = []
  /// Per-hour buckets for events since the start of yesterday (as of the last scan).
  public var hourly: [UsageBucket] = []
  public var files = 0, errors = 0, unreadable = 0
  public var scanned: Date?
  /// Identifies the prices behind every cost in this snapshot.
  public var version = ""
  /// The time zone the days were cut in.
  fileprivate var zone = ""
  /// When the public price list was last downloaded.
  public var pricesUpdated: Date?
  public var hasImportedPrices = false
  /// Every model in the index with its price, most requests first.
  public var prices: [UsageModelPrice] = []
  /// Models without a price of their own: estimated, or not priced at all.
  public var modelsWithoutPrice: [UsageModelPrice] { prices.filter { $0.price == nil || $0.price?.origin == .estimated } }
  public var bytesRead = 0
}

/// Price files in the usage folder. The name of the imported table predates the others.
enum PriceFile {
  static let imported = "prices.json", online = "prices-online.json", custom = "prices-custom.json"
  static let updates = "price-updates.json"
}

public actor UsageIndex {
  let files: JSONFileStore
  nonisolated let roots: [LocalSource: URL]
  private var cached: UsageSnapshot?
  public init(directory: URL) {
    files = JSONFileStore(directory: directory)
    roots = Dictionary(
      uniqueKeysWithValues: LocalSource.allCases.map {
        ($0, FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent($0.folder))
      })
  }
  init(directory: URL, roots: [LocalSource: URL]) {
    files = JSONFileStore(directory: directory)
    self.roots = roots
  }

  public func clear() throws {
    cached = nil
    for suffix in ["", "-wal", "-shm", "-journal"] {
      let url = files.url("usage.sqlite" + suffix)
      if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
    }
  }

  public func scan(rebuild: Bool = false, priceFile: URL? = nil) throws -> UsageSnapshot {
    cached = nil
    let full = try performScan(rebuild: rebuild, priceFile: priceFile, changed: nil, prior: nil)
    cached = full
    return full
  }

  func update(_ files: Set<URL>) throws -> UsageSnapshot {
    guard let cached else { return try scan() }
    self.cached = nil
    let next = try performScan(rebuild: false, priceFile: nil, changed: files, prior: cached)
    self.cached = next
    return next
  }

  private nonisolated func performScan(
    rebuild: Bool, priceFile: URL?, changed: Set<URL>?, prior: UsageSnapshot?
  ) throws -> UsageSnapshot {
    try DataDirectory.ensureDirectory(files.directory)
    let prices = try loadPrices(importing: priceFile)
    let url = files.url("usage.sqlite")
    let db = try SQLiteConnection(path: url.path)
    DataDirectory.restrictFile(url)
    try db.execute(
      """
      PRAGMA secure_delete=ON;
      CREATE TABLE IF NOT EXISTS cursors(id TEXT PRIMARY KEY, data BLOB);
      CREATE TABLE IF NOT EXISTS events(id TEXT PRIMARY KEY, data BLOB, size INTEGER);
      CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
      """)
    try Self.migrate(db)
    // Set by schema 2: Codex launch origins are being re-derived; cleared after a full pass.
    let relabel: Bool = try {
      let statement = try db.prepare("SELECT 1 FROM meta WHERE key='relabel_codex'")
      return try statement.step()
    }()
    var snapshot = prior ?? UsageSnapshot()
    snapshot.bytesRead = 0
    var appended = [(String, UsageEvent)]()
    let zone = TimeZone.current.identifier
    var recompute = prior == nil || prior?.version != prices.version || prior?.zone != zone
    let existed = try db.prepare("SELECT size, certain FROM events WHERE id=?")
    snapshot.version = prices.version
    snapshot.zone = zone
    let get = try db.prepare("SELECT data FROM cursors WHERE id=?")
    let save = try db.prepare("INSERT OR REPLACE INTO cursors VALUES(?,?)")
    // One row per response or cumulative step. A certain snapshot beats an uncertain one; among equals
    // the larger total wins (later streaming snapshots of the same Claude response).
    let put = try db.prepare(
      "INSERT INTO events(id,data,size,certain) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data,size=excluded.size,certain=excluded.certain WHERE excluded.certain>events.certain OR (excluded.certain=events.certain AND excluded.size>events.size)"
    )
    let addState = try db.prepare("INSERT OR IGNORE INTO codex_states VALUES(?,?)")
    let addInherited = try db.prepare("INSERT OR REPLACE INTO codex_inherited VALUES(?,?,?,?)")
    let stored = try db.prepare("SELECT data FROM events WHERE id=?")
    let relabelRow = try db.prepare("UPDATE events SET data=? WHERE id=?")
    var enumerated = Set<LocalSource>()
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    try db.transaction {
      if rebuild {
        try db.execute(
          "DELETE FROM cursors; DELETE FROM events; DELETE FROM codex_states; DELETE FROM codex_inherited")
      }
      for (source, root) in roots {
        let candidates: [URL]
        if let changed {
          let prefix = root.standardizedFileURL.path + "/"
          candidates = Array(Set(changed.map(\.standardizedFileURL))).filter { url in
            guard url.isFileURL, url.pathExtension == "jsonl", url.path.hasPrefix(prefix),
              url.standardizedFileURL.path == url.path,
              !url.path.dropFirst(prefix.count).contains("/.")
                && !url.path.dropFirst(prefix.count).hasPrefix("."),
              url.resolvingSymlinksInPath().path == url.path
            else { return false }
            return true
          }
        } else {
          guard root.standardizedFileURL.path == root.resolvingSymlinksInPath().path,
            FileManager.default.isReadableFile(atPath: root.path),
            let iter = FileManager.default.enumerator(
              at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
              options: [.skipsHiddenFiles, .skipsPackageDescendants],
              errorHandler: { _, _ in
                snapshot.unreadable += 1
                return true
              })
          else {
            snapshot.unreadable += 1
            continue
          }
          candidates = iter.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }
          enumerated.insert(source)
        }
        for file in candidates {
          try Task.checkCancellation()
          guard let v = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            v.isRegularFile == true, v.isSymbolicLink != true
          else { continue }
          let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
          guard fd >= 0 else {
            snapshot.unreadable += 1
            continue
          }
          let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
          defer { try? handle.close() }
          var meta = stat()
          guard fstat(fd, &meta) == 0, meta.st_mode & S_IFMT == S_IFREG, meta.st_nlink == 1 else {
            continue
          }
          let fileID = "\(source.rawValue)/\(meta.st_dev)/\(meta.st_ino)"
          let id = SQLiteValue.text(fileID)
          get.bind([id])
          var cursor = Cursor()
          if try get.step(), let b = get.blob(0) {
            cursor = try decoder.decode(Cursor.self, from: b)
          }
          func signature(_ end: UInt64) throws -> String {
            let length = min(end, 256)
            try handle.seek(toOffset: end - length)
            return digest(try handle.read(upToCount: Int(length)) ?? Data())
          }
          if cursor.offset > 0 {
            if cursor.offset > meta.st_size {
              cursor = Cursor()
            } else if try signature(cursor.offset) != cursor.signature {
              cursor = Cursor()
            }
          }
          if snapshot.seenFiles.insert(fileID).inserted {
            snapshot.files += 1
            snapshot.coverage[source, default: SourceCoverage()].files += 1
          }
          try handle.seek(toOffset: cursor.offset)
          var pending = Data()
          var skipped = false
          var position = cursor.offset
          while let chunk = try handle.read(upToCount: 262144), !chunk.isEmpty {
            try Task.checkCancellation()
            snapshot.bytesRead += chunk.count
            var start = chunk.startIndex
            while let end = chunk[start...].firstIndex(of: 10) {
              if !skipped { pending.append(chunk[start..<end]) }
              position += UInt64(end - start + 1)
              cursor.offset = position
              defer {
                start = end + 1
                pending.removeAll(keepingCapacity: true)
                skipped = false
              }
              if skipped {
                cursor.errors += 1
                continue
              }
              if pending.isEmpty { continue }
              let parsed: (String, UsageEvent, CodexLineage?)?
              do {
                parsed = try autoreleasepool {
                  guard let root = try JSONSerialization.jsonObject(with: pending) as? Fields else {
                    throw UsageFailure.malformed
                  }
                  return try source == .claude
                    ? ClaudeCodeUsageProvider.parse(root).map { ($0.0, $0.1, CodexLineage?.none) }
                    : CodexUsageProvider.parse(root, cursor: &cursor)
                }
              } catch {
                cursor.errors += 1
                continue
              }
              if let (key, parsedEvent, lineage) = parsed {
                let eventID = digest(Data(key.utf8))
                var event = parsedEvent
                // Registered on every read, also for rows already stored, so any file order resolves.
                if let lineage {
                  if lineage.inherited {
                    try addInherited.bind([
                      .text(eventID), .text(lineage.state), lineage.base.map { .text($0) } ?? .null,
                      .double(event.date.timeIntervalSince1970),
                    ]).run()
                  } else {
                    try addState.bind([.text(lineage.state), .text(eventID)]).run()
                  }
                }
                // Schema 2: a stored row keeps its counts and flags and takes the current origin.
                if relabel && source == .codex {
                  stored.bind([.text(eventID)])
                  if try stored.step(), let blob = stored.blob(0),
                    var old = try? decoder.decode(UsageEvent.self, from: blob),
                    old.origin != event.origin || old.rawOrigin != event.rawOrigin
                  {
                    old.origin = event.origin
                    old.rawOrigin = event.rawOrigin
                    try relabelRow.bind([.blob(try encoder.encode(old)), .text(eventID)]).run()
                    recompute = true
                  }
                }
                let certain: Int64 = event.uncertain ? 0 : 1
                if !recompute {
                  existed.bind([.text(eventID)])
                  if try existed.step() {
                    let size = existed.int(0)
                    let stored = existed.int(1)
                    if stored > certain || (stored == certain && size >= Int64(event.counts.total ?? 0)) {
                      continue
                    }
                    recompute = true
                  } else if appended.count > 2048 {
                    recompute = true
                  }
                }
                event.realtime = changed != nil && abs(event.date.timeIntervalSinceNow) <= 120
                if !recompute { appended.append((eventID, event)) }
                try put.bind([
                  .text(eventID), .blob(try encoder.encode(event)),
                  .int(Int64(event.counts.total ?? 0)), .int(certain),
                ]).run()
              }
            }
            position += UInt64(chunk.endIndex - start)
            if !skipped { pending.append(chunk[start...]) }
            if pending.count > 16_777_216 {
              skipped = true
              pending = Data()
            }
          }
          // Unfinished tail is retried from the last complete newline.
          if cursor.offset > 0 { cursor.signature = try signature(cursor.offset) }
          let increase = cursor.errors - (snapshot.errorsByFile[fileID] ?? 0)
          snapshot.errors += increase
          snapshot.errorsByFile[fileID] = cursor.errors
          snapshot.coverage[source, default: SourceCoverage()].errors += increase
          try save.bind([id, .blob(try encoder.encode(cursor))]).run()
        }
      }
      if try Self.resolveLineage(db) { recompute = true }
      if rebuild && snapshot.unreadable > 0 { throw UsageFailure.source }
      // Relabeling is done once a full pass has re-read every Codex log.
      if relabel && changed == nil && (roots[.codex] == nil || enumerated.contains(.codex)) {
        try db.execute("DELETE FROM meta WHERE key='relabel_codex'")
      }
      try Task.checkCancellation()
    }
    let calendar = Calendar.current
    if recompute {
      snapshot.buckets.removeAll()
      snapshot.hourly.removeAll()
      snapshot.recent.removeAll()
      snapshot.coverage = snapshot.coverage.mapValues { old in
        var empty = SourceCoverage()
        empty.files = old.files
        empty.errors = old.errors
        return empty
      }
    }
    var groups = Dictionary(uniqueKeysWithValues: snapshot.buckets.map { ($0.id, $0) })
    let hourlyStart = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: .now))!
    var hours = Dictionary(
      uniqueKeysWithValues: snapshot.hourly.filter { $0.day >= hourlyStart }.map { ($0.id, $0) })
    func record(_ id: String, _ e: UsageEvent) {
      let bucket = UsageBucket(
        day: calendar.startOfDay(for: e.date), source: e.source, model: e.model,
        origin: e.origin ?? .unknown)
      groups[bucket.id, default: bucket].add(e, prices: prices)
      if e.date >= hourlyStart, let hour = calendar.dateInterval(of: .hour, for: e.date)?.start {
        let slot = UsageBucket(
          day: hour, source: e.source, model: e.model, origin: e.origin ?? .unknown)
        hours[slot.id, default: slot].add(e, prices: prices)
      }
      var coverage = snapshot.coverage[e.source] ?? SourceCoverage()
      coverage.total += 1
      if e.uncertain { coverage.doubtful += 1 }
      if e.realtime == true { coverage.live += 1 }
      if e.origin == .cli {
        coverage.cli += 1
        if e.realtime == true { coverage.cliLive += 1 }
      }
      let reliable = e.reliable
      if reliable { coverage.complete += 1 }
      let origin = e.origin ?? .unknown
      if origin == .unknown { coverage.unknownLabels[e.rawOrigin ?? "—", default: 0] += 1 }
      var detail = coverage.origins[origin] ?? OriginCoverage()
      detail.total += 1
      if e.realtime == true { detail.live += 1 }
      if reliable { detail.complete += 1 }
      if e.uncertain { detail.doubtful += 1 }
      coverage.origins[origin] = detail
      coverage.last = max(coverage.last ?? .distantPast, e.date)
      snapshot.coverage[e.source] = coverage
      if snapshot.recent.count < 50 || e.date >= snapshot.recent.last!.time {
        snapshot.recent.append(
          UsageDetail(
            id: id, source: e.source, model: e.model, time: e.date, origin: e.origin ?? .unknown,
            tokens: e.counts.total, input: e.counts.input, output: e.counts.output,
            live: e.realtime == true, reliable: reliable, fresh: e.freshInput, cached: e.counts.cached,
            writes: e.counts.write, cost: prices.cost(e), estimated: prices.isEstimated(e), uncertain: e.uncertain))
        snapshot.recent.sort { $0.time > $1.time }
        if snapshot.recent.count > 50 { snapshot.recent.removeLast() }
      }
    }
    if recompute {
      let records = try db.prepare("SELECT id,data FROM events")
      while try records.step() {
        try Task.checkCancellation()
        if let id = records.text(0), let b = records.blob(1) {
          record(id, try decoder.decode(UsageEvent.self, from: b))
        }
      }
    } else {
      for (id, event) in appended { record(id, event) }
    }
    snapshot.buckets = groups.values.sorted { $0.day < $1.day }
    snapshot.hourly = hours.values.sorted { $0.day < $1.day }
    snapshot.pricesUpdated = prices.updated
    snapshot.hasImportedPrices = prices.hasImported
    var requests = [String: (LocalSource, String, Int)]()
    // Placeholder names such as "<synthetic>" and "unknown" are not models anyone sells.
    for b in snapshot.buckets where b.model != "unknown" && !b.model.hasPrefix("<") {
      requests[b.source.rawValue + "/" + b.model, default: (b.source, b.model, 0)].2 += b.requests
    }
    snapshot.prices = requests.values.sorted { ($0.2, $1.1) > ($1.2, $0.1) }.map {
      UsageModelPrice(source: $0.0, model: $0.1, requests: $0.2, price: prices.price($0.0, $0.1))
    }
    snapshot.scanned = Date()
    return snapshot
  }

  /// The shipped table, then an imported one, the downloaded list and the user's own prices. A damaged
  /// file is left out rather than stopping the statistics; only a bad import is reported.
  private nonisolated func loadPrices(importing file: URL?) throws -> PriceBook {
    if let file {
      guard file.isFileURL, (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) < 2_000_000
      else { throw UsageFailure.invalidPrices }
      let table = try PriceRegistry.decode(Data(contentsOf: file))
      try files.write(try JSONEncoder().encode(table), PriceFile.imported)
    }
    let imported = (try? Data(contentsOf: files.url(PriceFile.imported))).flatMap { try? PriceRegistry.decode($0) }
    let online = try? files.load(OnlinePrices.self, PriceFile.online)
    let custom = try? files.load([CustomPrice].self, PriceFile.custom)
    return PriceBook(bundled: try .bundled(), imported: imported, online: online ?? nil, custom: (custom ?? nil) ?? [])
  }

  /// Schema 1 (1.2.1): snapshots ranked by certainty, Codex cumulative states tracked across files.
  /// Codex cursors are reset once so states are learned for rows stored by 1.2.0. Reading a line again
  /// never replaces an equal snapshot, so stored rows and their live classification survive.
  /// Schema 2 (1.3.1): Codex launch origins follow the originator; Codex logs are re-read once and
  /// stored rows take the new origin only (see `relabel` in `performScan`).
  nonisolated static func migrate(_ db: SQLiteConnection) throws {
    let version: Int64 = try {
      let statement = try db.prepare("PRAGMA user_version")
      return try statement.step() ? statement.int(0) : 0
    }()
    if version < 1 { try migrateToV1(db) }
    if version < 2 {
      try db.transaction {
        try db.execute(
          """
          DELETE FROM cursors WHERE substr(id, 1, 6) = '\(LocalSource.codex.rawValue)/';
          INSERT OR REPLACE INTO meta VALUES('relabel_codex', '1');
          PRAGMA user_version=2;
          """)
      }
    }
  }

  private nonisolated static func migrateToV1(_ db: SQLiteConnection) throws {
    try db.transaction {
      try db.execute(
        """
        ALTER TABLE events ADD COLUMN certain INTEGER NOT NULL DEFAULT 1;
        CREATE TABLE IF NOT EXISTS codex_states(state TEXT PRIMARY KEY, event TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS codex_inherited(
          event TEXT PRIMARY KEY, state TEXT NOT NULL, base TEXT, date REAL NOT NULL);
        DELETE FROM cursors WHERE substr(id, 1, 6) = '\(LocalSource.codex.rawValue)/';
        """)
      let rows = try db.prepare("SELECT id, data FROM events")
      var doubtful = [String]()
      let decoder = JSONDecoder()
      while try rows.step() {
        if let id = rows.text(0), let blob = rows.blob(1),
          (try? decoder.decode(UsageEvent.self, from: blob))?.uncertain == true
        {
          doubtful.append(id)
        }
      }
      let mark = try db.prepare("UPDATE events SET certain=0 WHERE id=?")
      for id in doubtful { try mark.bind([.text(id)]).run() }
      try db.execute("PRAGMA user_version=1")
    }
  }

  /// Settles Codex usage whose totals start above the request, independent of file order:
  /// a cumulative state already reached elsewhere is a replay and is removed; a request whose starting
  /// state (total minus this request) was reached elsewhere is a real request and becomes certain.
  /// Anything else stays uncertain: listed, but kept out of token sums and cost.
  nonisolated static func resolveLineage(_ db: SQLiteConnection) throws -> Bool {
    let pending = try db.prepare("SELECT event, state, base FROM codex_inherited ORDER BY date, event")
    var rows = [(event: String, state: String, base: String?)]()
    while try pending.step() {
      if let event = pending.text(0), let state = pending.text(1) {
        rows.append((event, state, pending.text(2)))
      }
    }
    guard !rows.isEmpty else { return false }
    let owner = try db.prepare("SELECT event FROM codex_states WHERE state=?")
    let read = try db.prepare("SELECT data, certain FROM events WHERE id=?")
    let drop = try db.prepare("DELETE FROM events WHERE id=?")
    let write = try db.prepare("UPDATE events SET data=?, certain=? WHERE id=?")
    func ownerOf(_ state: String) throws -> String? {
      owner.bind([.text(state)])
      return try owner.step() ? owner.text(0) : nil
    }
    var accepted = Set<String>()  // states of inherited events kept so far, earliest first
    var changed = false
    for row in rows {
      if let first = try ownerOf(row.state) {
        // The same line read in its own lineage is an ordinary event, settled by the snapshot rank.
        if first == row.event { continue }
        try drop.bind([.text(row.event)]).run()
        changed = changed || db.changes > 0
        continue
      }
      if accepted.contains(row.state) {
        try drop.bind([.text(row.event)]).run()
        changed = changed || db.changes > 0
        continue
      }
      let certain = try row.base.map { try ownerOf($0) != nil || accepted.contains($0) } ?? false
      accepted.insert(row.state)
      read.bind([.text(row.event)])
      guard try read.step(), let blob = read.blob(0), (read.int(1) == 1) != certain,
        var event = try? JSONDecoder().decode(UsageEvent.self, from: blob)
      else { continue }
      event.uncertain = !certain
      try write.bind([.blob(try JSONEncoder().encode(event)), .int(certain ? 1 : 0), .text(row.event)])
        .run()
      changed = true
    }
    return changed
  }
}
