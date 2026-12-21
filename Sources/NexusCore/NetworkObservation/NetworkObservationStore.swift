import Darwin
import Foundation
import Observation

// MARK: - Sources and cost

/// How a reading arrived: pushed by the system, or read when NEXUS refreshed.
public enum NetworkDelivery: String, Sendable {
    case event, read
}

/// Where a source sends its readings. Safe to call from any thread; readings reach the store on
/// the main actor in the order they were sent.
public struct NetworkReadingSink: Sendable {
    private let deliver: @Sendable (NetworkReading, NetworkDelivery) -> Void

    public init(_ deliver: @escaping @Sendable (NetworkReading, NetworkDelivery) -> Void) {
        self.deliver = deliver
    }

    public func send(_ reading: NetworkReading, _ delivery: NetworkDelivery) { deliver(reading, delivery) }
}

/// A provider of network readings. `SystemNetworkSource` reads this Mac; `SimulatedNetworkSource`
/// produces fictional data. Neither sends network traffic.
public protocol NetworkObservationSource: AnyObject, Sendable {
    var mode: AppMode { get }
    var meter: ObservationCostMeter { get }
    /// Begins event delivery. Must not read anything before this call.
    func start(_ sink: NetworkReadingSink)
    /// Reads the polled sources now (Wi-Fi, neighbour table, interfaces, counters) and re-reads
    /// the current path and configuration.
    func refresh()
    func stop()
}

/// Counts the CPU time each source spends on its own work. Whether NEXUS uses the network at
/// all is checked separately, from outside the observation code (`ProcessNetworkCheck`).
public final class ObservationCostMeter: Sendable {
    private let cpu = LockedValue<[ObservationSource: UInt64]>([:])

    public init() {}

    public func measure<T>(_ source: ObservationSource, _ body: () throws -> T) rethrows -> T {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        defer {
            let spent = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) &- start
            cpu.withLock { $0[source, default: 0] &+= spent }
        }
        return try body()
    }

    public var cpuSeconds: [ObservationSource: Double] { cpu.value.mapValues { Double($0) / 1e9 } }
}

public struct SourceActivity: Sendable, Equatable {
    /// Updates the system pushed.
    public var events = 0
    /// Reads NEXUS made on refresh.
    public var reads = 0
    /// Updates that produced at least one recorded change.
    public var effective = 0
    /// System pushes identical to the previous reading from the same source. Reads on a timer
    /// are expected to repeat and are not counted.
    public var unchanged = 0
    /// Readings the system call failed to produce.
    public var failed = 0
    /// Readings knowingly without a value (not present, not measurable yet), and why.
    public var unavailable = 0
    public var unavailableReasons: [UnavailableReason: Int] = [:]
    /// Wi-Fi readings that were connected but carried no signal strength.
    public var partial = 0
    /// Longest time between two reads while awake, and reads that came later than expected.
    public var longestReadGap: TimeInterval = 0
    public var lateReads = 0
    public var lastAt: Date?
    var lastReadAt: Date?
    public var cpuSeconds: Double = 0

    public init() {}
}

/// Time from a source handing over a reading to the store having merged it.
public struct DeliveryTiming: Sendable, Equatable {
    public var count = 0
    public var total: TimeInterval = 0
    public var longest: TimeInterval = 0

    public var average: TimeInterval? { count > 0 ? total / Double(count) : nil }

    mutating func record(_ seconds: TimeInterval) {
        count += 1
        total += seconds
        longest = max(longest, seconds)
    }
}

/// How long values read before a sleep stayed on screen after the wake, until every polled
/// source had been read again.
public struct WakeRefreshTiming: Sendable, Equatable {
    public var wakes = 0
    public var completed = 0
    public var longest: TimeInterval = 0
}

/// Bytes counted since observation started.
public struct TrafficTotals: Sendable, Equatable {
    /// On the physical link carrying the connection at the time.
    public var link = ByteCount()
    /// Seconds in which a link was measured (not counting time without a connection).
    public var linkSeconds: TimeInterval = 0
    /// Every interface added up: activity, with tunnelled data counted more than once.
    public var allInterfaces = ByteCount()
    public var measuredSeconds: TimeInterval = 0
}

public struct ObservationCost: Sendable, Equatable {
    public var since: Date?
    public var elapsed: TimeInterval = 0
    /// CPU time spent inside the observation sources.
    public var observationCPU: Double = 0
    /// CPU time of the whole process since observation started, interface included.
    public var processCPU: Double = 0
    public var memoryFootprint: UInt64?
    public var refreshes = 0
    public var events = 0
    /// This process's own sockets, sampled at every refresh.
    public var processNetwork = ProcessNetworkCheck()

    public var observationCPUPercent: Double? { elapsed > 1 ? observationCPU / elapsed * 100 : nil }
    public var processCPUPercent: Double? { elapsed > 1 ? processCPU / elapsed * 100 : nil }
    /// Times per minute NEXUS woke to read or was woken by an update.
    public var wakeupsPerMinute: Double? { elapsed > 1 ? Double(refreshes + events) / elapsed * 60 : nil }
}

enum ProcessUsage {
    static func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    static func memoryFootprint() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }
}

// MARK: - Series

/// Recent values for charts. Kept in memory only.
public struct NetworkSeries: Sendable, Equatable {
    /// What carried the connection, as reported. Unknown moments (no report yet, just woke) are
    /// not recorded, so a span lasts until the next known state.
    public enum LinkState: String, Sendable, Hashable {
        case wifi, wired, cellular, other, offline, asleep
    }

    public struct LinkSpan: Sendable, Equatable {
        public var start: Date
        public var state: LinkState
    }

    public private(set) var link: [LinkSpan] = []
    public private(set) var rssi: [MetricPoint] = []
    public private(set) var noise: [MetricPoint] = []
    public private(set) var transmitRate: [MetricPoint] = []
    /// Traffic on the physical link carrying the connection. No points while not connected.
    public private(set) var linkDownload: [MetricPoint] = []
    public private(set) var linkUpload: [MetricPoint] = []
    public var retention: TimeInterval = 6 * 3600

    public init() {}

    mutating func recordLink(_ state: LinkState?, at date: Date) {
        guard let state, link.last?.state != state else { return }
        link.append(LinkSpan(start: date, state: state))
    }

    static func linkState(_ s: NetworkSnapshot) -> LinkState? {
        if s.isAsleep { return .asleep }
        let overview = NetworkOverview(s)
        switch overview.status {
        case .connected:
            switch overview.link?.kind {
            case .wifi: return .wifi
            case .wiredEthernet: return .wired
            case .cellular: return .cellular
            default: return .other
            }
        case .disconnected: return .offline
        case .asleep: return .asleep
        case .waking, .waiting: return nil
        }
    }

    mutating func record(_ reading: NetworkReading, in snapshot: NetworkSnapshot, at date: Date) {
        switch reading {
        case .wifi(.value(let w)) where w.isPoweredOn && w.isAssociated:
            if let v = w.rssi { rssi.append(MetricPoint(date: date, value: Double(v))) }
            if let v = w.noise { noise.append(MetricPoint(date: date, value: Double(v))) }
            if let v = w.transmitRate { transmitRate.append(MetricPoint(date: date, value: v)) }
        case .counters:
            guard let t = snapshot.traffic.value.value?.link else { return }
            linkDownload.append(MetricPoint(date: date, value: t.bytesInPerSecond))
            linkUpload.append(MetricPoint(date: date, value: t.bytesOutPerSecond))
        default:
            return
        }
        trim(before: date.addingTimeInterval(-retention))
    }

    private mutating func trim(before cutoff: Date) {
        // Trim in batches so appends stay cheap.
        guard let first = rssi.first?.date ?? linkDownload.first?.date, first < cutoff.addingTimeInterval(-600) else { return }
        rssi.removeAll { $0.date < cutoff }
        noise.removeAll { $0.date < cutoff }
        transmitRate.removeAll { $0.date < cutoff }
        linkDownload.removeAll { $0.date < cutoff }
        linkUpload.removeAll { $0.date < cutoff }
        // Keep the span that was current at the cutoff.
        if let keep = link.lastIndex(where: { $0.start <= cutoff }), keep > 0 { link.removeFirst(keep) }
    }
}

// MARK: - Store

/// Merges readings into one snapshot, records changes and keeps recent series. Nothing is
/// written to disk.
@MainActor
@Observable
public final class NetworkObservationStore {
    public private(set) var snapshot: NetworkSnapshot
    public private(set) var log = NetworkChangeLog()
    public private(set) var series = NetworkSeries()
    public private(set) var activity: [ObservationSource: SourceActivity] = [:]
    public private(set) var cost = ObservationCost()
    public private(set) var transferred = TrafficTotals()
    public private(set) var delivery = DeliveryTiming()
    public private(set) var wakeRefresh = WakeRefreshTiming()
    public private(set) var isRunning = false
    /// When the first reading since the last reset arrived.
    public private(set) var firstReadingAt: Date?
    /// The shortest and longest refresh interval used since the last reset.
    public private(set) var intervalsUsed: ClosedRange<TimeInterval>?
    /// Seconds between refreshes of the polled sources.
    public var refreshInterval: TimeInterval = 5 {
        didSet { if isRunning && refreshInterval != oldValue { schedule() } }
    }

    @ObservationIgnored private var source: (any NetworkObservationSource)?
    @ObservationIgnored private let clock: NexusClock
    @ObservationIgnored private var detector = NetworkChangeDetector()
    @ObservationIgnored private let ticker = RepeatingTask()
    @ObservationIgnored private var followUp: Task<Void, Never>?
    @ObservationIgnored private var pendingWake: Date?
    @ObservationIgnored private var disconnectedAt: Date?
    @ObservationIgnored private var processCPUAtStart: Double = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastReading: [ObservationSource: NetworkReading] = [:]
    @ObservationIgnored private var awaitingAfterWake: Set<ObservationSource> = []
    /// When the system last pushed a path. A path NEXUS reads itself is the monitor's latest
    /// known value, which right after a wake may still describe the network before the sleep.
    @ObservationIgnored private var pathPushedAt: Date?

    /// Sources NEXUS reads on a timer (the others push their updates).
    public static let polledSources: Set<ObservationSource> = [.wireless, .neighborTable, .interfaceList, .interfaceCounters]

    public init(mode: AppMode = .simulation, clock: NexusClock = SystemClock()) {
        self.clock = clock
        snapshot = NetworkSnapshot(mode: mode)
    }

    public var mode: AppMode { snapshot.mode }

    /// Starts observing with `source`, discarding everything observed before unless
    /// `keepingHistory` (used to continue seeded simulated history).
    public func start(_ source: any NetworkObservationSource, keepingHistory: Bool = false) {
        stop()
        if !keepingHistory { reset(mode: source.mode) }
        self.source = source
        generation += 1
        let gen = generation
        source.start(NetworkReadingSink { [weak self] reading, delivery in
            let handedOver = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == gen else { return }
                    self.ingest(reading, delivery: delivery)
                    self.delivery.record(Double(DispatchTime.now().uptimeNanoseconds &- handedOver) / 1e9)
                }
            }
        })
        isRunning = true
        cost.since = clock.now
        processCPUAtStart = ProcessUsage.cpuSeconds()
        schedule()
    }

    public func stop() {
        ticker.stop()
        followUp?.cancel()
        followUp = nil
        source?.stop()
        source = nil
        generation += 1
        isRunning = false
    }

    /// Reads the polled sources now.
    public func refreshNow() {
        guard let source, !snapshot.isAsleep else { return }
        source.refresh()
        cost.refreshes += 1
        cost.processNetwork.record(ProcessSocketSample.current())
        updateCost()
    }

    public func systemWillSleep() { ingest(.power(.willSleep), delivery: .event) }
    public func systemDidWake() { ingest(.power(.didWake), delivery: .event) }

    /// Starts from a clean state. Used when switching sources and to seed simulated history.
    public func reset(mode: AppMode) {
        snapshot = NetworkSnapshot(mode: mode)
        log = NetworkChangeLog()
        series = NetworkSeries()
        activity = [:]
        cost = ObservationCost()
        transferred = TrafficTotals()
        delivery = DeliveryTiming()
        wakeRefresh = WakeRefreshTiming()
        detector = NetworkChangeDetector()
        pendingWake = nil
        disconnectedAt = nil
        lastReading = [:]
        awaitingAfterWake = []
        pathPushedAt = nil
        firstReadingAt = nil
        intervalsUsed = nil
    }

    /// Merges one reading. `date` is for replaying recorded or simulated history.
    public func ingest(_ reading: NetworkReading, delivery: NetworkDelivery = .event, at date: Date? = nil) {
        let now = date ?? clock.now
        if firstReadingAt == nil { firstReadingAt = now }
        if case .path = reading, delivery == .event { pathPushedAt = now }
        snapshot.apply(reading, at: now)
        var kinds = detector.detect(reading, in: snapshot)

        switch reading {
        case .power(.willSleep):
            kinds.insert(.sleep, at: 0)
            if date == nil { ticker.stop() }
            // The gap across a sleep is not a late read.
            for s in activity.keys { activity[s]?.lastReadAt = nil }
        case .power(.didWake):
            kinds.insert(.wake, at: 0)
            pendingWake = now
            wakeRefresh.wakes += 1
            awaitingAfterWake = Self.polledSources
            if date == nil, isRunning { schedule() }
        default:
            break
        }

        if kinds.contains(where: { if case .disconnected = $0 { true } else { false } }) { disconnectedAt = now }
        var outage: TimeInterval?
        if kinds.contains(where: { if case .connected = $0 { true } else { false } }), let down = disconnectedAt {
            outage = now.timeIntervalSince(down)
            disconnectedAt = nil
        }
        if let wake = pendingWake, isReady(since: wake) {
            kinds.append(.readyAfterWake(seconds: now.timeIntervalSince(wake)))
            pendingWake = nil
        }
        if kinds.contains(where: \.startsNewAttachment) { snapshot.epoch += 1 }

        let recorded = log.record(kinds, at: now, source: reading.source, epoch: snapshot.epoch, outage: outage)
        series.record(reading, in: snapshot, at: now)
        series.recordLink(NetworkSeries.linkState(snapshot), at: now)
        if case .counters = reading, let t = snapshot.traffic.value.value {
            if let link = t.linkBytes {
                transferred.link += link
                transferred.linkSeconds += t.interval
            }
            transferred.allInterfaces += t.allBytes
            transferred.measuredSeconds += t.interval
        }

        var a = activity[reading.source] ?? SourceActivity()
        if delivery == .event { a.events += 1; cost.events += 1 } else { a.reads += 1 }
        if !recorded.isEmpty { a.effective += 1 }
        if delivery == .event, lastReading[reading.source] == reading { a.unchanged += 1 }
        lastReading[reading.source] = reading
        switch reading.availability {
        case .failed: a.failed += 1
        case .unavailable:
            a.unavailable += 1
            if let r = reading.unavailableReason { a.unavailableReasons[r, default: 0] += 1 }
        case .partial: a.partial += 1
        case .complete: break
        }
        if delivery == .read {
            if let last = a.lastReadAt {
                let gap = now.timeIntervalSince(last)
                a.longestReadGap = max(a.longestReadGap, gap)
                if gap > lateReadThreshold { a.lateReads += 1 }
            }
            a.lastReadAt = now
            if !awaitingAfterWake.isEmpty, awaitingAfterWake.remove(reading.source) != nil, awaitingAfterWake.isEmpty, let wake = snapshot.lastWake {
                wakeRefresh.completed += 1
                wakeRefresh.longest = max(wakeRefresh.longest, now.timeIntervalSince(wake))
            }
        }
        a.lastAt = now
        activity[reading.source] = a

        // A system event usually comes with changes the polled sources show only when read.
        if date == nil, delivery == .event, reading.source.isEventDriven, reading.source != .power { scheduleFollowUp() }
    }

    /// A read later than this after the previous one counts as late.
    public var lateReadThreshold: TimeInterval { max(refreshInterval * 2.5, refreshInterval + 2) }

    /// The network counts as ready after a wake once the system has pushed a usable path since the
    /// wake and the configuration has been read since. NEXUS's own re-read of the path does not
    /// count: it may return the state from before the sleep. Without a push, no time is recorded.
    private func isReady(since wake: Date) -> Bool {
        guard snapshot.isConnected, snapshot.configuration.value.value?.primaryInterface != nil,
              let p = pathPushedAt, let c = snapshot.configuration.observedAt else { return false }
        return p >= wake && c >= wake
    }

    private func schedule() {
        let i = refreshInterval
        intervalsUsed = intervalsUsed.map { min($0.lowerBound, i)...max($0.upperBound, i) } ?? i...i
        ticker.start(initialDelay: 0, interval: { [weak self] in self?.refreshInterval ?? 5 }) { [weak self] in
            self?.refreshNow()
        }
    }

    private func scheduleFollowUp() {
        followUp?.cancel()
        followUp = Task { @MainActor [weak self] in
            guard await Task.pause(seconds: 0.5) else { return }
            self?.refreshNow()
        }
    }

    private func updateCost() {
        guard let source, let since = cost.since else { return }
        cost.elapsed = clock.now.timeIntervalSince(since)
        let cpu = source.meter.cpuSeconds
        cost.observationCPU = cpu.values.reduce(0, +)
        for (s, seconds) in cpu { activity[s, default: SourceActivity()].cpuSeconds = seconds }
        cost.processCPU = max(0, ProcessUsage.cpuSeconds() - processCPUAtStart)
        cost.memoryFootprint = ProcessUsage.memoryFootprint()
    }
}
