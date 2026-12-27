import Foundation

/// Reads the logs of AI tools into the usage database and adds up what is in it. Reading, pricing and
/// adding up are separate: the history is there without reading a log, and a new price needs none.
///
/// Knows files only. There is no way from here to a network; `UsageIsolationTests` keeps it that way.
public actor UsageIndex {
  nonisolated let folders: [LogFolder]
  private let files: JSONFileStore
  private var prices: UsagePrices
  /// Whether folders that need the permission for further tools may be looked at.
  private var further = false
  private var summary: UsageSummary?
  private var snapshot = UsageSnapshot()

  public init(directory: URL, prices: URL? = nil) {
    self.init(directory: directory, prices: prices, folders: LogFolder.standard)
  }
  init(directory: URL, prices: URL? = nil, folders: [LogFolder]) {
    files = JSONFileStore(directory: directory)
    self.prices = UsagePrices(directory: directory, updates: prices)
    self.folders = folders
  }
  init(directory: URL, roots: [LocalSource: URL]) {
    self.init(directory: directory, folders: roots.map { LogFolder(source: $0.key, url: $0.value) })
  }

  private var database: URL { files.url("usage.sqlite") }
  /// The parts SQLite keeps a database in.
  private static let suffixes = ["", "-wal", "-shm", "-journal"]
  private var allowed: [LogFolder] { folders.filter { further || !$0.further } }

  func allowFurther(_ on: Bool) { further = on }

  // MARK: Passes

  /// The stored history at today's prices, without looking at any log.
  func load() throws -> UsageSnapshot {
    // Nothing was ever collected: nothing is created either.
    guard summary != nil || FileManager.default.fileExists(atPath: database.path) else { return snapshot }
    return try pass { _ in }
  }

  /// Looks through all folders and reads what is new. Rebuilding reads every log again from its start;
  /// what only the index knows, because the log is gone, is kept.
  public func scan(rebuild: Bool = false, priceFile: URL? = nil) throws -> UsageSnapshot {
    if let priceFile { try prices.importTable(priceFile) }
    return try pass { ledger in
      if rebuild { try ledger.startOver() }
      try collect(ledger)
    }
  }

  /// Reads what is new in files that a change was reported for.
  func update(_ changed: Set<URL>) throws -> UsageSnapshot {
    try pass { ledger in
      var logs = [LogFile]()
      withoutDownloads {
        for url in changed { if let file = allowed.lazy.compactMap({ $0.file(at: url) }).first { logs.append(file) } }
      }
      try read(try logs.filter { try ledger.fileState($0.id) != $0.state }, into: ledger, live: true)
    }
  }

  func importPrices(_ file: URL) throws { try prices.importTable(file) }

  public func clear() throws {
    (summary, snapshot) = (nil, UsageSnapshot())
    for name in ["usage.sqlite", "usage-damaged.sqlite", UsageLedger.earlier] {
      for url in Self.suffixes.map({ files.url(name + $0) }) where FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
    }
  }

  private func pass(_ work: (UsageLedger) throws -> Void) throws -> UsageSnapshot {
    try DataDirectory.ensureDirectory(files.directory)
    snapshot.bytesRead = 0
    do {
      do { try run(work) } catch let error as SQLiteError where error.isDamage {
        try replaceDatabase()
        try run(work)
      }
    } catch {
      summary = nil  // batches already filed are added up next time
      throw error
    }
    return snapshot
  }
  private func run(_ work: (UsageLedger) throws -> Void) throws {
    let ledger = try UsageLedger(database)
    try work(ledger)
    try addUp(ledger)
  }

  /// A damaged database is set aside, until the user erases the history. A new one takes over what is
  /// still readable.
  private func replaceDatabase() throws {
    summary = nil
    let aside = files.url("usage-damaged.sqlite")
    for suffix in Self.suffixes {
      files.remove("usage-damaged.sqlite" + suffix)
      try? FileManager.default.moveItem(at: files.url("usage.sqlite" + suffix), to: files.url("usage-damaged.sqlite" + suffix))
    }
    try UsageLedger(database).salvage(aside)
  }

  // MARK: Collecting

  private func collect(_ ledger: UsageLedger) throws {
    var found = [UsageFolder](), fresh = [LogFile](), unreadable = 0
    /// Every log there is, and the tools of which some folder could not be looked through.
    var present = Set<String>(), incomplete = Set<LocalSource>()
    let known = try ledger.fileStates()
    for folder in folders {
      var info = UsageFolder(source: folder.source, place: folder.place, further: folder.further, state: .notAllowed)
      if further || !folder.further {
        let list = withoutDownloads(folder.list)
        try Task.checkCancellation()
        info.state = list.condition
        (info.files, info.skipped) = (list.files.count, list.skipped)
        unreadable += list.unreadable + (list.condition == .unreadable ? 1 : 0)
        for file in list.files {
          present.insert(file.id)
          if known[file.id] != file.state { fresh.append(file) }
        }
        if list.unreadable > 0 || list.condition == .unreadable || list.condition == .refused { incomplete.insert(folder.source) }
      }
      found.append(info)
    }
    // The newest first, so that a long first pass begins with what matters most.
    unreadable += try read(fresh.sorted { $0.modified > $1.modified }, into: ledger, live: false)
    // Their requests stay; only where reading stopped is forgotten.
    let gone = known.keys.filter { id in
      !present.contains(id) && LocalSource(rawValue: String(id.prefix { $0 != "/" })).map { !incomplete.contains($0) } ?? true
    }
    try ledger.tidy(gone: gone)
    if found != snapshot.folders || unreadable != snapshot.unreadable { snapshot.revision += 1 }
    (snapshot.folders, snapshot.unreadable, snapshot.scanned) = (found, unreadable, .now)
  }

  /// Files the logs in batches, so that stopping halfway loses little. Returns how many could not be read.
  @discardableResult
  private func read(_ logs: [LogFile], into ledger: UsageLedger, live: Bool) throws -> Int {
    guard !logs.isEmpty else { return 0 }
    var failed = 0, start = 0
    while start < logs.count {
      try ledger.begin()
      do {
        var bytes = 0, end = start
        while end < logs.count, end - start < 400, bytes < 48 << 20 {
          try Task.checkCancellation()
          do { bytes += try withoutDownloads { try LogReader.read(logs[end], into: ledger, live: live) } } catch UsageFailure.source { failed += 1 }
          end += 1
        }
        snapshot.bytesRead += bytes
        start = end
        try ledger.commit()
      } catch {
        ledger.rollback()
        throw error
      }
    }
    return failed
  }

  // MARK: Adding up

  private func addUp(_ ledger: UsageLedger) throws {
    let book = try prices.load(), calendar = Calendar.current, now = Date()
    let whole = summary == nil || ledger.renewed || snapshot.version != book.version || summary?.calendar.timeZone != calendar.timeZone
    if whole {
      var sums = UsageSummary(calendar: calendar, now: now)
      try sums.fill(ledger, book)
      summary = sums
    } else if !ledger.touched.isEmpty {
      try summary!.refresh(ledger.touched, ledger, book)
    }
    summary!.advance(to: now)
    if whole || ledger.quotasChanged { snapshot.quotas = try ledger.usageQuotas() }
    let counts = try ledger.fileCounts()
    let changed = whole || !ledger.touched.isEmpty || ledger.quotasChanged
      || counts.contains { snapshot.coverage[$0.key]?.files != $0.value.files || snapshot.coverage[$0.key]?.errors != $0.value.errors }
    guard changed, let summary else { return }

    snapshot.revision += 1
    snapshot.buckets = summary.days.values.flatMap(\.buckets.values).sorted { $0.day < $1.day }
    snapshot.hourly = summary.hours.values.flatMap(\.buckets.values).sorted { $0.day < $1.day }
    var coverage = [LocalSource: SourceCoverage](), models = [Int64: Int]()
    for part in summary.days.values {
      for (source, c) in part.coverage { coverage[source, default: SourceCoverage()].add(c) }
      models.merge(part.models, uniquingKeysWith: +)
    }
    for (source, n) in counts { (coverage[source, default: SourceCoverage()].files, coverage[source]!.errors) = (n.files, n.errors) }
    snapshot.coverage = coverage
    snapshot.files = counts.values.map(\.files).reduce(0, +)
    snapshot.errors = counts.values.map(\.errors).reduce(0, +)
    snapshot.recent = try ledger.recent(50).map { UsageDetail($0, book) }
    snapshot.prices = Self.prices(models, ledger.models, book)
    snapshot.version = book.version
    snapshot.valuation = book.valuation
    snapshot.withheldPrices = book.withheld
    snapshot.pricesUpdated = book.updated
    snapshot.hasImportedPrices = book.hasImported
    snapshot.exchange = prices.exchange
  }

  /// One row per tool, model and seller, however the tool spelled the name.
  private static func prices(_ requests: [Int64: Int], _ models: [Int64: UsageLedger.Model], _ book: PriceBook) -> [UsageModelPrice] {
    let used = requests.compactMap { n, count in models[n].map { ($0, count) } }.filter { $0.0.id != "unknown" }
    return Dictionary(grouping: used) { "\($0.0.source.rawValue)/\($0.0.id)/\($0.0.seller?.rawValue ?? "")" }.values.map { same in
      let m = same.max { ($0.1, $1.0.raw ?? "") < ($1.1, $0.0.raw ?? "") }!.0
      return UsageModelPrice(
        source: m.source, model: m.id, seller: m.seller, requests: same.map(\.1).reduce(0, +),
        price: book.price(m.source, m.id, raw: m.raw, seller: m.seller))
    }.sorted { ($0.requests, $1.id) > ($1.requests, $0.id) }
  }
}

extension UsageDetail {
  init(_ row: UsageLedger.Row, _ prices: PriceBook) {
    let e = row.event, quote = prices.quote(e)
    self.init(
      id: row.id, source: e.source, model: e.model, time: e.date, origin: e.origin ?? .unknown, tokens: e.counts.total,
      input: e.counts.input, output: e.counts.output, live: e.realtime == true, reliable: e.reliable, fresh: e.freshInput,
      cached: e.counts.cached, writes: e.counts.write, cost: quote?.amount, estimated: quote?.estimated == true, uncertain: e.uncertain)
  }
}

/// Reads one log from where the last pass stopped and files what it says.
enum LogReader {
  /// Returns the number of bytes read. Damaged lines are counted and passed over.
  static func read(_ file: LogFile, into ledger: UsageLedger, live: Bool) throws -> Int {
    guard let handle = file.open() else { throw UsageFailure.source }
    var cursor = try ledger.cursor(file.id, name: file.nameTag) ?? Cursor()
    let size = UInt64(max(file.size, 0))
    if file.isCompressed {
      try unpack(file, handle, &cursor, ledger)
    } else if file.name.hasSuffix(".json") {
      try document(file, handle, &cursor, ledger, live)
    } else {
      if cursor.offset > 0, try cursor.offset > size || handle.signature(cursor.offset) != cursor.signature { cursor = Cursor() }
      let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(min(max(size - min(cursor.offset, size), 4_096), 1 << 20)), alignment: 16)
      defer { buffer.deallocate() }
      var lines = LineCutter(at: cursor.offset), at = cursor.offset
      while true {
        let n = try handle.read(buffer, at: at)
        if n == 0 { break }
        at += UInt64(n)
        try lines.feed(UnsafeRawBufferPointer(rebasing: buffer[..<n])) { try line($0, file, &cursor, ledger, live) }
        try Task.checkCancellation()
      }
      // An unfinished last line is read again when it is complete.
      if lines.position != cursor.offset || cursor.signature.isEmpty {
        cursor.offset = lines.position
        cursor.signature = try handle.signature(cursor.offset)
      }
    }
    try ledger.save(cursor, id: file.id, source: file.folder.source, name: file.nameTag, state: file.state)
    return handle.bytesRead
  }

  /// A compressed log is final. Mostly everything in it was read before it was compressed.
  private static func unpack(_ file: LogFile, _ handle: LogHandle, _ cursor: inout Cursor, _ ledger: UsageLedger) throws {
    do {
      if let content = try ZstdDecoder.Header(handle.read(18)).content, content > 0, cursor.offset == content { return }
      cursor = Cursor()
      var lines = LineCutter(), head = Data(), tail = Data()
      try ZstdDecoder.decode({ try handle.read($0, at: $1) }) { bytes in
        try lines.feed(bytes) { try line($0, file, &cursor, ledger, false) }
        if head.count < LogHandle.head { head += bytes.prefix(LogHandle.head - head.count) }
        tail = Data((tail + bytes.suffix(LogHandle.tail)).suffix(LogHandle.tail))
        try Task.checkCancellation()
      }
      try lines.finish { try line($0, file, &cursor, ledger, false) }
      (cursor.offset, cursor.signature) = (lines.position, LogHandle.signature(head: head, tail: tail))
    } catch is ZstdDecoder.Failure { cursor.errors += 1 }
  }

  /// One JSON document that is written anew with every message.
  private static func document(_ file: LogFile, _ handle: LogHandle, _ cursor: inout Cursor, _ ledger: UsageLedger, _ live: Bool) throws {
    cursor = Cursor()
    guard file.size < 64 << 20 else {
      cursor.errors = 1
      return
    }
    try handle.read(Int(file.size)).withUnsafeBytes { if !$0.isEmpty { try line($0, file, &cursor, ledger, live) } }
  }

  private static func line(_ bytes: UnsafeRawBufferPointer?, _ file: LogFile, _ cursor: inout Cursor, _ ledger: UsageLedger, _ live: Bool) throws {
    guard let bytes else {
      cursor.errors += 1
      return
    }
    let source = file.folder.source
    guard LineFilter.matters(bytes, source) else { return }
    try autoreleasepool {
      var readings = [UsageReading](), limits = [QuotaReading]()
      let before = (cursor.thread, cursor.ancestors.count)
      do {
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes.baseAddress!), count: bytes.count, deallocator: .none)
        guard let root = try JSONSerialization.jsonObject(with: data) as? Fields else { throw UsageFailure.malformed }
        switch source {
        case .claude, .cowork: readings = try ClaudeCodeUsageProvider.readings(root, source: source)
        case .codex:
          limits = CodexUsageProvider.quotas(root, cursor: cursor)
          readings = try CodexUsageProvider.reading(root, cursor: &cursor).map { [$0] } ?? []
        case .gemini: readings = try GeminiUsageProvider.readings(root, cursor: &cursor)
        case .antigravity: readings = try AntigravityUsageProvider.reading(root, conversation: file.conversation).map { [$0] } ?? []
        }
      } catch { cursor.errors += 1 }
      for limit in limits { ledger.file(limit) }
      if source == .codex, cursor.thread != before.0 || cursor.ancestors.count != before.1 {
        for thread in [cursor.thread].compactMap({ $0 }) + cursor.ancestors { try ledger.file(thread) }
      }
      for r in readings { try ledger.file(r, live: live && abs(r.event.date.timeIntervalSinceNow) <= 120) }
    }
  }
}
