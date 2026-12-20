import Foundation
import Observation

public struct EventDraft: Sendable {
    public var category: EventCategory
    public var severity: EventSeverity
    public var title: LocalizedText
    public var message: LocalizedText
    public var sourceID: String?
    public var dedupKey: String
    public var cooldownMinutes: Double?

    public init(category: EventCategory, severity: EventSeverity, title: LocalizedText, message: LocalizedText, sourceID: String? = nil, dedupKey: String, cooldownMinutes: Double? = nil) {
        self.category = category
        self.severity = severity
        self.title = title
        self.message = message
        self.sourceID = sourceID
        self.dedupKey = dedupKey
        self.cooldownMinutes = cooldownMinutes
    }
}

@MainActor
@Observable
public final class EventStore {
    public private(set) var events: [NexusEvent] = []
    @ObservationIgnored private var lastEmitted: [String: Date] = [:]
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let dispatcher: NotificationDispatcher
    @ObservationIgnored private let preferences: @MainActor () -> NotificationPreferences
    @ObservationIgnored private let clock: NexusClock
    @ObservationIgnored public let simulated: Bool
    @ObservationIgnored public var maxInMemory = 2_000

    public init(history: HistoryStore, dispatcher: NotificationDispatcher, simulated: Bool, clock: NexusClock = SystemClock(), preferences: @escaping @MainActor () -> NotificationPreferences) {
        self.history = history
        self.dispatcher = dispatcher
        self.simulated = simulated
        self.clock = clock
        self.preferences = preferences
    }

    public func load() async {
        events = await history.loadEvents(limit: maxInMemory)
        for e in events where lastEmitted[e.dedupKey] == nil { lastEmitted[e.dedupKey] = e.date }
    }

    public var unreadCount: Int { events.reduce(0) { $0 + ($1.isRead ? 0 : 1) } }

    public func unread(minimum: EventSeverity) -> [NexusEvent] {
        events.filter { !$0.isRead && $0.severity >= minimum }
    }

    /// Records an event unless suppressed by category settings or cooldown. Returns the stored event.
    @discardableResult
    public func post(_ draft: EventDraft) -> NexusEvent? {
        let now = clock.now
        let event = NexusEvent(date: now, category: draft.category, severity: draft.severity, title: draft.title.english, message: draft.message.english,
                               sourceID: draft.sourceID, dedupKey: draft.dedupKey, simulated: simulated && draft.category != .localResource && draft.category != .subscriptionDue,
                               titleText: draft.title, messageText: draft.message)
        let policy = AlertPolicy(preferences: preferences())
        switch policy.evaluate(event, lastEmitted: lastEmitted[draft.dedupKey], cooldownOverride: draft.cooldownMinutes, now: now) {
        case .suppressed:
            return nil
        case .record(let deliver):
            lastEmitted[draft.dedupKey] = now
            events.insert(event, at: 0)
            if events.count > maxInMemory { events.removeLast(events.count - maxInMemory) }
            let history = self.history, dispatcher = self.dispatcher
            Task.detached(priority: .utility) {
                await history.save(event)
                if deliver { await dispatcher.deliver(event) }
            }
            return event
        }
    }

    public func markRead(_ ids: Set<UUID>, read: Bool = true) {
        var changed: [NexusEvent] = []
        for i in events.indices where ids.contains(events[i].id) && events[i].isRead != read {
            events[i].isRead = read
            changed.append(events[i])
        }
        guard !changed.isEmpty else { return }
        let history = self.history
        Task.detached(priority: .utility) { await history.save(changed) }
    }

    public func markAllRead() {
        markRead(Set(events.filter { !$0.isRead }.map(\.id)))
    }

    public func delete(_ ids: Set<UUID>) {
        events.removeAll { ids.contains($0.id) }
        let history = self.history
        Task.detached(priority: .utility) { await history.deleteEvents(ids: Array(ids)) }
    }

    public func clearAll() {
        events.removeAll()
        lastEmitted.removeAll()
        let history = self.history
        Task.detached(priority: .utility) { await history.deleteAllEvents() }
    }
}
