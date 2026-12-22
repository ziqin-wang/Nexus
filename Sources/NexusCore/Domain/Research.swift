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

/// A named value: a metric an experiment reported, or a parameter it ran with.
public struct ResearchMetric: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var value: String
    public var id: String { name }

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }

    /// The value as a number when it is one: "0.913", "91.3%", "41k", "3e-4".
    public var number: Double? {
        var text = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        var scale = 1.0
        if let last = text.last, let s = ["%": 1, "k": 1e3, "K": 1e3, "M": 1e6, "B": 1e9][last] {
            scale = s
            text.removeLast()
        }
        guard let v = Double(text), v.isFinite else { return nil }
        return v * scale
    }

    public var isPercent: Bool { value.trimmingCharacters(in: .whitespaces).hasSuffix("%") }
}

/// What an experiment said about the thing it was meant to test.
public enum ResearchVerdict: String, Codable, Sendable, CaseIterable, Hashable {
    case confirmed, rejected, unclear

    public var title: String {
        switch self {
        case .confirmed: L("Confirmed")
        case .rejected: L("Rejected")
        case .unclear: L("Unclear")
        }
    }
}

/// One experiment. `project` names the project it belongs to.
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
    /// What was learned. An experiment that ended without one is waiting to be analysed.
    public var resultSummary: String
    public var metrics: [ResearchMetric]
    public var tags: [String]
    // Added in 1.5; optional so older files keep loading.
    /// What this experiment is meant to find out.
    public var purpose: String?
    public var params: [ResearchMetric]?
    public var verdict: ResearchVerdict?
    // Added in 1.5.1.
    /// Since when it is paused, and how long earlier pauses took: neither counts as running time.
    public var pausedAt: Date?
    public var pausedSeconds: TimeInterval?

    public init(id: UUID = UUID(), name: String, project: String, serverID: UUID? = nil, gpuIndices: [Int] = [], status: ResearchStatus = .planned, createdAt: Date = Date(), startedAt: Date? = nil, endedAt: Date? = nil, expectedDuration: TimeInterval? = nil, notes: String = "", logSource: LogSource = .none, resultSummary: String = "", metrics: [ResearchMetric] = [], tags: [String] = [], purpose: String? = nil, params: [ResearchMetric]? = nil, verdict: ResearchVerdict? = nil) {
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
        self.purpose = purpose
        self.params = params
        self.verdict = verdict
    }

    /// Time spent running, without pauses. nil before it has started.
    public func runtime(now: Date) -> TimeInterval? {
        guard let start = startedAt, status != .planned, status != .queued else { return nil }
        return max(0, (endedAt ?? pausedAt ?? now).timeIntervalSince(start) - (pausedSeconds ?? 0))
    }

    /// Progress estimate from elapsed vs expected time. nil when unknowable.
    public func estimatedProgress(now: Date) -> Double? {
        if status == .completed { return 1 }
        guard status == .running || status == .paused, let expected = expectedDuration, expected > 0, let rt = runtime(now: now) else { return nil }
        return min(0.99, rt / expected)
    }

    /// Still marked as running although the expected time is over: it has probably ended.
    public func isPastEstimate(now: Date) -> Bool {
        guard status == .running, let expected = expectedDuration, expected > 0, let rt = runtime(now: now) else { return false }
        return rt >= expected
    }

    /// Ended, but nothing was written down about it yet.
    public var needsAnalysis: Bool {
        (status == .completed || status == .failed) && verdict == nil && resultSummary.isEmpty
    }

    /// The last time something happened to it.
    public var lastActivity: Date { [createdAt, startedAt, endedAt].compactMap { $0 }.max() ?? createdAt }

    public func metric(_ name: String) -> ResearchMetric? { metrics.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
    public func param(_ name: String) -> ResearchMetric? { params?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }

    public func validated() throws -> ResearchTask {
        var copy = self
        copy.name = try InputValidator.displayName(name, field: "Experiment name", maxLength: 120)
        copy.project = try InputValidator.displayName(project.isEmpty ? "General" : project, field: "Project", maxLength: 60)
        copy.notes = try InputValidator.optionalText(notes, field: "Notes", maxLength: 10_000)
        copy.resultSummary = try InputValidator.optionalText(resultSummary, field: "Result", maxLength: 5_000)
        let why = try InputValidator.optionalText(purpose ?? "", field: "Purpose", maxLength: 1_000)
        copy.purpose = why.isEmpty ? nil : why
        copy.params = params.flatMap { $0.isEmpty ? nil : $0 }
        copy.tags = try tags.map(InputValidator.tag)
        if case .localFile(let p) = logSource { copy.logSource = .localFile(path: try InputValidator.filePath(p)) }
        if case .remoteReference(let r) = logSource { copy.logSource = .remoteReference(try InputValidator.optionalText(r, field: "Log reference", maxLength: 500)) }
        copy.gpuIndices = Array(Set(gpuIndices.filter { (0...63).contains($0) })).sorted()
        if let s = startedAt, let e = endedAt, e < s { throw ValidationError.outOfRange("End time") }
        return copy
    }
}
