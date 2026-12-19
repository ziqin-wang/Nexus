import Foundation

/// Time-series and event persistence.
///
/// Samples are aggregated in memory into one-minute buckets (avg/min/max) and written in
/// batched transactions, then rolled up into hourly buckets. Live charts read from in-memory
/// ring buffers; this store serves longer ranges. Retention pruning bounds disk usage.
public actor HistoryStore {
    private struct Bucket {
        var minute: Int64
        var sum: Double
        var count: Int
        var min: Double
        var max: Double
    }

    private struct Row {
        var series: String
        var ts: Int64
        var avg: Double
        var min: Double
        var max: Double
        var n: Int
    }

    private var db: SQLiteConnection?
    private var open: [String: Bucket] = [:]
    private var pending: [Row] = []
    public nonisolated let location: URL?

    /// `url == nil` keeps everything in memory (tests, or when the disk is unavailable).
    public init(url: URL?) {
        self.location = url
        do {
            if let url {
                // Create the file 0600 *before* SQLite opens it: SQLite gives the -wal and -shm
                // side files the same permissions as the main database file.
                try DataDirectory.ensureDirectory(url.deletingLastPathComponent())
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
                }
                DataDirectory.restrictFile(url)
            }
            let connection = try SQLiteConnection(path: url?.path ?? ":memory:")
            try Self.migrate(connection)
            db = connection
            if let url {
                for suffix in ["-wal", "-shm"] { DataDirectory.restrictFile(URL(fileURLWithPath: url.path + suffix)) }
            }
        } catch {
            NXLog.storage.error("History database unavailable: \(error.localizedDescription, privacy: .public)")
            db = try? SQLiteConnection(path: ":memory:")
            if let db { try? Self.migrate(db) }
        }
    }

    private static func migrate(_ db: SQLiteConnection) throws {
        try db.execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA temp_store=MEMORY;")
        try db.execute("""
        CREATE TABLE IF NOT EXISTS minute(series TEXT NOT NULL, ts INTEGER NOT NULL, avg REAL, min REAL, max REAL, n INTEGER, PRIMARY KEY(series, ts)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS hour(series TEXT NOT NULL, ts INTEGER NOT NULL, avg REAL, min REAL, max REAL, n INTEGER, PRIMARY KEY(series, ts)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS events(id TEXT PRIMARY KEY, ts REAL NOT NULL, is_read INTEGER NOT NULL DEFAULT 0, body BLOB NOT NULL);
        CREATE INDEX IF NOT EXISTS events_ts ON events(ts);
        """)
    }

    // MARK: Samples

    public func record(_ series: String, _ value: Double, at date: Date) {
        guard value.isFinite else { return }
        let minute = Int64(date.timeIntervalSince1970 / 60) * 60
        if var b = open[series] {
            if b.minute == minute {
                b.sum += value; b.count += 1
                b.min = Swift.min(b.min, value); b.max = Swift.max(b.max, value)
                open[series] = b
                return
            }
            close(series, b)
        }
        open[series] = Bucket(minute: minute, sum: value, count: 1, min: value, max: value)
    }

    public func record(_ values: [(String, Double)], at date: Date) {
        for (s, v) in values { record(s, v, at: date) }
    }

    private func close(_ series: String, _ b: Bucket) {
        pending.append(Row(series: series, ts: b.minute, avg: b.sum / Double(b.count), min: b.min, max: b.max, n: b.count))
    }

    /// Writes closed buckets. With `includeOpen`, also writes the in-progress minute (used at quit).
    public func flush(now: Date = Date(), includeOpen: Bool = false) {
        let currentMinute = Int64(now.timeIntervalSince1970 / 60) * 60
        for (series, b) in open where includeOpen || b.minute < currentMinute {
            close(series, b)
            open[series] = nil
        }
        guard !pending.isEmpty, let db else { return }
        let rows = pending
        pending.removeAll()
        do {
            try db.transaction {
                let minute = try db.prepare("INSERT OR REPLACE INTO minute(series, ts, avg, min, max, n) VALUES(?,?,?,?,?,?)")
                let hour = try db.prepare("""
                INSERT INTO hour(series, ts, avg, min, max, n) VALUES(?,?,?,?,?,?)
                ON CONFLICT(series, ts) DO UPDATE SET
                  avg = (hour.avg * hour.n + excluded.avg * excluded.n) / (hour.n + excluded.n),
                  min = MIN(hour.min, excluded.min), max = MAX(hour.max, excluded.max), n = hour.n + excluded.n
                """)
                for r in rows {
                    try minute.bind([.text(r.series), .int(r.ts), .double(r.avg), .double(r.min), .double(r.max), .int(Int64(r.n))]).run()
                    let h = (r.ts / 3_600) * 3_600
                    try hour.bind([.text(r.series), .int(h), .double(r.avg), .double(r.min), .double(r.max), .int(Int64(r.n))]).run()
                }
            }
        } catch {
            NXLog.storage.error("History flush failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Points for `series` between `from` and `to`, downsampled to `maxPoints`.
    public func query(_ series: String, from: Date, to: Date, maxPoints: Int = 240) -> [MetricPoint] {
        guard let db else { return [] }
        let span = to.timeIntervalSince(from)
        let table = span <= 2 * 86_400 ? "minute" : "hour"
        var points: [MetricPoint] = []
        do {
            let stmt = try db.prepare("SELECT ts, avg, max FROM \(table) WHERE series = ? AND ts >= ? AND ts <= ? ORDER BY ts")
            stmt.bind([.text(series), .int(Int64(from.timeIntervalSince1970)), .int(Int64(to.timeIntervalSince1970))])
            while try stmt.step() {
                points.append(MetricPoint(date: Date(timeIntervalSince1970: Double(stmt.int(0))), value: stmt.double(1), peak: stmt.double(2)))
            }
        } catch {
            NXLog.storage.error("History query failed")
        }
        // Include the in-progress minute so the newest data is visible.
        if table == "minute", let b = open[series] {
            let d = Date(timeIntervalSince1970: Double(b.minute))
            if d >= from && d <= to { points.append(MetricPoint(date: d, value: b.sum / Double(b.count), peak: b.max)) }
        }
        return SeriesMath.downsample(points, maxPoints: maxPoints)
    }

    public func prune(retention: RetentionSettings, now: Date = Date()) {
        guard let db else { return }
        let minuteCutoff = Int64(now.timeIntervalSince1970) - Int64(retention.minuteResolutionDays) * 86_400
        let hourCutoff = Int64(now.timeIntervalSince1970) - Int64(retention.hourResolutionDays) * 86_400
        let eventCutoff = now.timeIntervalSince1970 - Double(retention.eventDays) * 86_400
        do {
            try db.prepare("DELETE FROM minute WHERE ts < ?").bind([.int(minuteCutoff)]).run()
            try db.prepare("DELETE FROM hour WHERE ts < ?").bind([.int(hourCutoff)]).run()
            try db.prepare("DELETE FROM events WHERE ts < ?").bind([.double(eventCutoff)]).run()
            try db.prepare("DELETE FROM events WHERE id NOT IN (SELECT id FROM events ORDER BY ts DESC LIMIT ?)").bind([.int(Int64(retention.maxEvents))]).run()
            try db.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        } catch {
            NXLog.storage.error("History prune failed")
        }
    }

    public func removeSeries(prefix: String) {
        open = open.filter { !$0.key.hasPrefix(prefix) }
        pending.removeAll { $0.series.hasPrefix(prefix) }
        guard let db else { return }
        let pattern = prefix.replacingOccurrences(of: "%", with: "") + "%"
        try? db.prepare("DELETE FROM minute WHERE series LIKE ?").bind([.text(pattern)]).run()
        try? db.prepare("DELETE FROM hour WHERE series LIKE ?").bind([.text(pattern)]).run()
    }

    public func rowCount() -> (minute: Int, hour: Int, events: Int) {
        guard let db else { return (0, 0, 0) }
        func count(_ t: String) -> Int {
            guard let s = try? db.prepare("SELECT COUNT(*) FROM \(t)"), (try? s.step()) == true else { return 0 }
            return Int(s.int(0))
        }
        return (count("minute"), count("hour"), count("events"))
    }

    public func eraseAll() {
        open.removeAll()
        pending.removeAll()
        try? db?.execute("DELETE FROM minute; DELETE FROM hour; DELETE FROM events; VACUUM;")
    }

    // MARK: Events

    public func save(_ event: NexusEvent) {
        guard let db, let body = try? JSONFileStore.encoder().encode(event) else { return }
        try? db.prepare("INSERT OR REPLACE INTO events(id, ts, is_read, body) VALUES(?,?,?,?)")
            .bind([.text(event.id.uuidString), .double(event.date.timeIntervalSince1970), .int(event.isRead ? 1 : 0), .blob(body)]).run()
    }

    public func save(_ events: [NexusEvent]) {
        guard let db else { return }
        try? db.transaction { for e in events { save(e) } }
    }

    public func loadEvents(limit: Int = 2_000) -> [NexusEvent] {
        guard let db, let stmt = try? db.prepare("SELECT body FROM events ORDER BY ts DESC LIMIT ?") else { return [] }
        stmt.bind([.int(Int64(limit))])
        var out: [NexusEvent] = []
        let decoder = JSONFileStore.decoder()
        while (try? stmt.step()) == true {
            if let data = stmt.blob(0), let e = try? decoder.decode(NexusEvent.self, from: data) { out.append(e) }
        }
        return out
    }

    public func deleteEvents(ids: [UUID]) {
        guard let db else { return }
        try? db.transaction {
            let stmt = try db.prepare("DELETE FROM events WHERE id = ?")
            for id in ids { try stmt.bind([.text(id.uuidString)]).run() }
        }
    }

    public func deleteAllEvents() {
        try? db?.execute("DELETE FROM events")
    }
}
