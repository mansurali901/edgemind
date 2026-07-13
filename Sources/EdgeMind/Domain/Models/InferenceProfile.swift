import Foundation

/// Which on-device runtime executes a model. Adapters conform to
/// `InferenceEngine`; this enum is the manifest-level selector.
public enum InferenceBackend: String, Codable, Sendable, CaseIterable {
    case coreML
    case mlx
    case llamaCpp
}

/// Quantization format of the weights. Smaller = lower memory, lower fidelity.
public enum Quantization: String, Codable, Sendable, CaseIterable {
    case fp16
    case int8
    case q4_k_m   // llama.cpp 4-bit
    case q4_0
    case q3_k_m

    /// Rough multiplier of bytes-per-parameter, used for memory estimation.
    public var bytesPerParam: Double {
        switch self {
        case .fp16:   return 2.0
        case .int8:   return 1.0
        case .q4_k_m, .q4_0: return 0.5
        case .q3_k_m: return 0.4
        }
    }
}

/// The tunable knobs the `PerformanceGovernor` may adjust at runtime. A profile
/// is chosen from the device tier, then narrowed per-request under load.
public struct InferenceProfile: Codable, Sendable, Equatable {
    public var name: String
    public var maxContextTokens: Int
    public var maxOutputTokens: Int
    public var maxConcurrentInferences: Int
    public var timeoutSeconds: Int
    public var preferredBackends: [InferenceBackend]  // priority order
    public var allowNeuralEngine: Bool
    public var allowGPU: Bool

    public init(
        name: String,
        maxContextTokens: Int,
        maxOutputTokens: Int,
        maxConcurrentInferences: Int,
        timeoutSeconds: Int,
        preferredBackends: [InferenceBackend],
        allowNeuralEngine: Bool,
        allowGPU: Bool
    ) {
        self.name = name
        self.maxContextTokens = maxContextTokens
        self.maxOutputTokens = maxOutputTokens
        self.maxConcurrentInferences = maxConcurrentInferences
        self.timeoutSeconds = timeoutSeconds
        self.preferredBackends = preferredBackends
        self.allowNeuralEngine = allowNeuralEngine
        self.allowGPU = allowGPU
    }

    /// Baseline profiles per tier. These are starting points; the governor
    /// clamps them further when the device is hot, low, or memory-pressured.
    public static func baseline(for tier: DeviceTier) -> InferenceProfile {
        switch tier {
        case .tiny:
            return .init(name: "Low-Spec", maxContextTokens: 1024, maxOutputTokens: 256,
                         maxConcurrentInferences: 1, timeoutSeconds: 30,
                         preferredBackends: [.coreML, .llamaCpp],
                         allowNeuralEngine: true, allowGPU: false)
        case .small:
            return .init(name: "Balanced-Small", maxContextTokens: 2048, maxOutputTokens: 512,
                         maxConcurrentInferences: 1, timeoutSeconds: 45,
                         preferredBackends: [.coreML, .llamaCpp],
                         allowNeuralEngine: true, allowGPU: true)
        case .medium:
            return .init(name: "Balanced", maxContextTokens: 4096, maxOutputTokens: 1024,
                         maxConcurrentInferences: 1, timeoutSeconds: 60,
                         preferredBackends: [.mlx, .coreML, .llamaCpp],
                         allowNeuralEngine: true, allowGPU: true)
        case .highEnd:
            return .init(name: "High-Performance", maxContextTokens: 8192, maxOutputTokens: 2048,
                         maxConcurrentInferences: 2, timeoutSeconds: 90,
                         preferredBackends: [.mlx, .llamaCpp, .coreML],
                         allowNeuralEngine: true, allowGPU: true)
        }
    }
}
