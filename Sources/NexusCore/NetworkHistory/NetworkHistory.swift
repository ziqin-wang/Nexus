import Foundation

// The network over days, to answer "how was it today, this week, and when did it go wrong".
// One record per minute, closed from the live readings and quality checks (or generated for the
// simulation). Medians, counts and byte totals only: no addresses, names or identifiers, so the
// records can be kept on disk (`NetworkHistoryArchive`).

extension NetworkSeries.LinkState: Codable {
    public var isConnected: Bool { self != .offline && self != .asleep }
}

/// One minute of the network.
public struct NetworkMinute: Sendable, Equatable {
    /// Checks in one lane during the minute.
    public struct Lane: Sendable, Equatable {
        public var checks: Int
        public var answered: Int
        public var median: Double?

        public init(checks: Int, answered: Int, median: Double?) {
            self.checks = checks
            self.answered = answered
            self.median = median
        }

        init(_ outcomes: [QualityOutcome]) {
            let s = QualityStats(outcomes)
            self.init(checks: s.attempts, answered: s.answered, median: s.median)
        }

        var stats: QualityStats {
            var s = QualityStats([])
            s.attempts = checks
            s.answered = answered
            s.median = median
            return s
        }
    }

    public var start: Date
    /// What carried the connection for most of the minute; nil when unknown.
    public var link: NetworkSeries.LinkState?
    public var viaTunnel = false
    public var metered = false
    /// Seconds of the minute without a connection, and asleep.
    public var offlineSeconds: Double = 0
    public var asleepSeconds: Double = 0
    public var internet: Lane?
    public var router: Lane?
    public var rssi: Double?
    /// Bytes on the physical link carrying the connection.
    public var received: Double = 0
    public var sent: Double = 0

    public init(start: Date, link: NetworkSeries.LinkState?) {
        self.start = start
        self.link = link
    }

    public var end: Date { start.addingTimeInterval(60) }
    public var isConnected: Bool { link?.isConnected ?? false }
    /// Minutes with a known state that were not spent asleep.
    public var isAwake: Bool { link != nil && link != .asleep }
}

/// Minute records for the last eight days.
public struct NetworkHistory: Sendable, Equatable {
    public static let retention: TimeInterval = 8 * 86_400
    public private(set) var minutes: [NetworkMinute] = []

    public init(_ minutes: [NetworkMinute] = []) {
        self.minutes = minutes.sorted { $0.start < $1.start }
    }

    public var last: NetworkMinute? { minutes.last }

    /// Adds a minute after the last one; earlier or repeated minutes are ignored (returns false).
    @discardableResult
    public mutating func append(_ minute: NetworkMinute) -> Bool {
        if let last = minutes.last, minute.start <= last.start { return false }
        minutes.append(minute)
        let cutoff = minute.start.addingTimeInterval(-Self.retention)
        if let first = minutes.first, first.start < cutoff.addingTimeInterval(-3600) { minutes.removeAll { $0.start < cutoff } }
        return true
    }

    /// Drops the minutes starting at or after `date`.
    public mutating func removeAll(from date: Date) {
        minutes.removeAll { $0.start >= date }
    }

    public func minutes(in domain: ClosedRange<Date>) -> ArraySlice<NetworkMinute> {
        let lo = index(atOrAfter: domain.lowerBound.addingTimeInterval(-59))
        let hi = index(atOrAfter: domain.upperBound)
        return minutes[lo..<max(lo, hi)]
    }

    private func index(atOrAfter date: Date) -> Int {
        var lo = 0, hi = minutes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if minutes[mid].start < date { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Groups the minutes in `domain` into buckets of `size` seconds, aligned to the domain start.
    public func buckets(in domain: ClosedRange<Date>, size: TimeInterval) -> [NetworkBucket] {
        var out: [NetworkBucket] = []
        var current: [NetworkMinute] = []
        var bucketStart = domain.lowerBound
        func flush() {
            if !current.isEmpty { out.append(NetworkBucket(start: bucketStart, size: size, minutes: current)) }
            current = []
        }
        for m in minutes(in: domain) {
            while m.start >= bucketStart.addingTimeInterval(size) {
                flush()
                bucketStart = bucketStart.addingTimeInterval(size)
            }
            current.append(m)
        }
        flush()
        return out
    }
}

/// Several minutes summarised for a chart point.
public struct NetworkBucket: Sendable, Equatable {
    public var start: Date
    public var end: Date
    public var link: NetworkSeries.LinkState?
    public var internet: Double?
    public var router: Double?
    public var internetChecks = 0
    public var internetAnswered = 0
    public var rssi: Double?
    public var received: Double = 0
    public var sent: Double = 0

    init(start: Date, size: TimeInterval, minutes: [NetworkMinute]) {
        self.start = start
        end = start.addingTimeInterval(size)
        var counts: [NetworkSeries.LinkState: Int] = [:]
        for m in minutes { if let l = m.link { counts[l, default: 0] += 1 } }
        link = counts.max { a, b in a.value == b.value ? a.key.rawValue > b.key.rawValue : a.value < b.value }?.key
        internet = Self.median(minutes.compactMap { $0.internet?.median })
        router = Self.median(minutes.compactMap { $0.router?.median })
        internetChecks = minutes.reduce(0) { $0 + ($1.internet?.checks ?? 0) }
        internetAnswered = minutes.reduce(0) { $0 + ($1.internet?.answered ?? 0) }
        let signal = minutes.compactMap(\.rssi)
        rssi = signal.isEmpty ? nil : signal.reduce(0, +) / Double(signal.count)
        received = minutes.reduce(0) { $0 + $1.received }
        sent = minutes.reduce(0) { $0 + $1.sent }
    }

    public var middle: Date { start.addingTimeInterval(end.timeIntervalSince(start) / 2) }
    public var unansweredShare: Double { internetChecks > 0 ? Double(internetChecks - internetAnswered) / Double(internetChecks) : 0 }

    static func median(_ values: [Double]) -> Double? { QualityStats.percentile(values.sorted(), 0.5) }
}

// MARK: - Stored form

/// One short JSON object per minute, about 90 bytes: `{"t":1766300000,"l":"wifi","i":[6,6,17.2],"w":-53,"d":184000,"u":21000}`.
/// Defaults are left out; times are whole seconds, medians and signal tenths, bytes whole.
extension NetworkMinute: Codable {
    private enum Key: String, CodingKey { case t, l, v, m, o, s, i, r, w, d, u }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        self.init(start: Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .t)),
                  link: try c.decodeIfPresent(NetworkSeries.LinkState.self, forKey: .l))
        viaTunnel = try c.decodeIfPresent(Bool.self, forKey: .v) ?? false
        metered = try c.decodeIfPresent(Bool.self, forKey: .m) ?? false
        offlineSeconds = try c.decodeIfPresent(Double.self, forKey: .o) ?? 0
        asleepSeconds = try c.decodeIfPresent(Double.self, forKey: .s) ?? 0
        internet = try c.decodeIfPresent(Lane.self, forKey: .i)
        router = try c.decodeIfPresent(Lane.self, forKey: .r)
        rssi = try c.decodeIfPresent(Double.self, forKey: .w)
        received = try c.decodeIfPresent(Double.self, forKey: .d) ?? 0
        sent = try c.decodeIfPresent(Double.self, forKey: .u) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(Int64(start.timeIntervalSince1970.rounded()), forKey: .t)
        try c.encodeIfPresent(link, forKey: .l)
        if viaTunnel { try c.encode(true, forKey: .v) }
        if metered { try c.encode(true, forKey: .m) }
        if offlineSeconds > 0 { try c.encode(Self.tenth(offlineSeconds), forKey: .o) }
        if asleepSeconds > 0 { try c.encode(Self.tenth(asleepSeconds), forKey: .s) }
        try c.encodeIfPresent(internet, forKey: .i)
        try c.encodeIfPresent(router, forKey: .r)
        try c.encodeIfPresent(rssi.map(Self.tenth), forKey: .w)
        if received > 0 { try c.encode(Int64(received.rounded()), forKey: .d) }
        if sent > 0 { try c.encode(Int64(sent.rounded()), forKey: .u) }
    }

    static func tenth(_ v: Double) -> Double { (v * 10).rounded() / 10 }
}

/// `[checks, answered]` or `[checks, answered, median]`.
extension NetworkMinute.Lane: Codable {
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        let checks = try c.decode(Int.self), answered = try c.decode(Int.self)
        let median = c.isAtEnd ? nil : try c.decodeNil() ? nil : try c.decode(Double.self)
        guard checks >= 0, (0...checks).contains(answered) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "lane counts out of range")
        }
        self.init(checks: checks, answered: answered, median: median)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(checks)
        try c.encode(answered)
        if let median { try c.encode(NetworkMinute.tenth(median)) }
    }
}
