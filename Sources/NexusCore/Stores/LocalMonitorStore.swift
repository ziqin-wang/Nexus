import Foundation
import Observation

@MainActor
@Observable
public final class LocalMonitorStore {
    public private(set) var latest: LocalSnapshot?
    public private(set) var isSampling = false
    /// Live series (last ~15 minutes at foreground cadence), keyed by `LocalSeries`.
    public private(set) var live: [LocalSeries: RingBuffer<MetricPoint>] = [:]
    public private(set) var interval: Double = 2

    @ObservationIgnored private let provider: LocalMetricsProvider
    @ObservationIgnored public let history: HistoryStore
    @ObservationIgnored private let settings: @MainActor () -> AppSettings
    @ObservationIgnored private let post: @MainActor (EventDraft) -> Void
    @ObservationIgnored private let loop = RepeatingTask()
    @ObservationIgnored private var activity: ActivityLevel = .foreground
    @ObservationIgnored private var cpuHighSince: Date?
    @ObservationIgnored public static let liveCapacity = 450

    public init(provider: LocalMetricsProvider, history: HistoryStore, settings: @escaping @MainActor () -> AppSettings, post: @escaping @MainActor (EventDraft) -> Void) {
        self.provider = provider
        self.history = history
        self.settings = settings
        self.post = post
    }

    public func start() {
        isSampling = true
        loop.start(interval: { [weak self] in self?.currentInterval() ?? 10 }) { [weak self] in
            await self?.tick()
        }
    }

    public func stop() {
        isSampling = false
        loop.stop()
    }

    public func setActivity(_ level: ActivityLevel) {
        let old = currentInterval()
        activity = level
        // Restart only when the cadence changes, so the loop wakes on the new schedule.
        if isSampling && currentInterval() < old { start() }
    }

    private func currentInterval() -> Double {
        let s = settings()
        let snap = latest?.system
        let v = RefreshPolicy.localInterval(activity: activity, settings: s.refresh, lowPower: snap?.lowPowerMode ?? false, thermal: snap?.thermal ?? .nominal)
        if interval != v { interval = v }
        return v
    }

    public func refreshNow() async { await tick() }

    func tick() async {
        let options = LocalSamplingOptions(settings().privacy)
        let snap = await provider.sample(options: options)
        if !Task.isCancelled { ingest(snap) }
    }

    /// Applies a snapshot: live buffers, history and threshold alerts. Internal for tests.
    func ingest(_ snap: LocalSnapshot) {
        latest = snap
        var values: [(LocalSeries, Double)] = []
        if let cpu = snap.cpu.value {
            values += [(.cpu, cpu.total * 100), (.cpuUser, cpu.user * 100), (.cpuSystem, cpu.system * 100)]
        }
        if let m = snap.memory.value {
            values.append((.memory, m.usedFraction * 100))
            if let p = m.pressureLevel { values.append((.memoryPressure, p * 100)) }
            values.append((.swap, Double(m.swapUsed)))
        }
        if let d = snap.disk.value {
            if let r = d.readBytesPerSecond.value { values.append((.diskRead, r)) }
            if let w = d.writeBytesPerSecond.value { values.append((.diskWrite, w)) }
        }
        if let n = snap.network.value { values += [(.netIn, n.bytesInPerSecond), (.netOut, n.bytesOutPerSecond)] }
        if let b = snap.battery.value {
            values.append((.battery, b.level * 100))
            if let w = b.batteryPowerWatts { values.append((.batteryPower, w)) }
        }

        var buffers = live
        for (series, value) in values {
            var buffer = buffers[series] ?? RingBuffer(capacity: Self.liveCapacity)
            buffer.append(MetricPoint(date: snap.timestamp, value: value))
            buffers[series] = buffer
        }
        live = buffers
        let history = self.history
        let rows = values.map { ($0.0.rawValue, $0.1) }
        let ts = snap.timestamp
        Task.detached(priority: .utility) { await history.record(rows, at: ts) }
        evaluateAlerts(snap)
    }

    public func points(_ series: LocalSeries) -> [MetricPoint] {
        live[series]?.elements ?? []
    }

    public func points(_ series: LocalSeries, within seconds: TimeInterval, now: Date = Date()) -> [MetricPoint] {
        let cutoff = now.addingTimeInterval(-seconds)
        return points(series).filter { $0.date >= cutoff }
    }

    /// Series for any range: live buffer for short ranges, history database otherwise.
    public func series(_ series: LocalSeries, range: TimeRange, now: Date = Date()) async -> [MetricPoint] {
        if range.isLive { return points(series, within: range.duration, now: now) }
        return await history.query(series.rawValue, from: now.addingTimeInterval(-range.duration), to: now, maxPoints: 300)
    }

    private func evaluateAlerts(_ snap: LocalSnapshot) {
        let t = settings().localAlerts
        if let cpu = snap.cpu.value {
            if cpu.total >= t.cpu {
                if cpuHighSince == nil { cpuHighSince = snap.timestamp }
                if let since = cpuHighSince, snap.timestamp.timeIntervalSince(since) >= 120 {
                    post(EventDraft(category: .localResource, severity: .warning, title: LocalizedText("Sustained high CPU"),
                                    message: LocalizedText("CPU usage has stayed above %@ for over two minutes.", raw: NXFormat.percent(t.cpu)), dedupKey: "local.cpu", cooldownMinutes: 60))
                }
            } else {
                cpuHighSince = nil
            }
        }
        if t.memoryPressure, let m = snap.memory.value, m.pressure == .critical {
            post(EventDraft(category: .localResource, severity: .critical, title: LocalizedText("Memory pressure is critical"),
                            message: LocalizedText("macOS reports critical memory pressure. Swap in use: %@.", raw: NXFormat.bytes(m.swapUsed)), dedupKey: "local.mem", cooldownMinutes: 60))
        }
        if let d = snap.disk.value, d.total > 0, Double(d.available) / Double(d.total) < t.diskFree {
            post(EventDraft(category: .localResource, severity: .warning, title: LocalizedText("Startup disk is almost full"),
                            message: LocalizedText("%@ available of %@.", raw: NXFormat.bytes(d.available, style: .file), NXFormat.bytes(d.total, style: .file)), dedupKey: "local.disk", cooldownMinutes: 720))
        }
        if let b = snap.battery.value, b.state == .discharging, b.level <= t.batteryLow {
            post(EventDraft(category: .localResource, severity: .warning, title: LocalizedText("Battery low"),
                            message: LocalizedText("Battery at %@.", raw: NXFormat.percent(b.level)), dedupKey: "local.battery", cooldownMinutes: 120))
        }
    }
}
