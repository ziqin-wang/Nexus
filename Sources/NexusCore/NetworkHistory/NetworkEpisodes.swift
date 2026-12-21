import Foundation

/// Something worth knowing about a period, found directly in the minute records with fixed rules:
/// no baseline, no cause. Spans: no connection, internet not answering, slow internet, slow
/// router, weak Wi-Fi signal. Moments: a different kind of connection, the tunnel route on or off.
public struct NetworkEpisode: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case offline
        /// Connected, but no reference answered.
        case noInternet
        case slowInternet(peak: Double)
        case slowRouter(peak: Double)
        case weakSignal(weakest: Double)
        case switched(to: NetworkSeries.LinkState, metered: Bool)
        case tunnel(on: Bool)

        var key: String {
            switch self {
            case .offline: "offline"
            case .noInternet: "noInternet"
            case .slowInternet: "slowInternet"
            case .slowRouter: "slowRouter"
            case .weakSignal: "weakSignal"
            case .switched: "switched"
            case .tunnel: "tunnel"
            }
        }

        public var isSpan: Bool {
            switch self {
            case .switched, .tunnel: false
            default: true
            }
        }

        /// Problems are what the period summary counts; the rest is context.
        public var isProblem: Bool {
            switch self {
            case .offline, .noInternet, .slowInternet, .slowRouter: true
            default: false
            }
        }
    }

    public var kind: Kind
    public var start: Date
    public var end: Date
    /// For spans: the measured length (offline seconds for `offline`, whole minutes otherwise).
    public var duration: TimeInterval
    /// The connection when it started.
    public var link: NetworkSeries.LinkState?
    public var metered = false
    /// Median over the span, for slow periods.
    public var median: Double?

    public var id: String { "\(kind.key)-\(Int(start.timeIntervalSince1970))" }
}

public enum NetworkEpisodes {
    /// Rules, all fixed:
    /// - offline: minutes with time not connected (sleep excluded), merged across one-minute gaps,
    ///   at least 10 seconds in all (joining another network always drops for a moment);
    /// - no internet: connected minutes where checks ran and none answered;
    /// - slow internet / router: at least 3 minutes graded degraded on the 2B scale, merged
    ///   across recoveries of up to 3 minutes;
    /// - weak signal: at least 5 minutes below −70 dBm;
    /// - switched / tunnel: the kind of connection, metered state or tunnel route differs from the
    ///   previous connected minute.
    /// Shorter drops (switching networks, roaming) are not outages.
    public static let minimumOutage: TimeInterval = 10

    public static func find(in minutes: some Collection<NetworkMinute>) -> [NetworkEpisode] {
        let ms = Array(minutes)
        var out: [NetworkEpisode] = []

        for r in runs(ms, minLength: 1, gap: 1, { $0.offlineSeconds > 0 }) {
            let span = ms[r]
            var e = episode(.offline, span)
            e.duration = span.reduce(0) { $0 + $1.offlineSeconds }
            guard e.duration >= minimumOutage else { continue }
            e.link = previousConnected(ms, before: r.lowerBound)?.link
            out.append(e)
        }
        for r in runs(ms, minLength: 1, gap: 0, { $0.isConnected && ($0.internet.map { $0.checks > 0 && $0.answered == 0 } ?? false) }) {
            out.append(episode(.noInternet, ms[r]))
        }
        for r in runs(ms, minLength: 3, gap: 3, { m in degraded(m.internet, .internet) && !(m.internet.map { $0.answered == 0 } ?? false) }) {
            let span = ms[r]
            let medians = span.compactMap { $0.internet?.median }
            var e = episode(.slowInternet(peak: medians.max() ?? 0), span)
            e.median = NetworkBucket.median(medians)
            out.append(e)
        }
        for r in runs(ms, minLength: 3, gap: 3, { degraded($0.router, .router) }) {
            let span = ms[r]
            let medians = span.compactMap { $0.router?.median }
            var e = episode(.slowRouter(peak: medians.max() ?? 0), span)
            e.median = NetworkBucket.median(medians)
            out.append(e)
        }
        for r in runs(ms, minLength: 5, gap: 1, { m in m.isConnected && (m.rssi.map { $0 < -70 } ?? false) }) {
            out.append(episode(.weakSignal(weakest: ms[r].compactMap(\.rssi).min() ?? 0), ms[r]))
        }

        var previous: NetworkMinute?
        for m in ms where m.isConnected {
            if let p = previous {
                if p.link != m.link || p.metered != m.metered, let link = m.link {
                    out.append(NetworkEpisode(kind: .switched(to: link, metered: m.metered), start: m.start, end: m.start, duration: 0, link: link, metered: m.metered))
                }
                if p.viaTunnel != m.viaTunnel {
                    out.append(NetworkEpisode(kind: .tunnel(on: m.viaTunnel), start: m.start, end: m.start, duration: 0, link: m.link, metered: m.metered))
                }
            }
            previous = m
        }
        return out.sorted { $0.start == $1.start ? $0.kind.key < $1.kind.key : $0.start < $1.start }
    }

    /// A router that answered no echo at all in a minute is one that does not answer echoes (many
    /// do not), not a slow router; it says nothing about the connection.
    static func degraded(_ lane: NetworkMinute.Lane?, _ q: QualityLane) -> Bool {
        guard let lane, lane.checks > 0 else { return false }
        if q == .router, lane.answered == 0 { return false }
        return QualityGrade(q, lane.stats) == .degraded
    }

    private static func episode(_ kind: NetworkEpisode.Kind, _ span: ArraySlice<NetworkMinute>) -> NetworkEpisode {
        let first = span.first!, last = span.last!
        return NetworkEpisode(kind: kind, start: first.start, end: last.end, duration: last.end.timeIntervalSince(first.start),
                              link: first.link, metered: first.metered)
    }

    private static func previousConnected(_ ms: [NetworkMinute], before i: Int) -> NetworkMinute? {
        ms[..<i].last { $0.isConnected }
    }

    /// Index ranges of consecutive minutes matching `match`, joined across up to `gap` minutes
    /// that do not (or are missing), kept when at least `minLength` minutes match.
    static func runs(_ ms: [NetworkMinute], minLength: Int, gap: Int, _ match: (NetworkMinute) -> Bool) -> [ClosedRange<Int>] {
        var out: [ClosedRange<Int>] = []
        var start: Int?, last = 0, matched = 0
        func close() {
            if let s = start, matched >= minLength { out.append(s...last) }
            start = nil
            matched = 0
        }
        for (i, m) in ms.enumerated() where match(m) {
            // Minutes between this match and the previous one, whether recorded or missing.
            if start != nil, Int((m.start.timeIntervalSince(ms[last].start) / 60).rounded()) - 1 > gap { close() }
            if start == nil { start = i }
            last = i
            matched += 1
        }
        close()
        return out
    }
}

/// How a period went, for the line above the chart and the dashboard card.
public struct NetworkPeriod: Sendable, Equatable {
    /// Time with a known state, not asleep.
    public var awake: TimeInterval = 0
    public var offline: TimeInterval = 0
    public var outages = 0
    public var problems = 0
    public var problemTime: TimeInterval = 0
    public var internetMedian: Double?
    public var routerMedian: Double?
    public var received: Double = 0
    public var sent: Double = 0
    /// Connected minutes with internet checks. Zero means slowness was not measured at all.
    public var checked = 0

    public init(_ minutes: some Collection<NetworkMinute>, episodes: [NetworkEpisode]) {
        for m in minutes {
            if m.link != nil { awake += max(0, 60 - m.asleepSeconds) }
            if m.isConnected, (m.internet?.checks ?? 0) > 0 { checked += 1 }
            offline += m.offlineSeconds
            received += m.received
            sent += m.sent
        }
        let connected = minutes.filter(\.isConnected)
        internetMedian = NetworkBucket.median(connected.compactMap { $0.internet?.median })
        routerMedian = NetworkBucket.median(connected.compactMap { $0.router?.median })
        for e in episodes where e.kind.isProblem {
            if e.kind == .offline { outages += 1 } else { problems += 1; problemTime += e.duration }
        }
    }

    /// Share of awake time with a connection; nil before anything was recorded.
    public var onlineShare: Double? { awake > 0 ? max(0, awake - offline) / awake : nil }
}
