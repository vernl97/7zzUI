import Foundation

/// Injectable wall clock so models and handoff helpers stay deterministic in tests.
// periphery:ignore - public SevenZipCore port consumed by SevenZipCoreTests and holdouts
public protocol AppClock: Sendable {
    var now: Date { get }
}

/// Production clock backed by the system clock.
// periphery:ignore - production adapter for AppClock
public struct SystemClock: AppClock {
    public init() {}

    public var now: Date { .now }
}
