import Foundation

/// Coarse device tier derived from the capability score. Drives which model
/// size and inference profile the app selects.
public enum DeviceTier: Int, Codable, Sendable, Comparable, CaseIterable {
    case tiny = 0      // e.g. older A-series, <=3GB RAM
    case small = 1     // mid A-series, ~4GB RAM
    case medium = 2    // recent A-series, ~6GB RAM
    case highEnd = 3   // Pro / A17+ / M-series iPad, >=8GB RAM

    public static func < (lhs: DeviceTier, rhs: DeviceTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayName: String {
        switch self {
        case .tiny:    return "Tiny"
        case .small:   return "Small"
        case .medium:  return "Medium"
        case .highEnd: return "High-End"
        }
    }
}

/// Thermal state mirrored from `ProcessInfo.ThermalState` so the domain layer
/// stays framework-free and testable.
public enum ThermalLevel: Int, Codable, Sendable, Comparable {
    case nominal = 0, fair = 1, serious = 2, critical = 3
    public static func < (l: ThermalLevel, r: ThermalLevel) -> Bool { l.rawValue < r.rawValue }
    public var displayName: String {
        switch self {
        case .nominal:  return "Nominal"
        case .fair:     return "Fair"
        case .serious:  return "Serious"
        case .critical: return "Critical"
        }
    }
}

/// A point-in-time snapshot of everything the governor and detector need.
/// Immutable & `Sendable` so it can cross actor boundaries freely.
public struct DeviceSnapshot: Codable, Sendable, Equatable {
    public let modelIdentifier: String      // e.g. "iPhone15,3"
    public let totalRAMBytes: UInt64
    public let availableMemoryBytes: UInt64
    public let freeDiskBytes: UInt64
    public let osMajorVersion: Int
    public let hasNeuralEngine: Bool
    public let processorCoreCount: Int
    public let thermal: ThermalLevel
    public let batteryLevel: Double         // 0.0–1.0, or -1 if unknown
    public let isCharging: Bool
    public let isLowPowerMode: Bool
    public let capturedAt: Date

    public init(
        modelIdentifier: String,
        totalRAMBytes: UInt64,
        availableMemoryBytes: UInt64,
        freeDiskBytes: UInt64,
        osMajorVersion: Int,
        hasNeuralEngine: Bool,
        processorCoreCount: Int,
        thermal: ThermalLevel,
        batteryLevel: Double,
        isCharging: Bool,
        isLowPowerMode: Bool,
        capturedAt: Date = Date()
    ) {
        self.modelIdentifier = modelIdentifier
        self.totalRAMBytes = totalRAMBytes
        self.availableMemoryBytes = availableMemoryBytes
        self.freeDiskBytes = freeDiskBytes
        self.osMajorVersion = osMajorVersion
        self.hasNeuralEngine = hasNeuralEngine
        self.processorCoreCount = processorCoreCount
        self.thermal = thermal
        self.batteryLevel = batteryLevel
        self.isCharging = isCharging
        self.isLowPowerMode = isLowPowerMode
        self.capturedAt = capturedAt
    }
}

/// Result of scoring a `DeviceSnapshot`. The `score` (0–100) is the durable
/// hardware-capability figure; `tier` is its bucketed form.
public struct DeviceCapability: Codable, Sendable, Equatable {
    public let score: Int              // 0–100, static hardware capability
    public let tier: DeviceTier
    public let snapshot: DeviceSnapshot

    public init(score: Int, tier: DeviceTier, snapshot: DeviceSnapshot) {
        self.score = score
        self.tier = tier
        self.snapshot = snapshot
    }
}
