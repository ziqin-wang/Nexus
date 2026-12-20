import Foundation

// MARK: - Topology

public enum NodeKind: Codable, Sendable, Hashable {
    case localDevice
    case remoteHost
    case networkService
    case endpoint
    case custom(String)

    public static let builtIn: [NodeKind] = [.localDevice, .remoteHost, .networkService, .endpoint]

    public var title: String {
        switch self {
        case .localDevice: L("Local Device")
        case .remoteHost: L("Remote Host")
        case .networkService: L("Network Service")
        case .endpoint: L("Endpoint")
        case .custom(let name): name.isEmpty ? L("Custom Node") : name
        }
    }

    public var defaultSymbol: String {
        switch self {
        case .localDevice: "laptopcomputer"
        case .remoteHost: "server.rack"
        case .networkService: "point.3.connected.trianglepath.dotted"
        case .endpoint: "scope"
        case .custom: "circle.hexagongrid"
        }
    }
}

/// Palette slot names; the UI maps them to the categorical palette so colours stay consistent.
public enum NodeTint: String, Codable, Sendable, CaseIterable, Hashable {
    case blue, orange, aqua, yellow, magenta, green, violet, red, graphite
}

public struct TopologyPoint: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

public struct TopologyNode: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var kind: NodeKind
    public var symbol: String
    public var tint: NodeTint
    public var notes: String
    public var position: TopologyPoint
    /// Optional zone used for multi-level grouping (e.g. "Site 1", "Edge").
    public var zone: String

    public init(id: UUID = UUID(), name: String, kind: NodeKind, symbol: String? = nil, tint: NodeTint = .blue, notes: String = "", position: TopologyPoint = .init(x: 0, y: 0), zone: String = "") {
        self.id = id
        self.name = name
        self.kind = kind
        self.symbol = symbol ?? kind.defaultSymbol
        self.tint = tint
        self.notes = notes
        self.position = position
        self.zone = zone
    }
}

public struct TopologyEdge: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var from: UUID
    public var to: UUID
    public var isDirected: Bool
    public var label: String

    public init(id: UUID = UUID(), from: UUID, to: UUID, isDirected: Bool = true, label: String = "") {
        self.id = id
        self.from = from
        self.to = to
        self.isDirected = isDirected
        self.label = label
    }

    public func connects(_ a: UUID, _ b: UUID) -> Bool {
        (from == a && to == b) || (!isDirected && from == b && to == a)
    }
}

public struct TopologyDocument: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var name: String
    public var nodes: [TopologyNode]
    public var edges: [TopologyEdge]

    public init(schemaVersion: Int = 1, name: String, nodes: [TopologyNode] = [], edges: [TopologyEdge] = []) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.nodes = nodes
        self.edges = edges
    }

    public func node(_ id: UUID) -> TopologyNode? { nodes.first { $0.id == id } }

    /// Removes a node and every edge that references it.
    public mutating func removeNode(_ id: UUID) {
        nodes.removeAll { $0.id == id }
        edges.removeAll { $0.from == id || $0.to == id }
    }

    /// Adds an edge unless it is a self-loop or duplicates an existing connection.
    @discardableResult
    public mutating func connect(_ from: UUID, _ to: UUID, directed: Bool = true) -> TopologyEdge? {
        guard from != to, node(from) != nil, node(to) != nil else { return nil }
        if edges.contains(where: { $0.connects(from, to) || ($0.from == from && $0.to == to) }) { return nil }
        let edge = TopologyEdge(from: from, to: to, isDirected: directed)
        edges.append(edge)
        return edge
    }
}

// MARK: - Probes

public enum ProbeKind: String, Codable, Sendable, CaseIterable, Hashable {
    case icmp, tcp, http, dns

    public var title: String {
        switch self {
        case .icmp: L("ICMP echo")
        case .tcp: L("TCP connect")
        case .http: L("HTTP(S)")
        case .dns: L("DNS lookup")
        }
    }

    public var symbol: String {
        switch self {
        case .icmp: "dot.radiowaves.left.and.right"
        case .tcp: "cable.connector"
        case .http: "globe"
        case .dns: "character.book.closed"
        }
    }
}

public enum IPFamily: String, Codable, Sendable, CaseIterable, Hashable {
    case any, ipv4, ipv6
    public var title: String {
        switch self {
        case .any: L("Any")
        case .ipv4: L("IPv4")
        case .ipv6: L("IPv6")
        }
    }
}

/// What a probe is evidence of. Determines which status it may influence.
public enum ProbeRole: String, Codable, Sendable, CaseIterable, Hashable {
    /// Can the node be reached at all?
    case reachability
    /// Is a service on the node behaving correctly?
    case service
    /// Does a user-defined request succeed end to end across a configured path?
    case endToEnd

    public var title: String {
        switch self {
        case .reachability: L("Reachability")
        case .service: L("Service health")
        case .endToEnd: L("End-to-end")
        }
    }
}

public enum ProbeScope: Codable, Sendable, Hashable {
    case node(UUID)
    /// An ordered list of node ids the user believes traffic traverses.
    case path([UUID])
    case standalone
}

public enum Comparison: String, Codable, Sendable, CaseIterable, Hashable {
    case equals, notEquals, contains, greaterThan, lessThan, exists

    public var symbol: String {
        switch self {
        case .equals: "="
        case .notEquals: "≠"
        case .contains: L("contains")
        case .greaterThan: ">"
        case .lessThan: "<"
        case .exists: L("exists")
        }
    }
}

public enum Expectation: Codable, Sendable, Hashable {
    case statusCodeIn([Int])
    case latencyBelow(milliseconds: Double)
    case bodyContains(String)
    case jsonField(path: String, comparison: Comparison, value: String)
    /// The observed value (JSON field at `path`, whole body when nil, DNS answer set for DNS)
    /// must equal the user-specified baseline.
    case matchesBaseline(path: String?)
    case resolves

    public var summary: String {
        switch self {
        case .statusCodeIn(let codes): L("Status in %@", codes.map(String.init).joined(separator: ", "))
        case .latencyBelow(let ms): L("Latency < %@ ms", Int(ms))
        case .bodyContains(let s): L("Body contains “%@”", s)
        case .jsonField(let p, let c, let v): c == .exists ? L("%@ exists", p) : "\(p) \(c.symbol) \(v)"
        case .matchesBaseline(let p): p.map { L("%@ matches baseline", $0) } ?? L("Response matches baseline")
        case .resolves: L("Name resolves")
        }
    }

    public var isBaseline: Bool { if case .matchesBaseline = self { return true }; return false }
}

public struct ProbeTarget: Codable, Sendable, Hashable {
    public var host: String
    public var port: Int?
    public var url: String?

    public init(host: String = "", port: Int? = nil, url: String? = nil) {
        self.host = host
        self.port = port
        self.url = url
    }

    public var display: String {
        if let url, !url.isEmpty { return url }
        if let port { return "\(host):\(port)" }
        return host
    }
}

public struct ProbeConfig: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var kind: ProbeKind
    public var role: ProbeRole
    public var scope: ProbeScope
    public var target: ProbeTarget
    public var ipFamily: IPFamily
    public var interval: TimeInterval
    public var timeout: TimeInterval
    public var expectations: [Expectation]
    /// Consecutive failures before the probe is declared down.
    public var failureThreshold: Int
    /// User-supplied reference value for consistency checks.
    public var baseline: String?
    /// When true, a fresh success that includes a passing baseline check counts as
    /// independent evidence that the configured path is in use.
    public var verifiesPath: Bool
    public var notify: Bool
    public var cooldownMinutes: Double
    /// Off by default. Live probes never run unless the user enables them.
    public var requiresHeader: Bool?
    public var enabled: Bool

    public init(id: UUID = UUID(), name: String, kind: ProbeKind, role: ProbeRole, scope: ProbeScope, target: ProbeTarget, ipFamily: IPFamily = .any, interval: TimeInterval = 60, timeout: TimeInterval = 5, expectations: [Expectation] = [], failureThreshold: Int = 3, baseline: String? = nil, verifiesPath: Bool = false, notify: Bool = true, cooldownMinutes: Double = 30, enabled: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.role = role
        self.scope = scope
        self.target = target
        self.ipFamily = ipFamily
        self.interval = interval
        self.timeout = timeout
        self.expectations = expectations
        self.failureThreshold = failureThreshold
        self.baseline = baseline
        self.verifiesPath = verifiesPath
        self.notify = notify
        self.cooldownMinutes = cooldownMinutes
        self.enabled = enabled
    }

    public var nodeID: UUID? { if case .node(let id) = scope { return id }; return nil }
    public var pathNodes: [UUID] { if case .path(let ids) = scope { return ids }; return [] }

    public var hasBaselineCheck: Bool { baseline != nil && expectations.contains(where: \.isBaseline) }

    public func validated() throws -> ProbeConfig {
        var copy = self
        copy.name = try InputValidator.displayName(name, field: "Check name")
        switch kind {
        case .http:
            let endpoint = try InputValidator.httpURL(target.url ?? "")
            guard endpoint.query == nil && endpoint.fragment == nil else { throw ValidationError.invalidURL }
            copy.target.url = endpoint.absoluteString
            copy.ipFamily = .any
            copy.target.host = URL(string: copy.target.url ?? "")?.host ?? ""
        case .tcp:
            copy.target.host = try InputValidator.host(target.host)
            copy.target.port = try InputValidator.port(target.port ?? 0)
        case .icmp, .dns:
            copy.target.host = try InputValidator.host(target.host)
            copy.target.port = nil
        }
        guard (5...86_400).contains(interval) else { throw ValidationError.outOfRange("Interval") }
        guard (0.5...60).contains(timeout), timeout < interval else { throw ValidationError.outOfRange("Timeout") }
        guard (1...50).contains(failureThreshold) else { throw ValidationError.outOfRange("Failure threshold") }
        if let b = baseline { copy.baseline = try InputValidator.optionalText(b, field: "Baseline", maxLength: 500) }
        if role != .endToEnd { copy.verifiesPath = false }
        return copy
    }
}

public enum ProbeOutcome: String, Codable, Sendable, Hashable {
    case success, failure, timeout, error

    public var isSuccess: Bool { self == .success }
}

public struct ProbeResult: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var probeID: UUID
    public var timestamp: Date
    /// Human-readable method, e.g. "TCP connect · IPv6".
    public var method: String
    /// Human-readable scope, e.g. "Node B" or "Node A → Node D".
    public var scopeDescription: String
    public var outcome: ProbeOutcome
    public var latencyMs: Double?
    public var statusCode: Int?
    public var observedValue: String?
    /// Failed expectations as translation keys, rendered in the active language.
    public var failures: [LocalizedText]
    public var baselineChecked: Bool
    public var baselineMatched: Bool?
    public var error: LocalizedText?
    public var simulated: Bool

    public var failedExpectations: [String] { failures.map(\.resolved) }
    public var errorMessage: String? { error?.resolved }

    public init(id: UUID = UUID(), probeID: UUID, timestamp: Date, method: String, scopeDescription: String, outcome: ProbeOutcome, latencyMs: Double? = nil, statusCode: Int? = nil, observedValue: String? = nil, failures: [LocalizedText] = [], baselineChecked: Bool = false, baselineMatched: Bool? = nil, error: LocalizedText? = nil, simulated: Bool) {
        self.id = id
        self.probeID = probeID
        self.timestamp = timestamp
        self.method = method
        self.scopeDescription = scopeDescription
        self.outcome = outcome
        self.latencyMs = latencyMs
        self.statusCode = statusCode
        self.observedValue = observedValue
        self.failures = failures
        self.baselineChecked = baselineChecked
        self.baselineMatched = baselineMatched
        self.error = error
        self.simulated = simulated
    }
}

/// Raw observation from a probe provider, before expectations are evaluated.
public struct ProbeObservation: Sendable, Equatable {
    public enum Failure: Error, Sendable, Equatable {
        case unreachable(String)
        case timeout
        case refused
        case permissionDenied
        case resolutionFailed(String)
        case other(String)

        public var text: LocalizedText {
            switch self {
            case .unreachable(let s): LocalizedText("Unreachable: %@", [.key(s)])
            case .timeout: LocalizedText("Timed out")
            case .refused: LocalizedText("Connection refused")
            case .permissionDenied: LocalizedText("The system denied this probe type (permission).")
            case .resolutionFailed(let s): LocalizedText("Name resolution failed: %@", [.key(s)])
            case .other(let s): LocalizedText("%@", [.key(s)])
            }
        }

        public var message: String { text.resolved }
    }

    public var latencyMs: Double?
    public var statusCode: Int?
    public var body: Data?
    /// For DNS: sorted, comma-separated answer set.
    public var answer: String?
    public var failure: Failure?
    public var method: String

    public init(latencyMs: Double? = nil, statusCode: Int? = nil, body: Data? = nil, answer: String? = nil, failure: Failure? = nil, method: String) {
        self.latencyMs = latencyMs
        self.statusCode = statusCode
        self.body = body
        self.answer = answer
        self.failure = failure
        self.method = method
    }
}

// MARK: - Status semantics

/// Health of an individual check, derived from its recent results.
public enum ProbeHealth: Sendable, Equatable {
    case passing
    /// Failing but below the failure threshold.
    case failing(consecutive: Int, threshold: Int)
    case down(consecutive: Int)
    case unknown
    case paused

    public var title: String {
        switch self {
        case .passing: L("Passing")
        case .failing(let n, let t): L("Failing %@/%@", n, t)
        case .down: L("Down")
        case .unknown: L("No data")
        case .paused: L("Paused")
        }
    }
}

public enum NodeReachability: Sendable, Equatable {
    case online(checkedAt: Date)
    case unreachable(since: Date?, failures: Int)
    case unknown(reason: String)
    case paused
}

public enum ServiceHealth: Sendable, Equatable {
    case healthy(checkedAt: Date)
    case abnormal(reason: String)
    case unknown(reason: String)
    case paused
}

public enum EndToEndState: Sendable, Equatable {
    case succeeded(checkedAt: Date)
    case failed(reason: String, checkedAt: Date)
    case unknown(reason: String)
    case paused
}

/// Whether traffic is *known* to traverse a configured link. Topology alone never verifies a path.
public enum PathVerification: Sendable, Equatable {
    case verified(evidence: String, checkedAt: Date)
    case unverified(reason: String)
    case unknown(reason: String)
    case paused

    public var isVerified: Bool { if case .verified = self { return true }; return false }
}

public struct NodeStatus: Sendable, Equatable {
    public var reachability: NodeReachability
    public var service: ServiceHealth
}

public struct EdgeStatus: Sendable, Equatable {
    public var endToEnd: EndToEndState
    public var verification: PathVerification
}

public enum NetworkScenario: String, Codable, Sendable, CaseIterable, Identifiable {
    case allHealthy
    case singleNodeDown
    case multipleNodesDown
    case onlineButEndToEndFails
    case latencySpike
    case baselineMismatch
    case timeouts
    case pathUnverifiable

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .allHealthy: L("All nodes healthy")
        case .singleNodeDown: L("Single node offline")
        case .multipleNodesDown: L("Multiple nodes offline")
        case .onlineButEndToEndFails: L("Nodes online, end-to-end fails")
        case .latencySpike: L("Sudden latency increase")
        case .baselineMismatch: L("Response differs from baseline")
        case .timeouts: L("Check timeouts")
        case .pathUnverifiable: L("Path cannot be verified")
        }
    }
}

public enum ProbeSeries {
    public static func latency(_ id: UUID) -> String { "probe.\(id.uuidString).latency" }
    public static func success(_ id: UUID) -> String { "probe.\(id.uuidString).ok" }
}
