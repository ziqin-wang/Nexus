import Foundation

/// Derives node, service, end-to-end and path statuses from probe results.
///
/// Rules (see SECURITY.md › Status semantics):
/// * A node is online only if one of *its own* reachability checks passes.
/// * Several nodes being online never implies traffic flows through them.
/// * A configured edge is "unverified" until a fresh end-to-end check that is marked
///   as path evidence passes *including* a matching user-defined baseline.
public enum NetworkStatusEvaluator {
    public static func consecutiveFailures(_ results: [ProbeResult]) -> Int {
        var n = 0
        for r in results.reversed() {
            if r.outcome.isSuccess { break }
            n += 1
        }
        return n
    }

    public static func health(of probe: ProbeConfig, results: [ProbeResult], paused: Bool) -> ProbeHealth {
        if paused || !probe.enabled { return .paused }
        guard let last = results.last else { return .unknown }
        if last.outcome.isSuccess { return .passing }
        let n = consecutiveFailures(results)
        return n >= probe.failureThreshold ? .down(consecutive: n) : .failing(consecutive: n, threshold: probe.failureThreshold)
    }

    private static func reason(_ r: ProbeResult?) -> String {
        guard let r else { return L("No result yet") }
        if let e = r.errorMessage { return e }
        if !r.failedExpectations.isEmpty { return r.failedExpectations.joined(separator: "; ") }
        return L(r.outcome.rawValue.capitalized)
    }

    public static func nodeStatus(nodeID: UUID, probes: [ProbeConfig], results: [UUID: [ProbeResult]], paused: Bool) -> NodeStatus {
        let mine = probes.filter { $0.nodeID == nodeID }
        return NodeStatus(
            reachability: reachability(mine.filter { $0.role == .reachability }, results: results, paused: paused),
            service: service(mine.filter { $0.role == .service }, results: results, paused: paused)
        )
    }

    static func reachability(_ probes: [ProbeConfig], results: [UUID: [ProbeResult]], paused: Bool) -> NodeReachability {
        guard !probes.isEmpty else { return .unknown(reason: L("No reachability check configured")) }
        let active = probes.filter { $0.enabled && !paused }
        guard !active.isEmpty else { return .paused }
        var lastSuccess: Date?
        var downStreaks: [(since: Date?, failures: Int)] = []
        var pending = false
        for p in active {
            let rs = results[p.id] ?? []
            let success = rs.last(where: { $0.outcome.isSuccess })?.timestamp
            switch health(of: p, results: rs, paused: false) {
            case .passing:
                lastSuccess = max(lastSuccess ?? .distantPast, success ?? .distantPast)
            case .failing:
                if let success { lastSuccess = max(lastSuccess ?? .distantPast, success) } else { pending = true }
            case .down(let n):
                let since = rs.suffix(n).first?.timestamp
                downStreaks.append((since, n))
            case .unknown:
                pending = true
            case .paused:
                break
            }
        }
        if let lastSuccess { return .online(checkedAt: lastSuccess) }
        if let worst = downStreaks.max(by: { $0.failures < $1.failures }), !pending || downStreaks.count == active.count {
            return .unreachable(since: worst.since, failures: worst.failures)
        }
        if !downStreaks.isEmpty, let worst = downStreaks.first { return .unreachable(since: worst.since, failures: worst.failures) }
        return .unknown(reason: L("Awaiting first result"))
    }

    static func service(_ probes: [ProbeConfig], results: [UUID: [ProbeResult]], paused: Bool) -> ServiceHealth {
        guard !probes.isEmpty else { return .unknown(reason: L("No service check configured")) }
        let active = probes.filter { $0.enabled && !paused }
        guard !active.isEmpty else { return .paused }
        var latestSuccess: Date?
        var awaiting = false
        for p in active {
            let rs = results[p.id] ?? []
            switch health(of: p, results: rs, paused: false) {
            case .down:
                return .abnormal(reason: L("%@: %@", p.name, reason(rs.last)))
            case .passing, .failing:
                if let s = rs.last(where: { $0.outcome.isSuccess })?.timestamp {
                    latestSuccess = max(latestSuccess ?? .distantPast, s)
                } else {
                    awaiting = true
                }
            case .unknown:
                awaiting = true
            case .paused:
                break
            }
        }
        if awaiting { return .unknown(reason: L("Awaiting first result")) }
        return latestSuccess.map { .healthy(checkedAt: $0) } ?? .unknown(reason: L("Awaiting first result"))
    }

    /// End-to-end checks whose configured path includes this edge as a consecutive hop.
    public static func probesCovering(edge: TopologyEdge, probes: [ProbeConfig]) -> [ProbeConfig] {
        probes.filter { p in
            guard p.role == .endToEnd else { return false }
            let ids = p.pathNodes
            guard ids.count >= 2 else { return false }
            for i in 0..<(ids.count - 1) {
                if ids[i] == edge.from && ids[i + 1] == edge.to { return true }
                if !edge.isDirected && ids[i] == edge.to && ids[i + 1] == edge.from { return true }
            }
            return false
        }
    }

    public static func freshnessWindow(for probe: ProbeConfig) -> TimeInterval {
        max(120, probe.interval * 3)
    }

    public static func edgeStatus(edge: TopologyEdge, probes: [ProbeConfig], results: [UUID: [ProbeResult]], paused: Bool, now: Date) -> EdgeStatus {
        let covering = probesCovering(edge: edge, probes: probes)
        guard !covering.isEmpty else {
            return EdgeStatus(
                endToEnd: .unknown(reason: L("No end-to-end check covers this link")),
                verification: .unverified(reason: L("Configured link only. Node status alone cannot confirm that traffic uses this path."))
            )
        }
        return pathStatus(probes: covering, results: results, paused: paused, now: now)
    }

    public static func pathStatus(probes covering: [ProbeConfig], results: [UUID: [ProbeResult]], paused: Bool, now: Date) -> EdgeStatus {
        let active = covering.filter { $0.enabled && !paused }
        guard !active.isEmpty else { return EdgeStatus(endToEnd: .paused, verification: .paused) }

        var e2e: EndToEndState = .unknown(reason: L("Awaiting first result"))
        for p in active {
            let rs = results[p.id] ?? []
            switch health(of: p, results: rs, paused: false) {
            case .down:
                e2e = .failed(reason: L("%@: %@", p.name, reason(rs.last)), checkedAt: rs.last?.timestamp ?? now)
            case .passing:
                if case .failed = e2e { break }
                e2e = .succeeded(checkedAt: rs.last?.timestamp ?? now)
            case .failing:
                if case .unknown = e2e, let s = rs.last(where: { $0.outcome.isSuccess }) { e2e = .succeeded(checkedAt: s.timestamp) }
            default: break
            }
        }

        let verifiers = active.filter { $0.verifiesPath && $0.hasBaselineCheck }
        var verification: PathVerification
        if verifiers.isEmpty {
            if case .succeeded = e2e {
                verification = .unverified(reason: L("End-to-end check passes, but no check is marked as path evidence with a baseline."))
            } else {
                verification = .unverified(reason: L("No path evidence configured."))
            }
        } else {
            verification = .unknown(reason: L("Awaiting path evidence"))
            for p in verifiers {
                guard let last = (results[p.id] ?? []).last else { continue }
                guard last.simulated else {
                    verification = .unverified(reason:L("Configured link only. Node status alone cannot confirm that traffic uses this path."))
                    continue
                }
                let age = now.timeIntervalSince(last.timestamp)
                if last.outcome.isSuccess, last.baselineChecked, last.baselineMatched == true, age <= freshnessWindow(for: p) {
                    verification = .verified(evidence: L("“%@” matched its baseline", p.name), checkedAt: last.timestamp)
                    break
                } else if last.baselineMatched == false {
                    verification = .unverified(reason: L("Baseline mismatch: traffic may be taking a different path."))
                } else if last.baselineChecked && last.baselineMatched == nil {
                    if case .unknown = verification { verification = .unverified(reason: L("Path evidence unavailable: the response did not include the evidence field.")) }
                } else if age > freshnessWindow(for: p) {
                    if case .unknown = verification { verification = .unverified(reason: L("Evidence is stale (last check %@).", NXFormat.relative(last.timestamp, now: now))) }
                } else if !last.outcome.isSuccess {
                    if case .unknown = verification { verification = .unverified(reason: L("Path evidence check is failing.")) }
                }
            }
        }
        return EdgeStatus(endToEnd: e2e, verification: verification)
    }
}

public struct NetworkSummary: Sendable, Equatable {
    public var nodesOnline = 0
    public var nodesUnreachable = 0
    public var nodesUnknown = 0
    public var nodesPaused = 0
    public var servicesAbnormal = 0
    public var checksPassing = 0
    public var checksFailing = 0
    public var checksDown = 0
    public var checksPaused = 0
    public var checksUnknown = 0
    public var edgesVerified = 0
    public var edgesUnverified = 0
    public var endToEndFailing = 0

    public init() {}

    public var issueCount: Int { nodesUnreachable + servicesAbnormal + checksDown + endToEndFailing }
    public var totalChecks: Int { checksPassing + checksFailing + checksDown + checksPaused + checksUnknown }
}
