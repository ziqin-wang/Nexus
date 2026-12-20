import Foundation
import Observation

/// Everything that belongs to one mode (Simulation or Live). Swapped wholesale on mode change,
/// so simulated data and real configuration can never mix.
@MainActor
@Observable
public final class Workspace {
    public let mode: AppMode
    public let history: HistoryStore
    public let events: EventStore
    public let servers: ServerStore
    public let network: NetworkStore
    public let ssh: SSHStore
    public let subscriptions: SubscriptionStore
    public let ai: AIUsageStore
    public let research: ResearchStore
    private let directory: DataDirectory

    init(mode: AppMode, directory: DataDirectory, writer: DocumentWriter, gate: LiveAccessGate, secrets: SecretStore,
         dispatcher: NotificationDispatcher, launcher: TerminalLauncher?, clock: NexusClock, inMemoryHistory: Bool,
         settings: @escaping @MainActor () -> AppSettings) {
        self.mode = mode
        self.directory = directory
        let simulated = mode == .simulation
        let files = JSONFileStore(directory: directory.workspace(mode))
        history = HistoryStore(url: inMemoryHistory ? nil : directory.workspace(mode).appendingPathComponent("history.sqlite"))
        let events = EventStore(history: history, dispatcher: dispatcher, simulated: simulated, clock: clock, preferences: { settings().notifications })
        self.events = events
        let post: @MainActor (EventDraft) -> Void = { [weak events] in events?.post($0) }

        let serverProvider: ServerMetricsProvider = simulated
            ? MockServerProvider(clock: clock)
            : SSHServerProvider(gate: gate, knownHostsPath: directory.knownHostsURL(mode).path)
        let probeProvider: ProbeProvider = simulated
            ? MockProbeProvider(clock: clock)
            : LiveProbeProvider(gate: gate, secrets: secrets)

        servers = ServerStore(provider: serverProvider, history: history, files: files, writer: writer, clock: clock, settings: settings, post: post)
        network = NetworkStore(provider: probeProvider, history: history, files: files, writer: writer, clock: clock, settings: settings, post: post)
        ssh = SSHStore(files: files, writer: writer, gate: gate, launcher: launcher, clock: clock)
        subscriptions = SubscriptionStore(files: files, writer: writer, clock: clock, post: post)
        ai = AIUsageStore(files: files, writer: writer, clock: clock)
        research = ResearchStore(files: files, writer: writer, simulated: simulated, clock: clock, post: post)
    }

    func load(now: Date) async {
        let seed = mode == .simulation
        servers.load(seed: seed ? SeedData.servers(now: now) : nil)
        network.load(seedTopology: seed ? SeedData.topology() : nil, seedProbes: seed ? SeedData.probes() : nil)
        ssh.load(seed: seed ? SeedData.sshHosts(now: now) : nil)
        // AI usage and subscriptions are personal records: never seeded, in either mode.
        subscriptions.load(seed: nil)
        ai.load(seedRecords: nil, seedQuotas: nil)
        research.load(seed: seed ? SeedData.research(now: now) : nil)
        if seed { migrateSimulationSeed() }
        await events.load()
    }

    /// One-time cleanup for Simulation workspaces created by an older seed: removes exactly the
    /// items that seed generated (simulated AI records/quotas, the demo subscriptions).
    private func migrateSimulationSeed() {
        let marker = JSONFileStore(directory: directory.workspace(.simulation))
        let stored = (try? marker.load([String: Int].self, "seed-version.json"))?["version"] ?? 1
        guard stored < SeedData.version else { return }
        ai.removeSimulated()
        subscriptions.removeMatching(SeedData.legacySubscriptionSignatures, signature: SeedData.signature)
        for h in ssh.hosts where h.alias == nil {
            if let a = SeedData.hostAliases[h.host] { var c = h; c.alias = a; try? ssh.upsert(c) }
        }
        for s in servers.servers where s.sshAlias == nil {
            if let a = SeedData.serverAliases[s.id] { var c = s; c.sshAlias = a; try? servers.upsert(c) }
        }
        if let data = try? marker.encode(["version": SeedData.version]) { try? marker.write(data, "seed-version.json") }
    }

    func start(modules: AppSettings) {
        if modules.isEnabled(.servers) { servers.start() }
        if modules.isEnabled(.network) { network.start() }
        if modules.isEnabled(.subscriptions) { subscriptions.checkReminders() }
    }

    func stop() {
        servers.stop()
        network.stop()
    }

    func setActivity(_ level: ActivityLevel) {
        servers.setActivity(level)
        network.setActivity(level)
    }
}

/// Composition root. Owns long-lived services and the active workspace.
@MainActor
@Observable
public final class AppContainer {
    public let directory: DataDirectory
    public let settingsStore: SettingsStore
    public let gate: LiveAccessGate
    public let usage: LocalUsageStore
    public let local: LocalMonitorStore
    public private(set) var workspace: Workspace
    public private(set) var activity: ActivityLevel = .foreground
    public private(set) var isSwitchingMode = false
    public private(set) var started = false

    @ObservationIgnored public let writer: DocumentWriter
    @ObservationIgnored public let localHistory: HistoryStore
    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let dispatcher: NotificationDispatcher
    @ObservationIgnored private weak var launcher: TerminalLauncher?
    @ObservationIgnored private let clock: NexusClock
    @ObservationIgnored private let inMemoryHistory: Bool
    @ObservationIgnored private let maintenance = RepeatingTask()
    @ObservationIgnored private var lastPrune: Date = .distantPast
    @ObservationIgnored private var lastReminderCheck: Date = .distantPast

    public init(directory: DataDirectory, dispatcher: NotificationDispatcher = NullNotificationDispatcher(), launcher: TerminalLauncher? = nil,
                secrets: SecretStore, localProvider: LocalMetricsProvider = SystemMetricsSampler(), clock: NexusClock = SystemClock(),
                inMemoryHistory: Bool = false) {
        try? directory.prepare([.simulation])
        usage = LocalUsageStore(directory: directory.root.appendingPathComponent("Usage"))
        self.directory = directory
        self.dispatcher = dispatcher
        self.launcher = launcher
        self.secrets = secrets
        self.clock = clock
        self.inMemoryHistory = inMemoryHistory
        let writer = DocumentWriter()
        self.writer = writer
        let settingsStore = SettingsStore(directory: directory, writer: writer)
        self.settingsStore = settingsStore
        let mode = settingsStore.settings.mode
        let gate = LiveAccessGate(mode: mode)
        self.gate = gate
        localHistory = HistoryStore(url: inMemoryHistory ? nil : directory.localHistoryURL)
        let settingsProvider: @MainActor () -> AppSettings = { [weak settingsStore] in settingsStore?.settings ?? AppSettings() }
        if mode == .live { try? directory.prepare([.live]) }
        let ws = Workspace(mode: mode, directory: directory, writer: writer, gate: gate, secrets: secrets, dispatcher: dispatcher,
                           launcher: launcher, clock: clock, inMemoryHistory: inMemoryHistory, settings: settingsProvider)
        workspace = ws
        var postLocal: (@MainActor (EventDraft) -> Void)?
        local = LocalMonitorStore(provider: localProvider, history: localHistory, settings: settingsProvider, post: { postLocal?($0) })
        postLocal = { [weak self] draft in self?.workspace.events.post(draft) }
    }

    public var settings: AppSettings { settingsStore.settings }
    public var mode: AppMode { workspace.mode }

    public func start() async {
        guard !started else { return }
        started = true
        await workspace.load(now: clock.now)
        if settings.isEnabled(.localMonitor) { local.start() }
        if settings.isEnabled(.aiUsage) { usage.refresh() }
        workspace.start(modules: settings)
        startMaintenance()
    }

    private func startMaintenance() {
        maintenance.start(initialDelay: 30, interval: { 60 }) { [weak self] in
            await self?.runMaintenance()
        }
    }

    func runMaintenance() async {
        let now = clock.now
        if settings.isEnabled(.aiUsage), now.timeIntervalSince(usage.lastCatchUp) >= (activity == .background ? 900 : 300) { usage.refresh() }
        let retention = settings.retention
        await localHistory.flush(now: now)
        await workspace.history.flush(now: now)
        if now.timeIntervalSince(lastPrune) > 6 * 3_600 {
            lastPrune = now
            await localHistory.prune(retention: retention, now: now)
            await workspace.history.prune(retention: retention, now: now)
        }
        if now.timeIntervalSince(lastReminderCheck) > 3_600, settings.isEnabled(.subscriptions) {
            lastReminderCheck = now
            workspace.subscriptions.checkReminders()
        }
        if settings.isEnabled(.research) { workspace.research.advanceSimulation() }
    }

    public func setActivity(_ level: ActivityLevel) {
        guard level != activity else { return }
        activity = level
        usage.background = level == .background
        local.setActivity(level)
        workspace.setActivity(level)
    }

    /// Applies module on/off changes to running collectors.
    public func applyModuleSettings() {
        let s = settings
        if s.isEnabled(.localMonitor) {
            if !local.isSampling { local.start() }
        } else { local.stop() }
        if s.isEnabled(.aiUsage) { usage.refresh() } else { usage.stop() }
        if s.isEnabled(.servers) { workspace.servers.start() } else { workspace.servers.stop() }
        if s.isEnabled(.network) { workspace.network.start() } else { workspace.network.stop() }
    }

    /// Switches workspaces. Live mode requires `confirmed == true` (the UI shows a disclosure first).
    public func switchMode(to mode: AppMode, confirmed: Bool) async throws {
        guard mode != workspace.mode else { return }
        if mode == .live && !confirmed { throw LiveAccessDenied(capability: .remoteMonitoring) }
        isSwitchingMode = true
        defer { isSwitchingMode = false }
        workspace.stop()
        await workspace.history.flush(now: clock.now, includeOpen: true)
        await writer.flush()
        if mode == .live { try directory.prepare([.live]) }
        settingsStore.update {
            $0.mode = mode
            if mode == .live { $0.liveModeConfirmedAt = self.clock.now }
        }
        gate.setMode(mode)
        let settingsProvider: @MainActor () -> AppSettings = { [weak settingsStore] in settingsStore?.settings ?? AppSettings() }
        let ws = Workspace(mode: mode, directory: directory, writer: writer, gate: gate, secrets: secrets, dispatcher: dispatcher,
                           launcher: launcher, clock: clock, inMemoryHistory: inMemoryHistory, settings: settingsProvider)
        await ws.load(now: clock.now)
        ws.setActivity(activity)
        workspace = ws
        if started { ws.start(modules: settings) }
        NXLog.app.notice("Switched workspace to \(mode.rawValue, privacy: .public)")
    }

    /// Restores the fictional demo data. Only affects the Simulation workspace.
    public func resetSimulationData() async throws {
        guard workspace.mode == .simulation else { return }
        workspace.stop()
        await writer.flush()
        let ws = directory.workspace(.simulation)
        for name in ["servers.json", "topology.json", "probes.json", "ssh-hosts.json", "research.json"] {
            try? FileManager.default.removeItem(at: ws.appendingPathComponent(name))
        }
        await workspace.history.eraseAll()
        let settingsProvider: @MainActor () -> AppSettings = { [weak settingsStore] in settingsStore?.settings ?? AppSettings() }
        let fresh = Workspace(mode: .simulation, directory: directory, writer: writer, gate: gate, secrets: secrets, dispatcher: dispatcher,
                              launcher: launcher, clock: clock, inMemoryHistory: inMemoryHistory, settings: settingsProvider)
        await fresh.load(now: clock.now)
        fresh.setActivity(activity)
        workspace = fresh
        if started { fresh.start(modules: settings) }
    }

    public func eraseLocalHistory() async {
        await localHistory.eraseAll()
    }

    // MARK: Export / import

    public func exportConfiguration(includeConnectionDetails: Bool) throws -> Data {
        let w = workspace
        let bundle = ConfigBundle(exportedAt: clock.now, includesConnectionDetails: true, servers: w.servers.servers, sshHosts: w.ssh.hosts,
                                  topology: w.network.topology, probes: w.network.probes, subscriptions: w.subscriptions.subscriptions,
                                  research: w.research.tasks, aiRecords: w.ai.records, aiQuotas: w.ai.quotas)
        return try ConfigBundle.encoder().encode(includeConnectionDetails ? bundle : bundle.redactingConnectionDetails())
    }

    /// Replaces the current workspace's configuration. Monitoring and checks arrive disabled.
    public func importConfiguration(_ data: Data) throws {
        let bundle = try ConfigBundle.decoder().decode(ConfigBundle.self, from: data).sanitizedForImport()
        guard bundle.format == "nexus.config.v1" else { throw ValidationError.invalidPath }
        let w = workspace
        func unique<T:Identifiable>(_ items:[T]) -> Bool { Set(items.map(\.id)).count == items.count }
        guard bundle.includesConnectionDetails, unique(bundle.servers), unique(bundle.sshHosts),
              unique(bundle.probes), unique(bundle.topology.nodes), unique(bundle.topology.edges),
              unique(bundle.subscriptions),unique(bundle.research),unique(bundle.aiRecords),unique(bundle.aiQuotas),
              bundle.topology.nodes.count <= 500,bundle.topology.edges.count <= 2000,
              bundle.topology.edges.allSatisfy({ bundle.topology.node($0.from) != nil && bundle.topology.node($0.to) != nil && $0.from != $0.to })
              else { throw ValidationError.invalidPath }
        let servers = try bundle.servers.map { try $0.validated() }
        let hosts = try bundle.sshHosts.map { try $0.validated() }
        let probes = try bundle.probes.map { try $0.validated() }
        let subs = try bundle.subscriptions.map { try $0.validated() }
        let research = try bundle.research.map { try $0.validated() }
        let records = try bundle.aiRecords.map { try $0.validated() }
        w.servers.replaceAll(servers)
        w.ssh.replaceAll(hosts)
        w.network.replaceAll(topology: bundle.topology, probes: probes)
        w.subscriptions.replaceAll(subs)
        w.research.replaceAll(research)
        w.ai.replaceAll(records: records, quotas: bundle.aiQuotas)
        if started { w.start(modules: settings) }
    }

    // MARK: Shutdown

    public func shutdown() async {
        maintenance.stop()
        usage.stop()
        local.stop()
        workspace.stop()
        await localHistory.flush(now: clock.now, includeOpen: true)
        await workspace.history.flush(now: clock.now, includeOpen: true)
        await writer.flush()
    }

    public func requestNotificationPermission() async -> Bool {
        await dispatcher.requestAuthorization()
    }

    public func notificationAuthorization() async -> NotificationAuthorization {
        await dispatcher.authorization()
    }

    public func storageFootprint() async -> (local: (Int, Int, Int), workspace: (Int, Int, Int)) {
        let l = await localHistory.rowCount()
        let w = await workspace.history.rowCount()
        return ((l.minute, l.hour, l.events), (w.minute, w.hour, w.events))
    }

    // MARK: Cross-module summaries

    public struct Attention: Identifiable, Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case server, gpu, network, task, subscription, local }
        public var id: String
        public var kind: Kind
        public var severity: EventSeverity
        public var title: String
        public var detail: String
        public var module: AppModule
    }

    /// Current problems derived from live state (not from the event log), most severe first.
    public func attentionItems() -> [Attention] {
        var items: [Attention] = []
        let s = settings
        let w = workspace
        if s.isEnabled(.servers) {
            for server in w.servers.servers {
                guard let rt = w.servers.runtime[server.id] else { continue }
                if case .offline(let since, let error) = rt.state {
                    items.append(Attention(id: "srv-\(server.id)", kind: .server, severity: .critical, title: L("%@ offline", server.name),
                                           detail: L("Since %@ · %@", NXFormat.relative(since, now: clock.now), error.resolved), module: .servers))
                } else if case .retrying(let n, _) = rt.state {
                    items.append(Attention(id: "srv-r-\(server.id)", kind: .server, severity: .warning, title: L("%@ not responding", server.name),
                                           detail: LP("%@ failed attempt, retrying with backoff", "%@ failed attempts, retrying with backoff", n), module: .servers))
                }
                if let snap = rt.latest, rt.state.isOnline {
                    for g in snap.gpus {
                        if let f = g.memoryFraction, f >= server.gpuMemoryAlertThreshold {
                            items.append(Attention(id: "vram-\(server.id)-\(g.index)", kind: .gpu, severity: .warning, title: L("GPU %@ VRAM %@", g.index, NXFormat.percent(f)),
                                                   detail: "\(server.name) · \(g.name)", module: .servers))
                        }
                    }
                }
            }
        }
        if s.isEnabled(.network) {
            for p in w.network.probes {
                if case .down(let n) = w.network.health(p) {
                    items.append(Attention(id: "probe-\(p.id)", kind: .network, severity: p.role == .reachability ? .critical : .warning,
                                           title: p.name, detail: L("%@ consecutive failures · %@", n, w.network.scopeDescription(p.scope)), module: .network))
                } else if let last = w.network.results[p.id]?.last, last.baselineMatched == false {
                    items.append(Attention(id: "base-\(p.id)", kind: .network, severity: .warning, title: L("Baseline mismatch"),
                                           detail: L("%@ observed “%@”", p.name, last.observedValue ?? "—"), module: .network))
                }
            }
        }
        if s.isEnabled(.subscriptions) {
            for u in w.subscriptions.upcoming(days: 3) {
                items.append(Attention(id: "sub-\(u.id)", kind: .subscription, severity: .info,
                                       title: u.daysAway == 0 ? L("%@ renews today", u.subscription.name) : L("%@ renews in %@ days", u.subscription.name, u.daysAway),
                                       detail: NXFormat.currency(u.subscription.price, code: u.subscription.currency), module: .subscriptions))
            }
        }
        if let snap = local.latest {
            if let m = snap.memory.value, m.pressure != .normal {
                items.append(Attention(id: "local-mem", kind: .local, severity: m.pressure == .critical ? .critical : .warning,
                                       title: L("Memory pressure: %@", m.pressure.title), detail: L("Swap %@", NXFormat.bytes(m.swapUsed)), module: .localMonitor))
            }
            if snap.system.thermal == .serious || snap.system.thermal == .critical {
                items.append(Attention(id: "local-thermal", kind: .local, severity: .warning, title: L("Thermal state: %@", snap.system.thermal.title),
                                       detail: L("macOS may be throttling performance"), module: .localMonitor))
            }
        }
        return items.sorted { $0.severity > $1.severity }
    }
}
