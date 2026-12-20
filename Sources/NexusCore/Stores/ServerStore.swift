import Foundation
import Observation

@MainActor
@Observable
public final class ServerStore {
    public private(set) var servers: [ServerConfig] = []
    public private(set) var runtime: [UUID: ServerRuntime] = [:]
    /// Live series keyed by `ServerSeries` identifiers.
    public private(set) var live: [String: RingBuffer<MetricPoint>] = [:]

    @ObservationIgnored public let provider: ServerMetricsProvider
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let files: JSONFileStore
    @ObservationIgnored private let writer: DocumentWriter
    @ObservationIgnored private let clock: NexusClock
    @ObservationIgnored private let settings: @MainActor () -> AppSettings
    @ObservationIgnored private let post: @MainActor (EventDraft) -> Void
    @ObservationIgnored private var loops: [UUID: RepeatingTask] = [:]
    @ObservationIgnored private var activity: ActivityLevel = .foreground
    @ObservationIgnored private var idleSince: [String: Date] = [:]
    @ObservationIgnored private var idleNotified: Set<String> = []
    @ObservationIgnored private var inFlight = Set<UUID>()
    @ObservationIgnored private var running = false
    @ObservationIgnored public var offlineThreshold = 2
    @ObservationIgnored public static let liveCapacity = 360
    @ObservationIgnored static let fileName = "servers.json"

    public init(provider: ServerMetricsProvider, history: HistoryStore, files: JSONFileStore, writer: DocumentWriter, clock: NexusClock = SystemClock(),
                settings: @escaping @MainActor () -> AppSettings, post: @escaping @MainActor (EventDraft) -> Void) {
        self.provider = provider
        self.history = history
        self.files = files
        self.writer = writer
        self.clock = clock
        self.settings = settings
        self.post = post
    }

    public var isSimulated: Bool { provider.isSimulated }

    public func load(seed: [ServerConfig]?) {
        do {
            if let stored = try files.load([ServerConfig].self, Self.fileName) {
                servers = stored
            } else if let seed {
                servers = seed
                persist()
            }
        } catch {
            NXLog.storage.error("servers.json unreadable")
        }
        for s in servers where runtime[s.id] == nil { runtime[s.id] = ServerRuntime() }
    }

    private func persist() {
        guard let data = try? files.encode(servers) else { return }
        let url = files.url(Self.fileName), writer = self.writer
        writer.submit(data, to: url)
    }

    // MARK: Lifecycle

    public func start() {
        running = true
        for s in servers { schedule(s) }
    }

    public func stop() {
        running = false
        loops.values.forEach { $0.stop() }
        loops.removeAll()
    }

    public func setActivity(_ level: ActivityLevel) {
        activity = level
    }

    private func schedule(_ server: ServerConfig) {
        loops[server.id]?.stop()
        loops[server.id] = nil
        guard running, server.monitoringEnabled else {
            var rt = runtime[server.id] ?? ServerRuntime()
            rt.state = .notMonitored
            rt.nextAttempt = nil
            runtime[server.id] = rt
            return
        }
        let loop = RepeatingTask()
        loops[server.id] = loop
        let id = server.id
        let stagger = Double(abs(id.hashValue % 1_000)) / 1_000
        loop.start(initialDelay: stagger, interval: { [weak self] in self?.nextDelay(id) ?? 60 }) { [weak self] in
            await self?.poll(id)
        }
    }

    func nextDelay(_ id: UUID) -> Double {
        guard let server = servers.first(where: { $0.id == id }) else { return 60 }
        let s = settings()
        let base = RefreshPolicy.remoteInterval(base: server.pollInterval, activity: activity, settings: s.refresh, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        let failures = runtime[id]?.consecutiveFailures ?? 0
        let delay = ExponentialBackoff(base: base, multiplier: 2, maximum: max(base, 600)).delay(afterFailures: failures)
        runtime[id]?.nextAttempt = clock.now.addingTimeInterval(delay)
        return delay
    }

    public func refreshNow(_ id: UUID) {
        guard let s = servers.first(where: { $0.id == id }), s.monitoringEnabled else { return }
        Task { await poll(id) }
    }

    // MARK: Polling

    func poll(_ id: UUID) async {
        guard let server = servers.first(where: { $0.id == id }), server.monitoringEnabled else { return }
        guard !inFlight.contains(id), inFlight.count < 3, !Task.isCancelled else { return }
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        var rt = runtime[id] ?? ServerRuntime()
        rt.lastAttempt = clock.now
        if case .notMonitored = rt.state { rt.state = .connecting }
        runtime[id] = rt
        do {
            let snap = try await provider.collect(server)
            guard !Task.isCancelled, servers.contains(server) else { return }
            handleSuccess(server, snap)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, servers.contains(server) else { return }
            handleFailure(server, error)
        }
    }

    func handleSuccess(_ server: ServerConfig, _ snap: ServerSnapshot) {
        var rt = runtime[server.id] ?? ServerRuntime()
        if case .offline(let since, _) = rt.state {
            post(EventDraft(category: .serverRecovered, severity: .info, title: LocalizedText("%@ is back online", raw: server.name),
                            message: LocalizedText("Reachable again after %@.", [.duration(clock.now.timeIntervalSince(since))]),
                            sourceID: server.id.uuidString, dedupKey: "srv.recovered.\(server.id)", cooldownMinutes: 1))
        }
        rt.state = .online
        rt.latest = snap
        rt.lastSuccess = snap.timestamp
        rt.consecutiveFailures = 0
        runtime[server.id] = rt

        var rows: [(String, Double)] = []
        if let c = snap.cpuUsage { rows.append((ServerSeries.cpu(server.id), c * 100)) }
        if let m = snap.memoryFraction { rows.append((ServerSeries.memory(server.id), m * 100)) }
        for g in snap.gpus {
            if let u = g.utilization { rows.append((ServerSeries.gpuUtil(server.id, g.index), u)) }
            if let f = g.memoryFraction { rows.append((ServerSeries.gpuMemory(server.id, g.index), f * 100)) }
        }
        var buffers = live
        for (key, value) in rows {
            var b = buffers[key] ?? RingBuffer(capacity: Self.liveCapacity)
            b.append(MetricPoint(date: snap.timestamp, value: value))
            buffers[key] = b
        }
        live = buffers
        let history = self.history, ts = snap.timestamp
        Task.detached(priority: .utility) { await history.record(rows, at: ts) }
        evaluateGPU(server, snap)
    }

    func handleFailure(_ server: ServerConfig, _ error: Error) {
        var rt = runtime[server.id] ?? ServerRuntime()
        rt.consecutiveFailures += 1
        let message: LocalizedText = (error as? ServerCollectionError)?.text
            ?? LocalizedText("%@", raw: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        if rt.consecutiveFailures >= offlineThreshold {
            if case .offline = rt.state {
                rt.state = .offline(since: offlineSince(rt), lastError: message)
            } else {
                let since = rt.lastSuccess ?? clock.now
                rt.state = .offline(since: since, lastError: message)
                post(EventDraft(category: .serverOffline, severity: .critical, title: LocalizedText("%@ is offline", raw: server.name),
                                message: LocalizedText("%@ consecutive collection failures. %@", [.raw("\(rt.consecutiveFailures)"), .nested(message)]),
                                sourceID: server.id.uuidString, dedupKey: "srv.offline.\(server.id)", cooldownMinutes: 5))
            }
        } else {
            rt.state = .retrying(failures: rt.consecutiveFailures, lastError: message)
        }
        runtime[server.id] = rt
    }

    private func offlineSince(_ rt: ServerRuntime) -> Date {
        if case .offline(let since, _) = rt.state { return since }
        return clock.now
    }

    func evaluateGPU(_ server: ServerConfig, _ snap: ServerSnapshot) {
        let now = clock.now
        for g in snap.gpus {
            let key = "\(server.id).\(g.index)"
            if let u = g.utilization, u <= server.gpuIdleUtilizationThreshold {
                let since = idleSince[key] ?? now
                idleSince[key] = since
                if now.timeIntervalSince(since) >= server.gpuIdleMinutes * 60, !idleNotified.contains(key) {
                    idleNotified.insert(key)
                    post(EventDraft(category: .gpuIdle, severity: .info, title: LocalizedText("GPU %@ on %@ is idle", raw: "\(g.index)", server.name),
                                    message: LocalizedText("%@ has been below %@% utilisation for %@.", [.raw(g.name), .raw("\(Int(server.gpuIdleUtilizationThreshold))"), .duration(now.timeIntervalSince(since))]),
                                    sourceID: server.id.uuidString, dedupKey: "gpu.idle.\(key)", cooldownMinutes: 60))
                }
            } else {
                idleSince[key] = nil
                idleNotified.remove(key)
            }
            if let f = g.memoryFraction, f >= server.gpuMemoryAlertThreshold {
                post(EventDraft(category: .gpuMemory, severity: .warning, title: LocalizedText("GPU %@ memory high on %@", raw: "\(g.index)", server.name),
                                message: LocalizedText("VRAM at %@ (threshold %@).", raw: NXFormat.percent(f), NXFormat.percent(server.gpuMemoryAlertThreshold)),
                                sourceID: server.id.uuidString, dedupKey: "gpu.mem.\(key)", cooldownMinutes: 30))
            }
        }
    }

    // MARK: Editing

    public func upsert(_ server: ServerConfig) throws {
        let valid = try server.validated()
        if let i = servers.firstIndex(where: { $0.id == valid.id }) {
            servers[i] = valid
        } else {
            servers.append(valid)
            runtime[valid.id] = ServerRuntime()
        }
        persist()
        schedule(valid)
    }

    public func setMonitoring(_ id: UUID, enabled: Bool) {
        guard let i = servers.firstIndex(where: { $0.id == id }) else { return }
        servers[i].monitoringEnabled = enabled
        persist()
        schedule(servers[i])
    }

    public func delete(_ id: UUID) {
        loops[id]?.stop()
        loops[id] = nil
        servers.removeAll { $0.id == id }
        runtime[id] = nil
        live = live.filter { !$0.key.hasPrefix("srv.\(id.uuidString)") }
        persist()
        let history = self.history
        Task.detached { await history.removeSeries(prefix: "srv.\(id.uuidString)") }
    }

    public func replaceAll(_ list: [ServerConfig]) {
        stop()
        servers = list
        runtime = Dictionary(uniqueKeysWithValues: list.map { ($0.id, ServerRuntime()) })
        live.removeAll()
        persist()
    }

    // MARK: Queries

    public func server(_ id: UUID?) -> ServerConfig? { servers.first { $0.id == id } }

    public func points(_ key: String) -> [MetricPoint] { live[key]?.elements ?? [] }

    public func historyPoints(_ key: String, range: TimeRange, now: Date = Date()) async -> [MetricPoint] {
        if range.isLive {
            let cutoff = now.addingTimeInterval(-range.duration)
            return points(key).filter { $0.date >= cutoff }
        }
        return await history.query(key, from: now.addingTimeInterval(-range.duration), to: now, maxPoints: 300)
    }

    public var monitored: [ServerConfig] { servers.filter(\.monitoringEnabled) }
    public var onlineCount: Int { servers.filter { runtime[$0.id]?.state.isOnline == true }.count }
    public var offlineCount: Int { servers.filter { runtime[$0.id]?.state.isOffline == true }.count }

    public struct GPUFleetSummary: Equatable, Sendable {
        public var total = 0
        public var busy = 0
        public var idle = 0
        public var averageUtilization: Double?
        public var memoryUsedMiB = 0.0
        public var memoryTotalMiB = 0.0
    }

    public var gpuSummary: GPUFleetSummary {
        var s = GPUFleetSummary()
        var utilSum = 0.0, utilCount = 0
        for server in servers {
            guard let rt = runtime[server.id], rt.state.isOnline, let snap = rt.latest else { continue }
            for g in snap.gpus {
                s.total += 1
                if let u = g.utilization {
                    utilSum += u; utilCount += 1
                    if u <= server.gpuIdleUtilizationThreshold { s.idle += 1 } else { s.busy += 1 }
                }
                s.memoryUsedMiB += g.memoryUsedMiB ?? 0
                s.memoryTotalMiB += g.memoryTotalMiB ?? 0
            }
        }
        s.averageUtilization = utilCount > 0 ? utilSum / Double(utilCount) : nil
        return s
    }
}
