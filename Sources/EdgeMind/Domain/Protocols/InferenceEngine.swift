import Foundation

/// The pluggable backend contract. Core ML, MLX, and llama.cpp each provide a
/// conforming actor. The scheduler talks only to this protocol, so backends are
/// swappable without touching UI or policy code.
///
/// Engines are actors (or actor-isolated) so their model handle & KV cache are
/// mutated race-free. Loading is explicit and lazy; heavy weights are only
/// mapped when `load` is called and released on `unload`.
public protocol InferenceEngine: Actor {
    /// Which backend this engine implements.
    nonisolated var backend: InferenceBackend { get }

    /// Whether this backend can run on the current device at all
    /// (e.g. MLX requires a GPU family; llama.cpp needs Metal for accel).
    nonisolated static func isSupported(on snapshot: DeviceSnapshot) -> Bool

    /// Memory-map / warm the model. Must be idempotent. Should honor
    /// `profile.allowNeuralEngine` / `allowGPU` compute-unit hints.
    func load(model: InstalledModel, profile: InferenceProfile) async throws

    /// Release weights & caches. Called on memory pressure and backgrounding.
    func unload() async

    /// True once `load` has completed and no `unload` has run since.
    var isLoaded: Bool { get }

    /// Stream tokens for a request. Implementations MUST:
    ///  - check `Task.isCancelled` between tokens and finish with `.cancelled`,
    ///  - emit exactly one element with `isFinal == true` as the last element,
    ///  - never touch the main thread.
    func generate(_ request: InferenceRequest) -> AsyncThrowingStream<InferenceToken, Error>

    /// A tiny deterministic prompt used to validate a freshly downloaded model
    /// before promotion. Returns true if it produced at least one token safely.
    func smokeTest(model: InstalledModel, profile: InferenceProfile) async -> Bool
}
