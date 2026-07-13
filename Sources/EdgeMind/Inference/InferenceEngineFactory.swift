import Foundation

/// Builds the right `InferenceEngine` for a backend, respecting device support.
/// Registered as a value type so it can be shared across actors; the engines it
/// produces own all mutable model state.
public struct InferenceEngineFactory: Sendable {

    /// Constructors are injected so tests can register fakes and the real app
    /// can wire Core ML / MLX / llama.cpp adapters without this type importing
    /// those frameworks directly.
    private let builders: [InferenceBackend: @Sendable () -> any InferenceEngine]
    private let supportCheck: @Sendable (InferenceBackend, DeviceSnapshot) -> Bool

    public init(
        builders: [InferenceBackend: @Sendable () -> any InferenceEngine],
        supportCheck: @escaping @Sendable (InferenceBackend, DeviceSnapshot) -> Bool
    ) {
        self.builders = builders
        self.supportCheck = supportCheck
    }

    /// Make an engine for a backend if it exists and is supported here.
    public func make(for backend: InferenceBackend, snapshot: DeviceSnapshot) throws -> (any InferenceEngine)? {
        guard supportCheck(backend, snapshot) else {
            throw EdgeMindError.engineUnavailable(backend: backend.rawValue)
        }
        return builders[backend]?()
    }

    /// Choose the first preferred backend that is both available and supported.
    public func makePreferred(from profile: InferenceProfile,
                              snapshot: DeviceSnapshot) throws -> (any InferenceEngine) {
        for backend in profile.preferredBackends {
            if supportCheck(backend, snapshot), let builder = builders[backend] {
                return builder()
            }
        }
        throw EdgeMindError.engineUnavailable(backend: profile.preferredBackends.first?.rawValue ?? "none")
    }

    /// The production wiring. Swap in real adapters here; kept as a factory
    /// method so `AppShell` has one place to compose backends.
    public static func production() -> InferenceEngineFactory {
        InferenceEngineFactory(
            builders: [
                .coreML: { CoreMLInferenceEngine() },
                .mlx: { GPUBackedInferenceEngine(backend: .mlx) },
                .llamaCpp: { makeLlamaCppEngine() }
            ],
            supportCheck: { backend, snapshot in
                switch backend {
                case .coreML:   return CoreMLInferenceEngine.isSupported(on: snapshot)
                case .mlx:      return GPUBackedInferenceEngine.isSupported(on: snapshot)
                case .llamaCpp:
                    // Only offer llama.cpp when its runtime is actually linked
                    // (xcframework present) AND a Metal device exists.
                    return LlamaCppRuntime.isAvailable
                        && GPUBackedInferenceEngine.isSupported(on: snapshot)
                }
            }
        )
    }
}
