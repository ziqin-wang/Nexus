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
    /// My part, averaged per month.
    public static func monthlyCost(_ s: Subscription) -> Decimal {
        (s.myPrice * s.cycle.monthlyFactor).rounded(scale: 2)
    }

    public static func yearlyCost(_ s: Subscription) -> Decimal {
        (s.myPrice * s.cycle.monthlyFactor * 12).rounded(scale: 2)
    }

    /// Running, so its next date matters. Trials are live although nothing was charged yet.
    public static func isLive(_ s: Subscription, now: Date) -> Bool {
        let status = s.status(now: now)
        return status == .active || status == .trial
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

    /// What running subscriptions cost me. Trials do not count until they are charged.
    public static func totalsByCurrency(_ subs: [Subscription], now: Date) -> [CurrencyTotals] {
        var map: [String: CurrencyTotals] = [:]
        for s in subs where s.status(now: now) == .active {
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

    // MARK: Charges

    /// One dated line of the billing calendar.
    public struct Charge: Sendable, Equatable, Identifiable {
        public var subscription: Subscription
        public var date: Date
        /// My part of the price in effect on that day.
        public var amount: Decimal
        public var currency: String
        /// A plan that has to be renewed by hand runs out on this day; nothing is charged by itself.
        public var isExpiry: Bool
        public var id: String { "\(subscription.id)-\(Int(date.timeIntervalSince1970))" }
    }

    /// Every charge of `s` in [from, to). Past ones count from the start date, coming ones from the
    /// next renewal, so moving the next date never rewrites the past. Cancelled and paused time is free.
    public static func charges(_ s: Subscription, from: Date, to: Date, now: Date, calendar: Calendar = .current) -> [Charge] {
        let today = calendar.startOfDay(for: now)
        let status = s.status(now: now, calendar: calendar)
        let first = calendar.startOfDay(for: s.trialEnds ?? s.startDate)
        /// Nothing is charged after this moment.
        let stop: Date? = s.cancelledAt ?? s.pausedAt ?? (s.isActive ? nil : s.endDate ?? .distantPast)
        var paid = Set<Date>()
        if s.autoRenew {
            let next = calendar.startOfDay(for: nextRenewal(s, now: now, calendar: calendar))
            let previous = s.cycle.advance(next, by: -1, calendar: calendar)
            let half = previous.addingTimeInterval(next.timeIntervalSince(previous) / 2)
            var n = skippable(s.cycle, from: first, to: from, calendar: calendar)
            while n < 20_000 {
                let d = calendar.startOfDay(for: s.cycle.advance(first, by: n, calendar: calendar))
                guard d < to, d <= today else { break }
                // Close to the next renewal means the billing day was moved, not that both were charged.
                if n == 0 || d <= half || d == next || status != .active { paid.insert(d) }
                n += 1
            }
            if status == .active || status == .trial {
                var i = 0
                var d = calendar.startOfDay(for: s.nextRenewal)
                while d < to, i < 50_000 {
                    if d >= today, d >= first { paid.insert(d) }
                    i += 1
                    d = calendar.startOfDay(for: occurrence(s, index: i, calendar: calendar))
                }
            }
        } else {
            paid.insert(first)
        }
        paid.subtract((s.payments ?? []).map { calendar.startOfDay(for: $0.date) })
        var out = paid.filter { d in
            d >= from && d < to && (stop.map { d <= $0 } ?? true) && !(s.gaps ?? []).contains { $0.start <= d && d < $0.end }
        }.map { d -> Charge in
            let point = s.priceHistory.sorted { $0.date < $1.date }.last { calendar.startOfDay(for: $0.date) <= d }
            return Charge(subscription: s, date: d, amount: s.mine(point?.amount ?? s.price(on: d)), currency: point?.currency ?? s.currency, isExpiry: false)
        }
        for p in s.payments ?? [] where p.date >= from && p.date < to {
            out.append(Charge(subscription: s, date: calendar.startOfDay(for: p.date), amount: s.mine(p.amount), currency: p.currency, isExpiry: false))
        }
        let expiry = calendar.startOfDay(for: s.nextRenewal)
        if !s.autoRenew, status.isCurrent, expiry >= from, expiry < to, expiry > first {
            out.append(Charge(subscription: s, date: expiry, amount: s.myPrice, currency: s.currency, isExpiry: true))
        }
        return out.sorted { $0.date < $1.date }
    }

    public static func charges(_ subs: [Subscription], from: Date, to: Date, now: Date, calendar: Calendar = .current) -> [Charge] {
        subs.flatMap { charges($0, from: from, to: to, now: now, calendar: calendar) }.sorted { ($0.date, $0.subscription.name) < ($1.date, $1.subscription.name) }
    }

    /// How many whole cycles can be skipped before `to` without missing a date.
    private static func skippable(_ cycle: BillingCycle, from: Date, to: Date, calendar: Calendar) -> Int {
        guard to > from else { return 0 }
        let days = to.timeIntervalSince(from) / 86_400
        let length: Double = switch cycle {
        case .weekly: 7
        case .monthly: 31
        case .quarterly: 93
        case .semiannual: 186
        case .yearly: 366
        case .customDays(let d): Double(max(1, d))
        }
        return max(0, Int(days / length) - 1)
    }

    /// What was charged per calendar month and currency over the last `months` months, up to now.
    public static func monthlySpend(_ subs: [Subscription], months: Int, now: Date, calendar: Calendar = .current) -> [MonthlySpend] {
        guard let thisMonth = calendar.dateInterval(of: .month, for: now)?.start else { return [] }
        var out: [MonthlySpend] = []
        for offset in stride(from: months - 1, through: 0, by: -1) {
            guard let start = calendar.date(byAdding: .month, value: -offset, to: thisMonth),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else { continue }
            var byCurrency: [String: Decimal] = [:]
            for c in charges(subs, from: start, to: end, now: now, calendar: calendar) where !c.isExpiry && c.date <= now {
                byCurrency[c.currency, default: 0] += c.amount
            }
            if byCurrency.isEmpty { out.append(MonthlySpend(month: start, currency: "—", amount: 0)) }
            for (cur, amt) in byCurrency { out.append(MonthlySpend(month: start, currency: cur, amount: amt)) }
        }
        return out
    }

    /// Subscriptions with a charge or an expiry inside a calendar month, keyed by start of day.
    public static func renewals(inMonthOf month: Date, subs: [Subscription], now: Date = Date(), calendar: Calendar = .current) -> [Date: [Subscription]] {
        guard let range = calendar.dateInterval(of: .month, for: month) else { return [:] }
        return Dictionary(grouping: charges(subs, from: range.start, to: range.end, now: now, calendar: calendar), by: \.date).mapValues { $0.map(\.subscription) }
    }

    /// A day that renews every `cycle` and last did so on or before `now`, for a plan first paid on `start`.
    public static func upcomingDate(from start: Date, cycle: BillingCycle, now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        var n = max(1, skippable(cycle, from: start, to: today, calendar: calendar))
        while n < 20_000, cycle.advance(start, by: n, calendar: calendar) < today { n += 1 }
        return cycle.advance(start, by: n, calendar: calendar)
    }
}

/// Everything the overview shows, in one currency. Amounts without a user-entered exchange rate
/// are left out and named in `missingRates`, never guessed.
public struct SubscriptionSummary: Sendable, Equatable {
    public struct Month: Sendable, Equatable, Identifiable {
        public var month: Date
        public var paid: Decimal
        /// Charges still to come.
        public var expected: Decimal
        public var total: Decimal { paid + expected }
        public var id: Date { month }
    }

    public struct Slice: Sendable, Equatable, Identifiable {
        public var name: String
        public var monthly: Decimal
        public var fraction: Double
        public var id: String { name }
    }

    public var currency: String
    public var missingRates: [String] = []
    public var monthly: Decimal = 0
    public var yearly: Decimal = 0
    public var activeCount = 0
    public var trialCount = 0
    /// Added per month once the running trials are charged.
    public var afterTrials: Decimal = 0
    /// Charges from today to the end of the month.
    public var remainingThisMonth: Decimal = 0
    /// Real charges of the coming twelve months, not an average.
    public var nextYear: Decimal = 0
    /// Eleven months back, this one, and eleven ahead.
    public var months: [Month] = []
    public var categories: [Slice] = []
    private let table: ExchangeRates

    /// An amount in the summary's own currency; nil without a rate.
    public func converted(_ amount: Decimal, _ code: String) -> Decimal? { table.rate(for: code).map { amount * $0 } }

    public init(_ subs: [Subscription], rates: ExchangeRates, now: Date, calendar: Calendar = .current) {
        let current = subs.filter { $0.status(now: now, calendar: calendar).isCurrent }
        let used = Set((current.isEmpty ? subs : current).map(\.currency))
        // One currency needs no conversion at all.
        currency = used.count == 1 ? used.first! : rates.baseCurrency
        table = currency == rates.baseCurrency ? rates : ExchangeRates(baseCurrency: currency)
        var missing = Set<String>()
        let table = self.table
        func convert(_ amount: Decimal, _ code: String) -> Decimal? {
            guard let r = table.rate(for: code) else { missing.insert(code); return nil }
            return amount * r
        }

        var byCategory: [String: Decimal] = [:]
        for s in current {
            let cost = convert(s.myPrice * s.cycle.monthlyFactor, s.currency) ?? 0
            switch s.status(now: now, calendar: calendar) {
            case .active:
                activeCount += 1
                monthly += cost
                byCategory[s.category, default: 0] += cost
            case .trial:
                trialCount += 1
                afterTrials += cost
            default: break
            }
        }
        yearly = (monthly * 12).rounded()
        categories = byCategory.filter { $0.value > 0 }.map { Slice(name: $0.key, monthly: $0.value.rounded(), fraction: monthly == 0 ? 0 : ($0.value / monthly).doubleValue) }
            .sorted { ($1.monthly, $0.name) < ($0.monthly, $1.name) }
        monthly = monthly.rounded()
        afterTrials = afterTrials.rounded()

        guard let thisMonth = calendar.dateInterval(of: .month, for: now), let from = calendar.date(byAdding: .month, value: -11, to: thisMonth.start),
              let to = calendar.date(byAdding: .month, value: 12, to: thisMonth.start), let yearAhead = calendar.date(byAdding: .year, value: 1, to: calendar.startOfDay(for: now)) else { return }
        let today = calendar.startOfDay(for: now)
        var buckets: [Date: Month] = [:]
        for c in SubscriptionMath.charges(subs, from: from, to: max(to, yearAhead), now: now, calendar: calendar) where !c.isExpiry {
            guard let amount = convert(c.amount, c.currency), let month = calendar.dateInterval(of: .month, for: c.date)?.start else { continue }
            let past = c.date < today
            if month < to {
                buckets[month, default: Month(month: month, paid: 0, expected: 0)].paid += past ? amount : 0
                buckets[month]!.expected += past ? 0 : amount
            }
            if !past, c.date < thisMonth.end { remainingThisMonth += amount }
            if !past, c.date < yearAhead { nextYear += amount }
        }
        remainingThisMonth = remainingThisMonth.rounded()
        nextYear = nextYear.rounded()
        months = (0..<23).compactMap { i in
            calendar.date(byAdding: .month, value: i, to: from).map { buckets[$0] ?? Month(month: $0, paid: 0, expected: 0) }
        }
        missingRates = missing.sorted()
    }
}

/// Something about a subscription that calls for a decision, most urgent first.
public struct SubscriptionInsight: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case overdue(days: Int)
        case trialEnding(days: Int)
        /// Has to be renewed by hand.
        case expiring(days: Int)
        /// A large, rare charge is coming.
        case bigRenewal(days: Int)
        case priceIncrease(from: Decimal, to: Decimal, date: Date)
        case accessEnding(days: Int)
    }

    public var subscription: Subscription
    public var kind: Kind
    public var id: String { "\(subscription.id)-\(rank)" }

    /// Lower comes first.
    private var rank: Int {
        switch kind {
        case .overdue: 0
        case .trialEnding: 1
        case .expiring: 2
        case .bigRenewal: 3
        case .accessEnding: 4
        case .priceIncrease: 5
        }
    }

    public static func all(_ subs: [Subscription], now: Date, calendar: Calendar = .current) -> [SubscriptionInsight] {
        let today = calendar.startOfDay(for: now)
        func days(_ d: Date) -> Int { calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: d)).day ?? 0 }
        var out: [SubscriptionInsight] = []
        for s in subs {
            let next = days(SubscriptionMath.nextRenewal(s, now: now, calendar: calendar))
            switch s.status(now: now, calendar: calendar) {
            case .overdue: out.append(SubscriptionInsight(subscription: s, kind: .overdue(days: -days(s.nextRenewal))))
            case .trial: if next <= 14 { out.append(SubscriptionInsight(subscription: s, kind: .trialEnding(days: next))) }
            case .cancelled: if let end = s.endDate, days(end) <= 14 { out.append(SubscriptionInsight(subscription: s, kind: .accessEnding(days: days(end)))) }
            case .active:
                if !s.autoRenew {
                    if (0...30).contains(next) { out.append(SubscriptionInsight(subscription: s, kind: .expiring(days: next))) }
                } else if s.cycle.isLong, next <= 30 {
                    out.append(SubscriptionInsight(subscription: s, kind: .bigRenewal(days: next)))
                }
                let history = s.priceHistory.sorted { $0.date < $1.date }
                if let last = history.last, let before = history.dropLast().last, last.amount > before.amount, (before.currency ?? s.currency) == s.currency,
                   days(last.date) >= -60 {
                    out.append(SubscriptionInsight(subscription: s, kind: .priceIncrease(from: before.amount, to: last.amount, date: last.date)))
                }
            case .paused, .ended: break
            }
        }
        return out.sorted { ($0.rank, $0.subscription.nextRenewal) < ($1.rank, $1.subscription.nextRenewal) }
    }
}
