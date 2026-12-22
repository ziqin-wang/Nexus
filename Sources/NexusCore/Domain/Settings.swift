import Foundation

public enum AppModule: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    /// In the order of the sidebar, which is also the order of ⌘1…⌘9.
    case dashboard, research, subscriptions, aiUsage, localMonitor, servers, network, ssh, notifications, settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dashboard: L("Dashboard")
        case .localMonitor: L("Local Monitor")
        case .servers: L("Servers")
        case .network: L("Network")
        case .ssh: L("SSH")
        case .research: L("Research Tasks")
        case .aiUsage: L("AI Usage")
        case .subscriptions: L("Subscriptions")
        case .notifications: L("Notifications")
        case .settings: L("Settings")
        }
    }

    public var symbol: String {
        switch self {
        case .dashboard: "square.grid.2x2"
        case .localMonitor: "gauge.with.dots.needle.33percent"
        case .servers: "server.rack"
        case .network: "network"
        case .ssh: "terminal"
        case .research: "flask"
        case .aiUsage: "sparkles"
        case .subscriptions: "creditcard"
        case .notifications: "bell"
        case .settings: "gearshape"
        }
    }

    /// Modules that can be switched off. Dashboard, Notifications and Settings are always on.
    public var canDisable: Bool { ![.dashboard, .notifications, .settings].contains(self) }
}

public enum AppearancePreference: String, Codable, Sendable, CaseIterable, Identifiable {
    case system, light, dark
    public var id: String { rawValue }
    public var title: String { L(rawValue.capitalized) }
}

public enum DashboardCard: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case health, vitals, attention, fleet, gpu, network, research, subscriptions, aiUsage, events

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .health: L("System health")
        case .vitals: L("This Mac")
        case .attention: L("Needs attention")
        case .fleet: L("Server fleet")
        case .gpu: L("GPU capacity")
        case .network: L("Network")
        case .research: L("Running experiments")
        case .subscriptions: L("Upcoming renewals")
        case .aiUsage: L("AI usage")
        case .events: L("Recent events")
        }
    }

    /// Column span in the dashboard grid (1 or 2).
    public var span: Int {
        switch self {
        case .health, .vitals, .events: 2
        case .attention, .fleet, .gpu: 2
        default: 1
        }
    }

    public var module: AppModule {
        switch self {
        case .health, .attention: .dashboard
        case .vitals: .localMonitor
        case .fleet, .gpu: .servers
        case .network: .network
        case .research: .research
        case .subscriptions: .subscriptions
        case .aiUsage: .aiUsage
        case .events: .notifications
        }
    }
}

public struct DashboardCardConfig: Codable, Sendable, Hashable, Identifiable {
    public var card: DashboardCard
    public var visible: Bool
    public var id: DashboardCard { card }

    public init(card: DashboardCard, visible: Bool = true) {
        self.card = card
        self.visible = visible
    }
}

public enum MenuBarItem: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    // `networkIssues` keeps its stored name; it now shows the network's state.
    case cpu, memory, battery, gpu, servers, networkIssues, tasks, renewals, aiCost, aiTokens

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cpu: L("CPU usage")
        case .memory: L("Memory usage")
        case .battery: L("Battery")
        case .gpu: L("GPU utilisation")
        case .servers: L("Servers online")
        case .networkIssues: L("Network status")
        case .tasks: L("Running tasks")
        case .renewals: L("Upcoming renewals")
        case .aiCost: L("AI cost today")
        case .aiTokens: L("AI new tokens today")
        }
    }
}

public struct RefreshSettings: Codable, Sendable, Equatable {
    /// Local sampling while the main window is visible.
    public var localForeground: Double
    /// Local sampling while only the menu bar is visible.
    public var localBackground: Double
    /// Multiplier applied to server/probe intervals while in the background.
    public var backgroundMultiplier: Double
    /// Slow everything down further in Low Power Mode.
    public var respectLowPowerMode: Bool

    public init(localForeground: Double = 2, localBackground: Double = 10, backgroundMultiplier: Double = 3, respectLowPowerMode: Bool = true) {
        self.localForeground = localForeground
        self.localBackground = localBackground
        self.backgroundMultiplier = backgroundMultiplier
        self.respectLowPowerMode = respectLowPowerMode
    }
}

public struct RetentionSettings: Codable, Sendable, Equatable {
    public var minuteResolutionDays: Int
    public var hourResolutionDays: Int
    public var eventDays: Int
    public var maxEvents: Int

    public init(minuteResolutionDays: Int = 7, hourResolutionDays: Int = 180, eventDays: Int = 90, maxEvents: Int = 5_000) {
        self.minuteResolutionDays = minuteResolutionDays
        self.hourResolutionDays = hourResolutionDays
        self.eventDays = eventDays
        self.maxEvents = maxEvents
    }
}

public struct PrivacySettings: Codable, Sendable, Equatable {
    public var collectNetworkThroughput: Bool
    public var collectDiskActivity: Bool
    public var collectBatteryDetails: Bool
    /// Hosts, usernames and key paths are excluded from exports unless this is on.
    public var exportIncludesConnectionDetails: Bool

    public init(collectNetworkThroughput: Bool = true, collectDiskActivity: Bool = true, collectBatteryDetails: Bool = true, exportIncludesConnectionDetails: Bool = false) {
        self.collectNetworkThroughput = collectNetworkThroughput
        self.collectDiskActivity = collectDiskActivity
        self.collectBatteryDetails = collectBatteryDetails
        self.exportIncludesConnectionDetails = exportIncludesConnectionDetails
    }
}

public struct LocalAlertThresholds: Codable, Sendable, Equatable {
    public var cpu: Double
    public var memoryPressure: Bool
    public var diskFree: Double
    public var batteryLow: Double

    public init(cpu: Double = 0.9, memoryPressure: Bool = true, diskFree: Double = 0.1, batteryLow: Double = 0.15) {
        self.cpu = cpu
        self.memoryPressure = memoryPressure
        self.diskFree = diskFree
        self.batteryLow = batteryLow
    }
}

/// The network module's choices. Quality checks are the only thing it sends, and stay off until the
/// user confirms the targets; notifications about network problems are off by default too.
public struct NetworkSettings: Codable, Sendable, Equatable {
    /// Router echo plus a TCP handshake with each target, every 10 s (30 s on metered networks).
    public var qualityChecks: Bool
    /// Targets as the user confirmed them ("host" or "host:port"). Empty until first confirmed.
    public var targets: [String]
    /// Notify when the connection drops, the internet stops answering or slows for a while.
    public var notifyProblems: Bool

    public init(qualityChecks: Bool = false, targets: [String] = [], notifyProblems: Bool = false) {
        self.qualityChecks = qualityChecks
        self.targets = targets
        self.notifyProblems = notifyProblems
    }

    /// The confirmed targets that still parse; quality checks need at least one.
    public var qualityTargets: [QualityTarget] { targets.compactMap { try? QualityTarget.parse($0) } }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        qualityChecks = (try? c.decodeIfPresent(Bool.self, forKey: .qualityChecks)) ?? false
        targets = (try? c.decodeIfPresent([String].self, forKey: .targets)) ?? []
        notifyProblems = (try? c.decodeIfPresent(Bool.self, forKey: .notifyProblems)) ?? false
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var mode: AppMode
    /// When the user last confirmed the Live mode disclosure.
    public var liveModeConfirmedAt: Date?
    public var appearance: AppearancePreference
    public var disabledModules: Set<AppModule>
    public var refresh: RefreshSettings
    public var retention: RetentionSettings
    public var notifications: NotificationPreferences
    public var menuBarItems: [MenuBarItem]
    public var showMenuBarExtra: Bool
    public var dashboardCards: [DashboardCardConfig]
    public var privacy: PrivacySettings
    public var localAlerts: LocalAlertThresholds
    public var exchangeRates: ExchangeRates
    public var network: NetworkSettings
    public var language: AppLanguage
    /// The user chose “Don't remind me again” for the AI usage help reminder.
    public var aiHelpDismissed: Bool

    public static let defaultDashboard: [DashboardCardConfig] = [
        .init(card: .health), .init(card: .vitals), .init(card: .attention), .init(card: .fleet),
        .init(card: .network), .init(card: .research), .init(card: .subscriptions), .init(card: .aiUsage),
        .init(card: .gpu), .init(card: .events),
    ]

    public init() {
        schemaVersion = 2
        mode = .simulation
        liveModeConfirmedAt = nil
        appearance = .system
        disabledModules = []
        refresh = RefreshSettings()
        retention = RetentionSettings()
        notifications = NotificationPreferences()
        menuBarItems = [.cpu, .memory, .aiCost]
        showMenuBarExtra = true
        dashboardCards = Self.defaultDashboard
        privacy = PrivacySettings()
        localAlerts = LocalAlertThresholds()
        exchangeRates = ExchangeRates()
        network = NetworkSettings()
        language = AppLanguage.systemDefault
        aiHelpDismissed = false
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, mode, liveModeConfirmedAt, appearance, disabledModules, refresh, retention, notifications
        case menuBarItems, showMenuBarExtra, dashboardCards, privacy, localAlerts, exchangeRates, network, language, aiHelpDismissed
    }

    /// Tolerant decoding: unknown or missing keys fall back to defaults so old files keep working.
    public init(from decoder: Decoder) throws {
        let d = AppSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? d.schemaVersion
        mode = (try? c.decodeIfPresent(AppMode.self, forKey: .mode)) ?? d.mode
        liveModeConfirmedAt = try? c.decodeIfPresent(Date.self, forKey: .liveModeConfirmedAt)
        appearance = (try? c.decodeIfPresent(AppearancePreference.self, forKey: .appearance)) ?? d.appearance
        disabledModules = (try? c.decodeIfPresent(Set<AppModule>.self, forKey: .disabledModules)) ?? d.disabledModules
        refresh = (try? c.decodeIfPresent(RefreshSettings.self, forKey: .refresh)) ?? d.refresh
        retention = (try? c.decodeIfPresent(RetentionSettings.self, forKey: .retention)) ?? d.retention
        notifications = (try? c.decodeIfPresent(NotificationPreferences.self, forKey: .notifications)) ?? d.notifications
        menuBarItems = (try? c.decodeIfPresent([MenuBarItem].self, forKey: .menuBarItems)) ?? d.menuBarItems
        showMenuBarExtra = (try? c.decodeIfPresent(Bool.self, forKey: .showMenuBarExtra)) ?? d.showMenuBarExtra
        var cards = (try? c.decodeIfPresent([DashboardCardConfig].self, forKey: .dashboardCards)) ?? d.dashboardCards
        for card in DashboardCard.allCases where !cards.contains(where: { $0.card == card }) {
            cards.append(.init(card: card, visible: false))
        }
        dashboardCards = cards
        privacy = (try? c.decodeIfPresent(PrivacySettings.self, forKey: .privacy)) ?? d.privacy
        localAlerts = (try? c.decodeIfPresent(LocalAlertThresholds.self, forKey: .localAlerts)) ?? d.localAlerts
        exchangeRates = (try? c.decodeIfPresent(ExchangeRates.self, forKey: .exchangeRates)) ?? d.exchangeRates
        network = (try? c.decodeIfPresent(NetworkSettings.self, forKey: .network)) ?? d.network
        language = (try? c.decodeIfPresent(AppLanguage.self, forKey: .language)) ?? d.language
        aiHelpDismissed = (try? c.decodeIfPresent(Bool.self, forKey: .aiHelpDismissed)) ?? d.aiHelpDismissed
        // Schema 2 (1.3): today's AI cost joins the menu bar once; removing it later sticks.
        if schemaVersion < 2 {
            if !menuBarItems.contains(.aiCost) && !menuBarItems.contains(.aiTokens) { menuBarItems.append(.aiCost) }
            schemaVersion = 2
        }
        // Live mode is never restored without a recorded confirmation.
        if mode == .live && liveModeConfirmedAt == nil { mode = .simulation }
    }

    public func isEnabled(_ module: AppModule) -> Bool {
        !module.canDisable || !disabledModules.contains(module)
    }
}
