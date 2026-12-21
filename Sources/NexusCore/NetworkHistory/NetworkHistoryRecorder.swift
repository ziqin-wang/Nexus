import Foundation
import Observation

/// Closes each whole minute from the store's readings and the quality checks into `history`, and
/// hands each closed minute to `onClose` (the monitor stores and evaluates it).
@MainActor
@Observable
public final class NetworkHistoryRecorder {
    public private(set) var history: NetworkHistory

    @ObservationIgnored private let store: NetworkObservationStore
    @ObservationIgnored private let quality: NetworkQualityChecker
    @ObservationIgnored private let clock: NexusClock
    @ObservationIgnored private let ticker = RepeatingTask()
    @ObservationIgnored private var closedUntil: Date?
    @ObservationIgnored private var lastBytes: ByteCount? = ByteCount()
    /// Called with every minute added to the history.
    @ObservationIgnored public var onClose: ((NetworkMinute) -> Void)?

    public init(store: NetworkObservationStore, quality: NetworkQualityChecker, history: NetworkHistory = NetworkHistory(), clock: NexusClock = SystemClock()) {
        self.store = store
        self.quality = quality
        self.history = history
        self.clock = clock
        closedUntil = history.last?.end
    }

    public func start() {
        ticker.start(initialDelay: 1, interval: { 20 }) { [weak self] in
            guard let self else { return }
            self.catchUp(to: self.clock.now)
        }
    }

    public func stop() { ticker.stop() }

    /// Starts over with `history` (empty after the user clears it).
    public func reset(_ history: NetworkHistory = NetworkHistory()) {
        self.history = history
        closedUntil = max(closedUntil ?? .distantPast, history.last?.end ?? .distantPast)
    }

    /// Closes every whole minute that ended by `date`.
    public func catchUp(to date: Date) {
        guard let first = store.firstReadingAt else { return }
        // The clock was set back by more than a few minutes: minutes "from the future" are dropped
        // so recording continues instead of waiting for the clock to catch up.
        if let closed = closedUntil, date < closed.addingTimeInterval(-300) {
            history.removeAll(from: Self.floor(date))
            closedUntil = Self.floor(date)
        }
        var next = max(closedUntil ?? Self.floor(first), Self.floor(first))
        if date.timeIntervalSince(next) > NetworkHistory.retention { next = Self.floor(date.addingTimeInterval(-NetworkHistory.retention)) }
        while next.addingTimeInterval(60) <= date {
            if let minute = minute(starting: next), history.append(minute) { onClose?(minute) }
            next = next.addingTimeInterval(60)
        }
        closedUntil = next
    }

    /// Time after a wake in which no connection is not counted as an outage.
    public static let wakeGrace: TimeInterval = 30

    public static func floor(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60)
    }

    private func minute(starting start: Date) -> NetworkMinute? {
        let end = start.addingTimeInterval(60)
        var seconds: [NetworkSeries.LinkState: Double] = [:]
        let spans = store.series.link
        func add(_ state: NetworkSeries.LinkState, _ from: Date, _ to: Date) {
            let overlap = min(to, end).timeIntervalSince(max(from, start))
            if overlap > 0 { seconds[state, default: 0] += overlap }
        }
        for i in spans.indices.reversed() {
            let spanEnd = i + 1 < spans.count ? spans[i + 1].start : .distantFuture
            if spanEnd <= start { break }
            // Reconnecting just after a wake belongs to the sleep, not to an outage.
            if spans[i].state == .offline, i > 0, spans[i - 1].state == .asleep {
                let settled = min(spanEnd, spans[i].start.addingTimeInterval(Self.wakeGrace))
                add(.asleep, spans[i].start, settled)
                add(.offline, settled, spanEnd)
            } else {
                add(spans[i].state, spans[i].start, spanEnd)
            }
        }
        guard let link = seconds.max(by: { $0.value < $1.value })?.key else { return nil }
        var m = NetworkMinute(start: start, link: link)
        m.offlineSeconds = seconds[.offline] ?? 0
        m.asleepSeconds = seconds[.asleep] ?? 0
        let s = store.snapshot
        m.viaTunnel = s.isDefaultRouteViaTunnel
        m.metered = s.path.value.value?.isExpensive ?? false

        var rounds: [QualityRound] = []
        for r in quality.rounds.reversed() {
            if r.at < start { break }
            if r.at < end { rounds.append(r) }
        }
        let internet = rounds.compactMap(\.internet), router = rounds.compactMap(\.router)
        m.internet = internet.isEmpty ? nil : NetworkMinute.Lane(internet)
        // Answered by tunnel software on this Mac: not a measurement of the internet.
        if m.viaTunnel, let median = m.internet?.median, median < NetworkQualityChecker.localAnswerCeiling { m.internet = nil }
        m.router = router.isEmpty ? nil : NetworkMinute.Lane(router)

        var rssi: [Double] = []
        for p in store.series.rssi.reversed() {
            if p.date < start { break }
            if p.date < end { rssi.append(p.value) }
        }
        m.rssi = rssi.isEmpty ? nil : rssi.reduce(0, +) / Double(rssi.count)

        let bytes = store.transferred.link
        if let last = lastBytes {
            m.received = max(0, Double(bytes.received) - Double(last.received))
            m.sent = max(0, Double(bytes.sent) - Double(last.sent))
        }
        lastBytes = bytes
        return m
    }
}
