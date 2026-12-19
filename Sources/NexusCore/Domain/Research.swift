import Foundation

public enum ResearchStatus: String, Codable, Sendable, CaseIterable, Hashable {
    case planned, queued, running, paused, completed, failed, cancelled

    public var title: String { L(rawValue.capitalized) }

    public var isActive: Bool { self == .running || self == .queued || self == .paused }
    public var isFinished: Bool { self == .completed || self == .failed || self == .cancelled }

    /// Columns shown on the board.
    public static let boardColumns: [ResearchStatus] = [.planned, .queued, .running, .completed, .failed]
}

public enum LogSource: Codable, Sendable, Hashable {
    case none
    /// A local file the user selected. Read only on explicit request.
    case localFile(path: String)
    /// A remote path recorded for reference. NEXUS does not fetch remote logs.
    case remoteReference(String)

    public var title: String {
        switch self {
        case .none: L("None")
        case .localFile(let p): (p as NSString).lastPathComponent
        case .remoteReference(let s): s
        }
    }
}

public struct ResearchMetric: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var value: String
    public var id: String { name }

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

public struct ResearchTask: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var project: String
    public var serverID: UUID?
    public var gpuIndices: [Int]
    public var status: ResearchStatus
    public var createdAt: Date
    public var startedAt: Date?
    public var endedAt: Date?
    /// User estimate, used for progress display and simulation.
    public var expectedDuration: TimeInterval?
    public var notes: String
    public var logSource: LogSource
    public var resultSummary: String
    public var metrics: [ResearchMetric]
    public var tags: [String]

    public init(id: UUID = UUID(), name: String, project: String, serverID: UUID? = nil, gpuIndices: [Int] = [], status: ResearchStatus = .planned, createdAt: Date = Date(), startedAt: Date? = nil, endedAt: Date? = nil, expectedDuration: TimeInterval? = nil, notes: String = "", logSource: LogSource = .none, resultSummary: String = "", metrics: [ResearchMetric] = [], tags: [String] = []) {
        self.id = id
        self.name = name
        self.project = project
        self.serverID = serverID
        self.gpuIndices = gpuIndices
        self.status = status
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.expectedDuration = expectedDuration
        self.notes = notes
        self.logSource = logSource
        self.resultSummary = resultSummary
        self.metrics = metrics
        self.tags = tags
    }

    public func runtime(now: Date) -> TimeInterval? {
        guard let start = startedAt else { return nil }
        return max(0, (endedAt ?? now).timeIntervalSince(start))
    }

    /// Progress estimate from elapsed vs expected time. nil when unknowable.
    public func estimatedProgress(now: Date) -> Double? {
        if status == .completed { return 1 }
        guard status == .running || status == .paused, let expected = expectedDuration, expected > 0, let rt = runtime(now: now) else { return nil }
        return min(0.99, rt / expected)
    }

    public func validated() throws -> ResearchTask {
        var copy = self
        copy.name = try InputValidator.displayName(name, field: "Experiment name", maxLength: 120)
        copy.project = try InputValidator.displayName(project.isEmpty ? "General" : project, field: "Project", maxLength: 60)
        copy.notes = try InputValidator.optionalText(notes, field: "Notes", maxLength: 10_000)
        copy.resultSummary = try InputValidator.optionalText(resultSummary, field: "Result", maxLength: 5_000)
        copy.tags = try tags.map(InputValidator.tag)
        if case .localFile(let p) = logSource { copy.logSource = .localFile(path: try InputValidator.filePath(p)) }
        if case .remoteReference(let r) = logSource { copy.logSource = .remoteReference(try InputValidator.optionalText(r, field: "Log reference", maxLength: 500)) }
        copy.gpuIndices = Array(Set(gpuIndices.filter { (0...63).contains($0) })).sorted()
        if let s = startedAt, let e = endedAt, e < s { throw ValidationError.outOfRange("End time") }
        return copy
    }
}
