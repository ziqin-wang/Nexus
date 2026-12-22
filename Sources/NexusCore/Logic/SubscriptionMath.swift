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

    /// The dates that follow `nextRenewal`. Counting from the start date, where it fits, keeps the
    /// 31st through shorter months.
    private struct Schedule {
        var base: Date
        var offset: Int
        var cycle: BillingCycle
        var calendar: Calendar

        init(_ s: Subscription, _ calendar: Calendar) {
            (base, offset, cycle, self.calendar) = (s.nextRenewal, 0, s.cycle, calendar)
            var n = max(1, skippable(s.cycle, from: s.startDate, to: s.nextRenewal, calendar: calendar))
            while n < 20_000 {
                let d = s.cycle.advance(s.startDate, by: n, calendar: calendar)
                if calendar.isDate(d, inSameDayAs: s.nextRenewal) { (base, offset) = (s.startDate, n) }
                if d >= s.nextRenewal { break }
                n += 1
            }
        }

        /// 0 is `nextRenewal` itself.
        func date(_ i: Int) -> Date { cycle.advance(base, by: offset + i, calendar: calendar) }
    }

    /// The next renewal on or after `now`. Auto-renewing subscriptions roll forward;
    /// others keep their stored date (which may be in the past = expired).
    public static func nextRenewal(_ s: Subscription, now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        guard s.autoRenew, s.nextRenewal < today else { return s.nextRenewal }
        let schedule = Schedule(s, calendar)
        var i = max(1, skippable(s.cycle, from: s.nextRenewal, to: today, calendar: calendar))
        while i < 50_000, schedule.date(i) < today { i += 1 }
        return schedule.date(i)
    }

    /// The date after `nextRenewal`.
    static func following(_ s: Subscription, calendar: Calendar = .current) -> Date { Schedule(s, calendar).date(1) }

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
        /// Already charged. A charge of today counts as paid once the next one lies on a later day,
        /// and as still due while it is itself the next one.
        public var isPaid: Bool
        public var isDue: Bool { !isPaid && !isExpiry }
        public var id: String { "\(subscription.id)-\(Int(date.timeIntervalSince1970))-\(isPaid)" }
    }

    /// Every charge of `s` in [from, to). Up to `nextRenewal` they are counted from the start date, from
    /// there on they follow it, so the dates never shift as time goes by. Stopped and paused time is free.
    public static func charges(_ s: Subscription, from: Date, to: Date, now: Date, calendar: Calendar = .current) -> [Charge] {
        let today = calendar.startOfDay(for: now)
        let status = s.status(now: now, calendar: calendar)
        let first = calendar.startOfDay(for: s.trialEnds ?? s.startDate)
        var days: [Date: Bool] = [:]
        if s.autoRenew {
            let next = calendar.startOfDay(for: nextRenewal(s, now: now, calendar: calendar))
            let anchor = calendar.startOfDay(for: s.nextRenewal), schedule = Schedule(s, calendar)
            let previous = s.cycle.advance(anchor, by: -1, calendar: calendar)
            let half = previous.addingTimeInterval(anchor.timeIntervalSince(previous) / 2)
            let limit = min(anchor, s.countsUntil ?? .distantFuture)
            var n = skippable(s.cycle, from: first, to: from, calendar: calendar)
            while n < 20_000 {
                let d = calendar.startOfDay(for: s.cycle.advance(first, by: n, calendar: calendar))
                guard d < to, d < limit, d <= today else { break }
                // Close to the next renewal means the billing day was moved, not that both were charged.
                if n == 0 || d <= half { days[d] = true }
                n += 1
            }
            var i = 0
            while i < 50_000 {
                let d = calendar.startOfDay(for: schedule.date(i))
                guard d < to else { break }
                if d >= first { days[d] = d < next }
                i += 1
            }
        } else if first < s.countsUntil ?? .distantFuture {
            days[first] = first <= today
        }
        // Nothing is charged after it stopped, nor what was still due at that moment.
        if let stop = s.cancelledAt ?? s.pausedAt ?? (s.isActive ? nil : s.endDate ?? .distantPast) {
            let open = s.autoRenew ? calendar.startOfDay(for: nextRenewal(s, now: stop, calendar: calendar)) : .distantFuture
            days = days.filter { $0.key <= stop && $0.key < open }
        }
        for p in s.payments ?? [] { days[calendar.startOfDay(for: p.date)] = nil }
        let history = s.priceHistory.sorted { $0.date < $1.date }
        var out = days.filter { d, _ in
            d >= from && d < to && !(s.gaps ?? []).contains { $0.start <= d && d < $0.end }
        }.map { d, paid -> Charge in
            let point = history.last { calendar.startOfDay(for: $0.date) <= d }
            return Charge(subscription: s, date: d, amount: s.mine(point?.amount ?? s.price(on: d)), currency: point?.currency ?? s.currency, isExpiry: false, isPaid: paid)
        }
        for p in s.payments ?? [] {
            let d = calendar.startOfDay(for: p.date)
            if d >= from, d < to { out.append(Charge(subscription: s, date: d, amount: s.mine(p.amount), currency: p.currency, isExpiry: false, isPaid: true)) }
        }
        let expiry = calendar.startOfDay(for: s.nextRenewal)
        if !s.autoRenew, status.isCurrent, expiry >= from, expiry < to, expiry > first {
            out.append(Charge(subscription: s, date: expiry, amount: s.myPrice, currency: s.currency, isExpiry: true, isPaid: false))
        }
        return out.sorted { $0.date < $1.date }
    }

    /// What has been paid so far, at the full price rather than my part.
    public static func paidSoFar(_ s: Subscription, now: Date, calendar: Calendar = .current) -> [PaymentRecord] {
        var whole = s
        whole.share = nil
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        return charges(whole, from: .distantPast, to: tomorrow, now: now, calendar: calendar).filter(\.isPaid)
            .map { PaymentRecord(date: $0.date, amount: $0.amount, currency: $0.currency) }
    }

    /// `s` takes the place of `old` with another cycle, next date or way of renewing. That changes what
    /// comes, never what was paid: where the new settings would tell another past, it is written down.
    static func keepPast(of old: Subscription, in s: inout Subscription, now: Date, calendar: Calendar = .current) {
        let paid = paidSoFar(old, now: now, calendar: calendar)
        // A stopped plan keeps the date it had when it stopped: resuming looks at that one.
        s.nextRenewal = nextRenewal(s, now: min(now, s.cancelledAt ?? s.pausedAt ?? now), calendar: calendar)
        s.countsUntil = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        guard paidSoFar(s, now: now, calendar: calendar) != paid else { return }
        s.payments = paid
        s.countsUntil = calendar.startOfDay(for: s.trialEnds ?? s.startDate)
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
            for c in charges(subs, from: start, to: end, now: now, calendar: calendar) where c.isPaid {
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
    /// Expired and neither renewed nor cancelled; not part of the monthly figure.
    public var overdueCount = 0
    /// Added per month once the running trials are charged.
    public var afterTrials: Decimal = 0
    /// Charges not made yet, up to the end of the month.
    public var remainingThisMonth: Decimal = 0
    /// Charges of the coming twelve months that are still to be made, not an average.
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
        table = rates.rebased(to: currency)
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
            case .overdue: overdueCount += 1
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
        let charges = SubscriptionMath.charges(subs, from: from, to: max(to, yearAhead.addingTimeInterval(1)), now: now, calendar: calendar)
        // Twelve months hold a yearly charge once: what is due today does not count again a year from now.
        let today = calendar.startOfDay(for: now), dueToday = Set(charges.filter { $0.isDue && $0.date == today }.map(\.subscription.id))
        var buckets: [Date: Month] = [:]
        for c in charges where !c.isExpiry {
            guard let amount = convert(c.amount, c.currency), let month = calendar.dateInterval(of: .month, for: c.date)?.start else { continue }
            if month < to {
                buckets[month, default: Month(month: month, paid: 0, expected: 0)].paid += c.isPaid ? amount : 0
                buckets[month]!.expected += c.isPaid ? 0 : amount
            }
            if c.isDue, c.date < thisMonth.end { remainingThisMonth += amount }
            if c.isDue, c.date < yearAhead || (c.date == yearAhead && !dueToday.contains(c.subscription.id)) { nextYear += amount }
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
