import Foundation

/// The single decision point every inference must pass through. It fuses live
/// thermal/battery/memory/power signals with the device capability and user
/// settings to either APPROVE (possibly with a downgraded profile), or DENY
/// with a precise, user-presentable reason.
///
/// Keeping this logic in one pure-ish actor means safety policy is testable and
/// there are no ad-hoc `if thermalState == ...` checks scattered across the app.
public actor PerformanceGovernor {

    public struct Decision: Sendable, Equatable {
        public enum Verdict: Sendable, Equatable {
            case approved
            case denied(EdgeMindError)
        }
        public let verdict: Verdict
        /// The profile to actually run with (may be narrower than requested).
        public let effectiveProfile: InferenceProfile
        public let thermal: ThermalLevel
        public let batteryLevel: Double
    }

    private let thermal: ThermalMonitoring
    private let battery: BatteryMonitoring
    private let memory: MemoryMonitoring
    private let power: PowerModeProviding

    // Tunable safety thresholds.
    private let minBatteryLevel: Double = 0.15
    private let minAvailableMemorySlackBytes: UInt64 = 256 * 1_048_576 // 256 MiB

    public init(thermal: ThermalMonitoring, battery: BatteryMonitoring,
                memory: MemoryMonitoring, power: PowerModeProviding) {
        self.thermal = thermal
        self.battery = battery
        self.memory = memory
        self.power = power
    }

    /// Evaluate whether an inference may proceed for `model` under `capability`.
    public func evaluate(
        requested profile: InferenceProfile,
        for model: InstalledModel,
        capability: DeviceCapability,
        settings: AppSettings,
        activeInferences: Int
    ) async -> Decision {

        let thermalNow = await thermal.current
        let (batteryLevel, isCharging) = await battery.current
        let availableMem = await memory.availableBytes
        let underPressure = await memory.isUnderPressure
        let lowPower = power.isLowPowerModeEnabled

        func deny(_ e: EdgeMindError) -> Decision {
            Decision(verdict: .denied(e), effectiveProfile: profile,
                     thermal: thermalNow, batteryLevel: batteryLevel)
        }

        // 1. Concurrency ceiling.
        if activeInferences >= profile.maxConcurrentInferences {
            return deny(.deniedConcurrencyLimit(limit: profile.maxConcurrentInferences))
        }

        // 2. Thermal: critical is a hard stop; serious downgrades hard.
        if thermalNow == .critical {
            return deny(.deniedThermal(state: thermalNow.displayName))
        }

        // 3. Battery: block if low and not charging (unless unknown level).
        if batteryLevel >= 0, batteryLevel < minBatteryLevel, !isCharging {
            return deny(.deniedBatteryLow(level: batteryLevel))
        }

        // 4. Low Power Mode: deny unless the user explicitly opted in.
        if lowPower, !settings.allowInferenceInLowPowerMode {
            return deny(.deniedLowPowerMode)
        }

        // 5. Memory: need model estimate + slack to fit; honor pressure latch.
        let required = model.manifest.estimatedMemoryBytes + minAvailableMemorySlackBytes
        if underPressure || availableMem < required {
            return deny(.deniedMemoryPressure)
        }

        // 6. Model must be eligible for this device at all.
        if model.manifest.minDeviceScore > capability.score {
            return deny(.modelIncompatible(reason: "below-min-score"))
        }

        // Approved — now derive the *effective* (possibly downgraded) profile.
        let effective = downgrade(profile, thermal: thermalNow, lowPower: lowPower,
                                  charging: isCharging, batteryLevel: batteryLevel)
        return Decision(verdict: .approved, effectiveProfile: effective,
                        thermal: thermalNow, batteryLevel: batteryLevel)
    }

    /// Narrow a profile under sub-critical stress instead of denying outright:
    /// shorter context, fewer output tokens, GPU/NE off when hot or on battery.
    func downgrade(_ base: InferenceProfile, thermal: ThermalLevel, lowPower: Bool,
                   charging: Bool, batteryLevel: Double) -> InferenceProfile {
        var p = base

        switch thermal {
        case .serious:
            p.maxOutputTokens = max(64, p.maxOutputTokens / 2)
            p.maxContextTokens = max(512, p.maxContextTokens / 2)
            p.allowGPU = false                     // shed the hottest compute unit
            p.timeoutSeconds = min(p.timeoutSeconds, 30)
        case .fair:
            p.maxOutputTokens = max(96, Int(Double(p.maxOutputTokens) * 0.75))
        case .nominal, .critical:
            break // nominal: no change. critical is already denied upstream.
        }

        // On battery & getting low, trim generation to save power.
        if !charging, batteryLevel >= 0, batteryLevel < 0.30 {
            p.maxOutputTokens = max(64, p.maxOutputTokens / 2)
            p.allowGPU = false
        }

        if lowPower {
            p.maxConcurrentInferences = 1
            p.allowGPU = false
            p.maxOutputTokens = max(64, p.maxOutputTokens / 2)
        }

        p.name = base.name + " (adaptive)"
        return p
    }
}
