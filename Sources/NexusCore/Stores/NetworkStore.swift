import Foundation
import Observation

@MainActor
@Observable
public final class NetworkStore {
    public private(set) var topology: TopologyDocument
    public private(set) var probes: [ProbeConfig] = []
    public private(set) var results: [UUID: [ProbeResult]] = [:]
    public private(set) var isPaused = false
    public private(set) var scenario: NetworkScenario = .allHealthy
    public private(set) var inFlight: Set<UUID> = []

    @ObservationIgnored public let provider: ProbeProvider
    @ObservationIgnored private let mock: MockProbeProvider?
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let files: JSONFileStore
    @ObservationIgnored private let writer: DocumentWriter
    @ObservationIgnored private let clock: NexusClock
    @ObservationIgnored private let settings: @MainActor () -> AppSettings
    @ObservationIgnored private let post: @MainActor (EventDraft) -> Void
    @ObservationIgnored private var loops: [UUID: RepeatingTask] = [:]
    @ObservationIgnored private var lastHealth: [UUID: ProbeHealth] = [:]
    @ObservationIgnored private var lastBaseline: [UUID: Bool] = [:]
    @ObservationIgnored private var activity: ActivityLevel = .foreground
    @ObservationIgnored private var running = false
    @ObservationIgnored public static let resultsPerProbe = 180

    public init(provider: ProbeProvider, history: HistoryStore, files: JSONFileStore, writer: DocumentWriter, clock: NexusClock = SystemClock(),
                settings: @escaping @MainActor () -> AppSettings, post: @escaping @MainActor (EventDraft) -> Void) {
        self.provider = provider
        self.mock = provider as? MockProbeProvider
        self.history = history
        self.files = files
        self.writer = writer
        self.clock = clock
        self.settings = settings
        self.post = post
        self.topology = TopologyDocument(name: "Topology")
    }

    public var isSimulated: Bool { provider.isSimulated }

    public func load(seedTopology: TopologyDocument?, seedProbes: [ProbeConfig]?) {
        do {
            if let t = try files.load(TopologyDocument.self, "topology.json") { topology = t } else if let seedTopology { topology = seedTopology; persistTopology() }
            if let p = try files.load([ProbeConfig].self, "probes.json") { probes = p } else if let seedProbes { probes = seedProbes; persistProbes() }
        } catch {
            NXLog.storage.error("Network configuration unreadable")
        }
        if isSimulated { setScenario(settings().networkScenario) }
    }

    private func persistTopology() {
        guard let data = try? files.encode(topology) else { return }
        let url = files.url("topology.json"), writer = self.writer
        writer.submit(data, to: url)
    }

    private func persistProbes() {
        guard let data = try? files.encode(probes) else { return }
        let url = files.url("probes.json"), writer = self.writer
        writer.submit(data, to: url)
    }

    // MARK: Scheduling

    public func start() {
        running = true
        for p in probes { schedule(p) }
    }

    public func stop() {
        running = false
        loops.values.forEach { $0.stop() }
        loops.removeAll()
    }

    public func setActivity(_ level: ActivityLevel) { activity = level }

    public func setPaused(_ paused: Bool) {
        isPaused = paused
        if paused {
            loops.values.forEach { $0.stop() }
            loops.removeAll()
        } else if running {
            for p in probes { schedule(p) }
        }
    }

    public func setScenario(_ s: NetworkScenario) {
        scenario = s
        mock?.setFaults(MockFaults.resolve(s, topology: topology))
    }

    private func schedule(_ probe: ProbeConfig) {
        loops[probe.id]?.stop()
        loops[probe.id] = nil
        guard running, !isPaused, probe.enabled else { return }
        let loop = RepeatingTask()
        loops[probe.id] = loop
        let id = probe.id
        let stagger = Double(abs(id.hashValue % 2_000)) / 1_000
        loop.start(initialDelay: stagger, interval: { [weak self] in self?.delay(id) ?? 60 }) { [weak self] in
            await self?.run(id)
        }
    }

    private func delay(_ id: UUID) -> Double {
        guard let p = probes.first(where: { $0.id == id }) else { return 60 }
        let base = RefreshPolicy.remoteInterval(base: p.interval, activity: activity, settings: settings().refresh, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        let failures = results[id]?.reversed().prefix(while:{ !$0.outcome.isSuccess }).count ?? 0
        return ExponentialBackoff(base:max(p.interval,base),maximum:max(p.interval,900)).delay(afterFailures:max(0,failures-p.failureThreshold+1))
    }

    public func runNow(_ id: UUID) {
        Task { await run(id, manual: true) }
    }

    func run(_ id: UUID, manual: Bool = false) async {
        guard let probe = probes.first(where: { $0.id == id }), (probe.enabled || manual), !inFlight.contains(id) else { return }
        if isPaused && !manual { return }
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        let observation = await provider.observe(probe)
        guard !Task.isCancelled, probes.contains(probe), (!isPaused || manual) else { return }
        let result = ExpectationEvaluator.evaluate(probe: probe, observation: observation, scopeDescription: scopeDescription(probe.scope),
                                                   at: clock.now, simulated: provider.isSimulated)
        record(result, for: probe)
    }

    func record(_ result: ProbeResult, for probe: ProbeConfig) {
        var list = results[probe.id] ?? []
        list.append(result)
        if list.count > Self.resultsPerProbe { list.removeFirst(list.count - Self.resultsPerProbe) }
        results[probe.id] = list

        var rows: [(String, Double)] = [(ProbeSeries.success(probe.id), result.outcome.isSuccess ? 100 : 0)]
        if let l = result.latencyMs, result.outcome.isSuccess || result.outcome == .failure { rows.append((ProbeSeries.latency(probe.id), l)) }
        let history = self.history, ts = result.timestamp
        Task.detached(priority: .utility) { await history.record(rows, at: ts) }
        evaluateAlerts(probe, result: result, list: list)
    }

    private func evaluateAlerts(_ probe: ProbeConfig, result: ProbeResult, list: [ProbeResult]) {
        let health = NetworkStatusEvaluator.health(of: probe, results: list, paused: false)
        let previous = lastHealth[probe.id]
        lastHealth[probe.id] = health
        let simulated = provider.isSimulated
        if probe.notify {
            if case .down(let n) = health, !(previous.map(isDown) ?? false) {
                let reason: LocalizedText = simulated ? (result.error ?? result.failures.first ?? LocalizedText("Check failed")) : LocalizedText("Check failed")
                post(EventDraft(category: .networkCheck, severity: probe.role == .reachability ? .critical : .warning,
                                title: LocalizedText("%@ is failing", raw: probe.name),
                                message: LocalizedText(simulated ? "%@ consecutive failures (simulated). %@" : "%@ consecutive failures. %@", [.raw("\(n)"), .nested(reason)]),
                                sourceID: probe.id.uuidString, dedupKey: "probe.down.\(probe.id)", cooldownMinutes: probe.cooldownMinutes))
            } else if case .passing = health, previous.map(isDown) ?? false {
                post(EventDraft(category: .networkCheck, severity: .info, title: LocalizedText("%@ recovered", raw: probe.name),
                                message: LocalizedText(simulated ? "Check passing again (simulated). Latency %@." : "Check passing again. Latency %@.", raw: NXFormat.milliseconds(result.latencyMs)),
                                sourceID: probe.id.uuidString, dedupKey: "probe.up.\(probe.id)", cooldownMinutes: 1))
            }
        }
        if probe.notify, result.baselineChecked, let matched = result.baselineMatched {
            let before = lastBaseline[probe.id]
            lastBaseline[probe.id] = matched
            if !matched && before != false {
                post(EventDraft(category: .baselineChange, severity: .warning, title: LocalizedText("Baseline changed: %@", raw: probe.name),
                                message: LocalizedText(simulated ? "Observed “%@”, expected “%@” (simulated)." : "Observed “%@”, expected “%@”.", raw: simulated ? result.observedValue ?? "—" : "•••", simulated ? probe.baseline ?? "" : "•••"),
                                sourceID: probe.id.uuidString, dedupKey: "probe.baseline.\(probe.id)", cooldownMinutes: probe.cooldownMinutes))
            }
        }
    }

    private func isDown(_ h: ProbeHealth) -> Bool { if case .down = h { return true }; return false }

    // MARK: Status

    public func health(_ probe: ProbeConfig) -> ProbeHealth {
        NetworkStatusEvaluator.health(of: probe, results: results[probe.id] ?? [], paused: isPaused)
    }

    public func nodeStatus(_ id: UUID) -> NodeStatus {
        NetworkStatusEvaluator.nodeStatus(nodeID: id, probes: probes, results: results, paused: isPaused)
    }

    public func edgeStatus(_ edge: TopologyEdge) -> EdgeStatus {
        NetworkStatusEvaluator.edgeStatus(edge: edge, probes: probes, results: results, paused: isPaused, now: clock.now)
    }

    public func pathStatus(_ probe: ProbeConfig) -> EdgeStatus {
        NetworkStatusEvaluator.pathStatus(probes: [probe], results: results, paused: isPaused, now: clock.now)
    }

    public func scopeDescription(_ scope: ProbeScope) -> String {
        switch scope {
        case .node(let id): return topology.node(id)?.name ?? L("Deleted node")
        case .path(let ids): return ids.map { topology.node($0)?.name ?? "?" }.joined(separator: " → ")
        case .standalone: return L("Standalone")
        }
    }

    public func probes(forNode id: UUID) -> [ProbeConfig] { probes.filter { $0.nodeID == id } }

    public func successRate(_ probe: ProbeConfig) -> Double? {
        let list = results[probe.id] ?? []
        guard !list.isEmpty else { return nil }
        return Double(list.filter { $0.outcome.isSuccess }.count) / Double(list.count)
    }

    public func latencyPoints(_ probe: ProbeConfig) -> [MetricPoint] {
        (results[probe.id] ?? []).compactMap { r in r.latencyMs.map { MetricPoint(date: r.timestamp, value: $0) } }
    }

    public func latencyHistory(_ probe: ProbeConfig, range: TimeRange, now: Date = Date()) async -> [MetricPoint] {
        if range.isLive { return latencyPoints(probe).filter { $0.date >= now.addingTimeInterval(-range.duration) } }
        return await history.query(ProbeSeries.latency(probe.id), from: now.addingTimeInterval(-range.duration), to: now, maxPoints: 300)
    }

    public func availabilityHistory(_ probe: ProbeConfig, range: TimeRange, now: Date = Date()) async -> [MetricPoint] {
        await history.query(ProbeSeries.success(probe.id), from: now.addingTimeInterval(-range.duration), to: now, maxPoints: 200)
    }

    public var summary: NetworkSummary {
        var s = NetworkSummary()
        for n in topology.nodes {
            let st = nodeStatus(n.id)
            switch st.reachability {
            case .online: s.nodesOnline += 1
            case .unreachable: s.nodesUnreachable += 1
            case .unknown: s.nodesUnknown += 1
            case .paused: s.nodesPaused += 1
            }
            if case .abnormal = st.service { s.servicesAbnormal += 1 }
        }
        for p in probes {
            switch health(p) {
            case .passing: s.checksPassing += 1
            case .failing: s.checksFailing += 1
            case .down: s.checksDown += 1
            case .paused: s.checksPaused += 1
            case .unknown: s.checksUnknown += 1
            }
        }
        for e in topology.edges {
            let st = edgeStatus(e)
            if st.verification.isVerified { s.edgesVerified += 1 } else { s.edgesUnverified += 1 }
        }
        for p in probes where p.role == .endToEnd {
            if case .down = health(p) { s.endToEndFailing += 1 }
        }
        return s
    }

    /// All results, newest first, for the timeline.
    public func recentResults(limit: Int = 200, failuresOnly: Bool = false) -> [ProbeResult] {
        var all = results.values.flatMap { $0 }
        if failuresOnly { all = all.filter { !$0.outcome.isSuccess } }
        return Array(all.sorted { $0.timestamp > $1.timestamp }.prefix(limit))
    }

    // MARK: Topology editing

    public func updateTopology(_ mutate: (inout TopologyDocument) -> Void) {
        var t = topology
        mutate(&t)
        guard t != topology else { return }
        topology = t
        persistTopology()
        if isSimulated { setScenario(scenario) }
    }

    public func addNode(_ node: TopologyNode) throws {
        var n = node
        n.name = try InputValidator.displayName(node.name, field: "Node name", maxLength: 40)
        n.notes = try InputValidator.optionalText(node.notes, field: "Description", maxLength: 500)
        updateTopology { $0.nodes.append(n) }
    }

    public func updateNode(_ node: TopologyNode) throws {
        var n = node
        n.name = try InputValidator.displayName(node.name, field: "Node name", maxLength: 40)
        n.notes = try InputValidator.optionalText(node.notes, field: "Description", maxLength: 500)
        if case .custom(let label) = n.kind { n.kind = .custom(try InputValidator.optionalText(label, field: "Type", maxLength: 30)) }
        updateTopology { doc in
            if let i = doc.nodes.firstIndex(where: { $0.id == n.id }) { doc.nodes[i] = n }
        }
    }

    public func moveNode(_ id: UUID, to point: TopologyPoint) {
        guard let i = topology.nodes.firstIndex(where: { $0.id == id }) else { return }
        topology.nodes[i].position = point
    }

    /// Persists after a drag gesture ends (moves are not written on every frame).
    public func commitMoves() { persistTopology() }

    public func deleteNode(_ id: UUID) {
        updateTopology { $0.removeNode(id) }
        // Checks scoped to the node become standalone instead of silently disappearing.
        var changed = false
        for i in probes.indices {
            if probes[i].nodeID == id { probes[i].scope = .standalone; changed = true }
            if probes[i].pathNodes.contains(id) { probes[i].scope = .path(probes[i].pathNodes.filter { $0 != id }); changed = true }
        }
        if changed { persistProbes() }
    }

    @discardableResult
    public func connect(_ from: UUID, _ to: UUID, directed: Bool = true) -> TopologyEdge? {
        var created: TopologyEdge?
        updateTopology { created = $0.connect(from, to, directed: directed) }
        return created
    }

    public func updateEdge(_ edge: TopologyEdge) {
        updateTopology { doc in
            if let i = doc.edges.firstIndex(where: { $0.id == edge.id }) { doc.edges[i] = edge }
        }
    }

    public func deleteEdge(_ id: UUID) { updateTopology { $0.edges.removeAll { $0.id == id } } }

    public func autoLayout() { updateTopology { $0 = TopologyLayout.apply(to: $0) } }

    public func exportTopology() throws -> Data { try ConfigBundle.encoder().encode(topology) }

    public func importTopology(_ data: Data) throws {
        let doc = try ConfigBundle.decoder().decode(TopologyDocument.self, from: data)
        guard doc.nodes.count <= 500, doc.edges.count <= 2_000 else { throw ValidationError.outOfRange("Topology size") }
        for n in doc.nodes { _ = try InputValidator.displayName(n.name, field: "Node name", maxLength: 40) }
        let ids = Set(doc.nodes.map(\.id))
        guard ids.count == doc.nodes.count, Set(doc.edges.map(\.id)).count == doc.edges.count else { throw ValidationError.invalidPath }
        var clean = doc
        clean.edges = doc.edges.filter { ids.contains($0.from) && ids.contains($0.to) && $0.from != $0.to }
        updateTopology { $0 = clean }
    }

    // MARK: Probe editing

    public func upsertProbe(_ probe: ProbeConfig) throws {
        let valid = try probe.validated()
        if let i = probes.firstIndex(where: { $0.id == valid.id }) {
            probes[i] = valid
        } else {
            probes.append(valid)
        }
        lastHealth[valid.id] = nil
        persistProbes()
        schedule(valid)
    }

    public func setProbeEnabled(_ id: UUID, _ enabled: Bool) {
        guard let i = probes.firstIndex(where: { $0.id == id }) else { return }
        probes[i].enabled = enabled
        persistProbes()
        schedule(probes[i])
    }

    public func deleteProbe(_ id: UUID) {
        loops[id]?.stop()
        loops[id] = nil
        probes.removeAll { $0.id == id }
        results[id] = nil
        persistProbes()
        let history = self.history
        Task.detached { await history.removeSeries(prefix: "probe.\(id.uuidString)") }
    }

    public func replaceAll(topology: TopologyDocument, probes list: [ProbeConfig]) {
        stop()
        self.topology = topology
        probes = list
        results.removeAll()
        persistTopology()
        persistProbes()
    }
}
