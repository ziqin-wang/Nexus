import Foundation

/// Fault injection derived from a `NetworkScenario` and the current topology.
public struct MockFaults: Sendable, Equatable {
    public var downNodes: Set<UUID> = []
    public var timeoutNodes: Set<UUID> = []
    public var slowNodes: Set<UUID> = []
    public var endToEndFails = false
    public var endToEndSlow = false
    public var baselineMismatch = false
    public var evidenceMissing = false

    public init() {}

    /// Maps a scenario onto nodes by their fictional names ("Node C" etc.).
    public static func resolve(_ scenario: NetworkScenario, topology: TopologyDocument) -> MockFaults {
        func ids(_ names: [String]) -> Set<UUID> {
            Set(topology.nodes.filter { names.contains($0.name) }.map(\.id))
        }
        var f = MockFaults()
        switch scenario {
        case .allHealthy: break
        case .singleNodeDown: f.downNodes = ids(["Node C"])
        case .multipleNodesDown: f.downNodes = ids(["Node C", "Node E"])
        case .onlineButEndToEndFails: f.endToEndFails = true
        case .latencySpike: f.slowNodes = ids(["Node C"]); f.endToEndSlow = true
        case .baselineMismatch: f.baselineMismatch = true
        case .timeouts: f.timeoutNodes = ids(["Node D"])
        case .pathUnverifiable: f.evidenceMissing = true
        }
        return f
    }
}

public protocol ProbeProvider: Sendable {
    var isSimulated: Bool { get }
    func observe(_ probe: ProbeConfig) async -> ProbeObservation
}

/// Produces observations without any I/O. Latency is synthesised from deterministic noise.
public final class MockProbeProvider: ProbeProvider, @unchecked Sendable {
    private let faults = LockedValue(MockFaults())
    private let clock: NexusClock
    private let delay: Bool
    public var isSimulated: Bool { true }

    public init(clock: NexusClock = SystemClock(), simulateDelay: Bool = true) {
        self.clock = clock
        self.delay = simulateDelay
    }

    public func setFaults(_ f: MockFaults) { faults.set(f) }
    public var currentFaults: MockFaults { faults.value }

    public func observe(_ probe: ProbeConfig) async -> ProbeObservation {
        let f = faults.value
        let t = clock.now.timeIntervalSince1970
        let method = "\(probe.kind.title) · \(probe.ipFamily == .any ? "auto" : probe.ipFamily.title) · simulated"
        let nodes: [UUID] = probe.nodeID.map { [$0] } ?? probe.pathNodes
        let seed = Noise.seed(probe.id.uuidString)
        var latency = 6 + Noise.lattice(seed, 0) * 30 + Noise.fractal(seed, t / 30) * 9
        if probe.role == .endToEnd { latency = 70 + Noise.lattice(seed, 1) * 60 + Noise.fractal(seed, t / 30) * 25 }

        if delay { _ = await Task.pause(seconds: min(0.25, latency / 1_000)) }

        if nodes.contains(where: f.timeoutNodes.contains) {
            return ProbeObservation(failure: .timeout, method: method)
        }
        if let down = nodes.first(where: f.downNodes.contains) {
            _ = down
            return ProbeObservation(failure: .unreachable("simulated host is down"), method: method)
        }
        if nodes.contains(where: f.slowNodes.contains) { latency *= 9 + Noise.smooth(seed &+ 2, t / 20) * 3 }

        switch probe.kind {
        case .icmp, .tcp:
            return ProbeObservation(latencyMs: latency, method: method)
        case .dns:
            let answer = probe.baseline ?? (probe.ipFamily == .ipv6 ? "2001:db8::10" : "192.0.2.10")
            return ProbeObservation(latencyMs: latency / 2, answer: answer, method: method)
        case .http:
            if probe.role == .endToEnd {
                if f.endToEndSlow { latency *= 6 }
                if f.endToEndFails {
                    return ProbeObservation(latencyMs: latency, statusCode: 502, body: Data(#"{"status":"upstream_error"}"#.utf8), method: method)
                }
                var payload: [String: Any] = ["status": "ok"]
                if probe.verifiesPath && !f.evidenceMissing {
                    let egress = f.baselineMismatch ? "node-e" : (probe.baseline ?? "node-c")
                    payload["path"] = ["egress": egress, "hops": nodes.count]
                }
                let body = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
                return ProbeObservation(latencyMs: latency, statusCode: 200, body: body, method: method)
            }
            let body = Data(#"{"status":"ok","version":"1.4.2","uptime":86400}"#.utf8)
            return ProbeObservation(latencyMs: latency, statusCode: 200, body: body, method: method)
        }
    }
}
