import Foundation

public struct MetricPoint: Sendable, Equatable, Hashable, Identifiable {
    public var date: Date
    public var value: Double
    /// Highest raw value inside the bucket this point summarises (equals `value` for raw samples).
    public var peak: Double

    public var id: Date { date }

    public init(date: Date, value: Double, peak: Double? = nil) {
        self.date = date
        self.value = value
        self.peak = peak ?? value
    }
}

/// Fixed-capacity FIFO used for in-memory live series. Never grows beyond `capacity`.
public struct RingBuffer<Element>: Sequence {
    public let capacity: Int
    private var storage: [Element] = []
    private var head = 0

    public init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
        storage.reserveCapacity(capacity)
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }

    public mutating func append(_ element: Element) {
        if storage.count < capacity {
            storage.append(element)
        } else {
            storage[head] = element
            head = (head + 1) % capacity
        }
    }

    public mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        head = 0
    }

    public var elements: [Element] {
        if storage.count < capacity || head == 0 { return storage }
        return Array(storage[head...] + storage[..<head])
    }

    public var last: Element? {
        guard !storage.isEmpty else { return nil }
        if storage.count < capacity || head == 0 { return storage.last }
        return storage[(head - 1 + capacity) % capacity]
    }

    public func makeIterator() -> IndexingIterator<[Element]> { elements.makeIterator() }
}

extension RingBuffer: Sendable where Element: Sendable {}

public struct SeriesStatistics: Sendable, Equatable {
    public var latest: Double?
    public var average: Double?
    public var minimum: Double?
    public var peak: Double?
    public var count: Int

    public static let empty = SeriesStatistics(latest: nil, average: nil, minimum: nil, peak: nil, count: 0)

    public init(latest: Double?, average: Double?, minimum: Double?, peak: Double?, count: Int) {
        self.latest = latest
        self.average = average
        self.minimum = minimum
        self.peak = peak
        self.count = count
    }

    public init<S: Sequence>(_ points: S) where S.Element == MetricPoint {
        var sum = 0.0, n = 0
        var lo = Double.infinity, hi = -Double.infinity
        var last: Double?
        for p in points where p.value.isFinite {
            sum += p.value; n += 1
            lo = Swift.min(lo, p.value)
            hi = Swift.max(hi, p.peak)
            last = p.value
        }
        self.count = n
        self.latest = last
        self.average = n > 0 ? sum / Double(n) : nil
        self.minimum = n > 0 ? lo : nil
        self.peak = n > 0 ? hi : nil
    }
}

public enum SeriesMath {
    /// Bucket-average downsampling that keeps each bucket's peak, so spikes survive.
    public static func downsample(_ points: [MetricPoint], maxPoints: Int) -> [MetricPoint] {
        guard maxPoints > 1, points.count > maxPoints else { return points }
        let bucketSize = Double(points.count) / Double(maxPoints)
        var result: [MetricPoint] = []
        result.reserveCapacity(maxPoints)
        var start = 0
        for b in 0..<maxPoints {
            let end = Swift.min(points.count, Int((Double(b + 1) * bucketSize).rounded()))
            guard end > start else { continue }
            let slice = points[start..<end]
            let avg = slice.reduce(0) { $0 + $1.value } / Double(slice.count)
            let peak = slice.map(\.peak).max() ?? avg
            let mid = slice[slice.startIndex + slice.count / 2].date
            result.append(MetricPoint(date: mid, value: avg, peak: peak))
            start = end
        }
        return result
    }

    /// Exponential smoothing used for display only (never for stored history).
    public static func smoothed(_ previous: Double?, _ next: Double, factor: Double = 0.35) -> Double {
        guard let previous, previous.isFinite else { return next }
        return previous + (next - previous) * factor
    }

    /// Validates a reading: finite and inside the given closed range, else nil.
    public static func sanitize(_ value: Double, in range: ClosedRange<Double>) -> Double? {
        guard value.isFinite, range.contains(value) else { return nil }
        return value
    }
}

public enum TimeRange: String, CaseIterable, Sendable, Codable, Identifiable {
    case fiveMinutes = "5m"
    case fifteenMinutes = "15m"
    case oneHour = "1h"
    case sixHours = "6h"
    case oneDay = "24h"
    case sevenDays = "7d"

    public var id: String { rawValue }
    public var title: String { rawValue }

    public var duration: TimeInterval {
        switch self {
        case .fiveMinutes: 300
        case .fifteenMinutes: 900
        case .oneHour: 3_600
        case .sixHours: 21_600
        case .oneDay: 86_400
        case .sevenDays: 604_800
        }
    }

    /// Ranges served from the in-memory live buffer rather than the history database.
    public var isLive: Bool { self == .fiveMinutes || self == .fifteenMinutes }
}
