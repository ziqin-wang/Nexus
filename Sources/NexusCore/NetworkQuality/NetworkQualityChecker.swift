import Foundation
import Observation

/// What one round should check. The snapshot is used only by the simulation.
public struct QualityPlan: Sendable {
    public struct Result: Sendable, Equatable {
        public var router: QualityOutcome?
        public var targets: [QualityOutcome]
    }

    public var router: NetworkAddress?
    public var targets: [QualityTarget]
    public var epoch: Int
    public var at: Date
    public var snapshot: NetworkSnapshot
}

public protocol NetworkQualityProber: Sendable {
    /// Switches the prober's own access gate. Nothing can be sent while it is closed.
    func allow(_ allowed: Bool)
    func measure(_ plan: QualityPlan) async -> QualityPlan.Result
}

/// Runs a round of checks every 10 seconds (30 on a metered or Low Data Mode network) while the
/// network is up, and keeps the results in memory for six hours. A round runs only on a settled
/// network: after any change of attachment the next round is skipped, and results that come back
/// after the attachment changed are discarded.
@MainActor
@Observable
public final class NetworkQualityChecker {
    public static let window: TimeInterval = 300
    /// Rounds in the window before a lane is graded: one unanswered round right after a change
    /// is not "internet not answering".
    public static let minimumRounds = 3
    /// Through a tunnel, a handshake faster than this was answered on this Mac (proxy tools often
    /// complete TCP handshakes locally), not by the target.
    public static let localAnswerCeiling: Double = 3
    public static let retention: TimeInterval = 6 * 3600

    public private(set) var isOn = false
    public private(set) var targets: [QualityTarget] = []
    public private(set) var rounds: [QualityRound] = []
    public private(set) var sent = QualitySent()
    public let isSimulated: Bool

    @ObservationIgnored private let store: NetworkObservationStore
    @ObservationIgnored private let prober: any NetworkQualityProber
    @ObservationIgnored private let clock: NexusClock
    @ObservationIgnored private let ticker = RepeatingTask()
    @ObservationIgnored private var settledEpoch: Int?

    public init(store: NetworkObservationStore, prober: any NetworkQualityProber, isSimulated: Bool, clock: NexusClock = SystemClock()) {
        self.store = store
        self.prober = prober
        self.isSimulated = isSimulated
        self.clock = clock
    }

    /// Real checks through `QualityProbes`, behind a gate that opens only while turned on.
    public static func live(store: NetworkObservationStore) -> NetworkQualityChecker {
        NetworkQualityChecker(store: store, prober: LiveQualityProber(), isSimulated: false)
    }

    /// Fictional results derived from the simulated network. Sends nothing.
    public static func simulated(store: NetworkObservationStore) -> NetworkQualityChecker {
        NetworkQualityChecker(store: store, prober: SimulatedQualityProber(), isSimulated: true)
    }

    /// Every 30 s instead of 10 (Low Power Mode).
    public var relaxed = false

    public var interval: TimeInterval {
        let path = store.snapshot.path.value.value
        return relaxed || (path?.isExpensive ?? false) || (path?.isConstrained ?? false) ? 30 : 10
    }

    public func turnOn(_ targets: [QualityTarget], running: Bool = true) {
        precondition(!targets.isEmpty)
        self.targets = targets
        isOn = true
        prober.allow(true)
        settledEpoch = store.snapshot.epoch
        if sent.since == nil { sent.since = clock.now }
        guard running else { return }
        ticker.start(initialDelay: 0, interval: { [weak self] in self?.interval ?? 10 }) { [weak self] in
            await self?.runRound()
        }
    }

    public func turnOff() {
        ticker.stop()
        prober.allow(false)
        isOn = false
    }

    /// The round to send now, or nil: off, not connected, asleep, or the attachment changed
    /// since the last round (it gets one interval to settle).
    func plan(at now: Date) -> QualityPlan? {
        let s = store.snapshot
        guard isOn, NetworkOverview(s).status == .connected else { return nil }
        if settledEpoch != s.epoch {
            settledEpoch = s.epoch
            return nil
        }
        return QualityPlan(router: Self.router(in: s), targets: targets, epoch: s.epoch, at: now, snapshot: s)
    }

    /// The router to echo: the IPv4 router of a physical link. Through a tunnel the listed router
    /// belongs to the tunnel, so none is checked.
    static func router(in s: NetworkSnapshot) -> NetworkAddress? {
        s.isDefaultRouteViaTunnel ? nil : s.configuration.value.value?.routerV4
    }

    func runRound() async {
        guard let plan = plan(at: clock.now) else { return }
        let result = await prober.measure(plan)
        count(result)
        // A result from an earlier attachment or across a sleep says nothing about this one.
        guard isOn, store.snapshot.epoch == plan.epoch, !store.snapshot.isAsleep else { return }
        record(QualityRound(at: plan.at, epoch: plan.epoch, router: result.router, targets: result.targets))
    }

    /// Simulated history: one round at `date`, from the store's snapshot at that moment.
    public func replayRound(at date: Date) {
        guard isSimulated, let plan = plan(at: date) else { return }
        let result = SimulatedQualityProber.results(plan)
        count(result)
        record(QualityRound(at: date, epoch: plan.epoch, router: result.router, targets: result.targets))
    }

    private func count(_ result: QualityPlan.Result) {
        if result.router != nil { sent.echoes += 1 }
        sent.handshakes += result.targets.count
    }

    func record(_ round: QualityRound) {
        rounds.append(round)
        let cutoff = round.at.addingTimeInterval(-Self.retention)
        if let first = rounds.first, first.at < cutoff.addingTimeInterval(-600) { rounds.removeAll { $0.at < cutoff } }
    }

    // MARK: Reading

    public func summary(now: Date) -> NetworkQualitySummary {
        let s = store.snapshot
        let base = NetworkQualitySummary(isOn: isOn, router: .off, internet: .off, targets: [], interval: interval,
                                         window: Self.window, viaTunnel: s.isDefaultRouteViaTunnel)
        guard isOn else { return base }
        var out = base
        let status = NetworkOverview(s).status
        let pause: QualityPause? = switch status {
        case .connected: nil
        case .disconnected: .notConnected
        case .asleep: .asleep
        case .waking, .waiting: .waitingForSystem
        }
        if let pause {
            out.router = .paused(pause)
            out.internet = .paused(pause)
            return out
        }
        let current = rounds.filter { $0.epoch == s.epoch }
        let recent = current.filter { $0.at >= now.addingTimeInterval(-Self.window) }

        if s.isDefaultRouteViaTunnel {
            out.router = .paused(.routerBehindTunnel)
        } else if s.configuration.value.value?.routerV4 == nil {
            out.router = .paused(.noRouter)
        } else {
            let all = current.compactMap(\.router)
            if all.count >= 3, all.allSatisfy({ $0.latency == nil }) {
                out.router = .silent
            } else {
                out.router = Self.reading(.router, recent.compactMap(\.router))
            }
        }
        out.internet = Self.reading(.internet, recent.compactMap(\.internet))
        if s.isDefaultRouteViaTunnel, case .measured(let st, _) = out.internet, let median = st.median, median < Self.localAnswerCeiling {
            out.internet = .paused(.answeredOnThisMac)
        }
        out.targets = targets.enumerated().map { i, t in
            .init(target: t, stats: QualityStats(recent.compactMap { $0.targets.indices.contains(i) ? $0.targets[i] : nil }))
        }
        return out
    }

    static func reading(_ lane: QualityLane, _ outcomes: [QualityOutcome]) -> QualityReading {
        guard outcomes.count >= minimumRounds else { return .measuring }
        let stats = QualityStats(outcomes)
        return .measured(stats, QualityGrade(lane, stats))
    }

    /// Answered checks as chart points, and the times of unanswered ones. The router's are left
    /// out on a network where it never answered.
    public func points(_ lane: QualityLane, in domain: ClosedRange<Date>) -> (answers: [MetricPoint], misses: [Date]) {
        var answers: [MetricPoint] = []
        var misses: [Date] = []
        var silentEpochs: Set<Int> = []
        if lane == .router {
            let answeredEpochs = Set(rounds.filter { $0.router?.latency != nil }.map(\.epoch))
            silentEpochs = Set(rounds.filter { $0.router != nil }.map(\.epoch)).subtracting(answeredEpochs)
        }
        for r in rounds where domain.contains(r.at) && !silentEpochs.contains(r.epoch) {
            switch r.outcome(lane) {
            case .answered(let ms): answers.append(MetricPoint(date: r.at, value: ms))
            case .noAnswer, .failed: misses.append(r.at)
            case nil: break
            }
        }
        return (answers, misses)
    }
}

// MARK: - Probers

/// Real checks through `QualityProbes`, behind its own `LiveAccessGate`, closed until the user
/// turns the checks on. Only the router and the confirmed targets are contacted.
final class LiveQualityProber: NetworkQualityProber, @unchecked Sendable {
    let gate = LiveAccessGate(mode: .simulation)

    func allow(_ allowed: Bool) { gate.setMode(allowed ? .live : .simulation) }

    func measure(_ plan: QualityPlan) async -> QualityPlan.Result {
        guard (try? gate.authorize(.networkProbes)) != nil else {
            return QualityPlan.Result(router: plan.router == nil ? nil : .failed, targets: plan.targets.map { _ in .failed })
        }
        async let router: QualityOutcome? = plan.router == nil ? nil : await QualityProbes.echo(plan.router!.exposedText, timeout: 2)
        let targets = await withTaskGroup(of: (Int, QualityOutcome).self) { group in
            for (i, t) in plan.targets.enumerated() {
                group.addTask { (i, await QualityProbes.handshake(host: t.host, port: t.port, timeout: 3)) }
            }
            var out = [QualityOutcome](repeating: .failed, count: plan.targets.count)
            for await (i, o) in group { out[i] = o }
            return out
        }
        return QualityPlan.Result(router: await router, targets: targets)
    }
}

/// Fictional results shaped by the simulated network: link type, Wi-Fi signal, metered and
/// tunnel route. Deterministic for a given time.
struct SimulatedQualityProber: NetworkQualityProber {
    func allow(_ allowed: Bool) {}

    func measure(_ plan: QualityPlan) async -> QualityPlan.Result { Self.results(plan) }

    static func results(_ plan: QualityPlan) -> QualityPlan.Result {
        let s = plan.snapshot
        let metered = s.path.value.value?.isExpensive ?? false
        var router: Double, internet: Double, loss: Double
        switch s.physicalLink?.kind {
        case .wiredEthernet: (router, internet, loss) = (0.6, 9, 0)
        case .cellular: (router, internet, loss) = (25, 55, 0.02)
        default: (router, internet, loss) = metered ? (7, 46, 0.01) : (2.5, 17, 0.004)
        }
        if let rssi = s.currentWiFi?.rssi, rssi < -70 {
            router *= 9
            internet += 45
            loss = 0.09
        }
        if s.isDefaultRouteViaTunnel { internet += 32 }

        let tick = Int64(plan.at.timeIntervalSince1970.rounded())
        func noise(_ salt: UInt64) -> Double { Noise.lattice(0x5EED ^ salt, tick) }
        func sample(_ base: Double, _ salt: UInt64, spread: Double) -> QualityOutcome {
            if noise(salt) < loss { return .noAnswer }
            let spike = noise(salt &+ 7) > 0.97 ? base * (2 + 4 * noise(salt &+ 11)) : 0
            return .answered(ms: base * (1 + spread * (noise(salt &+ 3) - 0.3)) + spike)
        }
        return QualityPlan.Result(
            router: plan.router == nil ? nil : sample(router, 1, spread: 0.8),
            targets: plan.targets.indices.map { i in sample(internet * (1 + 0.35 * Double(i)), 100 + UInt64(i), spread: 0.35) }
        )
    }
}
