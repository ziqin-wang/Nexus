import Foundation

public enum BillingCycle: Codable, Sendable, Hashable {
    case weekly
    case monthly
    case quarterly
    case semiannual
    case yearly
    case customDays(Int)

    public static let presets: [BillingCycle] = [.weekly, .monthly, .quarterly, .semiannual, .yearly]

    public var title: String {
        switch self {
        case .weekly: L("Weekly")
        case .monthly: L("Monthly")
        case .quarterly: L("Quarterly")
        case .semiannual: L("Every 6 months")
        case .yearly: L("Yearly")
        case .customDays(let d): L("Every %@ days", d)
        }
    }

    /// English source title (translation key), for language-independent storage.
    public var englishTitle: String {
        switch self {
        case .weekly: "Weekly"
        case .monthly: "Monthly"
        case .quarterly: "Quarterly"
        case .semiannual: "Every 6 months"
        case .yearly: "Yearly"
        case .customDays(let d): "Every \(d) days"
        }
    }

    /// Multiplier that converts one charge to an average monthly amount.
    public var monthlyFactor: Decimal {
        switch self {
        case .weekly: Decimal(52) / Decimal(12)
        case .monthly: 1
        case .quarterly: Decimal(1) / Decimal(3)
        case .semiannual: Decimal(1) / Decimal(6)
        case .yearly: Decimal(1) / Decimal(12)
        case .customDays(let d): Decimal(365) / Decimal(12) / Decimal(max(1, d))
        }
    }

    /// Charged rarely enough to be forgotten.
    public var isLong: Bool {
        switch self {
        case .weekly, .monthly, .quarterly: false
        case .semiannual, .yearly: true
        case .customDays(let d): d >= 150
        }
    }

    public func advance(_ date: Date, by n: Int = 1, calendar: Calendar = .current) -> Date {
        let next: Date?
        switch self {
        case .weekly: next = calendar.date(byAdding: .day, value: 7 * n, to: date)
        case .monthly: next = calendar.date(byAdding: .month, value: 1 * n, to: date)
        case .quarterly: next = calendar.date(byAdding: .month, value: 3 * n, to: date)
        case .semiannual: next = calendar.date(byAdding: .month, value: 6 * n, to: date)
        case .yearly: next = calendar.date(byAdding: .year, value: 1 * n, to: date)
        case .customDays(let d): next = calendar.date(byAdding: .day, value: min(3650, max(1, d)) * n, to: date)
        }
        return next ?? date.addingTimeInterval(86_400 * 30)
    }
}

public struct PricePoint: Codable, Sendable, Hashable, Identifiable {
    public var date: Date
    public var amount: Decimal
    public var currency: String?
    public var id: Date { date }

    public init(date: Date, amount: Decimal) {
        self.date = date
        self.amount = amount
    }
}

/// How a shared plan is divided. Prices are always stored in full; totals count only my part.
public enum CostShare: Codable, Sendable, Hashable {
    /// Split evenly between this many people, me included.
    case split(Int)
    /// I pay a fixed amount per charge.
    case fixed(Decimal)

    public func mine(of amount: Decimal) -> Decimal {
        switch self {
        case .split(let people): (amount / Decimal(max(1, people))).rounded()
        case .fixed(let part): min(part, amount)
        }
    }
}

/// A renewal paid by hand, for plans that do not renew by themselves.
public struct PaymentRecord: Codable, Sendable, Hashable {
    public var date: Date
    public var amount: Decimal
    public var currency: String

    public init(date: Date, amount: Decimal, currency: String) {
        self.date = date
        self.amount = amount
        self.currency = currency
    }
}

public enum SubscriptionStatus: String, Sendable, CaseIterable, Hashable {
    /// Free until the first charge.
    case trial
    case active
    /// Not renewed automatically and past its date.
    case overdue
    case paused
    /// Will not be charged again, still usable until its end date.
    case cancelled
    case ended

    public var title: String {
        switch self {
        case .trial: L("Trial")
        case .active: L("Active")
        case .overdue: L("Overdue")
        case .paused: L("Paused")
        case .cancelled: L("Cancelled")
        case .ended: L("Ended")
        }
    }

    /// In use, or needing a decision.
    public var isCurrent: Bool { self == .trial || self == .active || self == .overdue }
}

public struct Subscription: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var symbol: String
    public var tint: NodeTint
    public var plan: String
    public var price: Decimal
    public var currency: String
    public var cycle: BillingCycle
    public var category: String
    public var startDate: Date
    public var endDate: Date?
    public var nextRenewal: Date
    public var autoRenew: Bool
    public var paymentNote: String
    /// Days before renewal to remind, e.g. [7, 1].
    public var reminderDays: [Int]
    public var priceHistory: [PricePoint]
    public var isActive: Bool
    public var notes: String
    // Added in 1.5; optional so older files keep loading.
    /// The day a free trial turns into the first charge.
    public var trialEnds: Date?
    public var pausedAt: Date?
    /// Cancelled on this day; `endDate` says how long it can still be used.
    public var cancelledAt: Date?
    /// Past pauses and lapses, during which nothing was charged.
    public var gaps: [DateInterval]?
    public var share: CostShare?
    /// Where the plan is managed.
    public var url: String?
    /// The e-mail address or user name it belongs to.
    public var account: String?
    public var payments: [PaymentRecord]?
    /// Charges are counted from the start date up to this day only; later ones follow `nextRenewal`.
    /// Set when a new period, cycle or billing day begins.
    public var countsUntil: Date?

    public init(id: UUID = UUID(), name: String, symbol: String = "app.badge", tint: NodeTint = .blue, plan: String = "", price: Decimal, currency: String = "USD", cycle: BillingCycle = .monthly, category: String = "Software", startDate: Date, endDate: Date? = nil, nextRenewal: Date, autoRenew: Bool = true, paymentNote: String = "", reminderDays: [Int] = [3], priceHistory: [PricePoint] = [], isActive: Bool = true, notes: String = "", trialEnds: Date? = nil, share: CostShare? = nil, url: String? = nil, account: String? = nil) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.tint = tint
        self.plan = plan
        self.price = price
        self.currency = currency
        self.cycle = cycle
        self.category = category
        self.startDate = startDate
        self.endDate = endDate
        self.nextRenewal = nextRenewal
        self.autoRenew = autoRenew
        self.paymentNote = paymentNote
        self.reminderDays = reminderDays
        self.priceHistory = priceHistory.isEmpty ? [PricePoint(date: startDate, amount: price)] : priceHistory
        self.isActive = isActive
        self.notes = notes
        self.trialEnds = trialEnds
        self.share = share
        self.url = url
        self.account = account
    }

    public func status(now: Date, calendar: Calendar = .current) -> SubscriptionStatus {
        let today = calendar.startOfDay(for: now)
        if cancelledAt != nil { return (endDate ?? .distantPast) >= today ? .cancelled : .ended }
        guard isActive else { return .paused }
        if !autoRenew, (endDate ?? nextRenewal) < today { return endDate == nil ? .overdue : .ended }
        if let trialEnds, calendar.startOfDay(for: trialEnds) > today { return .trial }
        return .active
    }

    /// My part of `amount`.
    public func mine(_ amount: Decimal) -> Decimal { share?.mine(of: amount) ?? amount }
    public var myPrice: Decimal { mine(price) }

    public func validated() throws -> Subscription {
        var copy = self
        copy.name = try InputValidator.displayName(name, field: "Service name")
        copy.plan = try InputValidator.optionalText(plan, field: "Plan", maxLength: 80)
        copy.currency = try InputValidator.currencyCode(currency)
        guard price >= 0, price < 1_000_000_000 else { throw ValidationError.outOfRange("Price") }
        if case .customDays(let d) = cycle, !(1...3_650).contains(d) { throw ValidationError.outOfRange("Cycle") }
        copy.category = try InputValidator.displayName(category.isEmpty ? "Other" : category, field: "Category", maxLength: 40)
        copy.paymentNote = try InputValidator.optionalText(paymentNote, field: "Payment note", maxLength: 200)
        copy.reminderDays = Array(Set(reminderDays.filter { (0...60).contains($0) })).sorted(by: >)
        copy.notes = try InputValidator.optionalText(notes, field: "Notes")
        switch share {
        case .split(let n)? where !(2...100).contains(n): copy.share = nil
        case .fixed(let part)? where part < 0 || part > price: throw ValidationError.outOfRange("My share")
        default: break
        }
        let link = (url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        copy.url = link.isEmpty ? nil : try InputValidator.httpURL(link.contains("://") ? link : "https://" + link).absoluteString
        let who = try InputValidator.optionalText(account ?? "", field: "Account", maxLength: 120)
        copy.account = who.isEmpty ? nil : who
        // The first charge is the end of the trial.
        if let trialEnds, nextRenewal < trialEnds { copy.nextRenewal = trialEnds }
        return copy
    }

    /// Price in effect on `date`, using the recorded history.
    public func price(on date: Date) -> Decimal {
        let sorted = priceHistory.sorted { $0.date < $1.date }
        return sorted.last(where: { $0.date <= date })?.amount ?? sorted.first?.amount ?? price
    }
}

/// User-maintained conversion table. NEXUS never fetches exchange rates.
public struct ExchangeRates: Codable, Sendable, Equatable {
    public var baseCurrency: String
    /// Units of `baseCurrency` per one unit of the keyed currency.
    public var rates: [String: Decimal]
    public var updatedAt: Date?

    public init(baseCurrency: String = "USD", rates: [String: Decimal] = [:], updatedAt: Date? = nil) {
        self.baseCurrency = baseCurrency
        self.rates = rates
        self.updatedAt = updatedAt
    }

    public func rate(for currency: String) -> Decimal? {
        currency == baseCurrency ? 1 : rates[currency]
    }

    /// The same rates seen from another currency. Without a rate between the two nothing carries
    /// over: a number that meant "yuan per dollar" must never be read as "euro per dollar".
    public func rebased(to currency: String) -> ExchangeRates {
        guard currency != baseCurrency else { return self }
        guard let pivot = rates[currency], pivot > 0 else { return ExchangeRates(baseCurrency: currency, updatedAt: updatedAt) }
        var out: [String: Decimal] = [baseCurrency: Self.rounded(1 / pivot)]
        for (code, rate) in rates where code != currency { out[code] = Self.rounded(rate / pivot) }
        return ExchangeRates(baseCurrency: currency, rates: out, updatedAt: updatedAt)
    }

    /// Six significant digits: more than any posted rate has, and short enough to read and edit.
    private static func rounded(_ value: Decimal) -> Decimal {
        let digits = value.isZero ? 0 : value.exponent + value.significand.description.count
        var (input, output) = (value, Decimal())
        NSDecimalRound(&output, &input, 6 - digits, .plain)
        return output
    }
}
