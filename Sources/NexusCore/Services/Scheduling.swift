import Foundation

/// How visible NEXUS currently is. Drives sampling cadence to protect battery life.
public enum ActivityLevel: String, Sendable, Equatable {
    /// Main window visible and frontmost.
    case foreground
    /// Main window visible but another app is active.
    case visible
    /// Menu bar panel open.
    case menuPanel
    /// Only the menu bar item is showing.
    case background
}

public enum RefreshPolicy {
    public static func localInterval(activity: ActivityLevel, settings: RefreshSettings, lowPower: Bool, thermal: ThermalLevel) -> Double {
        var base: Double
        switch activity {
        case .foreground, .menuPanel: base = settings.localForeground
        case .visible: base = max(settings.localForeground * 2, 4)
        case .background: base = settings.localBackground
        }
        if lowPower && settings.respectLowPowerMode { base *= 2 }
        if thermal == .serious || thermal == .critical { base *= 2 }
        return min(120, max(1, base))
    }

    public static func remoteInterval(base: Double, activity: ActivityLevel, settings: RefreshSettings, lowPower: Bool) -> Double {
        var v = base
        if activity == .background || activity == .visible { v *= max(1, settings.backgroundMultiplier) }
        if lowPower && settings.respectLowPowerMode { v *= 2 }
        return min(3_600, max(5, v))
    }
}

/// A single-flight periodic loop on the main actor. Starting it again replaces the previous
/// loop, so a collector can never run twice concurrently. Iterations never overlap.
@MainActor
public final class RepeatingTask {
    private var task: Task<Void, Never>?
    private var generation = 0

    public init() {}

    public var isRunning: Bool { task != nil }

    /// - Parameters:
    ///   - interval: evaluated after each iteration, so it may change dynamically (backoff, activity).
    public func start(initialDelay: Double = 0, interval: @escaping @MainActor () -> Double, action: @escaping @MainActor () async -> Void) {
        stop()
        generation += 1
        let gen = generation
        task = Task { @MainActor [weak self] in
            if initialDelay > 0, !(await Task.pause(seconds: initialDelay)) { return }
            while !Task.isCancelled {
                await action()
                guard self?.generation == gen else { return }
                if !(await Task.pause(seconds: interval())) { return }
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    deinit {
        task?.cancel()
    }
}

public enum NotificationAuthorization: String, Sendable {
    case notDetermined, denied, authorized, unavailable
}

/// Delivers events as system notifications. Implemented by the app with UserNotifications.
public protocol NotificationDispatcher: Sendable {
    func deliver(_ event: NexusEvent) async
    func requestAuthorization() async -> Bool
    func authorization() async -> NotificationAuthorization
}

public struct NullNotificationDispatcher: NotificationDispatcher {
    public init() {}
    public func deliver(_ event: NexusEvent) async {}
    public func requestAuthorization() async -> Bool { false }
    public func authorization() async -> NotificationAuthorization { .unavailable }
}

/// Records deliveries for tests.
public final class RecordingNotificationDispatcher: NotificationDispatcher, @unchecked Sendable {
    private let store = LockedValue<[NexusEvent]>([])
    public init() {}
    public var delivered: [NexusEvent] { store.value }
    public func deliver(_ event: NexusEvent) async { store.withLock { $0.append(event) } }
    public func requestAuthorization() async -> Bool { true }
    public func authorization() async -> NotificationAuthorization { .authorized }
}

/// Opens Terminal for an SSH session. Implemented by the app.
@MainActor
public protocol TerminalLauncher: AnyObject {
    func launch(_ request: TerminalLaunchRequest) throws
}

@MainActor
public final class RecordingTerminalLauncher: TerminalLauncher {
    public private(set) var requests: [TerminalLaunchRequest] = []
    public init() {}
    public func launch(_ request: TerminalLaunchRequest) throws { requests.append(request) }
}
