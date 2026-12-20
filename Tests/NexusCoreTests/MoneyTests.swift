import Foundation
import Testing

@testable import NexusCore

@Suite struct MoneyTests {
  @Test(arguments: ["en_US", "zh_CN", "tr_TR", "de_DE"])
  func prices(_ name: String) {
    let locale = Locale(identifier: name)
    for (input, cents) in [
      ("0", 0), ("20", 2000), ("20.00", 2000), ("19.99", 1999), ("499.99", 49999),
      ("499,99", 49999), ("₺499,99", 49999), ("1,299.50", 129950), ("1.299,50", 129950),
      ("４９９．９９", 49999),
    ] {
      #expect(MoneyInput.parse(input, code: "TRY", locale: locale) == Decimal(cents) / 100)
    }
    for bad in [
      "20.", "", " ", "-1", "20abc", "$20", "1,2,3", "12.34.56", "1e4", "0.001", "1,12.00",
    ] {
      #expect(MoneyInput.parse(bad, code: "TRY", locale: locale) == nil)
    }
    #expect(
      MoneyInput.parse("1" + locale.groupingSeparator! + "299", code: "USD", locale: locale) == 1299
    )
  }

  @MainActor @Test func restart() async throws {
    let files = JSONFileStore(directory: makeTempDirectory())
    let writer = DocumentWriter()
    func reopen() -> SubscriptionStore {
      let store = SubscriptionStore(files: files, writer: writer, post: { _ in })
      store.load(seed: nil)
      return store
    }
    let store = reopen()
    for code in MoneyInput.codes {
      var s = Subscription(name: code, price: 0, currency: code, startDate: .now, nextRenewal: .now)
      s.price = Decimal(49999) / 100
      try store.upsert(s)
    }
    await writer.flush()
    let next = reopen()
    #expect(next.totals().count == 10)
    var item = try #require(next.subscriptions.first)
    #expect(item.priceHistory.first?.amount == Decimal(49999) / 100)
    item.price = 21
    try next.upsert(item)
    await writer.flush()
    #expect(reopen().subscriptions.first?.price == 21)
    next.delete(item.id)
    await writer.flush()
    #expect(reopen().subscriptions.count == 9)
  }

  @Test func calendarAnchors() {
    let cal = Calendar(identifier: .gregorian)
    func d(_ y: Int, _ m: Int, _ n: Int) -> Date {
      cal.date(from: DateComponents(year: y, month: m, day: n))!
    }
    var s = Subscription(
      name: "A", price: 1, startDate: d(2023, 12, 31), nextRenewal: d(2024, 1, 31))
    #expect(SubscriptionMath.nextRenewal(s, now: d(2024, 3, 1), calendar: cal) == d(2024, 3, 31))
    s.startDate = d(2024, 1, 31)
    s.nextRenewal = d(2024, 2, 29)
    #expect(SubscriptionMath.nextRenewal(s, now: d(2024, 3, 1), calendar: cal) == d(2024, 3, 31))
    s.cycle = .yearly
    #expect(SubscriptionMath.nextRenewal(s, now: d(2028, 1, 1), calendar: cal) == d(2028, 2, 29))
    s.cycle = .customDays(4)
    #expect(SubscriptionMath.nextRenewal(s, now: d(2024, 3, 1), calendar: cal) == d(2024, 3, 4))
  }
}

extension MoneyTests {
  @Test func correctionAppliesToChargeDay() {
    let day = Calendar.current.startOfDay(for: .now)
    var s = Subscription(name: "Q", price: 1299.5, startDate: day, nextRenewal: day + 86400)
    s.price = Decimal(1999) / 100
    s.priceHistory.append(PricePoint(date: day + 60, amount: s.price))
    #expect(SubscriptionMath.monthlySpend([s], months: 1, now: day).first?.amount == s.price)
  }
}
