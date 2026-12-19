import Foundation

public struct TimeoutError: Error, LocalizedError, Equatable, Sendable {
    public let seconds: Double
    public init(seconds: Double) { self.seconds = seconds }
    public var errorDescription: String? { L("Timed out after %@ s.", NXFormat.number(seconds)) }
}

/// Runs `operation` and fails with `TimeoutError` when it outlives `seconds`.
/// The operation is cancelled on timeout, so it must cooperate with cancellation.
public func withTimeout<T: Sendable>(
    seconds: Double,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: .milliseconds(Int(seconds * 1_000)))
            throw TimeoutError(seconds: seconds)
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw CancellationError() }
        return first
    }
}

/// Exponential backoff with a ceiling. Jitter is deterministic per attempt so tests are stable.
public struct ExponentialBackoff: Sendable, Equatable {
    public var base: TimeInterval
    public var multiplier: Double
    public var maximum: TimeInterval

    public init(base: TimeInterval, multiplier: Double = 2, maximum: TimeInterval = 600) {
        self.base = base
        self.multiplier = multiplier
        self.maximum = maximum
    }

    /// Delay before the next attempt after `failures` consecutive failures (0 = healthy).
    public func delay(afterFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return base }
        let exponent = Double(min(failures, 16))
        return min(maximum, base * pow(multiplier, exponent))
    }
}

extension Task where Success == Never, Failure == Never {
    /// Sleep that returns false (instead of throwing) when cancelled.
    public static func pause(seconds: Double) async -> Bool {
        do {
            try await Task.sleep(for: .milliseconds(Int(max(0, seconds) * 1_000)))
            return true
        } catch {
            return false
        }
    }
}
