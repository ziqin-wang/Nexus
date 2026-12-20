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

    public init(id: UUID = UUID(), name: String, symbol: String = "app.badge", tint: NodeTint = .blue, plan: String = "", price: Decimal, currency: String = "USD", cycle: BillingCycle = .monthly, category: String = "Software", startDate: Date, endDate: Date? = nil, nextRenewal: Date, autoRenew: Bool = true, paymentNote: String = "", reminderDays: [Int] = [3], priceHistory: [PricePoint] = [], isActive: Bool = true, notes: String = "") {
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
    }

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
}
