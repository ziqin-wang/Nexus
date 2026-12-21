import Foundation

/// The minute records on disk: one JSON line per minute, one file per UTC day
/// (`2026-12-21.jsonl`), in the workspace folder with owner-only permissions. About 130 KB a day,
/// a little over 1 MB for the eight days kept. Nothing in a record identifies a network.
///
/// Appends are buffered and written in small batches, so a crash loses at most the minutes since
/// the last flush. A torn or unreadable line is skipped, never fatal.
public final class NetworkHistoryArchive: @unchecked Sendable {
    public let folder: URL
    private let lock = NSLock()
    private var pending: [NetworkMinute] = []

    public init(folder: URL) {
        self.folder = folder
    }

    /// Records within `NetworkHistory.retention` of `now`, oldest first. Older day files are deleted.
    public func load(now: Date) -> [NetworkMinute] {
        let cutoff = now.addingTimeInterval(-NetworkHistory.retention)
        var minutes: [NetworkMinute] = []
        for (day, url) in dayFiles() {
            guard day.addingTimeInterval(86_400) > cutoff else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            guard let data = try? Data(contentsOf: url), data.count < 8_000_000 else { continue }
            minutes += Self.decode(data).filter { $0.start >= cutoff && $0.start <= now.addingTimeInterval(120) }
        }
        minutes.sort { $0.start < $1.start }
        // One record per minute: a repeated minute (written twice around a crash) keeps the first.
        var seen = Set<Int64>()
        return minutes.filter { seen.insert(Int64($0.start.timeIntervalSince1970)).inserted }
    }

    /// Deletes day files that ended more than `NetworkHistory.retention` before `now`.
    public func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-NetworkHistory.retention)
        for (day, url) in dayFiles() where day.addingTimeInterval(86_400) <= cutoff {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func append(_ minute: NetworkMinute) {
        lock.withLock { pending.append(minute) }
    }

    public var hasPending: Bool { lock.withLock { !pending.isEmpty } }

    /// Writes the buffered minutes. Failures are dropped: the records stay in memory for the session.
    public func flush() {
        let batch = lock.withLock { () -> [NetworkMinute] in
            defer { pending = [] }
            return pending
        }
        guard !batch.isEmpty else { return }
        do {
            try DataDirectory.ensureDirectory(folder)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            for (day, group) in Dictionary(grouping: batch, by: { Self.dayName($0.start) }).sorted(by: { $0.key < $1.key }) {
                var data = Data()
                for m in group.sorted(by: { $0.start < $1.start }) {
                    data.append(try encoder.encode(m))
                    data.append(0x0A)
                }
                try Self.append(data, to: folder.appendingPathComponent(day + ".jsonl"))
            }
        } catch {
            NXLog.app.error("Network history not written: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Deletes every stored record, and anything still waiting to be written.
    public func erase() {
        lock.withLock { pending = [] }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Bytes on disk.
    public func size() -> Int64 {
        dayFiles().reduce(0) { sum, f in
            sum + Int64((try? f.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    // MARK: Files

    private func dayFiles() -> [(day: Date, url: URL)] {
        let names = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return names.compactMap { url in
            guard url.pathExtension == "jsonl", let day = Self.day(url.deletingPathExtension().lastPathComponent) else { return nil }
            return (day, url)
        }
        .sorted { $0.day < $1.day }
    }

    private static func append(_ data: Data, to url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: url, options: .atomic)
            DataDirectory.restrictFile(url)
        }
    }

    /// Whole file first (one decode); line by line if any line is damaged.
    static func decode(_ data: Data) -> [NetworkMinute] {
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        var joined = Data("[".utf8)
        for (i, line) in lines.enumerated() {
            if i > 0 { joined.append(0x2C) }
            joined.append(contentsOf: line)
        }
        joined.append(0x5D)
        let decoder = JSONDecoder()
        if let all = try? decoder.decode([NetworkMinute].self, from: joined) { return all }
        return lines.compactMap { try? decoder.decode(NetworkMinute.self, from: Data($0)) }
    }

    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    static func dayName(_ date: Date) -> String {
        let d = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
    }

    static func day(_ name: String) -> Date? {
        let parts = name.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
