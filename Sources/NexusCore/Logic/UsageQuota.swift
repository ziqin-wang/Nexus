import Foundation

/// One limit as the provider reported it at one moment.
struct QuotaReading: Sendable, Equatable {
  var source: LocalSource
  /// Which pool of the plan: "" for the main one, "credits" for bought credits, otherwise the provider's id.
  var pool: String
  var name: String?
  /// Length of the window in minutes; negative when the provider did not say; 0 for credits.
  var window: Int
  /// Percent used, or the credits left.
  var value: Double
  var resets: Date?
  var plan: String?
  var date: Date

  /// Readings with the same key say the same thing. Reset times are computed for every answer and wander
  /// by a few seconds, so they are compared in steps of ten minutes.
  var key: String {
    let slot = resets.map { Int(($0.timeIntervalSince1970 / 600).rounded()) } ?? 0
    return "\(source.rawValue)|\(pool)|\(window)|\(slot)|\(value)|\(plan ?? "")"
  }
}

/// When one value of a limit was first and last reported. Independent of the order logs are read in.
public struct QuotaSpan: Sendable, Equatable {
  public var since: Date, until: Date
  public var value: Double
  public var resets: Date?
  public var plan: String?

  public init(since: Date, until: Date, value: Double, resets: Date? = nil, plan: String? = nil) {
    (self.since, self.until, self.value, self.resets, self.plan) = (since, until, value, resets, plan)
  }

  func sameWindow(_ other: QuotaSpan) -> Bool {
    guard plan == other.plan else { return false }
    switch (resets, other.resets) {
    case (nil, nil): return true
    case (let a?, let b?): return abs(a.timeIntervalSince(b)) <= 600
    default: return false
    }
  }
}

/// A provider's own statement of one limit: how much is used, when it starts again, how old the news is.
/// Never turned into tokens or money, and never added to another limit.
public struct UsageQuota: Sendable, Identifiable, Equatable {
  public var source: LocalSource
  public var pool: String
  public var name: String?
  /// Minutes, nil when the provider did not say.
  public var window: Int?
  /// Oldest first.
  public var history: [QuotaSpan]
  public var id: String { "\(source.rawValue)/\(pool)/\(window ?? 0)" }
  public var isCredits: Bool { pool == "credits" }

  public init(source: LocalSource, pool: String, name: String? = nil, window: Int?, history: [QuotaSpan]) {
    (self.source, self.pool, self.name, self.window) = (source, pool, name, window)
    self.history = history.sorted { ($0.until, $0.value) < ($1.until, $1.value) }
  }

  /// The last thing the provider said. Another account or plan shows up here as soon as it is used.
  public var latest: QuotaSpan? { history.last }
  public var asOf: Date? { latest?.until }
  public var plan: String? { latest?.plan }
  public var resets: Date? { latest?.resets }

  /// Percent used in the window the newest reading belongs to, or the credits left. Within a window
  /// usage only grows: a lower figure within minutes of a higher one is an answer that came late. A
  /// lower figure that lasts means the provider has started the window again.
  public var used: Double? {
    guard let latest else { return nil }
    if isCredits { return latest.value }
    return history.filter { $0.sameWindow(latest) && latest.until.timeIntervalSince($0.until) <= 900 }.map(\.value).max()
  }

  /// The window has ended since. What is used now is unknown until the provider says so again.
  public func hasReset(_ now: Date) -> Bool { resets.map { $0 <= now } ?? false }

  /// Percent left in the running window; nil when that is not known.
  public func left(_ now: Date) -> Double? {
    guard !isCredits, !hasReset(now), let used else { return nil }
    return max(0, 100 - used)
  }

  /// Too old to describe the present: nothing heard for a whole window, or for a day.
  public func isStale(_ now: Date) -> Bool {
    guard let asOf else { return true }
    let length = window.map { $0 > 0 ? Double($0) * 60 : 86_400 } ?? 86_400  // credits have no window
    return now.timeIntervalSince(asOf) > min(86_400, length)
  }
}

extension UsageSnapshot {
  /// Limits that still say something: reported within two weeks, and not by a plan or account that has
  /// been replaced since. The main ones first, short windows before long ones, credits last.
  public func limits(of source: LocalSource? = nil, now: Date = .now) -> [UsageQuota] {
    let recent = quotas.filter { q in
      (source == nil || q.source == source) && q.asOf.map { now.timeIntervalSince($0) < 14 * 86_400 } == true
    }
    let newest = Dictionary(recent.map { ($0.source, $0) }) { $0.asOf! >= $1.asOf! ? $0 : $1 }
    return recent.filter { !$0.isStale(now) || $0.plan == newest[$0.source]!.plan }.sorted {
      ($0.source.rawValue, $0.isCredits ? 1 : 0, $0.pool, $0.window ?? .max) < ($1.source.rawValue, $1.isCredits ? 1 : 0, $1.pool, $1.window ?? .max)
    }
  }
}
