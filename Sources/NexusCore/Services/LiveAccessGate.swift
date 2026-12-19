import Foundation

/// Capabilities that touch something outside this Mac.
public enum LiveCapability: String, Sendable, CaseIterable {
    case remoteMonitoring
    case networkProbes
    case terminalLaunch

    public var title: String {
        switch self {
        case .remoteMonitoring: L("Remote server monitoring over SSH")
        case .networkProbes: L("Network health checks")
        case .terminalLaunch: L("Opening SSH sessions in Terminal")
        }
    }
}

public struct LiveAccessDenied: Error, LocalizedError, Equatable, Sendable {
    public let capability: LiveCapability
    public var errorDescription: String? { L("%@ is unavailable in Simulation mode.", capability.title) }
}

/// Central authorisation point consulted by every live provider before it performs I/O.
/// Defence in depth: even if a live provider were constructed by mistake, it cannot act
/// unless the user has switched NEXUS into Live mode.
public final class LiveAccessGate: Sendable {
    private let state: LockedValue<AppMode>
    private let attempts = LockedValue<[LiveCapability: Int]>([:])

    public init(mode: AppMode = .simulation) {
        state = LockedValue(mode)
    }

    public var mode: AppMode { state.value }

    public func setMode(_ mode: AppMode) {
        state.set(mode)
        NXLog.security.notice("Access mode changed to \(mode.rawValue, privacy: .public)")
    }

    public func authorize(_ capability: LiveCapability) throws {
        attempts.withLock { $0[capability, default: 0] += 1 }
        guard state.value == .live else {
            NXLog.security.notice("Blocked live capability: \(capability.rawValue, privacy: .public)")
            throw LiveAccessDenied(capability: capability)
        }
    }

    /// How many times live I/O was requested (allowed or not). Used by tests.
    public func attemptCount(_ capability: LiveCapability) -> Int {
        attempts.value[capability] ?? 0
    }
}
