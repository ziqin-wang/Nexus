import Foundation
import Observation

@MainActor
@Observable
public final class SubscriptionStore {
    public private(set) var subscriptions: [Subscription] = []
    /// Where the saved file was kept when it could not be read.
    public private(set) var unreadableCopy: URL?
    @ObservationIgnored private let doc: ListDocument<Subscription>
    @ObservationIgnored private let clock: NexusClock
    @ObservationIgnored private let post: @MainActor (EventDraft) -> Void

    public init(files: JSONFileStore, writer: DocumentWriter, clock: NexusClock = SystemClock(), post: @escaping @MainActor (EventDraft) -> Void) {
        doc = ListDocument(name: "subscriptions.json", files: files, writer: writer)
        self.clock = clock
        self.post = post
    }

    public func load(seed: [Subscription]?) {
        (subscriptions, unreadableCopy) = doc.read(seed: seed)
        applyDuePrices()
    }

    // MARK: Editing

    /// What a different price means: the service changed it, or it was typed wrong.
    public enum PriceEdit: Sendable, Equatable {
        case change(from: Date? = nil)
        case correction
    }

    public func upsert(_ s: Subscription, price edit: PriceEdit = .change()) throws {
        var valid = try s.validated()
        if let i = subscriptions.firstIndex(where: { $0.id == valid.id }) {
            let old = subscriptions[i]
            guard old != valid else { return }
            if old.currency != valid.currency || old.price != valid.price {
                switch edit {
                case .correction:
                    var history = old.priceHistory.sorted { $0.date < $1.date }
                    // The price in effect now is the last one that has already started.
                    let k = history.lastIndex { $0.date <= clock.now } ?? 0
                    if history.isEmpty { history = [PricePoint(date: valid.startDate, amount: valid.price)] }
                    else { history[k].amount = valid.price; history[k].currency = nil }
                    if old.currency != valid.currency { for j in history.indices where j != k { history[j].currency = history[j].currency ?? old.currency } }
                    valid.priceHistory = history
                case .change(let from):
                    let date = from ?? clock.now
                    let base = old.priceHistory.map { point in
                        var copy = point
                        if old.currency != valid.currency { copy.currency = point.currency ?? old.currency }
                        return copy
                    }
                    valid.priceHistory = base + [PricePoint(date: date, amount: valid.price)]
                    // A price that starts later is recorded now and takes effect on its day.
                    if date > clock.now, old.currency == valid.currency { valid.price = old.price }
                }
            }
            subscriptions[i] = valid
        } else {
            if valid.priceHistory.count <= 1 { valid.priceHistory = [PricePoint(date: valid.startDate, amount: valid.price)] }
            subscriptions.append(valid)
        }
        doc.save(subscriptions)
    }

    /// Puts an earlier version back: undo for every action below.
    public func restore(_ s: Subscription) {
        if let i = subscriptions.firstIndex(where: { $0.id == s.id }) { subscriptions[i] = s } else { subscriptions.append(s) }
        doc.save(subscriptions)
    }

    @discardableResult
    public func delete(_ id: UUID) -> Subscription? {
        guard let i = subscriptions.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = subscriptions.remove(at: i)
        doc.save(subscriptions)
        return removed
    }

    public func replaceAll(_ list: [Subscription]) {
        subscriptions = list
        doc.save(subscriptions)
    }

    /// Removes subscriptions whose signature is in `signatures` (used to drop old demo data).
    public func removeMatching(_ signatures: Set<String>, signature: (Subscription) -> String) {
        let before = subscriptions.count
        subscriptions.removeAll { signatures.contains(signature($0)) }
        if subscriptions.count != before { doc.save(subscriptions) }
    }

    // MARK: Lifecycle
    // These record a decision. NEXUS never contacts the service: cancelling happens on its own page.

    @discardableResult
    private func change(_ id: UUID, _ edit: (inout Subscription) -> Void) -> Subscription? {
        guard let i = subscriptions.firstIndex(where: { $0.id == id }) else { return nil }
        let before = subscriptions[i]
        edit(&subscriptions[i])
        if subscriptions[i] != before { doc.save(subscriptions) }
        return before
    }

    /// No further charges. It stays usable until `end`, by default the end of the paid period.
    @discardableResult
    public func cancel(_ id: UUID, until end: Date? = nil) -> Subscription? {
        change(id) { s in
            s.endDate = end ?? SubscriptionMath.nextRenewal(s, now: clock.now)
            s.cancelledAt = clock.now
        }
    }

    @discardableResult
    public func pause(_ id: UUID) -> Subscription? {
        change(id) { s in
            s.isActive = false
            s.pausedAt = clock.now
        }
    }

    /// Runs again after a pause or a cancellation. When the paid period is over, a new one starts and is paid today.
    @discardableResult
    public func resume(_ id: UUID) -> Subscription? {
        change(id) { s in
            let now = clock.now, today = Calendar.current.startOfDay(for: now)
            if let since = s.cancelledAt ?? s.pausedAt, since < now {
                s.gaps = (s.gaps ?? []) + [DateInterval(start: since, end: max(since, today))]
            }
            if s.cancelledAt != nil { s.endDate = nil }
            s.cancelledAt = nil
            s.pausedAt = nil
            s.isActive = true
            if s.nextRenewal < today {
                s.payments = (s.payments ?? []) + [PaymentRecord(date: now, amount: s.price, currency: s.currency)]
                s.nextRenewal = s.cycle.advance(today)
            }
        }
    }

    /// A plan without automatic renewal was paid for another cycle.
    @discardableResult
    public func renew(_ id: UUID) -> Subscription? {
        change(id) { s in
            let now = clock.now, today = Calendar.current.startOfDay(for: now)
            s.payments = (s.payments ?? []) + [PaymentRecord(date: now, amount: s.price, currency: s.currency)]
            let next = s.cycle.advance(s.nextRenewal)
            // Lapsed for longer than a cycle: the new period starts today.
            s.nextRenewal = next > today ? next : s.cycle.advance(today)
            if let end = s.endDate, end < s.nextRenewal { s.endDate = nil }
        }
    }

    /// Prices recorded for a later day take effect once it arrives.
    private func applyDuePrices() {
        let now = clock.now
        var changed = false
        for i in subscriptions.indices {
            let s = subscriptions[i]
            guard let point = s.priceHistory.sorted(by: { $0.date < $1.date }).last(where: { $0.date <= now }),
                  point.amount != s.price, (point.currency ?? s.currency) == s.currency,
                  s.priceHistory.count > 1 else { continue }
            subscriptions[i].price = point.amount
            changed = true
        }
        if changed { doc.save(subscriptions) }
    }

    // MARK: Reading

    public var categories: [String] { Array(Set(subscriptions.map(\.category))).sorted() }
    public func subscription(_ id: UUID?) -> Subscription? { subscriptions.first { $0.id == id } }

    public func upcoming(days: Int) -> [SubscriptionMath.Upcoming] {
        SubscriptionMath.upcoming(subscriptions, within: days, now: clock.now)
    }

    public func totals() -> [CurrencyTotals] { SubscriptionMath.totalsByCurrency(subscriptions, now: clock.now) }
    public func summary(rates: ExchangeRates) -> SubscriptionSummary { SubscriptionSummary(subscriptions, rates: rates, now: clock.now) }
    public func insights() -> [SubscriptionInsight] { SubscriptionInsight.all(subscriptions, now: clock.now) }

    /// Posts renewal reminders whose lead time has been reached. Deduplicated per renewal date.
    public func checkReminders() {
        applyDuePrices()
        let now = clock.now
        for u in SubscriptionMath.upcoming(subscriptions, within: 60, now: now) {
            let s = u.subscription
            guard let lead = s.reminderDays.sorted().first(where: { u.daysAway <= $0 }) else { continue }
            var args: [LocalizedText.Arg] = [.raw(NXFormat.currency(s.price, code: s.currency)), .nested(LocalizedText(s.cycle.englishTitle))]
            args.append(.raw(s.paymentNote.isEmpty ? "" : " · \(s.paymentNote)"))
            post(EventDraft(category: .subscriptionDue, severity: u.daysAway <= 1 ? .warning : .info,
                            title: Self.reminder(s, trial: s.status(now: now) == .trial, days: u.daysAway),
                            message: LocalizedText("%@ · %@%@", args),
                            sourceID: s.id.uuidString,
                            dedupKey: "sub.\(s.id).\(Int(u.date.timeIntervalSince1970)).\(lead)", cooldownMinutes: 60 * 24 * 90))
        }
    }

    /// "Netflix renews tomorrow": the one sentence used wherever a coming date is announced.
    public static func reminder(_ s: Subscription, trial: Bool, days: Int) -> LocalizedText {
        switch (trial, s.autoRenew, days) {
        case (true, _, 0): LocalizedText("%@ trial ends today", raw: s.name)
        case (true, _, 1): LocalizedText("%@ trial ends tomorrow", raw: s.name)
        case (true, _, _): LocalizedText("%@ trial ends in %@ days", raw: s.name, "\(days)")
        case (_, true, 0): LocalizedText("%@ renews today", raw: s.name)
        case (_, true, 1): LocalizedText("%@ renews tomorrow", raw: s.name)
        case (_, true, _): LocalizedText("%@ renews in %@ days", raw: s.name, "\(days)")
        case (_, false, 0): LocalizedText("%@ expires today", raw: s.name)
        case (_, false, 1): LocalizedText("%@ expires tomorrow", raw: s.name)
        case (_, false, _): LocalizedText("%@ expires in %@ days", raw: s.name, "\(days)")
        }
    }
}
