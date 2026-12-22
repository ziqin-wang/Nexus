import Foundation

public enum EventCategory: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    /// Categories that can still be produced (`baselineChange` only remains to read old events).
    public static var current: [EventCategory] { allCases.filter { $0 != .baselineChange } }

    case serverOffline
    case serverRecovered
    case gpuIdle
    case gpuMemory
    case networkCheck
    case baselineChange
    case taskCompleted
    case taskFailed
    case researchDue
    case subscriptionDue
    case localResource
    case system

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .serverOffline: L("Server offline")
        case .serverRecovered: L("Server recovered")
        case .gpuIdle: L("GPU idle")
        case .gpuMemory: L("GPU memory")
        case .networkCheck: L("Network")
        case .baselineChange: L("Baseline change")
        case .taskCompleted: L("Task completed")
        case .taskFailed: L("Task failed")
        case .researchDue: L("Milestone due")
        case .subscriptionDue: L("Subscription due")
        case .localResource: L("Local resources")
        case .system: L("System")
        }
    }

    public var symbol: String {
        switch self {
        case .serverOffline: "server.rack"
        case .serverRecovered: "checkmark.circle"
        case .gpuIdle: "moon.zzz"
        case .gpuMemory: "memorychip"
        case .networkCheck: "network"
        case .baselineChange: "arrow.triangle.branch"
        case .taskCompleted: "flag.checkered"
        case .taskFailed: "exclamationmark.octagon"
        case .researchDue: "flag"
        case .subscriptionDue: "creditcard"
        case .localResource: "cpu"
        case .system: "gearshape"
        }
    }
}

public enum EventSeverity: Int, Codable, Sendable, CaseIterable, Comparable, Hashable, Identifiable {
    case info = 0
    case warning = 1
    case critical = 2

    public var id: Int { rawValue }
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .info: L("Info")
        case .warning: L("Warning")
        case .critical: L("Critical")
        }
    }
}

public struct NexusEvent: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var date: Date
    public var category: EventCategory
    public var severity: EventSeverity
    public var title: String
    public var message: String
    /// Identifier of the source entity, for navigation.
    public var sourceID: String?
    /// Events sharing a key within the cooldown window are suppressed.
    public var dedupKey: String
    public var isRead: Bool
    public var simulated: Bool
    /// Language-independent forms of `title`/`message`; rendered in the active language.
    public var titleText: LocalizedText?
    public var messageText: LocalizedText?

    public var displayTitle: String { titleText?.resolved ?? title }
    public var displayMessage: String { messageText?.resolved ?? message }

    public init(id: UUID = UUID(), date: Date, category: EventCategory, severity: EventSeverity, title: String, message: String, sourceID: String? = nil, dedupKey: String, isRead: Bool = false, simulated: Bool, titleText: LocalizedText? = nil, messageText: LocalizedText? = nil) {
        self.id = id
        self.date = date
        self.category = category
        self.severity = severity
        self.title = title
        self.message = message
        self.sourceID = sourceID
        self.dedupKey = dedupKey
        self.isRead = isRead
        self.simulated = simulated
        self.titleText = titleText
        self.messageText = messageText
    }
}

public struct QuietHours: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// Minutes after midnight.
    public var start: Int
    public var end: Int

    public init(enabled: Bool = false, start: Int = 22 * 60, end: Int = 8 * 60) {
        self.enabled = enabled
        self.start = start
        self.end = end
    }

    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled, start != end else { return false }
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return start < end ? (m >= start && m < end) : (m >= start || m < end)
    }
}

public struct NotificationPreferences: Codable, Sendable, Equatable {
    /// System banners are opt-in; the in-app event log always records events.
    public var systemNotifications: Bool
    public var disabledCategories: Set<EventCategory>
    public var minimumSystemSeverity: EventSeverity
    public var quietHours: QuietHours
    public var cooldownMinutes: Double

    public init(systemNotifications: Bool = false, disabledCategories: Set<EventCategory> = [], minimumSystemSeverity: EventSeverity = .warning, quietHours: QuietHours = QuietHours(), cooldownMinutes: Double = 30) {
        self.systemNotifications = systemNotifications
        self.disabledCategories = disabledCategories
        self.minimumSystemSeverity = minimumSystemSeverity
        self.quietHours = quietHours
        self.cooldownMinutes = cooldownMinutes
    }
}

/// Pure alerting rules: de-duplication, cooldown and quiet hours.
public struct AlertPolicy: Sendable {
    public var preferences: NotificationPreferences

    public init(preferences: NotificationPreferences) {
        self.preferences = preferences
    }

    public enum Decision: Equatable, Sendable {
        case record(deliverToSystem: Bool)
        case suppressed(reason: String)
    }

    public func evaluate(_ event: NexusEvent, lastEmitted: Date?, cooldownOverride: Double? = nil, now: Date, calendar: Calendar = .current) -> Decision {
        if preferences.disabledCategories.contains(event.category) {
            return .suppressed(reason: "category disabled")
        }
        let cooldown = (cooldownOverride ?? preferences.cooldownMinutes) * 60
        if let last = lastEmitted, now.timeIntervalSince(last) < cooldown {
            return .suppressed(reason: "cooldown")
        }
        let deliver = preferences.systemNotifications
            && event.severity >= preferences.minimumSystemSeverity
            && !preferences.quietHours.contains(now, calendar: calendar)
        return .record(deliverToSystem: deliver)
    }
}
