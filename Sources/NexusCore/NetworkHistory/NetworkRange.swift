import Foundation

/// Everything one range of the timeline shows, from the minute records: the connection band,
/// sleep, the series of each metric, unanswered checks, what happened and the period summary.
public struct NetworkRange: Sendable {
    public struct Band: Sendable, Equatable, Identifiable {
        public var start: Date
        public var end: Date
        public var state: NetworkSeries.LinkState
        public var id: Date { start }
    }

    /// One cell of the day strip.
    public enum Cell: Sendable, Equatable {
        case none, asleep, offline, connected
        case graded(QualityGrade)
    }

    public var domain: ClosedRange<Date>
    public var bucketSize: TimeInterval
    public var bands: [Band] = []
    public var sleeps: [ClosedRange<Date>] = []
    public var internet: [MetricPoint] = []
    public var router: [MetricPoint] = []
    public var rssi: [MetricPoint] = []
    /// Average speed in bytes per second over each bucket.
    public var download: [MetricPoint] = []
    public var upload: [MetricPoint] = []
    /// Buckets where at least a fifth of internet checks went unanswered.
    public var misses: [Date] = []
    /// Episodes overlapping the range, oldest first.
    public var episodes: [NetworkEpisode] = []
    public var period: NetworkPeriod

    /// One minute per point up to about an hour and a half, five minutes up to two days, half an
    /// hour beyond.
    public static func bucketSize(for span: TimeInterval) -> TimeInterval {
        span <= 5_400 ? 60 : (span <= 172_800 ? 300 : 1_800)
    }

    public init(_ history: NetworkHistory, domain: ClosedRange<Date>) {
        self.domain = domain
        bucketSize = Self.bucketSize(for: domain.upperBound.timeIntervalSince(domain.lowerBound))
        let minutes = history.minutes(in: domain)
        // Look back a little so spans crossing the start are found whole.
        let all = NetworkEpisodes.find(in: history.minutes(in: domain.lowerBound.addingTimeInterval(-7_200)...domain.upperBound))
        episodes = all.filter { $0.end >= domain.lowerBound && $0.start <= domain.upperBound }
        period = NetworkPeriod(minutes, episodes: episodes)

        for b in history.buckets(in: domain, size: bucketSize) {
            if let state = b.link {
                if let last = bands.last, last.state == state, last.end >= b.start {
                    bands[bands.count - 1].end = b.end
                } else {
                    bands.append(Band(start: b.start, end: b.end, state: state))
                }
            }
            let t = b.middle
            if let v = b.internet { internet.append(MetricPoint(date: t, value: v)) }
            if let v = b.router { router.append(MetricPoint(date: t, value: v)) }
            if let v = b.rssi { rssi.append(MetricPoint(date: t, value: v)) }
            if b.link?.isConnected ?? false {
                download.append(MetricPoint(date: t, value: b.received / bucketSize))
                upload.append(MetricPoint(date: t, value: b.sent / bucketSize))
            }
            if b.internetChecks > 0, b.unansweredShare >= 0.2 { misses.append(t) }
        }
        for band in bands where band.state == .asleep {
            sleeps.append(max(band.start, domain.lowerBound)...min(band.end, domain.upperBound))
        }
        bands = bands.map { Band(start: max($0.start, domain.lowerBound), end: min($0.end, domain.upperBound), state: $0.state) }
    }

    /// `count` cells across the domain, for the compact day strip.
    public static func strip(_ history: NetworkHistory, domain: ClosedRange<Date>, count: Int) -> [Cell] {
        let size = domain.upperBound.timeIntervalSince(domain.lowerBound) / Double(count)
        var cells = [Cell](repeating: .none, count: count)
        for b in history.buckets(in: domain, size: size) {
            let i = Int((b.start.timeIntervalSince(domain.lowerBound) / size).rounded())
            guard cells.indices.contains(i), let link = b.link else { continue }
            switch link {
            case .asleep: cells[i] = .asleep
            case .offline: cells[i] = .offline
            default:
                if b.internetChecks > 0 {
                    var s = QualityStats([])
                    s.attempts = b.internetChecks
                    s.answered = b.internetAnswered
                    s.median = b.internet
                    cells[i] = .graded(QualityGrade(.internet, s))
                } else {
                    cells[i] = .connected
                }
            }
        }
        return cells
    }
}
