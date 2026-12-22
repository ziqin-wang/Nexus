import Foundation
import Testing

@testable import NexusCore

private let cal = Calendar.current
private func d(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 0) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day, hour: h))! }
private let now = d(2026, 12, 21, 10)

private func sub(_ name: String = "S", _ price: Decimal = 10, _ cycle: BillingCycle = .monthly, currency: String = "USD", start: Date = d(2026, 1, 5), next: Date = d(2027, 1, 5), auto: Bool = true) -> Subscription {
    Subscription(name: name, price: price, currency: currency, cycle: cycle, startDate: start, nextRenewal: next, autoRenew: auto)
}

@Suite struct SubscriptionStatusTests {
    @Test func lifecycle() {
        var s = sub()
        #expect(s.status(now: now) == .active)
        s.trialEnds = d(2026, 12, 25); #expect(s.status(now: now) == .trial)
        s.trialEnds = d(2026, 12, 21); #expect(s.status(now: now) == .active, "the first charge happens on that day")
        s.isActive = false; #expect(s.status(now: now) == .paused)
        s.cancelledAt = now; s.endDate = d(2026, 12, 21); #expect(s.status(now: now) == .cancelled)
        s.endDate = d(2026, 12, 20); #expect(s.status(now: now) == .ended)
        #expect(sub(next: d(2026, 12, 20), auto: false).status(now: now) == .overdue)
        #expect(sub(next: d(2026, 12, 21), auto: false).status(now: now) == .active)
        var fixed = sub(next: d(2026, 12, 20), auto: false); fixed.endDate = d(2026, 12, 20)
        #expect(fixed.status(now: now) == .ended)
    }

    @Test func filesFromOlderVersionsLoadUnchanged() throws {
        let json = #"[{"id":"7B1C0000-0000-4000-8000-000000000002","name":"Old","symbol":"app.badge","tint":"blue","plan":"","price":20,"currency":"USD","cycle":{"monthly":{}},"category":"Software","startDate":"2026-01-05T00:00:00Z","nextRenewal":"2026-02-05T00:00:00Z","autoRenew":true,"paymentNote":"","reminderDays":[3],"priceHistory":[],"isActive":true,"notes":""}]"#
        let dir = makeTempDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: dir.appendingPathComponent("subscriptions.json"))
        let list = try #require(try JSONFileStore(directory: dir).load([Subscription].self, "subscriptions.json"))
        #expect(list[0].status(now: now) == .active && list[0].share == nil && SubscriptionMath.monthlyCost(list[0]) == 20)
        #expect(!SubscriptionMath.charges(list, from: d(2026, 1, 1), to: d(2027, 2, 1), now: now).isEmpty)
    }

    @Test func onlyMyPartCounts() throws {
        var s = sub("F", 30)
        s.share = .split(4); #expect(SubscriptionMath.monthlyCost(s) == Decimal(string: "7.5"))
        s.share = .fixed(12); #expect(SubscriptionMath.yearlyCost(s) == 144)
        s.share = .fixed(31); #expect(throws: (any Error).self) { try s.validated() }
        s.share = .split(1); #expect(try s.validated().share == nil)
        s.url = "example.com/account"; #expect(try s.validated().url == "https://example.com/account")
        s.url = "javascript:alert(1)"; #expect(throws: (any Error).self) { try s.validated() }
        s.url = "file:///etc/passwd"; #expect(throws: (any Error).self) { try s.validated() }
    }
}

@Suite struct SubscriptionChargeTests {
    func dates(_ s: Subscription, _ from: Date = d(2026, 9, 1), _ to: Date = d(2027, 3, 1)) -> [Date] {
        SubscriptionMath.charges(s, from: from, to: to, now: now).filter { !$0.isExpiry }.map(\.date)
    }

    @Test func pastAndComingChargesMeetWithoutOverlap() {
        #expect(dates(sub()) == [d(2026, 9, 5), d(2026, 10, 5), d(2026, 11, 5), d(2026, 12, 5), d(2027, 1, 5), d(2027, 2, 5)])
        // The billing day moved from the 15th to the 26th: December is charged once.
        #expect(dates(sub(start: d(2026, 1, 15), next: d(2026, 12, 26))).filter { cal.component(.month, from: $0) == 12 } == [d(2026, 12, 26)])
    }

    @Test func dueTodayIsCountedOnce() {
        #expect(dates(sub(start: d(2026, 1, 21), next: d(2026, 12, 21))).filter { $0 == d(2026, 12, 21) }.count == 1)
    }

    @Test func trialsPausesAndCancellationsStopCharges() {
        var trial = sub(start: d(2026, 12, 15), next: d(2026, 12, 29)); trial.trialEnds = d(2026, 12, 29)
        #expect(dates(trial).first == d(2026, 12, 29))
        var cancelled = sub(); cancelled.cancelledAt = d(2026, 11, 20); cancelled.endDate = d(2026, 12, 5)
        #expect(dates(cancelled) == [d(2026, 9, 5), d(2026, 10, 5), d(2026, 11, 5)])
        var paused = sub(); paused.isActive = false; paused.pausedAt = d(2026, 10, 1)
        #expect(dates(paused) == [d(2026, 9, 5)])
        var resumed = sub(); resumed.gaps = [DateInterval(start: d(2026, 10, 1), end: d(2026, 11, 10))]
        #expect(dates(resumed) == [d(2026, 9, 5), d(2026, 12, 5), d(2027, 1, 5), d(2027, 2, 5)])
    }

    @Test func manualPlansExpireInsteadOfCharging() {
        let s = sub("Domain", 72, .yearly, start: d(2026, 2, 1), next: d(2027, 2, 1), auto: false)
        let list = SubscriptionMath.charges(s, from: d(2026, 1, 1), to: d(2028, 1, 1), now: now)
        #expect(list.map(\.date) == [d(2026, 2, 1), d(2027, 2, 1)] && list.map(\.isExpiry) == [false, true])
    }

    @Test func dailyCyclesFromLongAgoStayExactAndFast() {
        let s = sub("D", 1, .customDays(1), start: d(1990, 1, 1), next: d(2026, 12, 22))
        #expect(dates(s, d(2026, 12, 1), d(2027, 1, 1)).count == 31)
        #expect(dates(sub("W", 1, .weekly, start: d(2026, 1, 1), next: d(2026, 12, 24)), d(2026, 12, 1), d(2027, 1, 1)) == [d(2026, 12, 3), d(2026, 12, 10), d(2026, 12, 17), d(2026, 12, 24), d(2026, 12, 31)])
        #expect(dates(sub("M", 1, start: d(2025, 8, 31), next: d(2026, 12, 31)), d(2026, 2, 1), d(2026, 5, 1)) == [d(2026, 2, 28), d(2026, 3, 31), d(2026, 4, 30)])
    }

    @Test func ratesKeepTheirMeaningWhenTheBaseChanges() {
        let yuan = ExchangeRates(baseCurrency: "CNY", rates: ["USD": 7.2, "EUR": 7.8])
        let dollars = yuan.rebased(to: "USD")
        #expect(dollars.baseCurrency == "USD" && dollars.rates["USD"] == nil)
        #expect(dollars.rates["CNY"] == Decimal(string: "0.138889") && dollars.rates["EUR"] == Decimal(string: "1.08333"))
        #expect(yuan.rebased(to: "CNY") == yuan)
        let unknown = yuan.rebased(to: "JPY")
        #expect(unknown.baseCurrency == "JPY" && unknown.rates.isEmpty)
    }

    @Test func summaryUsesOneCurrencyAndNamesWhatIsMissing() {
        let subs = [sub("A", 10), sub("B", 120, .yearly, start: d(2026, 1, 10), next: d(2027, 1, 10))]
        let one = SubscriptionSummary(subs, rates: ExchangeRates(baseCurrency: "CNY"), now: now)
        #expect(one.currency == "USD" && one.missingRates.isEmpty && one.monthly == 20 && one.yearly == 240 && one.activeCount == 2)
        #expect(one.months.count == 23 && one.months[11].paid == 10 && one.months[12].expected == 130)
        #expect(one.nextYear == 240 && one.remainingThisMonth == 0)
        let two = SubscriptionSummary(subs + [sub("C", 5, currency: "EUR")], rates: ExchangeRates(baseCurrency: "USD"), now: now)
        #expect(two.missingRates == ["EUR"] && two.monthly == 20)
        var trial = sub("T", 8); trial.trialEnds = d(2026, 12, 28); trial.nextRenewal = d(2026, 12, 28)
        let three = SubscriptionSummary([trial], rates: ExchangeRates(), now: now)
        #expect(three.monthly == 0 && three.afterTrials == 8 && three.trialCount == 1 && three.remainingThisMonth == 8)
        #expect(SubscriptionSummary([], rates: ExchangeRates(), now: now).monthly == 0)
    }

    @Test func insightsNameWhatNeedsADecision() {
        var trial = sub("Trial"); trial.trialEnds = d(2026, 12, 24); trial.nextRenewal = d(2026, 12, 24)
        let overdue = sub("Late", next: d(2026, 12, 18), auto: false)
        let yearly = sub("Year", 100, .yearly, start: d(2026, 1, 5), next: d(2027, 1, 5))
        var dearer = sub("Up", 12); dearer.priceHistory = [PricePoint(date: d(2026, 1, 5), amount: 10), PricePoint(date: d(2026, 12, 1), amount: 12)]
        var gone = sub("Gone"); gone.cancelledAt = now; gone.endDate = d(2026, 12, 30)
        let list = SubscriptionInsight.all([dearer, gone, yearly, trial, overdue, sub("Calm")], now: now)
        #expect(list.map(\.subscription.name) == ["Late", "Trial", "Year", "Gone", "Up"])
        #expect(list[0].kind == .overdue(days: 3) && list[1].kind == .trialEnding(days: 3) && list[2].kind == .bigRenewal(days: 15))
    }
}

@Suite struct SubscriptionCaptureTests {
    func read(_ text: String, currency: String = "CNY") -> SubscriptionCapture { SubscriptionCapture(text, defaultCurrency: currency, now: now) }

    @Test func leavesNoFillerWordsInThePlan() {
        let trial = read("Notion 试用14天 之后每月10美元")
        #expect(trial.name == "Notion" && trial.plan.isEmpty && trial.price == 10 && trial.currency == "USD" && trial.trialEnds != nil)
        let english = read("Notion free for 14 days, then 10 USD a month")
        #expect(english.name == "Notion" && english.plan.isEmpty && english.price == 10 && english.trialEnds == trial.trialEnds)
        let twice = read("Spotify 家庭版 ¥15.9 每月 6人平摊 每月3号")
        #expect(twice.plan == "家庭版" && twice.share == .split(6) && twice.cycle == .monthly && twice.hasDate)
        let domain = read("域名 85 元 每年 不自动续费")
        #expect(domain.name == "域名" && domain.cycle == .yearly && !domain.autoRenew && domain.price == 85)
        let cloud = read("iCloud+ 200GB ¥21 on the 8th")
        #expect(cloud.name == "iCloud+" && cloud.plan == "200GB" && cloud.price == 21 && cloud.hasDate)
        let chat = read("ChatGPT Plus 20 USD on the 26th")
        #expect(chat.name == "ChatGPT" && chat.plan == "Plus" && chat.price == 20 && chat.hasDate)
    }

    @Test func chinese() {
        let a = read("ChatGPT Plus 20美元 每月26号")
        #expect(a.name == "ChatGPT" && a.plan == "Plus" && a.price == 20 && a.currency == "USD" && a.cycle == .monthly && a.nextRenewal == d(2026, 12, 26) && a.service?.category == "AI")
        let b = read("iCloud 21元/月 4人均摊")
        #expect(b.name == "iCloud+" && b.price == 21 && b.currency == "CNY" && b.share == .split(4) && b.cycle == .monthly)
        let c = read("哔哩哔哩大会员 168元 每年3月5日 自动续费")
        #expect(c.name == "哔哩哔哩" && c.price == 168 && c.cycle == .yearly && c.nextRenewal == d(2027, 3, 5) && c.autoRenew)
        let e = read("域名 ¥72 年付 2027年2月1日到期 不自动续费")
        #expect(e.name == "域名" && e.price == 72 && e.cycle == .yearly && e.nextRenewal == d(2027, 2, 1) && !e.autoRenew)
        let f = read("健身房 299 季付")
        #expect(f.name == "健身房" && f.price == 299 && f.currency == "CNY" && f.cycle == .quarterly)
    }

    @Test func english() {
        let a = read("Netflix $15.49/mo", currency: "USD")
        #expect(a.name == "Netflix" && a.price == Decimal(string: "15.49") && a.cycle == .monthly && a.currency == "USD")
        let b = read("1Password yearly 36 USD on Jan 5")
        #expect(b.name == "1Password" && b.price == 36 && b.cycle == .yearly && b.nextRenewal == d(2027, 1, 5))
        let c = read("Office 365 99")
        #expect(c.name == "Microsoft 365" && c.price == 99)
        let e = read("Server rental 1,299.50 EUR every 90 days")
        #expect(e.name == "Server rental" && e.price == Decimal(string: "1299.5") && e.currency == "EUR" && e.cycle == .customDays(90))
    }

    @Test func trials() {
        let a = read("Cursor Pro 20刀 试用到1月5日")
        #expect(a.trialEnds == d(2027, 1, 5) && a.nextRenewal == d(2027, 1, 5) && a.name == "Cursor" && a.plan == "Pro" && a.price == 20 && a.startDate == d(2026, 12, 21))
        #expect(read("Setapp $9.99 7天试用").trialEnds == d(2026, 12, 28))
        #expect(read("Setapp $9.99 14-day free trial").trialEnds == d(2027, 1, 4))
        #expect(read("Setapp 免费试用").trialEnds == d(2026, 12, 28))
    }

    @Test func aPastDateIsTheStart() {
        let a = read("Notion $10 2026-03-08")
        #expect(a.startDate == d(2026, 3, 8) && a.nextRenewal == d(2027, 1, 8))
    }

    @Test func incompleteLinesStayUsable() {
        #expect(read("").name.isEmpty && read("Spotify").price == nil && read("Spotify").service?.category == "Music")
        #expect(read("Primer 10元").name == "Primer", "a longer word is not a known service")
        #expect(SubscriptionCapture.lines("A 1元\n\n B\t$2 \n", defaultCurrency: "CNY", now: now).map(\.price) == [1, 2])
        #expect(ServiceCatalog.suggestions("cha").first?.name == "ChatGPT" && ServiceCatalog.suggestions(" ").isEmpty)
        #expect(Set(ServiceCatalog.all.map(\.name)).count == ServiceCatalog.all.count)
        #expect(ServiceCatalog.all.allSatisfy { (try? InputValidator.httpURL($0.url)) != nil && ServiceCatalog.categories.contains($0.category) })
    }
}

@MainActor @Suite struct SubscriptionStoreTests {
    @Test func keepsOneCopyOfAnUnreadableFile() throws {
        let folder = makeTempDirectory()
        let broken = Data("{ not json".utf8)
        try broken.write(to: folder.appendingPathComponent("subscriptions.json"))
        func open() -> SubscriptionStore {
            let s = SubscriptionStore(files: JSONFileStore(directory: folder), writer: DocumentWriter(), clock: ManualClock(now)) { _ in }
            s.load(seed: [sub("Demo", 1)])
            return s
        }
        let first = open(), second = open()
        let copy = try #require(first.unreadableCopy)
        #expect(first.subscriptions.isEmpty && second.unreadableCopy?.lastPathComponent == copy.lastPathComponent)
        #expect(try Data(contentsOf: copy) == broken)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }

    final class Box { var events: [EventDraft] = [] }

    func store(_ list: [Subscription], box: Box = Box()) -> SubscriptionStore {
        let s = SubscriptionStore(files: JSONFileStore(directory: makeTempDirectory()), writer: DocumentWriter(), clock: ManualClock(now)) { box.events.append($0) }
        s.load(seed: list)
        return s
    }

    @Test func cancellingKeepsAccessUntilThePeriodEnds() throws {
        let s = store([sub()]), id = s.subscriptions[0].id
        let before = try #require(s.cancel(id))
        #expect(s.subscriptions[0].status(now: now) == .cancelled && s.subscriptions[0].endDate == d(2027, 1, 5) && s.totals().isEmpty && s.upcoming(days: 60).isEmpty)
        s.resume(id)
        #expect(s.subscriptions[0].status(now: now) == .active && s.subscriptions[0].nextRenewal == d(2027, 1, 5) && s.subscriptions[0].endDate == nil)
        s.restore(before)
        #expect(s.subscriptions == [before])
        let gone = try #require(s.delete(id))
        s.restore(gone)
        #expect(s.subscriptions == [gone])
    }

    @Test func resumingLaterStartsANewPeriod() {
        var paused = sub(next: d(2026, 11, 5)); paused.isActive = false; paused.pausedAt = d(2026, 10, 20)
        let s = store([paused])
        s.resume(paused.id)
        #expect(s.subscriptions[0].nextRenewal == d(2027, 1, 21))
        let charges = SubscriptionMath.charges(s.subscriptions, from: d(2026, 10, 1), to: d(2027, 2, 1), now: now)
        #expect(charges.map(\.date) == [d(2026, 10, 5), d(2026, 12, 21), d(2027, 1, 21)])
    }

    @Test func manualRenewalIsRecorded() {
        let s = store([sub("Domain", 72, .yearly, start: d(2025, 12, 18), next: d(2026, 12, 18), auto: false)])
        s.renew(s.subscriptions[0].id)
        #expect(s.subscriptions[0].nextRenewal == d(2027, 12, 18) && s.subscriptions[0].status(now: now) == .active)
        #expect(SubscriptionMath.monthlySpend(s.subscriptions, months: 1, now: now).first?.amount == 72)
    }

    @Test func priceChangesAndCorrectionsDiffer() throws {
        let s = store([sub()])
        var edited = s.subscriptions[0]; edited.price = 12
        try s.upsert(edited, price: .change(from: d(2026, 12, 1)))
        #expect(s.subscriptions[0].priceHistory.map(\.amount) == [10, 12])
        edited = s.subscriptions[0]; edited.price = 11
        try s.upsert(edited, price: .correction)
        #expect(s.subscriptions[0].priceHistory.map(\.amount) == [10, 11] && s.subscriptions[0].price == 11)
        edited.price = 15
        try s.upsert(edited, price: .change(from: d(2027, 2, 1)))
        #expect(s.subscriptions[0].price == 11, "a later price waits for its day")
        #expect(SubscriptionMath.charges(s.subscriptions, from: d(2027, 1, 1), to: d(2027, 3, 1), now: now).map(\.amount) == [11, 15])
        let later = SubscriptionStore(files: JSONFileStore(directory: makeTempDirectory()), writer: DocumentWriter(), clock: ManualClock(d(2027, 2, 2))) { _ in }
        later.load(seed: s.subscriptions)
        #expect(later.subscriptions[0].price == 15)
    }

    @Test func remindersSayWhatHappens() {
        var trial = sub("T"); trial.trialEnds = d(2026, 12, 23); trial.nextRenewal = d(2026, 12, 23)
        let box = Box(), s = store([trial, sub("R", next: d(2026, 12, 22)), sub("M", next: d(2026, 12, 21), auto: false), sub("Far")], box: box)
        s.checkReminders()
        #expect(box.events.map { $0.title.key } == ["%@ expires today", "%@ renews tomorrow", "%@ trial ends in %@ days"])
    }

    @Test func exportsAreSafeAndComplete() {
        var evil = sub("=HYPERLINK(\"x\")", next: d(2026, 12, 31)); evil.notes = "a,b\n\"c\""
        evil.reminderDays = [7, 0]
        let csv = SubscriptionExport.csv([evil], now: now)
        #expect(csv.contains("\"'=HYPERLINK(\"\"x\"\")\"") && csv.contains("\"a,b\n\"\"c\"\"\"") && csv.contains("2026-12-31"))
        let ics = SubscriptionExport.calendar([evil], now: now)
        #expect(ics.components(separatedBy: "BEGIN:VEVENT").count == 13 && ics.contains("DTSTART;VALUE=DATE:20270228") && ics.contains("TRIGGER:-P6DT15H") && ics.contains("TRIGGER:PT9H"))
        #expect(ics.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
        #expect(SubscriptionExport.fold(String(repeating: "订阅", count: 40)).components(separatedBy: "\r\n ").joined() == String(repeating: "订阅", count: 40))
    }

    @Test func bundlesCarryProjectsAndHideAccounts() throws {
        var s = sub(); s.account = "me@example.com"; s.url = "https://example.com"
        let bundle = ConfigBundle(exportedAt: now, includesConnectionDetails: true, servers: [], sshHosts: [], subscriptions: [s], research: [], researchProjects: [ResearchProject(name: "Secret")], aiRecords: [], aiQuotas: [])
        let text = String(decoding: try ConfigBundle.encoder().encode(bundle.redactingConnectionDetails()), as: UTF8.self)
        #expect(!text.contains("me@example.com") && !text.contains("Secret") && !text.contains("example.com"))
        let old = #"{"format":"nexus.config.v1","exportedAt":"2026-01-01T00:00:00Z","includesConnectionDetails":true,"servers":[],"sshHosts":[],"subscriptions":[],"research":[],"aiRecords":[],"aiQuotas":[]}"#
        #expect(try ConfigBundle.decoder().decode(ConfigBundle.self, from: Data(old.utf8)).researchProjects == nil)
    }
}
