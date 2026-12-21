import Foundation

// Phase 2B: how good the network is, measured. Nothing is sent until the user turns quality
// checks on. A round sends one ICMP echo to the router and one TCP handshake, with no payload, to
// each reference target the user confirmed. Results stay in memory. Grades use fixed thresholds
// (below); there is no adaptive baseline.

/// A reference the user confirmed: an address or host name and a TCP port (443 by default).
public struct QualityTarget: Sendable, Hashable, Identifiable {
    public var host: String
    public var port: Int

    public init(host: String, port: Int = 443) {
        self.host = host
        self.port = port
    }

    public var id: String { display }
    public var display: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }
    /// As typed: the port only when it is not 443.
    public var inputText: String { port == 443 ? host : display }
    /// A literal address needs no name lookup before the handshake.
    public var isAddress: Bool { InputValidator.isIPv4(host) || InputValidator.isIPv6(host) }

    /// Shown in the confirmation, editable, and contacted only after the user confirms.
    public static let suggested = [QualityTarget(host: "1.1.1.1"), QualityTarget(host: "8.8.8.8")]
    public static let maximum = 3

    /// Parses "host", "host:port", "[v6]:port" or a bare IPv6 address.
    public static func parse(_ raw: String) throws -> QualityTarget {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var host = s
        var port = 443
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
            host = String(s[s.index(after: s.startIndex)..<close])
            let rest = s[s.index(after: close)...]
            if rest.hasPrefix(":") { port = try InputValidator.port(String(rest.dropFirst())) } else if !rest.isEmpty { throw ValidationError.invalidHost }
        } else if s.filter({ $0 == ":" }).count == 1, let colon = s.firstIndex(of: ":") {
            host = String(s[..<colon])
            port = try InputValidator.port(String(s[s.index(after: colon)...]))
        }
        return QualityTarget(host: try InputValidator.host(host), port: port)
    }

    /// Comma, space or newline separated; one to three distinct targets.
    public static func parseList(_ raw: String) throws -> [QualityTarget] {
        let parts = raw.split(whereSeparator: { $0 == "," || $0 == "，" || $0.isWhitespace }).map(String.init)
        var out: [QualityTarget] = []
        for p in parts {
            let t = try parse(p)
            if !out.contains(t) { out.append(t) }
        }
        guard !out.isEmpty else { throw ValidationError.empty("Reference targets") }
        guard out.count <= maximum else { throw ValidationError.outOfRange("Reference targets") }
        return out
    }
}

/// What one check produced.
public enum QualityOutcome: Sendable, Equatable {
    case answered(ms: Double)
    /// Sent, and no answer before the timeout.
    case noAnswer
    /// Could not be completed for a local reason: no route, refused, permission, name lookup.
    case failed

    public var latency: Double? { if case .answered(let ms) = self { ms } else { nil } }
}

/// One round of checks, tagged with the attachment (`NetworkSnapshot.epoch`) it ran on.
public struct QualityRound: Sendable, Equatable {
    public var at: Date
    public var epoch: Int
    /// Nil when the router was not checked in this round.
    public var router: QualityOutcome?
    /// In the order of the targets.
    public var targets: [QualityOutcome]

    public init(at: Date, epoch: Int, router: QualityOutcome?, targets: [QualityOutcome]) {
        self.at = at
        self.epoch = epoch
        self.router = router
        self.targets = targets
    }

    /// The round's internet result: the fastest answer among the targets. Unanswered only when
    /// no target answered, so one unreachable reference does not count against the internet.
    public var internet: QualityOutcome? {
        guard !targets.isEmpty else { return nil }
        if let best = targets.compactMap(\.latency).min() { return .answered(ms: best) }
        return targets.contains(.noAnswer) ? .noAnswer : .failed
    }

    public func outcome(_ lane: QualityLane) -> QualityOutcome? {
        lane == .router ? router : internet
    }
}

public enum QualityLane: String, Sendable, CaseIterable {
    case router, internet

    public var title: String { self == .router ? L("Router") : L("Internet") }
}

/// Latency and answers over a set of checks.
public struct QualityStats: Sendable, Equatable {
    public var attempts: Int
    public var answered: Int
    public var median: Double?
    public var p95: Double?
    /// Mean difference between consecutive answers.
    public var jitter: Double?

    public init(_ outcomes: [QualityOutcome]) {
        attempts = outcomes.count
        let answers = outcomes.compactMap(\.latency)
        answered = answers.count
        let sorted = answers.sorted()
        median = Self.percentile(sorted, 0.5)
        p95 = Self.percentile(sorted, 0.95)
        jitter = answers.count >= 2 ? zip(answers, answers.dropFirst()).map { abs($1 - $0) }.reduce(0, +) / Double(answers.count - 1) : nil
    }

    public var unansweredShare: Double { attempts > 0 ? Double(attempts - answered) / Double(attempts) : 0 }

    static func percentile(_ sorted: [Double], _ p: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let rank = p * Double(sorted.count - 1)
        let lo = Int(rank.rounded(.down)), hi = Int(rank.rounded(.up))
        return sorted[lo] + (sorted[hi] - sorted[lo]) * (rank - Double(lo))
    }
}

/// A fixed, documented scale. The worse of latency and unanswered share decides.
public enum QualityGrade: Int, Sendable, Comparable {
    case degraded, fair, good

    /// Router (local network): median up to 20 ms good, up to 60 ms fair.
    /// Internet: median up to 60 ms good, up to 150 ms fair.
    /// Unanswered checks: under 5 % good, under 20 % fair.
    public init(_ lane: QualityLane, _ stats: QualityStats) {
        let (good, fair) = lane == .router ? (20.0, 60.0) : (60.0, 150.0)
        let latency: QualityGrade = switch stats.median {
        case .some(let m) where m <= good: .good
        case .some(let m) where m <= fair: .fair
        default: .degraded
        }
        let share = stats.unansweredShare
        let answers: QualityGrade = share < 0.05 ? .good : (share < 0.2 ? .fair : .degraded)
        self = min(latency, answers)
    }

    public var title: String {
        switch self {
        case .good: L("Good")
        case .fair: L("Fair")
        case .degraded: L("Degraded")
        }
    }

    public static func < (l: QualityGrade, r: QualityGrade) -> Bool { l.rawValue < r.rawValue }

    public static func scale(_ lane: QualityLane) -> String {
        lane == .router
            ? L("Fixed scale: median up to 20 ms good, up to 60 ms fair; fewer than 5% unanswered good, fewer than 20% fair.")
            : L("Fixed scale: median up to 60 ms good, up to 150 ms fair; fewer than 5% unanswered good, fewer than 20% fair.")
    }
}

/// Why a lane is not being checked right now.
public enum QualityPause: Sendable, Equatable {
    case notConnected, asleep, waitingForSystem
    /// The default route goes through a tunnel, so the listed router is the tunnel's.
    case routerBehindTunnel
    case noRouter
    /// Through a tunnel, handshakes finished faster than `NetworkQualityChecker.localAnswerCeiling`:
    /// the tunnel software on this Mac completed them itself, so they say nothing about the internet.
    case answeredOnThisMac

    public var title: String {
        switch self {
        case .notConnected: L("Not connected")
        case .asleep: L("Asleep")
        case .waitingForSystem: L("Waiting for the system")
        case .routerBehindTunnel: L("Not checked through a tunnel")
        case .noRouter: L("No IPv4 router to check")
        case .answeredOnThisMac: L("Not measurable through this tunnel")
        }
    }
}

/// What one lane shows now.
public enum QualityReading: Sendable, Equatable {
    case off
    case paused(QualityPause)
    /// On, and nothing measured on this network yet.
    case measuring
    /// The router never answered an echo on this network. Many routers ignore them; this says
    /// nothing about the internet.
    case silent
    case measured(QualityStats, QualityGrade)

    public var stats: QualityStats? { if case .measured(let s, _) = self { s } else { nil } }
    public var grade: QualityGrade? { if case .measured(_, let g) = self { g } else { nil } }
}

/// Everything the views need, for the current network and the last `window` seconds.
public struct NetworkQualitySummary: Sendable, Equatable {
    public struct TargetResult: Sendable, Equatable, Identifiable {
        public var target: QualityTarget
        public var stats: QualityStats
        public var id: String { target.id }
    }

    public var isOn: Bool
    public var router: QualityReading
    public var internet: QualityReading
    public var targets: [TargetResult]
    public var interval: TimeInterval
    public var window: TimeInterval
    /// The default route goes through a tunnel interface, so internet checks go through it too.
    public var viaTunnel: Bool

    public func reading(_ lane: QualityLane) -> QualityReading { lane == .router ? router : internet }

    public static let off = NetworkQualitySummary(isOn: false, router: .off, internet: .off, targets: [], interval: 10, window: 300, viaTunnel: false)
}

/// Checks sent, for the cost panel and the acceptance summary. Sizes are estimates: an echo and
/// its reply are about 90 bytes; a handshake with its close is about 340 bytes.
public struct QualitySent: Sendable, Equatable {
    public var since: Date?
    public var echoes = 0
    public var handshakes = 0

    public init() {}

    public var checks: Int { echoes + handshakes }
    public var estimatedBytes: Double { Double(echoes) * 90 + Double(handshakes) * 340 }

    /// Bytes per hour for one router echo and `targets` handshakes every `interval` seconds.
    public static func hourlyBytes(targets: Int, interval: TimeInterval) -> Double {
        3600 / interval * (90 + Double(targets) * 340)
    }
}
