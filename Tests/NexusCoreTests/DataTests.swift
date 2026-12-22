import Foundation
import Testing
@testable import NexusCore

@Suite("Persistence & history")
struct DataTests {
    @Test func jsonFilesArePrivateAndAtomic() throws {
        let dir = makeTempDirectory().appendingPathComponent("nested", isDirectory: true)
        let store = JSONFileStore(directory: dir)
        try store.write(try store.encode(["a": 1]), "x.json")
        #expect(posixPermissions(dir) == 0o700)
        #expect(posixPermissions(store.url("x.json")) == 0o600)
        #expect(try store.load([String: Int].self, "x.json") == ["a": 1])
        #expect(try store.load([String: Int].self, "missing.json") == nil)
    }

    @Test func documentWriterCoalesces() async throws {
        let dir = makeTempDirectory()
        let writer = DocumentWriter(delay: 0.05)
        let url = dir.appendingPathComponent("doc.json")
        for i in 0..<20 { await writer.enqueue(Data("\(i)".utf8), to: url) }
        await writer.flush()
        #expect(try String(contentsOf: url, encoding: .utf8) == "19")
        #expect(posixPermissions(url) == 0o600)
    }

    @Test func historyAggregatesPerMinuteAndRollsUp() async throws {
        let dir = makeTempDirectory()
        let url = dir.appendingPathComponent("h.sqlite")
        let h = HistoryStore(url: url)
        let base = Date(timeIntervalSince1970: 1_800_000_000 - 1_800_000_000.truncatingRemainder(dividingBy: 3_600))
        for (i, v) in [10.0, 20, 30, 90].enumerated() { await h.record("s", v, at: base.addingTimeInterval(Double(i) * 10)) }
        await h.record("s", 50, at: base.addingTimeInterval(65))
        await h.flush(now: base.addingTimeInterval(130))
        let points = await h.query("s", from: base.addingTimeInterval(-60), to: base.addingTimeInterval(200))
        #expect(points.count == 2)
        #expect(points[0].value == 37.5 && points[0].peak == 90, "average per minute keeps the peak")
        let week = await h.query("s", from: base.addingTimeInterval(-86_400 * 3), to: base.addingTimeInterval(86_400))
        #expect(week.count == 1, "spans over two days read the hourly rollup")
        #expect(abs(week[0].value - (37.5 * 4 + 50) / 5) < 0.0001)
        #expect(posixPermissions(url) == 0o600)
        for suffix in ["-wal", "-shm"] {
            let side = URL(fileURLWithPath: url.path + suffix)
            if FileManager.default.fileExists(atPath: side.path) { #expect(posixPermissions(side) == 0o600, "\(suffix) must be private") }
        }
    }

    @Test func retentionPrunes() async {
        let h = HistoryStore(url: nil)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        await h.record("old", 1, at: now.addingTimeInterval(-86_400 * 30))
        await h.record("new", 1, at: now.addingTimeInterval(-120))
        await h.flush(now: now, includeOpen: true)
        await h.save(NexusEvent(date: now.addingTimeInterval(-86_400 * 200), category: .system, severity: .info, title: "t", message: "m", dedupKey: "k", simulated: true))
        await h.prune(retention: RetentionSettings(minuteResolutionDays: 7, hourResolutionDays: 7, eventDays: 90), now: now)
        #expect(await h.query("old", from: now.addingTimeInterval(-86_400 * 40), to: now).isEmpty)
        #expect(await h.query("new", from: now.addingTimeInterval(-3_600), to: now).count == 1)
        #expect(await h.loadEvents().isEmpty)
    }

    @Test func settingsDecodeTolerantly() throws {
        let s = try JSONFileStore.decoder().decode(AppSettings.self, from: Data(#"{"appearance":"dark","unknownKey":42,"language":"zh-Hans"}"#.utf8))
        #expect(s.appearance == .dark)
        #expect(s.language == .simplifiedChinese)
        #expect(s.dashboardCards.count == DashboardCard.allCases.count)
        let roundTrip = try JSONFileStore.decoder().decode(AppSettings.self, from: JSONFileStore.encoder().encode(s))
        #expect(roundTrip == s)
    }

    @Test func secretsStayInSecretStore() throws {
        let s = InMemorySecretStore()
        try s.setSecret("Bearer x", for: "k")
        #expect(s.secret(for: "k") == "Bearer x")
        try s.setSecret(nil, for: "k")
        #expect(s.secret(for: "k") == nil)
    }

    @Test func ringBufferAndStatistics() {
        var r = RingBuffer<Int>(capacity: 3)
        for i in 1...5 { r.append(i) }
        #expect(r.elements == [3, 4, 5] && r.last == 5)
        let pts = (0..<100).map { MetricPoint(date: Date(timeIntervalSince1970: Double($0)), value: $0 == 50 ? 1_000 : 1) }
        let down = SeriesMath.downsample(pts, maxPoints: 10)
        #expect(down.count == 10)
        #expect(down.map(\.peak).max() == 1_000, "spikes survive downsampling")
        let stats = SeriesStatistics(pts)
        #expect(stats.peak == 1_000 && stats.minimum == 1 && stats.count == 100)
        #expect(SeriesMath.sanitize(.nan, in: 0...1) == nil && SeriesMath.sanitize(2, in: 0...1) == nil)
    }
}

@Suite("Subscriptions & AI usage math")
struct MathTests {
    let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func d(_ y: Int, _ m: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day))! }

    @Test func monthlyEquivalents() {
        let yearly = Subscription(name: "Y", price: 120, cycle: .yearly, startDate: d(2026, 1, 1), nextRenewal: d(2027, 1, 1))
        let weekly = Subscription(name: "W", price: 12, cycle: .weekly, startDate: d(2026, 1, 1), nextRenewal: d(2026, 1, 8))
        #expect(SubscriptionMath.monthlyCost(yearly) == 10)
        #expect(SubscriptionMath.monthlyCost(weekly) == 52)
        #expect(SubscriptionMath.yearlyCost(weekly) == 624)
    }

    @Test func renewalRollsForwardOnlyWhenAutoRenewing() {
        let auto = Subscription(name: "A", price: 1, cycle: .monthly, startDate: d(2026, 1, 15), nextRenewal: d(2026, 2, 15))
        #expect(SubscriptionMath.nextRenewal(auto, now: d(2026, 5, 20), calendar: cal) == d(2026, 6, 15))
        var manual = auto; manual.autoRenew = false
        #expect(SubscriptionMath.nextRenewal(manual, now: d(2026, 5, 20), calendar: cal) == d(2026, 2, 15))
    }

    @Test func currenciesAreNeverSummedWithoutRates() {
        let subs = [Subscription(name: "A", price: 10, currency: "USD", startDate: d(2026, 1, 1), nextRenewal: d(2026, 2, 1)),
                    Subscription(name: "B", price: 70, currency: "CNY", startDate: d(2026, 1, 1), nextRenewal: d(2026, 2, 1))]
        let totals = SubscriptionMath.totalsByCurrency(subs, now: d(2026, 1, 10))
        #expect(totals.count == 2)
        let none = SubscriptionMath.converted(totals, rates: ExchangeRates(baseCurrency: "USD"))
        #expect(none.monthly == 10 && none.missingRates == ["CNY"])
        let full = SubscriptionMath.converted(totals, rates: ExchangeRates(baseCurrency: "USD", rates: ["CNY": Decimal(string: "0.14")!]))
        #expect(full.monthly == Decimal(string: "19.8") && full.missingRates.isEmpty)
    }

    @Test func spendUsesPriceHistory() {
        let s = Subscription(name: "S", price: 20, startDate: d(2026, 1, 5), nextRenewal: d(2026, 7, 5),
                             priceHistory: [PricePoint(date: d(2026, 1, 5), amount: 16), PricePoint(date: d(2026, 4, 1), amount: 20)])
        let spend = SubscriptionMath.monthlySpend([s], months: 6, now: d(2026, 6, 20), calendar: cal)
        let byMonth = Dictionary(uniqueKeysWithValues: spend.map { (cal.component(.month, from: $0.month), $0.amount) })
        #expect(byMonth[1] == 16 && byMonth[3] == 16 && byMonth[4] == 20 && byMonth[6] == 20)
        let upcoming = SubscriptionMath.upcoming([s], within: 30, now: d(2026, 6, 20), calendar: cal)
        #expect(upcoming.first?.daysAway == 15)
        let renewals = SubscriptionMath.renewals(inMonthOf: d(2026, 3, 1), subs: [s], calendar: cal)
        #expect(renewals[d(2026, 3, 5)]?.count == 1)
    }

    @Test func remainingQuotaRequiresOfficialFigures() {
        let official = AIQuota(tool: "T", label: "q", limit: 100, used: 40, provenance: .official)
        guard case .known(let rem, _) = AIUsageMath.remaining(official) else { Issue.record("official → known"); return }
        #expect(rem == 60)
        guard case .userTracked = AIUsageMath.remaining(AIQuota(tool: "T", label: "q", limit: 100, used: 40, provenance: .manualEntry)) else { Issue.record("manual → user tracked"); return }
        for p in [DataProvenance.localStatistics, .estimated, .unknown, .simulated] {
            guard case .unknown = AIUsageMath.remaining(AIQuota(tool: "T", label: "q", limit: 100, used: 40, provenance: p)) else {
                Issue.record("\(p) must not produce a remaining figure"); continue
            }
        }
        guard case .unknown = AIUsageMath.remaining(AIQuota(tool: "T", label: "q", limit: 100, used: nil, provenance: .official)) else { Issue.record("unknown usage"); return }
    }

    @Test func quotaFiguresExpireWithTheirPeriod() {
        var q = AIQuota(tool: "T", label: "q", limit: 100, used: 90, provenance: .manualEntry, reset: .monthly(day: 1), updatedAt: d(2026, 2, 20))
        #expect(!AIUsageMath.isOutdated(q, now: d(2026, 2, 27), calendar: cal) && AIUsageMath.isOutdated(q, now: d(2026, 3, 2), calendar: cal))
        guard case .unknown = AIUsageMath.remaining(q, now: d(2026, 3, 2), calendar: cal) else { Issue.record("last month's figures"); return }
        q.reset = .none
        #expect(!AIUsageMath.isOutdated(q, now: d(2027, 3, 2), calendar: cal))
    }

    @Test func thirtyDaysAreTheSameDaysEverywhere() {
        let now = cal.date(byAdding: .hour, value: 15, to: d(2026, 3, 31))!
        let list = [-30, -29, 0, 1].map { AIUsageRecord(tool: "A", date: cal.date(byAdding: .hour, value: 24 * $0 + 20, to: d(2026, 3, 31))!, inputTokens: 1, outputTokens: 0, provenance: .manualEntry) }
        #expect(AIUsageMath.summaries(list, days: 30, now: now, calendar: cal).first?.tokens == 2)
        #expect(AIUsageMath.daily(list, days: 30, now: now, calendar: cal).map(\.tokens).reduce(0, +) == 2)
    }

    @Test func aBareDateIsThatDayHere() {
        let day = AIUsageMath.parseCSV("2026-03-01,A,1,1,1,1").records.first?.date
        #expect(day.map { Calendar.current.dateComponents([.year, .month, .day], from: $0) } == DateComponents(year: 2026, month: 3, day: 1))
    }

    @Test func csvImportSkipsInvalidAndRefusesSimulatedProvenance() {
        let csv = """
        date,tool,requests,input_tokens,output_tokens,minutes,provenance,note
        2026-03-01,Assistant A,10,1000,500,12,official,ok
        not-a-date,Assistant A,1,1,1,1
        2026-03-02,Assistant B,,200,,,simulated,
        2026-03-03,,1,1,1,1
        2026-03-04,Assistant C,-5,1,1,1
        """
        let (records, skipped) = AIUsageMath.parseCSV(csv)
        #expect(records.count == 2 && skipped == 3)
        #expect(records[0].provenance == .official && records[0].totalTokens == 1_500)
        #expect(records[1].provenance == .imported, "imported data can never claim to be simulated")
        let daily = AIUsageMath.daily(records, days: 7, now: d(2026, 3, 3), calendar: cal)
        #expect(daily.count == 2)
    }
}
