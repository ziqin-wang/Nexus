import Foundation
import Testing

@testable import NexusCore

/// Limits that providers write into their logs: kept apart from requests, whatever order they arrive in.
@Suite struct UsageQuotaTests {
  /// Close to now, because limits are kept for ninety days only.
  static let start = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 86_400).rounded())
  static func stamp(_ seconds: Double) -> String {
    start.addingTimeInterval(seconds).formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
  }
  static func at(_ seconds: Double) -> Int { Int(start.timeIntervalSince1970 + seconds) }
  static func window(_ used: Double, _ minutes: Int?, resets: Double?) -> String {
    let parts = [#""used_percent":\#(used)"#, minutes.map { #""window_minutes":\#($0)"# }, resets.map { #""resets_at":\#(at($0))"# }]
    return "{" + parts.compactMap { $0 }.joined(separator: ",") + "}"
  }
  static func limits(_ primary: String?, _ secondary: String? = nil, id: String = "codex", name: String? = nil, plan: String? = "plus", credits: String? = nil) -> String {
    let parts = [
      #""limit_id":"\#(id)""#, name.map { #""limit_name":"\#($0)""# }, primary.map { #""primary":\#($0)"# }, secondary.map { #""secondary":\#($0)"# },
      plan.map { #""plan_type":"\#($0)""# }, credits.map { #""credits":\#($0)"# },
    ]
    return "{" + parts.compactMap { $0 }.joined(separator: ",") + "}"
  }
  static func line(_ limits: String, at t: Double) -> String {
    #"{"timestamp":"\#(stamp(t))","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":\#(limits)}}"#
  }
  static func meta(_ id: String, fork: String? = nil, at t: Double = 0) -> String {
    let from = fork.map { #","forked_from_id":"\#($0)""# } ?? ""
    return #"{"timestamp":"\#(stamp(t))","type":"session_meta","payload":{"id":"\#(id)","source":"cli"\#(from)}}"#
  }
  /// Reads the logs one after another in the given order, and everything once more.
  func read(_ logs: [String: [String]], order: [String]? = nil) async throws -> UsageSnapshot {
    let root = makeTempDirectory().resolvingSymlinksInPath()
    let index = UsageIndex(directory: makeTempDirectory(), roots: [.codex: root])
    _ = try await index.scan()
    for name in order ?? logs.keys.sorted() {
      let url = root.appendingPathComponent(name)
      try Data((logs[name]!.joined(separator: "\n") + "\n").utf8).write(to: url)
      _ = try await index.update([url])
    }
    return try await index.scan()
  }
  static let week = 10_080

  /// A changed limit is no request, and a limit says nothing about tokens or money.
  @Test func aLimitAloneIsNoRequest() async throws {
    let s = try await read(["a.jsonl": [
      Self.meta("a"), Self.line(Self.limits(Self.window(12, 300, resets: 9000), Self.window(40, Self.week, resets: 400_000)), at: 10),
      Self.line(Self.limits(Self.window(13, 300, resets: 9000), Self.window(40, Self.week, resets: 400_000)), at: 20),
    ]])
    #expect(s.buckets.isEmpty && s.recent.isEmpty && s.coverage[.codex]?.total ?? 0 == 0)
    #expect(s.quotas.map(\.window) == [300, Self.week] && s.quotas.map(\.used) == [13, 40] && s.quotas.map(\.plan) == ["plus", "plus"])
    #expect(s.quotas[0].history.map(\.value) == [12, 13] && s.quotas[1].history.count == 1)
    #expect(s.quotas[1].asOf == Self.start.addingTimeInterval(20) && s.quotas[1].history[0].since == Self.start.addingTimeInterval(10))
    #expect(s.quotas[0].resets == Self.start.addingTimeInterval(9000))
  }

  /// Several conversations report the same account, late and out of order.
  @Test func theOrderOfReadingDoesNotMatter() async throws {
    func log(_ id: String, _ readings: [(Double, Double)]) -> [String] {
      [Self.meta(id)] + readings.map { Self.line(Self.limits(Self.window($0.1, 300, resets: 9000 + $0.0.truncatingRemainder(dividingBy: 7))), at: $0.0) }
    }
    let logs = [
      "a.jsonl": log("a", [(10, 5), (200, 9), (900, 21)]), "b.jsonl": log("b", [(100, 7), (150, 7), (880, 20)]), "c.jsonl": log("c", [(20, 5), (905, 20)]),
    ]
    var seen = [[UsageQuota]]()
    for order in [["a.jsonl", "b.jsonl", "c.jsonl"], ["c.jsonl", "b.jsonl", "a.jsonl"], ["b.jsonl", "a.jsonl", "c.jsonl"]] {
      seen.append(try await read(logs, order: order).quotas)
    }
    #expect(seen[0] == seen[1] && seen[1] == seen[2] && seen[0].count == 1)
    // The last answer to arrive says 20, a parallel one said 21 five seconds before.
    #expect(seen[0][0].used == 21 && seen[0][0].asOf == Self.start.addingTimeInterval(905))
  }

  @Test func aNewWindowStartsFromTheNewReading() async throws {
    let first = Self.line(Self.limits(Self.window(80, 300, resets: 1000)), at: 900)
    let s = try await read(["a.jsonl": [Self.meta("a"), first, Self.line(Self.limits(Self.window(3, 300, resets: 19_100)), at: 1100)]])
    let q = try #require(s.quotas.first)
    #expect(q.used == 3 && q.history.map(\.value) == [80, 3])
    #expect(!q.hasReset(Self.start.addingTimeInterval(1200)) && q.hasReset(Self.start.addingTimeInterval(19_100)))
    #expect(!q.isStale(Self.start.addingTimeInterval(1100 + 299 * 60)) && q.isStale(Self.start.addingTimeInterval(1100 + 301 * 60)))
    // The provider started the window again before its end: a lower figure that lasts.
    let early = try await read(["a.jsonl": [
      Self.meta("a"), Self.line(Self.limits(Self.window(80, Self.week, resets: 500_000)), at: 100), Self.line(Self.limits(Self.window(2, Self.week, resets: 500_000)), at: 4000),
    ]])
    #expect(early.quotas.first?.used == 2)
  }

  /// Another account or plan shows up as soon as it is used; its figures are not mixed with the old ones.
  @Test func anotherPlanIsAnotherStory() async throws {
    let s = try await read(["a.jsonl": [
      Self.meta("a"), Self.line(Self.limits(Self.window(70, 300, resets: 9000), plan: "plus"), at: 100),
      Self.line(Self.limits(Self.window(4, 300, resets: 9000), plan: "pro"), at: 130),
    ]])
    let q = try #require(s.quotas.first)
    #expect(s.quotas.count == 1 && q.plan == "pro" && q.used == 4 && q.history.count == 2)
  }

  @Test func poolsAndCreditsStayApart() async throws {
    let s = try await read(["a.jsonl": [
      Self.meta("a"),
      Self.line(Self.limits(Self.window(30, 300, resets: 9000), Self.window(50, Self.week, resets: 400_000), credits: #"{"has_credits":true,"unlimited":false,"balance":"12.5"}"#), at: 10),
      Self.line(Self.limits(Self.window(60, 300, resets: 9000), id: "codex_astra", name: "GPT-6.3 Astra"), at: 20),
    ]])
    #expect(s.quotas.map(\.pool) == ["", "", "codex_astra", "credits"])
    #expect(s.quotas.map(\.used) == [30, 50, 60, 12.5] && s.quotas[2].name == "GPT-6.3 Astra")
    #expect(s.quotas.last?.isCredits == true && s.quotas.last?.resets == nil && s.quotas.last?.window == nil)
  }

  /// A fork repeats the limits of its parent under new times. They are old news.
  @Test func copiedHistoryIsNoNews() async throws {
    let old = Self.line(Self.limits(Self.window(90, 300, resets: 1000)), at: 5000)
    let s = try await read(["f.jsonl": [Self.meta("f", fork: "p", at: 5000), old, Self.line(Self.limits(Self.window(6, 300, resets: 22_000)), at: 5010)]])
    #expect(s.quotas.first?.history.map(\.value) == [6])
  }

  /// What is not understood is left out rather than guessed.
  @Test func strangeValuesAreLeftOut() async throws {
    let s = try await read(["a.jsonl": [
      Self.meta("a"),
      Self.line(#"{"primary":{"used_percent":"12"},"secondary":{"window_minutes":300}}"#, at: 10),
      Self.line(#"{"limit_id":"codex","primary":{"used_percent":-4},"secondary":{"used_percent":true}}"#, at: 20),
      Self.line(#"{"limit_id":null,"primary":{"used_percent":15,"resets_at":\#(Self.at(9000))000},"credits":{"has_credits":true,"unlimited":true,"balance":"0"}}"#, at: 30),
    ]])
    let q = try #require(s.quotas.first)
    #expect(s.quotas.count == 1 && q.used == 15 && q.window == nil && q.resets == nil && s.errors == 0)
    // An older form gives the seconds that are left.
    let before = try await read(["a.jsonl": [Self.meta("a"), Self.line(#"{"primary":{"used_percent":15,"window_minutes":300,"resets_in_seconds":600}}"#, at: 30)]])
    #expect(before.quotas.first?.resets == Self.start.addingTimeInterval(630))
  }

  @Test func oldLimitsAreForgotten() throws {
    let folder = makeTempDirectory()
    let ledger = try UsageLedger(folder.appendingPathComponent("usage.sqlite"))
    func reading(_ days: Double, _ value: Double) -> QuotaReading {
      QuotaReading(source: .codex, pool: "", name: nil, window: 300, value: value, resets: nil, plan: nil, date: .now.addingTimeInterval(-days * 86_400))
    }
    try ledger.begin()
    ledger.file(reading(200, 1))
    ledger.file(reading(89, 2))
    ledger.file(reading(1, 3))
    try ledger.commit()
    #expect(try ledger.usageQuotas().first?.history.map(\.value) == [2, 3])
    try ledger.tidy(gone: [], now: .now.addingTimeInterval(2 * 86_400))
    #expect(try ledger.usageQuotas().first?.history.map(\.value) == [3])
  }

  /// What the interface shows: nothing old, nothing of a plan that has been replaced, never a guess.
  @Test func onlyLimitsThatStillSaySomethingAreShown() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func limit(_ pool: String, _ window: Int?, used: Double, ago: Double, resets: Double?, plan: String, source: LocalSource = .codex) -> UsageQuota {
      let date = now.addingTimeInterval(-ago)
      return UsageQuota(source: source, pool: pool, window: window, history: [
        QuotaSpan(since: date, until: date, value: used, resets: resets.map { now.addingTimeInterval($0) }, plan: plan)
      ])
    }
    let hour = 3_600.0, day = 86_400.0
    var s = UsageSnapshot()
    s.quotas = [
      limit("credits", 0, used: 12.5, ago: hour, resets: nil, plan: "pro"),
      limit("", Self.week, used: 30, ago: hour, resets: 3 * day, plan: "pro"),
      limit("", 300, used: 100, ago: hour, resets: 2 * hour, plan: "pro"),
      limit("", 600, used: 80, ago: 5 * day, resets: -4 * day, plan: "plus"),  // of the plan before
      limit("spark", 300, used: 10, ago: 20 * day, resets: -20 * day, plan: "pro"),  // forgotten
      limit("review", Self.week, used: 5, ago: 2 * day, resets: -day, plan: "pro"),  // reset since
    ]
    let shown = s.limits(now: now)
    #expect(shown.map(\.id) == ["Codex//300", "Codex//\(Self.week)", "Codex/review/\(Self.week)", "Codex/credits/0"])
    #expect(shown.map { $0.left(now) } == [0, 70, nil, nil])
    #expect(shown.map { $0.isStale(now) } == [false, false, true, false] && shown[2].hasReset(now) && shown[3].used == 12.5)
    #expect(s.limits(of: .claude, now: now).isEmpty && s.limits(of: .codex, now: now).count == 4)
  }
}
