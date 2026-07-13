import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Reads raw hardware/OS signals and converts them into a `DeviceSnapshot`,
/// then scores that snapshot into a `DeviceCapability`. The scoring math is
/// pure and lives in `CapabilityScorer` so it is unit-testable without a device.
public struct DeviceCapabilityDetector: Sendable {

    private let powerMode: PowerModeProviding

    public init(powerMode: PowerModeProviding) {
        self.powerMode = powerMode
    }

    /// Capture a fresh snapshot of the current device state.
    public func snapshot() -> DeviceSnapshot {
        DeviceSnapshot(
            modelIdentifier: Self.hardwareModelIdentifier(),
            totalRAMBytes: ProcessInfo.processInfo.physicalMemory,
            availableMemoryBytes: Self.availableMemoryBytes(),
            freeDiskBytes: Self.freeDiskBytes(),
            osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            hasNeuralEngine: Self.hasNeuralEngine(),
            processorCoreCount: ProcessInfo.processInfo.processorCount,
            thermal: Self.thermalLevel(),
            batteryLevel: Self.batteryLevel(),
            isCharging: Self.isCharging(),
            isLowPowerMode: powerMode.isLowPowerModeEnabled
        )
    }

    /// Full capability including the derived score & tier.
    public func detect() -> DeviceCapability {
        let snap = snapshot()
        let score = CapabilityScorer.score(snap)
        return DeviceCapability(score: score, tier: CapabilityScorer.tier(forScore: score), snapshot: snap)
    }

    // MARK: - Raw signal readers

    static func hardwareModelIdentifier() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        let mirror = Mirror(reflecting: sysinfo.machine)
        let identifier = mirror.children.reduce(into: "") { partial, element in
            guard let value = element.value as? Int8, value != 0 else { return }
            partial.append(Character(UnicodeScalar(UInt8(value))))
        }
        return identifier.isEmpty ? "unknown" : identifier
    }

    /// Best-effort estimate of memory currently available before jetsam.
    static func availableMemoryBytes() -> UInt64 {
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        let result = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(host, HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            // Fall back to a conservative fraction of physical RAM.
            return ProcessInfo.processInfo.physicalMemory / 4
        }
        var pageSize: vm_size_t = 0
        host_page_size(host, &pageSize)
        let freePages = UInt64(vmStats.free_count) + UInt64(vmStats.inactive_count)
        return freePages * UInt64(pageSize)
    }

    static func freeDiskBytes() -> UInt64 {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let importantCapacity = values?.volumeAvailableCapacityForImportantUsage {
            return UInt64(max(0, importantCapacity))
        }
        return 0
    }

    static func hasNeuralEngine() -> Bool {
        // Heuristic: every Apple SoC since A11 (2017) ships a Neural Engine.
        // Devices on iOS 16+ are A9+; A11+ is effectively universal there, but
        // we gate on OS version as a conservative floor.
        return ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 15
    }

    static func thermalLevel() -> ThermalLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:  return .nominal
        case .fair:     return .fair
        case .serious:  return .serious
        case .critical: return .critical
        @unknown default: return .fair
        }
    }

    static func batteryLevel() -> Double {
        #if canImport(UIKit) && !os(macOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        return level < 0 ? -1 : Double(level)
        #else
        return -1
        #endif
    }

    static func isCharging() -> Bool {
        #if canImport(UIKit) && !os(macOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        switch UIDevice.current.batteryState {
        case .charging, .full: return true
        default: return false
        }
        #else
        return true
        #endif
    }
}

/// The pure capability-scoring math. Deliberately framework-free so it can be
/// exercised exhaustively in unit tests with synthetic snapshots.
public enum CapabilityScorer {

    /// Produce a 0–100 score. Weights favor RAM and NE/GPU availability since
    /// those most directly bound which models can run at all.
    public static func score(_ s: DeviceSnapshot) -> Int {
        var total = 0.0

        // RAM: 0–40 pts. 2GB→~10, 4GB→~22, 6GB→~30, 8GB+→40.
        let ramGB = Double(s.totalRAMBytes) / 1_073_741_824.0
        total += min(40.0, ramGB * 5.0)

        // CPU cores: 0–15 pts.
        total += min(15.0, Double(s.processorCoreCount) * 2.5)

        // Neural Engine: 15 pts (binary — huge for Core ML throughput).
        total += s.hasNeuralEngine ? 15.0 : 0.0

        // OS recency: 0–10 pts. Newer OS → newer frameworks/optimizations.
        let osBonus = Double(max(0, min(4, s.osMajorVersion - 16))) * 2.5
        total += osBonus

        // Free disk: 0–10 pts. Need room to stage model updates safely.
        let diskGB = Double(s.freeDiskBytes) / 1_073_741_824.0
        total += min(10.0, diskGB * 1.0)

        // Available memory headroom right now: 0–10 pts.
        let availGB = Double(s.availableMemoryBytes) / 1_073_741_824.0
        total += min(10.0, availGB * 5.0)

        return Int(total.rounded()).clamped(to: 0...100)
    }

    public static func tier(forScore score: Int) -> DeviceTier {
        switch score {
        case ..<35:  return .tiny
        case 35..<55: return .small
        case 55..<75: return .medium
        default:      return .highEnd
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
