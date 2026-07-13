import Foundation

/// Live device signal providers. Kept as protocols so tests can inject
/// deterministic fakes and the governor never depends on UIKit/ProcessInfo.
public protocol ThermalMonitoring: Sendable {
    var current: ThermalLevel { get async }
    /// Emits on every thermal-state transition.
    var stream: AsyncStream<ThermalLevel> { get }
}

public protocol BatteryMonitoring: Sendable {
    /// (level 0–1 or -1 unknown, isCharging).
    var current: (level: Double, isCharging: Bool) { get async }
    var stream: AsyncStream<(level: Double, isCharging: Bool)> { get }
}

public protocol MemoryMonitoring: Sendable {
    /// Bytes currently available to the app before jetsam risk.
    var availableBytes: UInt64 { get async }
    /// True when the OS has signalled memory pressure since last inference.
    var isUnderPressure: Bool { get async }
    /// Emits when a memory-pressure warning fires.
    var pressureStream: AsyncStream<Void> { get }
}

/// Abstraction over `ProcessInfo.isLowPowerModeEnabled` for testability.
public protocol PowerModeProviding: Sendable {
    var isLowPowerModeEnabled: Bool { get }
}
