import Foundation
import Testing
@testable import NexusCore

@Suite("Network status semantics")
struct NetworkSemanticsTests {
    let a = UUID(), b = UUID(), c = UUID()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func reach(_ node: UUID, threshold: Int = 3) -> ProbeConfig {
        ProbeConfig(name: "reach", kind: .tcp, role: .reachability, scope: .node(node), target: ProbeTarget(host: "192.0.2.1", port: 22), failureThreshold: threshold, enabled: true)
    }

    func result(_ p: ProbeConfig, ok: Bool, at: Date, baseline: Bool? = nil) -> ProbeResult {
        ProbeResult(probeID: p.id, timestamp: at, method: "m", scopeDescription: "s", outcome: ok ? .success : .failure,
                    latencyMs: 10, baselineChecked: baseline != nil, baselineMatched: baseline, simulated: true)
    }

    @Test func noChecksMeansUnknownNotOnline() {
        let st = NetworkStatusEvaluator.nodeStatus(nodeID: a, probes: [], results: [:], paused: false)
        guard case .unknown = st.reachability else { Issue.record("expected unknown"); return }
        guard case .unknown = st.service else { Issue.record("expected unknown service"); return }
    }

    @Test func failureThresholdRespected() {
        let p = reach(a)
        var rs = [result(p, ok: true, at: t0), result(p, ok: false, at: t0 + 10)]
        guard case .online = NetworkStatusEvaluator.nodeStatus(nodeID: a, probes: [p], results: [p.id: rs], paused: false).reachability else {
            Issue.record("one failure below threshold keeps the last confirmed state"); return
        }
        #expect(NetworkStatusEvaluator.health(of: p, results: rs, paused: false) == .failing(consecutive: 1, threshold: 3))
        rs += [result(p, ok: false, at: t0 + 20), result(p, ok: false, at: t0 + 30)]
        guard case .unreachable(let since, let n) = NetworkStatusEvaluator.nodeStatus(nodeID: a, probes: [p], results: [p.id: rs], paused: false).reachability else {
            Issue.record("expected unreachable"); return
        }
        #expect(n == 3 && since == t0 + 10)
    }

    @Test func onlineNodesNeverImplyVerifiedPath() {
        let pa = reach(a), pb = reach(b)
        let edge = TopologyEdge(from: a, to: b)
        let results = [pa.id: [result(pa, ok: true, at: t0)], pb.id: [result(pb, ok: true, at: t0)]]
        let st = NetworkStatusEvaluator.edgeStatus(edge: edge, probes: [pa, pb], results: results, paused: false, now: t0)
        #expect(!st.verification.isVerified)
        guard case .unknown = st.endToEnd else { Issue.record("no e2e check → end-to-end unknown"); return }
    }

    func e2e(verifies: Bool, baseline: String? = "node-c") -> ProbeConfig {
        ProbeConfig(name: "e2e", kind: .http, role: .endToEnd, scope: .path([a, b, c]), target: ProbeTarget(url: "https://x.test/"),
                    interval: 20, expectations: baseline == nil ? [] : [.matchesBaseline(path: "egress")], failureThreshold: 2,
                    baseline: baseline, verifiesPath: verifies, enabled: true)
    }

    @Test func e2eSuccessWithoutEvidenceStaysUnverified() {
        let p = e2e(verifies: false, baseline: nil)
        let st = NetworkStatusEvaluator.edgeStatus(edge: TopologyEdge(from: a, to: b), probes: [p], results: [p.id: [result(p, ok: true, at: t0)]], paused: false, now: t0)
        guard case .succeeded = st.endToEnd else { Issue.record("expected e2e success"); return }
        guard case .unverified = st.verification else { Issue.record("must stay unverified"); return }
    }

    @Test func freshMatchingEvidenceVerifies() {
        let p = e2e(verifies: true)
        let st = NetworkStatusEvaluator.edgeStatus(edge: TopologyEdge(from: b, to: c), probes: [p], results: [p.id: [result(p, ok: true, at: t0, baseline: true)]], paused: false, now: t0 + 30)
        #expect(st.verification.isVerified)
    }

    @Test func staleOrMismatchedEvidenceDoesNotVerify() {
        let p = e2e(verifies: true)
        let stale = NetworkStatusEvaluator.edgeStatus(edge: TopologyEdge(from: a, to: b), probes: [p], results: [p.id: [result(p, ok: true, at: t0, baseline: true)]], paused: false, now: t0 + 3_600)
        #expect(!stale.verification.isVerified)
        let mismatch = NetworkStatusEvaluator.edgeStatus(edge: TopologyEdge(from: a, to: b), probes: [p], results: [p.id: [result(p, ok: false, at: t0, baseline: false)]], paused: false, now: t0)
        #expect(!mismatch.verification.isVerified)
    }

    @Test func edgeNotOnPathIsNotCovered() {
        let p = e2e(verifies: true)
        #expect(NetworkStatusEvaluator.probesCovering(edge: TopologyEdge(from: a, to: c), probes: [p]).isEmpty, "a→c is not a consecutive hop")
        #expect(NetworkStatusEvaluator.probesCovering(edge: TopologyEdge(from: b, to: a, isDirected: false), probes: [p]).count == 1)
        #expect(NetworkStatusEvaluator.probesCovering(edge: TopologyEdge(from: b, to: a, isDirected: true), probes: [p]).isEmpty)
    }

    @Test func pausedIsDistinct() {
        let p = reach(a)
        let st = NetworkStatusEvaluator.nodeStatus(nodeID: a, probes: [p], results: [p.id: [result(p, ok: true, at: t0)]], paused: true)
        #expect(st.reachability == .paused)
    }
}

@Suite("Expectation evaluation")
struct ExpectationTests {
    let now = Date(timeIntervalSince1970: 0)

    func http(_ exps: [NexusCore.Expectation], baseline: String? = nil) -> ProbeConfig {
        ProbeConfig(name: "h", kind: .http, role: .service, scope: .standalone, target: ProbeTarget(url: "https://x.test/"), expectations: exps, baseline: baseline)
    }

    @Test func statusLatencyBodyJSON() {
        let body = Data(#"{"status":"ok","n":5}"#.utf8)
        let obs = ProbeObservation(latencyMs: 120, statusCode: 200, body: body, method: "m")
        let ok = ExpectationEvaluator.evaluate(probe: http([.statusCodeIn([200]), .latencyBelow(milliseconds: 500), .bodyContains("ok"), .jsonField(path: "n", comparison: .greaterThan, value: "3")]),
                                               observation: obs, scopeDescription: "s", at: now, simulated: true)
        #expect(ok.outcome == .success && ok.failures.isEmpty)
        let bad = ExpectationEvaluator.evaluate(probe: http([.statusCodeIn([204]), .latencyBelow(milliseconds: 50), .jsonField(path: "status", comparison: .equals, value: "down")]),
                                                observation: obs, scopeDescription: "s", at: now, simulated: true)
        #expect(bad.outcome == .failure && bad.failures.count == 3)
    }

    @Test func defaultHTTPRangeAndFailureMapping() {
        let r = ExpectationEvaluator.evaluate(probe: http([]), observation: ProbeObservation(statusCode: 503, method: "m"), scopeDescription: "s", at: now, simulated: true)
        #expect(r.outcome == .failure)
        let t = ExpectationEvaluator.evaluate(probe: http([]), observation: ProbeObservation(failure: .timeout, method: "m"), scopeDescription: "s", at: now, simulated: true)
        #expect(t.outcome == .timeout && t.error?.key == "Timed out")
        let p = ExpectationEvaluator.evaluate(probe: http([]), observation: ProbeObservation(failure: .permissionDenied, method: "m"), scopeDescription: "s", at: now, simulated: true)
        #expect(p.outcome == .error)
    }

    @Test func baselineMatchMismatchAndMissing() {
        let probe = http([.matchesBaseline(path: "path.egress")], baseline: "node-c")
        func run(_ json: String) -> ProbeResult {
            ExpectationEvaluator.evaluate(probe: probe, observation: ProbeObservation(latencyMs: 1, statusCode: 200, body: Data(json.utf8), method: "m"), scopeDescription: "s", at: now, simulated: true)
        }
        let match = run(#"{"path":{"egress":"node-c"}}"#)
        #expect(match.outcome == .success && match.baselineMatched == true && match.observedValue == "node-c")
        let mismatch = run(#"{"path":{"egress":"node-e"}}"#)
        #expect(mismatch.outcome == .failure && mismatch.baselineMatched == false)
        let missing = run(#"{"status":"ok"}"#)
        #expect(missing.outcome == .failure && missing.baselineMatched == nil && missing.baselineChecked)
    }

    @Test func dnsBaseline() {
        let probe = ProbeConfig(name: "d", kind: .dns, role: .reachability, scope: .standalone, target: ProbeTarget(host: "x.test"), expectations: [.resolves, .matchesBaseline(path: nil)], baseline: "192.0.2.40")
        let r = ExpectationEvaluator.evaluate(probe: probe, observation: ProbeObservation(latencyMs: 2, answer: "192.0.2.40", method: "m"), scopeDescription: "s", at: now, simulated: true)
        #expect(r.outcome == .success && r.baselineMatched == true)
        let empty = ExpectationEvaluator.evaluate(probe: probe, observation: ProbeObservation(latencyMs: 2, answer: "", method: "m"), scopeDescription: "s", at: now, simulated: true)
        #expect(empty.outcome == .failure)
    }

    @Test func icmpPacketHelpers() {
        let p = ICMPEcho.packet(identifier: 0x1234, sequence: 7, v6: false)
        #expect(p[0] == 8)
        #expect(ICMPEcho.checksum(p) == 0, "a correct checksum sums to zero")
        var reply = [UInt8](repeating: 0, count: 20) + p
        reply[0] = 0x45
        reply[20] = 0
        #expect(ICMPEcho.isReply(reply, sequence: 7, v6: false))
        #expect(!ICMPEcho.isReply(reply, sequence: 8, v6: false))
    }
}

@Suite("Mock network scenarios (integration)")
@MainActor
struct ScenarioTests {
    func makeStore(_ scenario: NetworkScenario, clock: ManualClock) -> (NetworkStore, () -> [EventDraft]) {
        let dir = makeTempDirectory()
        var settings = AppSettings()
        settings.networkScenario = scenario
        let events = collectEvents()
        let store = NetworkStore(provider: MockProbeProvider(clock: clock, simulateDelay: false), history: HistoryStore(url: nil),
                                 files: JSONFileStore(directory: dir), writer: DocumentWriter(), clock: clock,
                                 settings: { settings }, post: events.sink)
        store.load(seedTopology: SeedData.topology(), seedProbes: SeedData.probes())
        return (store, events.drafts)
    }

    func runRounds(_ store: NetworkStore, clock: ManualClock, rounds: Int = 4) async {
        for _ in 0..<rounds {
            for p in store.probes { await store.run(p.id, manual: true) }
            clock.advance(by: 15)
        }
    }

    func edge(_ store: NetworkStore, _ from: UUID, _ to: UUID) -> TopologyEdge {
        store.topology.edges.first { $0.from == from && $0.to == to }!
    }

    @Test func allHealthy() async {
        let clock = ManualClock()
        let (store, _) = makeStore(.allHealthy, clock: clock)
        await runRounds(store, clock: clock)
        for n in [SeedData.nodeB, SeedData.nodeC, SeedData.nodeD, SeedData.nodeE] {
            guard case .online = store.nodeStatus(n).reachability else { Issue.record("node should be online"); continue }
        }
        guard case .unknown = store.nodeStatus(SeedData.nodeA).reachability else { Issue.record("Node A has no checks → unknown"); return }
        #expect(store.edgeStatus(edge(store, SeedData.nodeB, SeedData.nodeC)).verification.isVerified)
        #expect(!store.edgeStatus(edge(store, SeedData.nodeB, SeedData.nodeE)).verification.isVerified, "backup path has no evidence")
        #expect(store.summary.issueCount == 0)
    }

    @Test func singleNodeDown() async {
        let clock = ManualClock()
        let (store, events) = makeStore(.singleNodeDown, clock: clock)
        await runRounds(store, clock: clock)
        guard case .unreachable = store.nodeStatus(SeedData.nodeC).reachability else { Issue.record("C unreachable"); return }
        guard case .online = store.nodeStatus(SeedData.nodeB).reachability else { Issue.record("B still online"); return }
        let st = store.edgeStatus(edge(store, SeedData.nodeB, SeedData.nodeC))
        guard case .failed = st.endToEnd else { Issue.record("primary e2e failed"); return }
        #expect(!st.verification.isVerified)
        #expect(events().contains { $0.category == .networkCheck && $0.title.key == "%@ is failing" })
    }

    @Test func multipleNodesDown() async {
        let clock = ManualClock()
        let (store, _) = makeStore(.multipleNodesDown, clock: clock)
        await runRounds(store, clock: clock)
        #expect(store.summary.nodesUnreachable == 2)
    }

    @Test func onlineButEndToEndFails() async {
        let clock = ManualClock()
        let (store, _) = makeStore(.onlineButEndToEndFails, clock: clock)
        await runRounds(store, clock: clock)
        #expect(store.summary.nodesUnreachable == 0)
        #expect(store.summary.endToEndFailing == 2)
        #expect(store.summary.edgesVerified == 0)
    }

    @Test func latencySpikeFailsLatencyExpectation() async {
        let clock = ManualClock()
        let (store, _) = makeStore(.latencySpike, clock: clock)
        await runRounds(store, clock: clock)
        let primary = store.probes.first { $0.verifiesPath }!
        #expect(store.health(primary) == .down(consecutive: 4))
        #expect(store.results[primary.id]!.last!.failures.contains { $0.key.hasPrefix("Latency") })
    }

    @Test func baselineMismatchRaisesEvent() async {
        let clock = ManualClock()
        let (store, events) = makeStore(.baselineMismatch, clock: clock)
        await runRounds(store, clock: clock)
        let primary = store.probes.first { $0.verifiesPath }!
        #expect(store.results[primary.id]!.last!.baselineMatched == false)
        #expect(!store.edgeStatus(edge(store, SeedData.nodeC, SeedData.nodeD)).verification.isVerified)
        #expect(events().filter { $0.category == .baselineChange }.count == 1, "deduplicated to one event")
    }

    @Test func timeoutsMarkNodeUnreachable() async {
        let clock = ManualClock()
        let (store, _) = makeStore(.timeouts, clock: clock)
        await runRounds(store, clock: clock)
        guard case .unreachable = store.nodeStatus(SeedData.nodeD).reachability else { Issue.record("D unreachable via timeouts"); return }
        #expect(store.results.values.flatMap { $0 }.contains { $0.outcome == .timeout })
    }

    @Test func pathUnverifiable() async {
        let clock = ManualClock()
        let (store, _) = makeStore(.pathUnverifiable, clock: clock)
        await runRounds(store, clock: clock)
        let st = store.edgeStatus(edge(store, SeedData.nodeB, SeedData.nodeC))
        guard case .unverified = st.verification else { Issue.record("expected unverified"); return }
        #expect(store.summary.edgesVerified == 0)
    }

    @Test func pauseAndResume() async {
        let clock = ManualClock()
        let (store, _) = makeStore(.allHealthy, clock: clock)
        await runRounds(store, clock: clock, rounds: 1)
        store.setPaused(true)
        #expect(store.nodeStatus(SeedData.nodeB).reachability == .paused)
        #expect(store.summary.checksPaused == store.probes.count)
        let before = store.results.values.map(\.count).reduce(0, +)
        for p in store.probes { await store.run(p.id) }
        #expect(store.results.values.map(\.count).reduce(0, +) == before, "paused checks do not run")
        store.setPaused(false)
        guard case .online = store.nodeStatus(SeedData.nodeB).reachability else { Issue.record("resumed"); return }
    }

    @Test func topologyEditing() throws {
        let clock = ManualClock()
        let (store, _) = makeStore(.allHealthy, clock: clock)
        #expect(store.connect(SeedData.nodeA, SeedData.nodeA) == nil, "no self loops")
        #expect(store.connect(SeedData.nodeA, SeedData.nodeB) == nil, "no duplicates")
        store.deleteNode(SeedData.nodeC)
        #expect(store.topology.edges.allSatisfy { $0.from != SeedData.nodeC && $0.to != SeedData.nodeC })
        #expect(store.probes.allSatisfy { $0.nodeID != SeedData.nodeC && !$0.pathNodes.contains(SeedData.nodeC) })
        #expect(throws: ValidationError.self) { try store.addNode(TopologyNode(name: "  ", kind: .endpoint)) }
    }

    @Test func layoutHandlesCycles() {
        var doc = TopologyDocument(name: "t")
        let ids = (0..<4).map { _ in UUID() }
        doc.nodes = ids.map { TopologyNode(id: $0, name: "N", kind: .remoteHost) }
        doc.connect(ids[0], ids[1]); doc.connect(ids[1], ids[2]); doc.connect(ids[2], ids[1]); doc.connect(ids[2], ids[3])
        let laid = TopologyLayout.apply(to: doc)
        #expect(Set(laid.nodes.map { $0.position.x }).count >= 2)
        #expect(laid.nodes.first { $0.id == ids[0] }!.position.x == 0)
    }
}
