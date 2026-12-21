import Foundation
import Observation

/// The network module of one workspace.
///
/// - Observation is passive and always on while the module is enabled: system path updates,
///   addresses, router, DNS, Wi-Fi signal and interface byte counters. It sends nothing.
/// - Quality checks (router echo + TCP handshake with confirmed targets) run only when the user
///   turned them on in settings. They are the only packets the module sends.
/// - Every closed minute goes into the history; in Live mode it is also appended to disk
///   (`NetworkHistoryArchive`, 8 days, owner-only files, no identifiers).
/// - Problem notifications are off by default; when on, one per problem as it qualifies.
///
/// Simulation mode runs the same pieces on a fictional network with a generated week of history,
/// simulated checks that send nothing, and no files.
@MainActor
@Observable
public final class NetworkMonitor {
    public let mode: AppMode
    public let store: NetworkObservationStore
    public private(set) var quality: NetworkQualityChecker
    public private(set) var recorder: NetworkHistoryRecorder
    public private(set) var isRunning = false
    /// Bytes of history on disk (Live mode); refreshed when written.
    public private(set) var storedBytes: Int64 = 0

    @ObservationIgnored private let archive: NetworkHistoryArchive?
    @ObservationIgnored private let settings: @MainActor () -> AppSettings
    @ObservationIgnored private let post: @MainActor (EventDraft) -> Void
    @ObservationIgnored private let clock: NexusClock
    @ObservationIgnored private let makeSource: @MainActor () -> any NetworkObservationSource
    @ObservationIgnored private var simulated: SimulatedNetworkSource?
    /// The simulated network's state while stopped, for `replaySimulated`.
    @ObservationIgnored private var stoppedNetwork: SimulatedNetwork?
    @ObservationIgnored private let housekeeping = RepeatingTask()
    @ObservationIgnored private var historyLoaded = false
    @ObservationIgnored private var alerts = NetworkAlerts()
    @ObservationIgnored private var activity: ActivityLevel = .foreground
    @ObservationIgnored private var cache: [String: NetworkRange] = [:]

    /// `folder` is where Live history is kept; nil keeps it in memory only.
    public init(mode: AppMode, folder: URL?, clock: NexusClock = SystemClock(),
                settings: @escaping @MainActor () -> AppSettings, post: @escaping @MainActor (EventDraft) -> Void,
                source: (@MainActor () -> any NetworkObservationSource)? = nil) {
        self.mode = mode
        self.clock = clock
        self.settings = settings
        self.post = post
        archive = mode == .live ? folder.map(NetworkHistoryArchive.init(folder:)) : nil
        makeSource = source ?? { mode == .live ? SystemNetworkSource() as any NetworkObservationSource : SimulatedNetworkSource() }
        let store = NetworkObservationStore(mode: mode, clock: clock)
        self.store = store
        let quality = mode == .live ? NetworkQualityChecker.live(store: store) : .simulated(store: store)
        self.quality = quality
        recorder = NetworkHistoryRecorder(store: store, quality: quality, clock: clock)
    }

    public var isSimulated: Bool { mode == .simulation }

    // MARK: Lifecycle

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        if mode == .simulation {
            startSimulated(now: clock.now)
        } else {
            if !historyLoaded, let archive {
                historyLoaded = true
                recorder.reset(NetworkHistory(archive.load(now: clock.now)))
                storedBytes = archive.size()
            }
            store.start(makeSource(), keepingHistory: true)
            recorder.onClose = { [weak self] in self?.closed($0) }
            recorder.start()
            applySettings()
        }
        applyActivity()
        housekeeping.start(initialDelay: 300, interval: { 300 }) { [weak self] in self?.housekeep() }
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        housekeeping.stop()
        recorder.catchUp(to: clock.now)
        recorder.stop()
        quality.turnOff()
        store.stop()
        flush()
    }

    /// Writes buffered history (also before sleep and at quit).
    public func flush() {
        guard let archive, archive.hasPending else { return }
        archive.flush()
        storedBytes = archive.size()
    }

    public func setActivity(_ level: ActivityLevel) {
        activity = level
        applyActivity()
    }

    public func systemWillSleep() {
        guard isRunning else { return }
        store.systemWillSleep()
        recorder.catchUp(to: clock.now)
        flush()
    }

    public func systemDidWake() {
        guard isRunning else { return }
        store.systemDidWake()
    }

    /// Follows the settings: quality checks on or off with the confirmed targets (Live mode; the
    /// simulation always shows simulated checks, which send nothing).
    public func applySettings() {
        guard isRunning, mode == .live else { return }
        let s = settings().network
        let targets = s.qualityTargets
        if s.qualityChecks, !targets.isEmpty {
            if !quality.isOn || quality.targets != targets { quality.turnOn(targets) }
        } else if quality.isOn {
            quality.turnOff()
        }
        applyActivity()
    }

    /// Deletes the stored history and starts a new one from now.
    public func clearHistory() {
        archive?.erase()
        storedBytes = 0
        recorder.reset()
        alerts = NetworkAlerts()
        cache = [:]
    }

    private func applyActivity() {
        store.refreshInterval = activity == .background ? 15 : 5
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled && settings().refresh.respectLowPowerMode
        quality.relaxed = lowPower
    }

    private func housekeep() {
        flush()
        archive?.prune(now: clock.now)
        applyActivity()
    }

    // MARK: Closed minutes

    private func closed(_ minute: NetworkMinute) {
        archive?.append(minute)
        for e in alerts.check(recorder.history) where settings().network.notifyProblems {
            post(NetworkAlerts.draft(for: e))
        }
    }

    // MARK: Simulation

    /// A fictional week: generated minute records up to forty minutes ago, then simulated readings
    /// and checks replayed through the store, the checker and the recorder like live data.
    /// `running: false` leaves everything stopped at `now` (screenshots and tests).
    public func startSimulated(now: Date, running: Bool = true, network: SimulatedNetwork = SimulatedNetwork()) {
        recorder.stop()
        quality.turnOff()
        store.stop()
        store.reset(mode: .simulation)
        quality = .simulated(store: store)
        quality.turnOn(QualityTarget.suggested, running: false)
        var network = network
        let events = network.history(endingAt: now, refreshInterval: store.refreshInterval)
        let liveStart = NetworkHistoryRecorder.floor(events.first?.date ?? now)
        let week = SimulatedNetworkWeek.minutes(from: now.addingTimeInterval(-7 * 86_400 - 3_600), to: liveStart)
        recorder = NetworkHistoryRecorder(store: store, quality: quality, history: NetworkHistory(week), clock: clock)
        var nextRound: Date?
        for e in events {
            var t = nextRound ?? e.date
            while t <= e.date {
                quality.replayRound(at: t)
                t = t.addingTimeInterval(quality.interval)
            }
            nextRound = t
            recorder.catchUp(to: e.date)
            store.ingest(e.reading, delivery: e.delivery, at: e.date)
        }
        recorder.catchUp(to: now)
        cache = [:]
        alerts = NetworkAlerts()
        let source = SimulatedNetworkSource(network: network)
        simulated = source
        stoppedNetwork = running ? nil : network
        recorder.onClose = { [weak self] in self?.closed($0) }
        guard running else { return }
        store.start(source, keepingHistory: true)
        quality.turnOn(QualityTarget.suggested)
        recorder.start()
    }

    /// Acts on the simulated network (development menu and tests).
    public func perform(_ action: SimulatedNetwork.Action) { simulated?.perform(action) }

    /// Screenshots and tests, on a simulation started with `running: false`: applies `actions` at
    /// `date`, then replays readings, checks and minutes for `duration` seconds.
    public func replaySimulated(_ actions: [SimulatedNetwork.Action], at date: Date, for duration: TimeInterval) {
        guard var network = stoppedNetwork else { return }
        for action in actions {
            for s in network.perform(action) { store.ingest(s.reading, delivery: .event, at: date.addingTimeInterval(s.delay)) }
        }
        var t: TimeInterval = 0
        while t <= duration {
            let at = date.addingTimeInterval(t + 1)
            if !network.isAsleep {
                for r in network.refresh(after: store.refreshInterval) { store.ingest(r, delivery: .read, at: at) }
                if Int(t) % Int(quality.interval) == 0 { quality.replayRound(at: at) }
            }
            recorder.catchUp(to: at)
            t += store.refreshInterval
        }
        stoppedNetwork = network
        cache = [:]
    }

    // MARK: Reading

    /// The selected span, ending at the last recorded minute. Rebuilt only when either changes.
    public func range(_ span: TimeInterval) -> NetworkRange {
        let history = recorder.history
        let end = history.last?.end ?? clock.now
        let key = "\(span)|\(end.timeIntervalSince1970)|\(history.minutes.count)"
        if let hit = cache[key] { return hit }
        let range = NetworkRange(history, domain: end.addingTimeInterval(-span)...end)
        if cache.count > 8 { cache.removeAll() }
        cache[key] = range
        return range
    }

    /// The last 24 hours.
    public var day: NetworkRange { range(86_400) }

    /// The last 24 hours in 96 cells of 15 minutes, for the strip in the hero and the dashboard.
    public func dayCells(count: Int = 96) -> [NetworkRange.Cell] {
        NetworkRange.strip(recorder.history, domain: day.domain, count: count)
    }

    /// Everything the compact surfaces (dashboard, menu bar, sidebar) show, from one place.
    public func glance(now: Date) -> NetworkGlance {
        let quality = quality.summary(now: now)
        return NetworkGlance(snapshot: store.snapshot, quality: quality)
    }
}

/// The network in a few words: the same verdict everywhere it appears.
public struct NetworkGlance: Sendable, Equatable {
    public var verdict: NetworkVerdict
    public var overview: NetworkOverview
    public var quality: NetworkQualitySummary
    public var viaTunnel: Bool

    public init(snapshot: NetworkSnapshot, quality: NetworkQualitySummary) {
        verdict = NetworkVerdict(snapshot, quality: quality)
        overview = NetworkOverview(snapshot)
        self.quality = quality
        viaTunnel = snapshot.isDefaultRouteViaTunnel
    }

    /// Internet latency (median of the last five minutes) when checks are on and answering.
    public var latency: Double? { quality.isOn ? quality.internet.stats?.median : nil }

    /// Short text for the menu bar: latency when measured, ✓ when connected, ✕ when not.
    public var menuBarText: String {
        switch overview.status {
        case .connected: latency.map { NXFormat.milliseconds($0) } ?? "✓"
        case .disconnected: "✕"
        default: "–"
        }
    }
}

/// Decides which problems to notify about, once each, while they last.
struct NetworkAlerts {
    /// How long each kind must last before it is worth a notification.
    static let thresholds: [String: TimeInterval] = ["offline": 120, "noInternet": 120, "slowInternet": 300]

    /// Kinds already notified and still going on.
    private(set) var open: Set<String> = []

    /// Problems that just qualified, given the history up to its last minute.
    mutating func check(_ history: NetworkHistory) -> [NetworkEpisode] {
        guard let last = history.last else { return [] }
        let recent = history.minutes(in: last.start.addingTimeInterval(-3 * 3_600)...last.end)
        var due: [NetworkEpisode] = []
        var ongoing: Set<String> = []
        for e in NetworkEpisodes.find(in: recent) {
            guard let threshold = Self.thresholds[e.kind.key], e.end >= last.end else { continue }
            ongoing.insert(e.kind.key)
            if !open.contains(e.kind.key), e.duration >= threshold {
                open.insert(e.kind.key)
                due.append(e)
            }
        }
        open.formIntersection(ongoing)
        return due
    }

    static func draft(for e: NetworkEpisode) -> EventDraft {
        let message: LocalizedText
        switch e.kind {
        case .slowInternet:
            message = LocalizedText("Since %@ · median %@", raw: NXFormat.time(e.start), NXFormat.milliseconds(e.median))
        case .offline:
            message = LocalizedText("Since %@ · the connection dropped", raw: NXFormat.time(e.start))
        default:
            message = LocalizedText("Since %@ · connected, but no reference target answers", raw: NXFormat.time(e.start))
        }
        return EventDraft(category: .networkCheck, severity: .warning, title: LocalizedText(e.titleKey), message: message,
                          sourceID: "network", dedupKey: "network.\(e.id)", cooldownMinutes: 30)
    }
}
