import Foundation
import os

/// Injectable wall clock so time-dependent logic is testable.
public protocol NexusClock: Sendable {
    var now: Date { get }
}

public struct SystemClock: NexusClock {
    public init() {}
    public var now: Date { Date() }
}

/// Test clock whose time only moves when told to.
public final class ManualClock: NexusClock, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Date>(initialState: Date(timeIntervalSince1970: 1_800_000_000))

    public init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        lock.withLock { $0 = start }
    }

    public var now: Date { lock.withLock { $0 } }

    public func advance(by seconds: TimeInterval) {
        lock.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    public func set(_ date: Date) { lock.withLock { $0 = date } }
}

/// Small lock-protected box for Sendable shared state.
public final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Value>

    public init(_ value: Value) {
        lock = OSAllocatedUnfairLock(initialState: value)
    }

    public var value: Value { lock.withLock { $0 } }

    public func set(_ value: Value) { lock.withLock { $0 = value } }

    @discardableResult
    public func withLock<R: Sendable>(_ body: @Sendable (inout Value) -> R) -> R {
        lock.withLock(body)
    }
}
