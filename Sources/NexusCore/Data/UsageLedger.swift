import Foundation

/// The usage database: one row per request with its counts, time and model, how Codex threads relate,
/// where reading of each log stopped, and what providers said about limits. Never any text, and never a
/// path or id as the tools wrote it.
///
/// A row is a fact and stays. Whether it counts is a verdict, drawn from the facts alone (`settle`), so
/// it can change when another log explains it, and does not depend on the order logs are read in.
final class UsageLedger {
  enum Verdict: Int64 { case counts = 0, doubtful = 1, replay = 2 }

  /// Schema 3 (1.6.0): plain columns instead of JSON, verdicts instead of deleted rows.
  static let version: Int64 = 3
  /// What the database looked like before it was converted, until the user erases the history.
  static let earlier = "usage-old.sqlite"
  private static let schema = """
    CREATE TABLE IF NOT EXISTS models(
      n INTEGER PRIMARY KEY, source TEXT NOT NULL, raw TEXT NOT NULL, seller TEXT NOT NULL, id TEXT NOT NULL,
      UNIQUE(source, raw, seller));
    CREATE TABLE IF NOT EXISTS requests(
      n INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, model INTEGER NOT NULL, date REAL NOT NULL,
      input INTEGER, output INTEGER, cached INTEGER, write INTEGER, reasoning INTEGER, total INTEGER,
      short INTEGER, long INTEGER, context INTEGER, searches INTEGER, modes INTEGER NOT NULL,
      origin TEXT, label TEXT, live INTEGER NOT NULL, sure INTEGER NOT NULL, verdict INTEGER NOT NULL,
      current INTEGER NOT NULL, step TEXT, thread INTEGER, state TEXT, base TEXT, role INTEGER NOT NULL);
    CREATE INDEX IF NOT EXISTS requests_date ON requests(date);
    CREATE INDEX IF NOT EXISTS requests_step ON requests(step) WHERE step IS NOT NULL AND thread IS NOT NULL;
    CREATE INDEX IF NOT EXISTS requests_state ON requests(state) WHERE state IS NOT NULL;
    CREATE INDEX IF NOT EXISTS requests_base ON requests(base) WHERE base IS NOT NULL;
    CREATE INDEX IF NOT EXISTS requests_role ON requests(thread) WHERE role != 0;
    CREATE INDEX IF NOT EXISTS requests_former ON requests(input, output) WHERE thread=0 AND current=0;
    CREATE TABLE IF NOT EXISTS threads(
      n INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, parent INTEGER, begun REAL, used INTEGER NOT NULL DEFAULT 0);
    CREATE INDEX IF NOT EXISTS threads_parent ON threads(parent) WHERE parent IS NOT NULL;
    CREATE TABLE IF NOT EXISTS files(
      id TEXT PRIMARY KEY, source TEXT NOT NULL, name TEXT NOT NULL, size INTEGER NOT NULL, mtime REAL NOT NULL,
      errors INTEGER NOT NULL, data BLOB NOT NULL);
    CREATE INDEX IF NOT EXISTS files_name ON files(name);
    CREATE TABLE IF NOT EXISTS quotas(
      key TEXT PRIMARY KEY, source TEXT NOT NULL, pool TEXT NOT NULL, name TEXT, span INTEGER NOT NULL,
      value REAL NOT NULL, resets REAL, plan TEXT, since REAL NOT NULL, until REAL NOT NULL);
    """

  struct Model: Sendable {
    var source: LocalSource
    var id: String
    var raw: String?
    var seller: Vendor?
  }

  private let db: SQLiteConnection
  private var statements = [String: SQLiteStatement]()
  private(set) var models = [Int64: Model]()
  private var modelNumbers = [String: Int64]()
  private var threads = [String: Int64]()
  /// Quarter hours whose rows changed. No time zone cuts a day anywhere else.
  private(set) var touched = Set<Int>()
  /// The rows were converted from an older version, or everything has to be summed up again.
  private(set) var renewed = false
  private var quotas = [String: (QuotaReading, since: Date, until: Date)]()
  private(set) var quotasChanged = false

  convenience init(_ url: URL) throws { try self.init(path: url.path) }
  init(path: String) throws {
    db = try SQLiteConnection(path: path)
    DataDirectory.restrictFile(URL(fileURLWithPath: path))
    try db.execute("PRAGMA secure_delete=ON")
    let version = try number("PRAGMA user_version")
    guard version <= Self.version else { throw UsageFailure.source }  // written by a newer app: hands off
    if version < Self.version { try migrate(path) }
    try loadModels()
  }

  private func statement(_ sql: String) throws -> SQLiteStatement {
    if let known = statements[sql] { return known }
    let new = try db.prepare(sql)
    statements[sql] = new
    return new
  }
  /// Runs a query and leaves no statement open, which would keep the file locked.
  @discardableResult
  private func rows<T>(_ sql: String, _ values: [SQLiteValue] = [], _ read: (SQLiteStatement) throws -> T) throws -> [T] {
    let s = try statement(sql).bind(values)
    defer { s.reset() }
    var out = [T]()
    while try s.step() { out.append(try read(s)) }
    return out
  }
  private func first<T>(_ sql: String, _ values: [SQLiteValue], _ read: (SQLiteStatement) throws -> T) throws -> T? {
    let s = try statement(sql).bind(values)
    defer { s.reset() }
    return try s.step() ? try read(s) : nil
  }
  private func run(_ sql: String, _ values: [SQLiteValue] = []) throws {
    let s = try statement(sql).bind(values)
    defer { s.reset() }
    try s.run()
  }
  private func number(_ sql: String) throws -> Int64 { try first(sql, []) { $0.int(0) } ?? 0 }

  // MARK: Batches

  func begin() throws { try db.execute("BEGIN IMMEDIATE") }
  func commit() throws {
    try settle()
    try saveQuotas()
    try db.execute("COMMIT")
  }
  func rollback() {
    try? db.execute("ROLLBACK")
    // What was looked up in the lost batch may not exist.
    (modelNumbers, threads, models) = ([:], [:], [:])
    try? loadModels()
    (pending, relinked, quotas, used, watched) = ([], [], [:], [:], nil)
  }

  /// Every log is read again from its start. Rows keep standing until their line confirms them, and those
  /// whose log is gone stay as they are.
  func startOver() throws {
    try db.transaction {
      try run("UPDATE requests SET current=0")
      try run("DELETE FROM files")
    }
  }

  // MARK: Files

  struct FileState: Sendable, Equatable {
    var size: Int64
    var mtime: Double
  }
  func fileStates() throws -> [String: FileState] {
    Dictionary(
      try rows("SELECT id, size, mtime FROM files") { ($0.text(0) ?? "", FileState(size: $0.int(1), mtime: $0.double(2))) },
      uniquingKeysWith: { a, _ in a })
  }
  func fileState(_ id: String) throws -> FileState? {
    try first("SELECT size, mtime FROM files WHERE id=?", [.text(id)]) { FileState(size: $0.int(0), mtime: $0.double(1)) }
  }
  /// Where reading stopped. A log that was compressed, unpacked or rewritten has a new id but the same
  /// name; whether it also has the same content is for the signature to say. Unreadable state means
  /// starting over, which is always safe.
  func cursor(_ id: String, name: String) throws -> Cursor? {
    let own = try first("SELECT data FROM files WHERE id=?", [.text(id)]) { $0.blob(0) }.flatMap { $0 }
    let data = try own ?? first("SELECT data FROM files WHERE name=? ORDER BY mtime DESC LIMIT 1", [.text(name)]) { $0.blob(0) }.flatMap { $0 }
    return data.flatMap { try? JSONDecoder().decode(Cursor.self, from: $0) }
  }
  func save(_ cursor: Cursor, id: String, source: LocalSource, name: String, state: FileState) throws {
    try run(
      "INSERT OR REPLACE INTO files VALUES(?,?,?,?,?,?,?)",
      [
        .text(id), .text(source.rawValue), .text(name), .int(state.size), .double(state.mtime), .int(Int64(cursor.errors)),
        .blob(try JSONEncoder().encode(cursor)),
      ])
  }
  /// After a complete pass: logs that no longer exist, and limits too old to tell anything.
  func tidy(gone: [String], now: Date = .now) throws {
    let old = now.addingTimeInterval(-Self.quotaMemory).timeIntervalSince1970
    let expired = try first("SELECT 1 FROM quotas WHERE until<? LIMIT 1", [.double(old)]) { _ in true } == true
    guard !gone.isEmpty || expired else { return }
    try db.transaction {
      for id in gone { try run("DELETE FROM files WHERE id=?", [.text(id)]) }
      if expired { try run("DELETE FROM quotas WHERE until<?", [.double(old)]) }
    }
    if expired { quotasChanged = true }
  }
  /// How long reported limits are kept.
  static let quotaMemory: TimeInterval = 90 * 86_400
  func fileCounts() throws -> [LocalSource: (files: Int, errors: Int)] {
    var out = [LocalSource: (files: Int, errors: Int)]()
    try rows("SELECT source, count(*), sum(errors) FROM files GROUP BY source") { s in
      if let source = LocalSource(rawValue: s.text(0) ?? "") { out[source] = (Int(s.int(1)), Int(s.int(2))) }
    }
    return out
  }

  // MARK: Requests

  private struct Stored {
    var n: Int64
    var date: Double
    var input, output, cached, write, total: Int64?
    var sure: Bool, role: Int64, live: Bool, current: Bool
    var step: String?, modes: Int64, thread: Int64?, model: Int64, origin: String?
  }
  private func stored(_ id: String) throws -> Stored? {
    try first(
      "SELECT n,date,input,output,cached,write,total,sure,role,live,current,step,modes,thread,model,origin FROM requests WHERE id=?", [.text(id)]
    ) { s in
      Stored(
        n: s.int(0), date: s.double(1), input: s.optional(2), output: s.optional(3), cached: s.optional(4), write: s.optional(5),
        total: s.optional(6), sure: s.int(7) != 0, role: s.int(8), live: s.int(9) != 0, current: s.int(10) != 0, step: s.text(11),
        modes: s.int(12), thread: s.optional(13), model: s.int(14), origin: s.text(15))
    }
  }

  /// Files what one line says. Reading the same line again changes nothing.
  func file(_ r: UsageReading, live: Bool) throws {
    var live = live
    if let half = r.lineage?.replaces {
      // The usage event of a response known from its record: one row for both.
      if let old = try stored(digest(Data(half.utf8))) {
        live = live || old.live
        try run("DELETE FROM requests WHERE n=?", [.int(old.n)])
        touch(old.date)
      }
    }
    try file(r, live)
    if let gap = r.lineage?.gap {
      var rest = r
      rest.key += "|gap"
      rest.step = nil
      rest.event.counts = gap
      rest.event.uncertain = true
      rest.lineage = CodexLineage(
        thread: r.lineage?.thread, state: r.lineage?.state.map { $0 + "|gap" }, role: r.lineage?.role.intersection(.copied) ?? [])
      try file(rest, live)
    }
  }

  private func file(_ r: UsageReading, _ live: Bool) throws {
    var id = digest(Data(r.key.utf8))
    var old = try stored(id)
    if let step = r.step, let holder = old, let other = holder.step, other != step {
      // Two answers of an endpoint that does not number them uniquely. The plain id always belongs to
      // the same one of them, whichever was read first.
      let own = digest(Data((r.key + "|" + step).utf8)), known = try stored(own)
      if known == nil, step < other {
        try run("UPDATE requests SET id=? WHERE n=?", [.text(digest(Data((r.key + "|" + other).utf8))), .int(holder.n)])
        old = nil
      } else {
        (id, old) = (own, known)
      }
    }
    let e = r.event, c = e.counts, line = r.lineage
    let role = Int64(line?.role.rawValue ?? 0)
    let sure = !(e.uncertain && line?.role.contains(.inherited) != true)
    let thread: Int64? = e.source == .codex ? try line?.thread.map(number(ofThread:)) ?? 0 : nil
    let values: [SQLiteValue] = [
      .int(try number(of: e)), .double(e.date.timeIntervalSince1970), .int(c.input), .int(c.output), .int(c.cached), .int(c.write),
      .int(c.reasoning), .int(c.total), .int(e.shortWrite), .int(e.longWrite), .int(e.context), .int(e.searches),
      .int(Int64(e.modes.rawValue)), .text(e.origin?.rawValue), .text(e.rawOrigin),
    ]
    let evidence: [SQLiteValue] = [.text(r.step), .int(thread), .text(line?.state), .text(line?.base), .int(role)]
    let verdict: Verdict = e.uncertain ? .doubtful : .counts
    guard let old else {
      try run(
        "INSERT INTO requests(id,model,date,input,output,cached,write,reasoning,total,short,long,context,searches,modes,origin,label,live,sure,verdict,current,step,thread,state,base,role) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,1,?,?,?,?,?)",
        [.text(id)] + values + [.int(live ? 1 : 0), .int(sure ? 1 : 0), .int(verdict.rawValue)] + evidence)
      touch(e.date.timeIntervalSince1970)
      if thread != nil { try notice(db.lastID, r, thread!, role) }
      return
    }
    guard try replaces(old, r, sure: sure, role: role, thread: thread) else {
      // The same request as before; a repeated line can still know more about it.
      let modes = old.modes | Int64(e.modes.rawValue)
      if (old.step == nil && r.step != nil) || modes != old.modes || !old.current {
        try run("UPDATE requests SET step=COALESCE(step,?), modes=?, current=1 WHERE n=?", [.text(r.step), .int(modes), .int(old.n)])
        if modes != old.modes { touch(old.date) }
      }
      return
    }
    try run(
      "UPDATE requests SET model=?,date=?,input=?,output=?,cached=?,write=?,reasoning=?,total=?,short=?,long=?,context=?,searches=?,modes=?,origin=?,label=?,live=?,sure=?,verdict=?,current=1,step=?,thread=?,state=?,base=?,role=? WHERE n=?",
      // A row from an older version keeps how it was captured; that cannot be read again.
      values + [.int(old.live || (live && old.current) ? 1 : 0), .int(sure ? 1 : 0), .int(verdict.rawValue)] + evidence + [.int(old.n)])
    touch(old.date)
    touch(e.date.timeIntervalSince1970)
    if thread != nil { try notice(old.n, r, thread!, role) }
  }

  /// Whether a line knows better than the row its request already has. A total order, so the same row
  /// wins whatever comes first.
  private func replaces(_ old: Stored, _ r: UsageReading, sure: Bool, role: Int64, thread: Int64?) throws -> Bool {
    let c = r.event.counts
    let output = Int64(c.output ?? 0), before = old.output ?? 0
    if !old.current {
      // Written by an older version, or to be checked again. A Codex line says all there is to say.
      if r.lineage != nil || r.event.source == .codex { return true }
      // For Claude another prompt size means the row was made from another request or from a first guess;
      // so may the same one be, where ids are not unique and older versions did not tell them apart.
      if r.isWeak && old.step == nil { return true }
      let prompt = [c.input, c.cached, c.write].compactMap { $0 }.reduce(0, +)
      let known = [old.input, old.cached, old.write].compactMap { $0 }.reduce(0, +)
      return Int64(prompt) != known || output >= before
    }
    if sure != old.sure { return sure }
    if role != old.role { return role == 0 || (old.role != 0 && role < old.role) }
    // Later lines of a streamed response have produced more output. The input may be a first guess.
    if output != before { return output > before }
    let total = Int64(c.total ?? 0)
    if total != old.total ?? 0 { return total > old.total ?? 0 }
    let date = r.event.date.timeIntervalSince1970
    if date != old.date { return date < old.date }
    // The same line in several logs: which one it is filed under must not depend on what is read first.
    let mine = [r.lineage?.thread ?? "", r.event.source.rawValue, r.event.origin?.rawValue ?? ""]
    let other = [try old.thread.flatMap(self.thread) ?? "", models[old.model]?.source.rawValue ?? "", old.origin ?? ""]
    return mine != other && mine.lexicographicallyPrecedes(other)
  }
  private func thread(_ n: Int64) throws -> String? { try first("SELECT id FROM threads WHERE n=?", [.int(n)]) { $0.text(0) }.flatMap { $0 } }

  private func touch(_ date: Double) { touched.insert(Int((date / 900).rounded(.down))) }

  private func loadModels() throws {
    for (n, source, raw, seller, id) in try rows("SELECT n,source,raw,seller,id FROM models", [], {
      ($0.int(0), $0.text(1) ?? "", $0.text(2) ?? "", $0.text(3) ?? "", $0.text(4) ?? "")
    }) {
      guard let tool = LocalSource(rawValue: source) else { continue }
      // How a name is read may improve with a new version; the logged name is kept for that.
      let now = ModelRef.parse(raw)?.id ?? "unknown"
      if now != id {
        try run("UPDATE models SET id=? WHERE n=?", [.text(now), .int(n)])
        renewed = true
      }
      models[n] = Model(source: tool, id: now, raw: raw == now ? nil : raw, seller: seller.isEmpty ? nil : Vendor(rawValue: seller))
      modelNumbers["\(source)|\(raw)|\(seller)"] = n
    }
  }

  private func number(of e: UsageEvent) throws -> Int64 {
    let raw = e.rawModel ?? e.model, seller = e.seller?.rawValue ?? ""
    let key = "\(e.source.rawValue)|\(raw)|\(seller)"
    if let n = modelNumbers[key] { return n }
    try run("INSERT INTO models(source,raw,seller,id) VALUES(?,?,?,?)", [.text(e.source.rawValue), .text(raw), .text(seller), .text(e.model)])
    let n = db.lastID
    models[n] = Model(source: e.source, id: e.model, raw: e.rawModel, seller: e.seller)
    modelNumbers[key] = n
    return n
  }

  // MARK: Threads

  private func number(ofThread id: String) throws -> Int64 {
    if let n = threads[id] { return n }
    var n = try first("SELECT n FROM threads WHERE id=?", [.text(id)]) { $0.int(0) }
    if n == nil {
      try run("INSERT INTO threads(id) VALUES(?)", [.text(id)])
      n = db.lastID
    }
    threads[id] = n!
    return n!
  }

  /// What a log says about a thread and where it came from. Several logs may each know a part.
  func file(_ thread: CodexThread) throws {
    let n = try number(ofThread: thread.id)
    let parent = try thread.parent.map(number(ofThread:))
    let (known, begun) = try first("SELECT parent, begun FROM threads WHERE n=?", [.int(n)]) { ($0.optional(0), $0.isNull(1) ? nil : $0.double(1)) } ?? (nil, nil)
    let start = [begun, thread.begun?.timeIntervalSince1970].compactMap { $0 }.min()
    // Two logs that disagree about the parent: always the same one, whichever came first.
    var from = known ?? parent
    if let known, let parent, known != parent, let a = try self.thread(known), thread.parent! < a { from = parent }
    guard from != known || start != begun else { return }
    try run("UPDATE threads SET parent=?, begun=? WHERE n=?", [.int(from), .double(start), .int(n)])
    relinked.insert(n)
  }

  // MARK: Verdicts

  private var pending = Set<Int64>()
  /// Threads whose relations changed, or whose own log appeared.
  private var relinked = Set<Int64>()
  /// Whether a thread's own log has been read.
  private var used = [Int64: Bool]()
  /// Totals that rows in need of an explanation have, or start from. Loaded when many rows are filed at
  /// once; for a few it is quicker to ask the database.
  private var watched: Set<String>?
  private var asked = 0

  private func mayExplain(_ state: String) throws -> Bool {
    if let watched { return watched.contains(state) }
    asked += 1
    if asked < 200 { return true }
    var all = Set<String>()
    try rows("SELECT state, base FROM requests WHERE role!=0") { s in
      if let state = s.text(0) { all.insert(state) }
      if let base = s.text(1) { all.insert(base) }
    }
    watched = all
    return all.contains(state)
  }
  private func isUsed(_ thread: Int64) throws -> Bool {
    if let known = used[thread] { return known }
    let known = try first("SELECT used FROM threads WHERE n=?", [.int(thread)]) { $0.int(0) != 0 } ?? false
    used[thread] = known
    return known
  }

  /// Remembers which rows a new one can explain, or needs explained.
  private func notice(_ n: Int64, _ r: UsageReading, _ thread: Int64, _ role: Int64) throws {
    if thread != 0, try !isUsed(thread) {
      try run("UPDATE threads SET used=1 WHERE n=?", [.int(thread)])
      used[thread] = true
      relinked.insert(thread)
    }
    if let step = r.step {
      let same = try rows("SELECT n FROM requests WHERE step=? AND thread IS NOT NULL", [.text(step)]) { $0.int(0) }
      if same.count > 1 { pending.formUnion(same) }
    }
    if role != 0 {
      pending.insert(n)
      if let state = r.lineage?.state { watched?.insert(state) }
      if let base = r.lineage?.base { watched?.insert(base) }
    }
    if let state = r.lineage?.state, try mayExplain(state) {
      pending.formUnion(try rows("SELECT n FROM requests WHERE state=? AND role!=0", [.text(state)]) { $0.int(0) })
      pending.formUnion(try rows("SELECT n FROM requests WHERE base=?", [.text(state)]) { $0.int(0) })
    }
  }

  /// What a verdict is based on. None of it changes with other rows, so it does not matter either which
  /// row is looked at first.
  private struct Facts {
    var n: Int64, id: String, date: Double, verdict: Int64
    var step: String?, thread: Int64, state: String?, base: String?
    var role: CodexLineage.Role, sure: Bool, input: Int64?, output: Int64?

    static let columns = "n,id,date,verdict,step,thread,state,base,role,sure,input,output"
    init(_ s: SQLiteStatement) {
      (n, id, date, verdict) = (s.int(0), s.text(1) ?? "", s.double(2), s.int(3))
      (step, thread, state, base) = (s.text(4), s.int(5), s.text(6), s.text(7))
      (role, sure, input, output) = (.init(rawValue: Int(s.int(8))), s.int(9) != 0, s.optional(10), s.optional(11))
    }
    func isBefore(_ other: Facts) -> Bool { (date, id) < (other.date, other.id) }
  }

  /// Looked up once per batch.
  private struct Lookups {
    var ancestors = [Int64: [Int64]](), begun = [Int64: Double?](), states = [String: [Facts]](), steps = [String: Int64]()
  }

  /// Draws the verdict on every row that something new could concern.
  private func settle() throws {
    for n in relinked {
      pending.formUnion(
        try rows(
          "WITH RECURSIVE d(n) AS (SELECT ? UNION SELECT t.n FROM threads t JOIN d ON t.parent=d.n) SELECT r.n FROM d JOIN requests r ON r.thread=d.n WHERE r.role!=0",
          [.int(n)]) { $0.int(0) })
    }
    var known = Lookups()
    for n in pending {
      // Only Codex rows depend on others. The number of a deleted row can meanwhile be that of another tool's.
      guard let r = try first("SELECT \(Facts.columns) FROM requests WHERE n=? AND thread IS NOT NULL", [.int(n)], Facts.init) else { continue }
      let verdict = try verdict(r, &known).rawValue
      if verdict != r.verdict {
        try run("UPDATE requests SET verdict=? WHERE n=?", [.int(verdict), .int(n)])
        touch(r.date)
      }
    }
    (pending, relinked) = ([], [])
  }

  private func verdict(_ r: Facts, _ known: inout Lookups) throws -> Verdict {
    let plain: Verdict = r.sure ? .counts : .doubtful
    // The provider numbers its responses: the same number is the same request, another one is another.
    if let step = r.step {
      let best = try known.steps[step] ?? first(
        "SELECT n FROM requests WHERE step=? AND thread IS NOT NULL ORDER BY sure DESC, role=0 DESC, date, id LIMIT 1", [.text(step)]
      ) { $0.int(0) }
      known.steps[step] = best
      if best != r.n { return .replay }
    }
    guard !r.role.isEmpty else { return plain }
    let line = try ancestors(r.thread, &known)
    // The moment a thread began ends what it can have taken over.
    let limit = try begun(r.thread, &known).map { $0 + CodexUsageProvider.copyWindow } ?? .greatestFiniteMagnitude
    // Whether an ancestor's own log is missing. Rows of older versions do not name their thread and
    // response, so they can be that ancestor's.
    let isGone = try !line.allSatisfy(isUsed)
    if r.step != nil {
      guard isGone, let state = r.state else { return plain }
      let old = try (reached(state, &known) + former(state, r)).contains {
        $0.n != r.n && $0.thread == 0 && $0.step == nil && $0.input == r.input && $0.output == r.output && $0.date <= limit
      }
      return old ? .replay : plain
    }
    if let state = r.state {
      let peers = try (reached(state, &known) + former(state, r)).filter { $0.n != r.n }
      // Other lines with this total that also state the same last request, where this one states any.
      let twins = r.base == nil ? peers : peers.filter { $0.input == r.input && $0.output == r.output }
      if line.isEmpty {
        // A log that goes on where another one ended starts by repeating its last line.
        if twins.contains(where: { $0.role.isEmpty && $0.date <= r.date }) { return .replay }
        // Two such logs with the same line: a repetition or two equal requests, nobody can tell.
        if twins.contains(where: { !$0.role.isEmpty && $0.isBefore(r) }) { return .doubtful }
      } else {
        // The total an ancestor had reached before this thread began: its line, taken over.
        if twins.contains(where: { (line.contains($0.thread) || isGone && $0.thread == 0) && $0.date <= limit }) { return .replay }
        if r.role.contains(.copied) {
          if isGone {
            // The ancestor's requests are known from copies alone. One copy counts.
            for other in peers where other.role.contains(.copied) && other.isBefore(r) {
              if try ancestors(other.thread, &known).last == line.last { return .replay }
            }
          }
          if !r.role.contains(.inherited) { return plain }
        }
      }
    }
    // The point it starts from is known, so it is a request of its own.
    if let base = r.base, try reached(base, &known).contains(where: { $0.n != r.n }) { return plain }
    return .doubtful
  }

  /// Every line after which the running total was this. Rows taken over from 1.5 have its digest.
  private func reached(_ state: String, _ known: inout Lookups) throws -> [Facts] {
    if let rows = known.states[state] { return rows }
    let rows = try rows("SELECT \(Facts.columns) FROM requests WHERE state IN (?,?)", [.text(state), .text(digest(Data(state.utf8)))], Facts.init)
    known.states[state] = rows
    return rows
  }
  /// Rows of versions before 1.6 whose log has not been read again. Most of them do not name their total,
  /// but their key was made from it and from their time, so a total can be tested against it.
  private func former(_ state: String, _ r: Facts) throws -> [Facts] {
    guard let total = Counts(state: state) else { return [] }
    return try rows(
      "SELECT \(Facts.columns) FROM requests WHERE thread=0 AND current=0 AND input IS ? AND output IS ?", [.int(r.input), .int(r.output)], Facts.init
    ).filter { $0.id == digest(Data(CodexUsageProvider.key($0.date, total).utf8)) }
  }
  private func begun(_ thread: Int64, _ known: inout Lookups) throws -> Double? {
    if let date = known.begun[thread] { return date }
    let date = try first("SELECT begun FROM threads WHERE n=?", [.int(thread)]) { $0.isNull(0) ? nil : $0.double(0) }.flatMap { $0 }
    known.begun[thread] = .some(date)
    return date
  }
  /// Parent, grandparent and so on.
  private func ancestors(_ thread: Int64, _ known: inout Lookups) throws -> [Int64] {
    if let line = known.ancestors[thread] { return line }
    var line = [Int64](), next = thread
    while line.count < 64, let parent = try first("SELECT parent FROM threads WHERE n=?", [.int(next)], { $0.optional(0) }).flatMap({ $0 }),
      parent != thread, !line.contains(parent)
    {
      line.append(parent)
      next = parent
    }
    known.ancestors[thread] = line
    return line
  }

  // MARK: Reading

  struct Row {
    /// Only for single requests, not when everything is added up.
    var id = ""
    /// Row of the model table.
    var model: Int64
    var event: UsageEvent
    var verdict: Verdict
  }
  private static let columns =
    "id,model,date,input,output,cached,write,reasoning,total,short,long,context,searches,modes,origin,label,live,verdict,sure"

  /// Every row of a stretch of time, or all of them.
  func each(from: Date? = nil, to: Date? = nil, _ body: (Row) throws -> Void) throws {
    let sql = "SELECT \(Self.columns) FROM requests" + (from == nil ? "" : " WHERE date>=? AND date<?")
    let s = try statement(sql).bind(from.map { [.double($0.timeIntervalSince1970), .double((to ?? .distantFuture).timeIntervalSince1970)] } ?? [])
    defer { s.reset() }
    while try s.step() { if let row = row(s) { try body(row) } }
  }
  /// The newest requests, one by one.
  func recent(_ limit: Int) throws -> [Row] {
    try rows("SELECT \(Self.columns) FROM requests WHERE verdict<2 ORDER BY date DESC, id LIMIT ?", [.int(Int64(limit))]) { s in
      row(s).map { row in
        var row = row
        row.id = s.text(0) ?? ""
        return row
      }
    }.compactMap { $0 }
  }

  private func row(_ s: SQLiteStatement) -> Row? {
    let number = s.int(1)
    guard let model = models[number], let verdict = Verdict(rawValue: s.int(17)) else { return nil }
    func value(_ column: Int32) -> Int? { s.optional(column).map(Int.init) }
    var e = UsageEvent(
      origin: s.text(14).flatMap(UsageOrigin.init), realtime: s.int(16) != 0, source: model.source, model: model.id,
      date: Date(timeIntervalSince1970: s.double(2)),
      counts: Counts(input: value(3), output: value(4), cached: value(5), write: value(6), reasoning: value(7), total: value(8)),
      shortWrite: value(9), longWrite: value(10), uncertain: verdict == .doubtful, rawOrigin: s.text(15), rawModel: model.raw,
      seller: model.seller)
    e.context = value(11)
    e.searches = value(12)
    e.modes = UsageModes(rawValue: Int(s.int(13)))
    return Row(model: number, event: e, verdict: verdict)
  }

  // MARK: Limits

  func file(_ q: QuotaReading) {
    guard q.date.timeIntervalSinceNow > -Self.quotaMemory else { return }
    if let old = quotas[q.key] {
      quotas[q.key] = (q.date > old.until ? q : old.0, min(old.since, q.date), max(old.until, q.date))
    } else {
      quotas[q.key] = (q, q.date, q.date)
    }
  }
  private func saveQuotas() throws {
    for (key, (q, since, until)) in quotas {
      try run(
        """
        INSERT INTO quotas VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(key) DO UPDATE SET
          resets=CASE WHEN excluded.until>until THEN excluded.resets ELSE resets END, name=COALESCE(excluded.name,name),
          since=MIN(since,excluded.since), until=MAX(until,excluded.until)
        """,
        [
          .text(key), .text(q.source.rawValue), .text(q.pool), .text(q.name), .int(Int64(q.window)), .double(q.value),
          .double(q.resets?.timeIntervalSince1970), .text(q.plan), .double(since.timeIntervalSince1970), .double(until.timeIntervalSince1970),
        ])
    }
    if !quotas.isEmpty { quotasChanged = true }
    quotas = [:]
  }
  func usageQuotas() throws -> [UsageQuota] {
    typealias Item = (source: String, pool: String, name: String?, window: Int64, span: QuotaSpan)
    let all: [Item] = try rows("SELECT source,pool,name,span,value,resets,plan,since,until FROM quotas ORDER BY until") { s in
      (
        s.text(0) ?? "", s.text(1) ?? "", s.text(2), s.int(3),
        QuotaSpan(
          since: Date(timeIntervalSince1970: s.double(7)), until: Date(timeIntervalSince1970: s.double(8)), value: s.double(4),
          resets: s.isNull(5) ? nil : Date(timeIntervalSince1970: s.double(5)), plan: s.text(6))
      )
    }
    return Dictionary(grouping: all) { "\($0.source)|\($0.pool)|\($0.window)" }.values.compactMap { items in
      guard let last = items.last, let source = LocalSource(rawValue: last.source) else { return nil }
      return UsageQuota(
        source: source, pool: last.pool, name: items.last { $0.name != nil }?.name, window: last.window > 0 ? Int(last.window) : nil,
        history: items.map(\.span))
    }
    .sorted { ($0.source.rawValue, $0.isCredits ? 1 : 0, $0.pool, $0.window ?? 0) < ($1.source.rawValue, $1.isCredits ? 1 : 0, $1.pool, $1.window ?? 0) }
  }

  // MARK: Damage

  /// Takes over what can still be read of a damaged database, oldest rows first: those are the ones
  /// whose logs may be gone by now. The logs that exist are read again and confirm or replace the rest.
  func salvage(_ damaged: URL) {
    guard let old = try? SQLiteConnection(path: damaged.path),
      let version = try? old.prepare("PRAGMA user_version"), (try? version.step()) == true, version.int(0) == Self.version
    else { return }
    for table in ["models", "threads", "requests", "quotas"] {
      try? db.transaction {
        let from = try old.prepare("SELECT * FROM \(table) ORDER BY rowid"), columns = from.columnCount
        let put = try db.prepare("INSERT OR IGNORE INTO \(table) VALUES(\(Array(repeating: "?", count: Int(columns)).joined(separator: ",")))")
        while (try? from.step()) == true { try? put.bind((0..<columns).map(from.value)).run() }
      }
    }
    try? db.execute("UPDATE requests SET current=0; DELETE FROM requests WHERE model NOT IN (SELECT n FROM models)")
    (modelNumbers, models) = ([:], [:])
    try? loadModels()
    renewed = true
  }

  // MARK: Older versions

  /// 1.2 to 1.5 kept each event as JSON. Rows are converted at once and keep how they were captured;
  /// every log that still exists is then read again, which fills in what those versions left out.
  private func migrate(_ path: String) throws {
    struct Old: Decodable {
      var origin: UsageOrigin?, realtime: Bool?, source: LocalSource, model: String, date: Date, counts: Counts
      var shortWrite: Int?, longWrite: Int?, uncertain: Bool, rawOrigin: String?
    }
    let filled = try number("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='events'") > 0
    if filled {
      // There is no way back from here, and these rows may be all that is left of logs that are gone.
      let copy = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent(Self.earlier)
      try? FileManager.default.removeItem(at: copy)
      try db.prepare("VACUUM INTO ?").bind([.text(copy.path)]).run()
      DataDirectory.restrictFile(copy)
    }
    try db.transaction {
      try db.execute(Self.schema)
      if filled {
        let decoder = JSONDecoder()
        for (id, blob) in try rows("SELECT id, data FROM events", [], { ($0.text(0), $0.blob(1)) }) {
          guard let id, let old = blob.flatMap({ try? decoder.decode(Old.self, from: $0) }) else { continue }
          var c = old.counts
          if c.isEmpty { continue }  // the marker of a full context window, once taken for a request
          var (short, long) = (old.shortWrite, old.longWrite)
          if old.source == .claude {
            (c.cached, c.write) = (c.cached ?? 0, c.write ?? 0)
            if c.total == nil, let i = c.input, let o = c.output { c.total = i + o + c.cached! + c.write! }
          } else if let write = c.write, write > 0, short == nil {
            (short, long) = (write, 0)
          }
          let ref = ModelRef.parse(old.model)
          let event = UsageEvent(source: old.source, model: ref?.id ?? "unknown", date: old.date, counts: c, rawModel: ref.flatMap { $0.raw == $0.id ? nil : $0.raw })
          try run(
            "INSERT OR IGNORE INTO requests(id,model,date,input,output,cached,write,reasoning,total,short,long,modes,origin,label,live,sure,verdict,current,thread,role) VALUES(?,?,?,?,?,?,?,?,?,?,?,0,?,?,?,?,?,0,?,0)",
            [
              .text(id), .int(try number(of: event)), .double(old.date.timeIntervalSince1970), .int(c.input), .int(c.output), .int(c.cached),
              .int(c.write), .int(c.reasoning), .int(c.total), .int(short), .int(long), .text(old.origin?.rawValue), .text(old.rawOrigin),
              .int(old.realtime == true ? 1 : 0), .int(old.uncertain ? 0 : 1), .int((old.uncertain ? Verdict.doubtful : .counts).rawValue),
              old.source == .codex ? .int(0) : .null,
            ])
        }
        statements = [:]
        try db.execute("DROP TABLE events")
      }
      if try number("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='codex_states'") > 0 {
        try db.execute("UPDATE requests SET state=c.state FROM codex_states c WHERE c.event=requests.id")
      }
      try db.execute(
        """
        DROP TABLE IF EXISTS cursors; DROP TABLE IF EXISTS codex_states; DROP TABLE IF EXISTS codex_inherited; DROP TABLE IF EXISTS meta;
        PRAGMA user_version=\(Self.version);
        """)
    }
    (modelNumbers, models) = ([:], [:])
    renewed = true
  }
}

extension Counts {
  init(input: Int?, output: Int?, cached: Int?, write: Int?, reasoning: Int?, total: Int?) {
    (self.input, self.output, self.cached) = (input, output, cached)
    (self.write, self.reasoning, self.total) = (write, reasoning, total)
  }
}
