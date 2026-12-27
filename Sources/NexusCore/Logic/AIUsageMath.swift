import Foundation

public struct DailyUsage: Sendable, Equatable, Identifiable {
    public var day: Date
    public var tool: String
    public var tokens: Int
    public var requests: Int
    public var minutes: Double
    public var id: String { "\(day.timeIntervalSince1970)-\(tool)" }
}

public struct ToolSummary: Sendable, Equatable, Identifiable {
    public var tool: String
    public var requests: Int
    public var tokens: Int
    public var minutes: Double
    public var provenances: Set<DataProvenance>
    public var lastActivity: Date?
    public var id: String { tool }
}

/// What remains of a quota: `known` from the provider's own figures, `userTracked` from figures typed in
/// or imported. Any other source, a missing figure or a reset since then leaves it `unknown`.
public enum QuotaRemaining: Sendable, Equatable {
    case known(remaining: Double, fraction: Double)
    case userTracked(remaining: Double, fraction: Double)
    case unknown(reason: String)
}

public enum AIUsageMath {
    public static func daily(_ records: [AIUsageRecord], days: Int, now: Date, calendar: Calendar = .current) -> [DailyUsage] {
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -(days - 1), to: today) else { return [] }
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        var map: [String: DailyUsage] = [:]
        for r in records where r.date >= start && r.date < end {
            let day = calendar.startOfDay(for: r.date)
            let key = "\(day.timeIntervalSince1970)-\(r.tool)"
            var u = map[key] ?? DailyUsage(day: day, tool: r.tool, tokens: 0, requests: 0, minutes: 0)
            u.tokens += r.totalTokens ?? 0
            u.requests += r.requests ?? 0
            u.minutes += r.activeMinutes ?? 0
            map[key] = u
        }
        return map.values.sorted { ($0.day, $0.tool) < ($1.day, $1.tool) }
    }

    public static func weekly(_ records: [AIUsageRecord], weeks: Int, now: Date, calendar: Calendar = .current) -> [DailyUsage] {
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start,
              let start = calendar.date(byAdding: .weekOfYear, value: -(weeks - 1), to: thisWeek) else { return [] }
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        var map: [String: DailyUsage] = [:]
        for r in records where r.date >= start && r.date < end {
            guard let week = calendar.dateInterval(of: .weekOfYear, for: r.date)?.start else { continue }
            let key = "\(week.timeIntervalSince1970)-\(r.tool)"
            var u = map[key] ?? DailyUsage(day: week, tool: r.tool, tokens: 0, requests: 0, minutes: 0)
            u.tokens += r.totalTokens ?? 0
            u.requests += r.requests ?? 0
            u.minutes += r.activeMinutes ?? 0
            map[key] = u
        }
        return map.values.sorted { ($0.day, $0.tool) < ($1.day, $1.tool) }
    }

    /// The last `days` days including today: the same days as `daily`.
    public static func summaries(_ records: [AIUsageRecord], days: Int, now: Date, calendar: Calendar = .current) -> [ToolSummary] {
        let today = calendar.startOfDay(for: now)
        guard let since = calendar.date(byAdding: .day, value: -(days - 1), to: today), let end = calendar.date(byAdding: .day, value: 1, to: today) else { return [] }
        var map: [String: ToolSummary] = [:]
        for r in records where r.date >= since && r.date < end {
            var s = map[r.tool] ?? ToolSummary(tool: r.tool, requests: 0, tokens: 0, minutes: 0, provenances: [], lastActivity: nil)
            s.requests += r.requests ?? 0
            s.tokens += r.totalTokens ?? 0
            s.minutes += r.activeMinutes ?? 0
            s.provenances.insert(r.provenance)
            s.lastActivity = max(s.lastActivity ?? .distantPast, r.date)
            map[r.tool] = s
        }
        return map.values.sorted { $0.tokens > $1.tokens }
    }

    /// Whether the quota started over after its figures were entered.
    public static func isOutdated(_ q: AIQuota, now: Date, calendar: Calendar = .current) -> Bool {
        guard let entered = q.updatedAt, let reset = nextReset(q.reset, after: entered, calendar: calendar) else { return false }
        return reset <= now
    }

    public static func remaining(_ q: AIQuota, now: Date = Date(), calendar: Calendar = .current) -> QuotaRemaining {
        guard let limit = q.limit, limit > 0 else { return .unknown(reason: L("No limit recorded")) }
        guard let used = q.used else { return .unknown(reason: L("Usage against this quota is unknown")) }
        if isOutdated(q, now: now, calendar: calendar) { return .unknown(reason: L("The quota was reset after these figures were entered")) }
        let rem = max(0, limit - used)
        switch q.provenance {
        case .official:
            return .known(remaining: rem, fraction: rem / limit)
        case .manualEntry, .imported:
            return .userTracked(remaining: rem, fraction: rem / limit)
        case .localStatistics, .estimated, .unknown, .simulated:
            return .unknown(reason: L("%@ figures cannot establish server-side remaining quota", q.provenance.title))
        }
    }

    public static func nextReset(_ schedule: ResetSchedule, after now: Date, calendar: Calendar = .current) -> Date? {
        switch schedule {
        case .none:
            return nil
        case .daily(let h, let m):
            return calendar.nextDate(after: now, matching: DateComponents(hour: h, minute: m), matchingPolicy: .nextTime)
        case .weekly(let wd, let h):
            return calendar.nextDate(after: now, matching: DateComponents(hour: h, minute: 0, weekday: wd), matchingPolicy: .nextTime)
        case .monthly(let d):
            return calendar.nextDate(after: now, matching: DateComponents(day: min(28, max(1, d)), hour: 0), matchingPolicy: .nextTime)
        case .fixed(let date):
            return date > now ? date : nil
        }
    }

    /// Parses `date,tool,requests,input_tokens,output_tokens,minutes[,provenance][,note]`.
    /// Invalid rows are skipped and counted, never guessed.
    public static func parseCSV(_ text: String, defaultProvenance: DataProvenance = .imported) -> (records: [AIUsageRecord], skipped: Int) {
        var records: [AIUsageRecord] = []
        var skipped = 0
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate]
        // A bare date means that day here, not in Greenwich.
        iso.timeZone = .current
        let isoFull = ISO8601DateFormatter()
        for (i, raw) in text.split(whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if i == 0, f.first?.lowercased() == "date" { continue }
            guard f.count >= 2, let date = iso.date(from: f[0]) ?? isoFull.date(from: f[0]) else { skipped += 1; continue }
            func int(_ k: Int) -> Int? { f.count > k && !f[k].isEmpty ? Int(f[k]) : nil }
            let minutes = f.count > 5 && !f[5].isEmpty ? Double(f[5]) : nil
            var provenance = defaultProvenance
            if f.count > 6, let p = DataProvenance(rawValue: f[6]), p != .simulated { provenance = p }
            let record = AIUsageRecord(tool: f[1], date: date, requests: int(2), inputTokens: int(3), outputTokens: int(4), activeMinutes: minutes, provenance: provenance, note: f.count > 7 ? f[7] : "")
            if let valid = try? record.validated() { records.append(valid) } else { skipped += 1 }
        }
        return (records, skipped)
    }
}
