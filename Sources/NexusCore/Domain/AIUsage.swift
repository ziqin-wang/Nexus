import Foundation

public struct AIUsageRecord: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var tool: String
    public var date: Date
    public var requests: Int?
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var activeMinutes: Double?
    public var provenance: DataProvenance
    public var note: String

    public init(id: UUID = UUID(), tool: String, date: Date, requests: Int? = nil, inputTokens: Int? = nil, outputTokens: Int? = nil, activeMinutes: Double? = nil, provenance: DataProvenance, note: String = "") {
        self.id = id
        self.tool = tool
        self.date = date
        self.requests = requests
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.activeMinutes = activeMinutes
        self.provenance = provenance
        self.note = note
    }

    public var totalTokens: Int? {
        switch (inputTokens, outputTokens) {
        case (nil, nil): nil
        default: (inputTokens ?? 0) + (outputTokens ?? 0)
        }
    }

    public func validated() throws -> AIUsageRecord {
        var copy = self
        copy.tool = try InputValidator.displayName(tool, field: "Tool", maxLength: 60)
        for v in [requests, inputTokens, outputTokens].compactMap({ $0 }) where v < 0 || v > 10_000_000_000 {
            throw ValidationError.outOfRange("Usage")
        }
        if let m = activeMinutes, m < 0 || m > 1_440 { throw ValidationError.outOfRange("Minutes") }
        copy.note = try InputValidator.optionalText(note, field: "Note", maxLength: 300)
        return copy
    }
}

public enum ResetSchedule: Codable, Sendable, Hashable {
    case none
    case daily(hour: Int, minute: Int)
    case weekly(weekday: Int, hour: Int)
    case monthly(day: Int)
    case fixed(Date)

    public var title: String {
        switch self {
        case .none:
            return L("No reset")
        case .daily(let h, let m):
            return L("Daily at %@", String(format: "%02d:%02d", h, m))
        case .weekly(let wd, let h):
            let symbols = NXLocalization.shared.calendar.weekdaySymbols
            let name = symbols.indices.contains(wd - 1) ? symbols[wd - 1] : "\(wd)"
            return L("Weekly · %@ %@", name, String(format: "%02d:00", h))
        case .monthly(let d):
            return L("Monthly on day %@", d)
        case .fixed(let date):
            return L("On %@", NXFormat.dateTime(date))
        }
    }
}

/// A quota the user tracks. `limit`/`used` carry provenance; nothing is inferred.
public struct AIQuota: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var tool: String
    public var label: String
    public var unit: String
    public var limit: Double?
    public var used: Double?
    public var provenance: DataProvenance
    public var reset: ResetSchedule
    public var updatedAt: Date?
    public var note: String

    public init(id: UUID = UUID(), tool: String, label: String, unit: String = "requests", limit: Double? = nil, used: Double? = nil, provenance: DataProvenance, reset: ResetSchedule = .none, updatedAt: Date? = nil, note: String = "") {
        self.id = id
        self.tool = tool
        self.label = label
        self.unit = unit
        self.limit = limit
        self.used = used
        self.provenance = provenance
        self.reset = reset
        self.updatedAt = updatedAt
        self.note = note
    }
}
