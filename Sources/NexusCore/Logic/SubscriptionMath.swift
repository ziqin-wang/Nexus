import Foundation

public struct CurrencyTotals: Sendable, Equatable, Identifiable {
    public var currency: String
    public var monthly: Decimal
    public var yearly: Decimal
    public var count: Int
    public var id: String { currency }
}

public struct ConvertedTotal: Sendable, Equatable {
    public var currency: String
    public var monthly: Decimal
    public var yearly: Decimal
    /// Currencies with no user-entered rate; excluded from the converted figure.
    public var missingRates: [String]
}

public struct MonthlySpend: Sendable, Equatable, Identifiable {
    public var month: Date
    public var currency: String
    public var amount: Decimal
    public var id: String { "\(month.timeIntervalSince1970)-\(currency)" }
}

public enum SubscriptionMath {
    public static func monthlyCost(_ s: Subscription) -> Decimal {
        (s.price * s.cycle.monthlyFactor).rounded(scale: 2)
    }

    public static func yearlyCost(_ s: Subscription) -> Decimal {
        (s.price * s.cycle.monthlyFactor * 12).rounded(scale: 2)
    }

    public static func isLive(_ s: Subscription, now: Date) -> Bool {
        guard s.isActive else { return false }
        let today = Calendar.current.startOfDay(for:now)
        if !s.autoRenew, (s.endDate ?? s.nextRenewal) < today { return false }
        return true
    }

    private static func occurrence(_ s:Subscription, index:Int, calendar:Calendar) -> Date {
        if s.cycle.advance(s.startDate,calendar:calendar) == s.nextRenewal {
            return s.cycle.advance(s.startDate,by:index+1,calendar:calendar)
        }
        return s.cycle.advance(s.nextRenewal,by:index,calendar:calendar)
    }

    /// The next renewal on or after `now`. Auto-renewing subscriptions roll forward;
    /// others keep their stored date (which may be in the past = expired).
    public static func nextRenewal(_ s: Subscription, now: Date, calendar: Calendar = .current) -> Date {
        guard s.autoRenew else { return s.nextRenewal }
        var date = s.nextRenewal
        var guardCount = 0
        while date < calendar.startOfDay(for: now), guardCount < 50_000 {
            date = occurrence(s,index:guardCount+1,calendar:calendar)
            guardCount += 1
        }
        return date
    }

    public static func totalsByCurrency(_ subs: [Subscription], now: Date) -> [CurrencyTotals] {
        var map: [String: CurrencyTotals] = [:]
        for s in subs where isLive(s, now: now) {
            var t = map[s.currency] ?? CurrencyTotals(currency: s.currency, monthly: 0, yearly: 0, count: 0)
            t.monthly += monthlyCost(s)
            t.yearly += yearlyCost(s)
            t.count += 1
            map[s.currency] = t
        }
        return map.values.sorted { $0.monthly.doubleValue > $1.monthly.doubleValue }
    }

    public static func converted(_ totals: [CurrencyTotals], rates: ExchangeRates) -> ConvertedTotal {
        var monthly: Decimal = 0, yearly: Decimal = 0
        var missing: [String] = []
        for t in totals {
            guard let r = rates.rate(for: t.currency) else { missing.append(t.currency); continue }
            monthly += t.monthly * r
            yearly += t.yearly * r
        }
        return ConvertedTotal(currency: rates.baseCurrency, monthly: monthly.rounded(), yearly: yearly.rounded(), missingRates: missing.sorted())
    }

    public struct Upcoming: Sendable, Equatable, Identifiable {
        public var subscription: Subscription
        public var date: Date
        public var daysAway: Int
        public var id: UUID { subscription.id }
    }

    public static func upcoming(_ subs: [Subscription], within days: Int, now: Date, calendar: Calendar = .current) -> [Upcoming] {
        let today = calendar.startOfDay(for: now)
        return subs.filter { isLive($0, now: now) }.compactMap { s in
            let date = nextRenewal(s, now: now, calendar: calendar)
            let d = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: date)).day ?? 0
            guard d >= 0, d <= days else { return nil }
            return Upcoming(subscription: s, date: date, daysAway: d)
        }.sorted { $0.date < $1.date }
    }

    /// Charge dates for `s` inside [from, to).
    public static func chargeDates(_ s: Subscription, from: Date, to: Date, calendar: Calendar = .current) -> [Date] {
        var dates: [Date] = []
        var d = s.startDate
        var n = 0
        while d < to, n < 5_000 {
            if d >= from {
                if let end = s.endDate, d > end, !s.autoRenew { break }
                dates.append(d)
            }
            if !s.autoRenew { break }
            n += 1
            d = s.cycle.advance(s.startDate, by: n, calendar: calendar)
        }
        return dates
    }

    /// Scheduled charges per calendar month (per currency) over the last `months` months.
    public static func monthlySpend(_ subs: [Subscription], months: Int, now: Date, calendar: Calendar = .current) -> [MonthlySpend] {
        guard let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) else { return [] }
        var out: [MonthlySpend] = []
        for offset in stride(from: months - 1, through: 0, by: -1) {
            guard let start = calendar.date(byAdding: .month, value: -offset, to: thisMonth),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else { continue }
            var byCurrency: [String: Decimal] = [:]
            for s in subs where s.isActive || (s.endDate ?? .distantPast) > start {
                for date in chargeDates(s, from: start, to: end, calendar: calendar) {
                    let day = calendar.startOfDay(for:date)
                    let point = s.priceHistory.sorted { $0.date < $1.date }.last { calendar.startOfDay(for:$0.date) <= day }
                    byCurrency[point?.currency ?? s.currency, default: 0] += point?.amount ?? s.price(on:date)
                }
            }
            if byCurrency.isEmpty { out.append(MonthlySpend(month: start, currency: "—", amount: 0)) }
            for (cur, amt) in byCurrency { out.append(MonthlySpend(month: start, currency: cur, amount: amt)) }
        }
        return out
    }

    /// Renewal dates inside a calendar month, keyed by start of day.
    public static func renewals(inMonthOf month: Date, subs: [Subscription], calendar: Calendar = .current) -> [Date: [Subscription]] {
        guard let start = calendar.date(from: calendar.dateComponents([.year, .month], from: month)),
              let end = calendar.date(byAdding: .month, value: 1, to: start) else { return [:] }
        var map: [Date: [Subscription]] = [:]
        for s in subs where s.isActive {
            var index = 0
            var d = s.nextRenewal
            while d >= end && index > -5000 && s.autoRenew {
                index -= 1
                d = occurrence(s,index:index,calendar:calendar)
            }
            while d < end && index < 50000 {
                if d >= start && d >= s.startDate { map[calendar.startOfDay(for: d), default: []].append(s) }
                guard s.autoRenew else { break }
                index += 1
                d = occurrence(s,index:index,calendar:calendar)
            }
        }
        return map
    }

    public static func byCategory(_ subs: [Subscription], currency: String, now: Date) -> [(category: String, monthly: Decimal)] {
        var map: [String: Decimal] = [:]
        for s in subs where isLive(s, now: now) && s.currency == currency {
            map[s.category, default: 0] += monthlyCost(s)
        }
        return map.map { ($0.key, $0.value) }.sorted { $0.monthly.doubleValue > $1.monthly.doubleValue }
    }
}
