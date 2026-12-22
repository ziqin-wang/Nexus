import Foundation
import Testing

@testable import NexusCore

@Suite struct UsageDashboardTests {
  var calendar: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
  }
  /// 2026-12-20 15:30 UTC.
  var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 15, minute: 30))! }
  func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))! }

  func bucket(
    _ start: Date, _ source: LocalSource, cost: Decimal, model: String = "m", origin: UsageOrigin = .cli,
    fresh: Int? = 10, writes: Int? = 20, output: Int? = 30, cached: Int? = 400
  ) -> UsageBucket {
    var b = UsageBucket(day: start, source: source, model: model, origin: origin)
    b.requests = 1
    b.priced = 1
    b.cost = cost
    b.fresh = fresh
    b.writes = writes
    b.output = output
    b.cached = cached
    return b
  }

  /// 60 days ending today: Claude $1 and Codex $2 per day.
  var history: UsageSnapshot {
    var s = UsageSnapshot()
    for offset in -59...0 {
      s.buckets.append(bucket(day(offset), .claude, cost: 1))
      s.buckets.append(bucket(day(offset), .codex, cost: 2, origin: .desktop))
    }
    return s
  }

  @Test func rangesAndPreviousPeriods() {
    let s = history
    let week = UsageDashboard(s, range: .week, now: now, calendar: calendar)
    #expect(week.totals.cost == 21 && week.finished.cost == 18 && week.previous.cost == 18 && week.costChange == 0)
    #expect(week.slots.count == 7 && week.slots.first == day(-6) && week.first == day(-6))
    #expect(week.totals.requests == 14 && week.byOrigin == [.cli: 7, .desktop: 7])
    let month = UsageDashboard(s, range: .month, now: now, calendar: calendar)
    #expect(month.slots.count == 20 && month.totals.cost == 60 && month.finished.cost == 57 && month.previous.cost == 57)
    let thirty = UsageDashboard(s, range: .days30, now: now, calendar: calendar)
    #expect(thirty.slots.count == 30 && thirty.totals.cost == 90 && thirty.finished.cost == 87 && thirty.previous.cost == 87)
    let claude = UsageDashboard(s, range: .week, source: .claude, now: now, calendar: calendar)
    #expect(claude.totals.cost == 7 && claude.sources == [.claude] && claude.bySource[.codex] == nil)
    #expect(claude.points(.cost).count == 7 && claude.points(.cost).allSatisfy { $0.value == 1 })
    #expect(week.models.count == 2 && week.models.first?.source == .codex)
  }

  /// "Today" compares with yesterday up to the same time of day and charts hours.
  @Test func todayUsesHoursAndSameTimeYesterday() {
    var s = UsageSnapshot()
    func hour(_ dayOffset: Int, _ h: Int) -> Date { calendar.date(byAdding: .hour, value: h, to: day(dayOffset))! }
    s.buckets = [bucket(day(0), .claude, cost: 3), bucket(day(-1), .claude, cost: 7)]
    s.hourly = [
      bucket(hour(0, 9), .claude, cost: 1), bucket(hour(0, 14), .claude, cost: 2),
      bucket(hour(-1, 10), .claude, cost: 2), bucket(hour(-1, 20), .claude, cost: 5),
    ]
    let today = UsageDashboard(s, range: .today, now: now, calendar: calendar)
    #expect(today.totals.cost == 3 && today.previous.cost == 2 && today.costChange == 0.5)
    #expect(today.hourly && today.slots.count == 24)
    let points = today.points(.cost)
    #expect(points.count == 48)
    #expect(points.first { $0.start == hour(0, 14) && $0.source == .claude }?.value == 2)
    #expect(points.filter(\.future).count == 16)  // 16:00 … 23:00, both tools
  }

  /// A day or hour that is still running is not held against a complete one.
  @Test func theRunningDayDoesNotLookLikeADrop() {
    var s = UsageSnapshot()
    for offset in -13...0 { s.buckets.append(bucket(day(offset), .claude, cost: offset == 0 ? Decimal(string: "0.1")! : 10)) }
    #expect(UsageDashboard(s, range: .week, now: now, calendar: calendar).costChange == 0)
    func hour(_ dayOffset: Int, _ h: Int) -> Date { calendar.date(byAdding: .hour, value: h, to: day(dayOffset))! }
    s.hourly = [bucket(hour(0, 9), .claude, cost: 4), bucket(hour(0, 15), .claude, cost: 1), bucket(hour(-1, 9), .claude, cost: 4), bucket(hour(-1, 15), .claude, cost: 6)]
    let today = UsageDashboard(s, range: .today, now: now, calendar: calendar)
    #expect(today.finished.cost == 4 && today.previous.cost == 4 && today.costChange == 0)
    // March 31 has more days behind it than February: the same number is compared.
    let march = calendar.date(from: DateComponents(year: 2027, month: 3, day: 31, hour: 12))!
    var m = UsageSnapshot()
    for offset in -58...0 { m.buckets.append(bucket(calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: march))!, .claude, cost: 1)) }
    let month = UsageDashboard(m, range: .month, now: march, calendar: calendar)
    #expect(month.totals.cost == 31 && month.finished.cost == 28 && month.previous.cost == 28 && month.costChange == 0)
    #expect(UsageDashboard(m, range: .month, now: calendar.date(from: DateComponents(year: 2027, month: 3, day: 1, hour: 9))!, calendar: calendar).costChange == nil)
  }

  @Test func newTokensLeaveOutCacheReads() {
    var t = UsageTotals()
    t.add(bucket(day(0), .claude, cost: 1))
    #expect(t.newTokens == 60 && t.allTokens == 460)
    #expect(abs((t.cacheShare ?? 0) - 400.0 / 460) < 1e-9)
    #expect(t.value(.cost) == 1 && t.value(.newTokens) == 60 && t.value(.allTokens) == 460)
    t.add(bucket(day(0), .claude, cost: 1, fresh: nil))
    #expect(t.newTokens == nil && t.allTokens == nil && t.value(.newTokens) == 0)
  }

  @Test func freshInputPerTool() throws {
    func event(_ source: LocalSource, _ fields: Fields) throws -> UsageEvent {
      UsageEvent(source: source, model: "m", date: .now, counts: try Counts(fields, claude: source == .claude))
    }
    #expect(try event(.claude, ["input_tokens": 10, "output_tokens": 1]).freshInput == 10)
    #expect(
      try event(.codex, ["input_tokens": 100, "output_tokens": 1, "cached_input_tokens": 60, "cache_write_input_tokens": 10])
        .freshInput == 30)
    #expect(try event(.codex, ["input_tokens": 50, "output_tokens": 1, "cached_input_tokens": 60]).freshInput == nil)
  }

  /// The index keeps launch origin per bucket, hourly buckets for recent events and priced call details.
  @Test func indexKeepsOriginHoursAndCallCost() async throws {
    let root = makeTempDirectory()
    let stamp = Date().addingTimeInterval(-60).ISO8601Format()
    let line =
      #"{"timestamp":"\#(stamp)","type":"assistant","entrypoint":"cli","message":{"model":"claude-opus-5-5","id":"r1","usage":{"input_tokens":10,"output_tokens":4,"cache_read_input_tokens":20,"cache_creation_input_tokens":3,"cache_creation":{"ephemeral_5m_input_tokens":1,"ephemeral_1h_input_tokens":2}}}}"#
    try Data((line + "\n").utf8).write(to: root.appendingPathComponent("s.jsonl"))
    let s = try await UsageIndex(directory: makeTempDirectory(), roots: [.claude: root]).scan()
    #expect(s.buckets.count == 1 && s.buckets.first?.origin == .cli && s.buckets.first?.fresh == 10)
    #expect(s.hourly.count == 1 && s.hourly.first?.cost == s.buckets.first?.cost)
    let call = try #require(s.recent.first)
    #expect(call.cost == Decimal(145) / 1_000_000 && call.fresh == 10 && call.cached == 20 && call.newTokens == 17)
    let d = UsageDashboard(s, range: .today)
    #expect(d.totals.newTokens == 17 && d.totals.cached == 20 && d.byOrigin[.cli] == 1)
  }

  /// Coverage per tool and model over the whole index: live, high confidence, uncertain, priced.
  @Test func coveragePerModel() throws {
    let prices = try PriceBook.bundled()
    func event(_ model: String, live: Bool, uncertain: Bool = false) throws -> UsageEvent {
      var e = UsageEvent(
        source: .claude, model: model, date: .now,
        counts: try Counts(
          ["input_tokens": 10, "output_tokens": 4, "cache_read_input_tokens": 20, "cache_creation_input_tokens": 0],
          claude: true))
      e.realtime = live
      e.uncertain = uncertain
      return e
    }
    var a = UsageBucket(day: day(0), source: .claude, model: "claude-opus-5-5", origin: .cli)
    try a.add(event("claude-opus-5-5", live: true), prices: prices)
    try a.add(event("claude-opus-5-5", live: false, uncertain: true), prices: prices)
    var b = UsageBucket(day: day(-1), source: .claude, model: "claude-opus-5-5", origin: .desktop)
    try b.add(event("claude-opus-5-5", live: true), prices: prices)
    var c = UsageBucket(day: day(0), source: .claude, model: "claude-haiku-5-5", origin: .desktop)
    try c.add(event("claude-haiku-5-5", live: false), prices: prices)
    #expect(a.live == 1 && a.complete == 1 && a.doubtful == 1)
    var s = UsageSnapshot()
    s.buckets = [a, b, c]
    let rows = s.modelCoverage
    #expect(rows.map(\.model) == ["claude-opus-5-5", "claude-haiku-5-5"])  // most requests first, origins merged
    let opus = try #require(rows.first)
    #expect(opus.requests == 3 && opus.live == 2 && opus.complete == 2 && opus.doubtful == 1 && opus.priced == 2)
  }

  /// Existing settings gain today's AI cost in the menu bar once; removing it afterwards sticks.
  @Test func menuBarGainsAICostOnce() throws {
    let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"schemaVersion":1,"menuBarItems":["cpu"]}"#.utf8))
    #expect(old.menuBarItems == [.cpu, .aiCost] && old.schemaVersion == 2)
    let kept = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"schemaVersion":1,"menuBarItems":["aiTokens"]}"#.utf8))
    #expect(kept.menuBarItems == [.aiTokens])
    let removed = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"schemaVersion":2,"menuBarItems":["cpu"]}"#.utf8))
    #expect(removed.menuBarItems == [.cpu])
    #expect(AppSettings().menuBarItems == [.cpu, .memory, .aiCost] && AppSettings().schemaVersion == 2)
  }

  @Test func formatting() {
    #expect(NXFormat.usd(Decimal(string: "1234.5")) == "$1,234.50")
    #expect(NXFormat.usd(Decimal(string: "0.004")) == "<$0.01" && NXFormat.usd(0) == "$0.00")
    #expect(NXFormat.usdShort(20) == "$20" && NXFormat.usdShort(2.5) == "$2.5")
    #expect(NXFormat.change(nil) == nil && NXFormat.change(0.124)?.hasPrefix("↑") == true)
    #expect(NXFormat.change(-0.08)?.hasPrefix("↓") == true)
  }
}
