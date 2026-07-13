import Foundation
#if canImport(CoreML)
import CoreML
#endif

/// Core ML backend adapter. This is the *integration seam*: the token-decode
/// loop, tokenizer, and MLModel wiring are model-specific and plugged in via
/// `CoreMLModelRunner`. The adapter guarantees the cross-cutting behaviour the
/// scheduler relies on: lazy loading, compute-unit selection, streaming with
/// cooperative cancellation, and a safe smoke test.
///
/// A real integration supplies a compiled `.mlmodelc` (converted with
/// coremltools, stateful KV-cache for LLMs) plus a `CoreMLModelRunner`.
public actor CoreMLInferenceEngine: InferenceEngine {

    public nonisolated var backend: InferenceBackend { .coreML }

    private var runner: CoreMLModelRunner?
    public private(set) var isLoaded: Bool = false

    public init() {}

    public nonisolated static func isSupported(on snapshot: DeviceSnapshot) -> Bool {
        #if canImport(CoreML)
        // Core ML is available on all target iOS versions; Neural Engine is a
        // performance bonus, not a hard requirement (CPU/GPU fallback exists).
        return snapshot.osMajorVersion >= 16
        #else
        return false
        #endif
    }

    public func load(model: InstalledModel, profile: InferenceProfile) async throws {
        #if canImport(CoreML)
        let config = MLModelConfiguration()
        // Map profile hints to compute units. Governor may forbid GPU when hot.
        if profile.allowNeuralEngine && profile.allowGPU {
            config.computeUnits = .all
        } else if profile.allowNeuralEngine {
            config.computeUnits = .cpuAndNeuralEngine
        } else if profile.allowGPU {
            config.computeUnits = .cpuAndGPU
        } else {
            config.computeUnits = .cpuOnly
        }
        do {
            // The runner memory-maps weights lazily; nothing large is copied.
            runner = try CoreMLModelRunner(compiledModelURL: model.fileURL, configuration: config)
            isLoaded = true
        } catch {
            throw EdgeMindError.modelIncompatible(reason: "coreml-load-failed")
        }
        #else
        throw EdgeMindError.engineUnavailable(backend: "coreML")
        #endif
    }

    public func unload() async {
        runner = nil
        isLoaded = false
    }

    public func generate(_ request: InferenceRequest) -> AsyncThrowingStream<InferenceToken, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                guard let runner = self.runner else {
                    continuation.finish(throwing: EdgeMindError.engineUnavailable(backend: "coreML"))
                    return
                }
                do {
                    var index = 0
                    let prompt = ChatTemplate.render(request.messages)
                    // The runner yields decoded token strings one at a time.
                    for try await piece in runner.stream(prompt: prompt, sampling: request.sampling) {
                        if Task.isCancelled {
                            continuation.yield(InferenceToken(text: "", index: index, isFinal: true))
                            continuation.finish(throwing: EdgeMindError.inferenceCancelled)
                            return
                        }
                        continuation.yield(InferenceToken(text: piece, index: index, isFinal: false))
                        index += 1
                        if index >= request.sampling.maxOutputTokens { break }
                    }
                    continuation.yield(InferenceToken(text: "", index: index, isFinal: true))
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: EdgeMindError.inferenceCancelled)
                } catch {
                    continuation.finish(throwing: EdgeMindError.modelIncompatible(reason: "decode-failed"))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func smokeTest(model: InstalledModel, profile: InferenceProfile) async -> Bool {
        do {
            try await load(model: model, profile: profile)
            let req = InferenceRequest(
                messages: [ChatMessage(role: .user, text: "ping")],
                sampling: SamplingParameters(maxOutputTokens: 4),
                profile: profile)
            for try await token in generate(req) where !token.text.isEmpty {
                return true // produced at least one real token safely
            }
            return false
        } catch {
            return false
        }
    }
}

/// Model-specific runner seam. A concrete implementation wraps the compiled
/// `MLModel`, tokenizer, and stateful decode loop. Left as a protocol so the
/// engine compiles and is testable without a bundled model.
public protocol CoreMLModelRunning: Sendable {
    func stream(prompt: String, sampling: SamplingParameters) -> AsyncThrowingStream<String, Error>
}

/// Default runner. Replace the body with real Core ML decoding for production;
/// today it throws so an unconfigured build fails loudly rather than pretending.
public struct CoreMLModelRunner: CoreMLModelRunning, Sendable {
    #if canImport(CoreML)
    public init(compiledModelURL: URL, configuration: MLModelConfiguration) throws {
        // Intentionally minimal: real code loads `try MLModel(contentsOf:...)`
        // and initializes the tokenizer + KV-cache state here.
        _ = compiledModelURL; _ = configuration
    }
    #endif
    public func stream(prompt: String, sampling: SamplingParameters) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish(throwing: EdgeMindError.engineUnavailable(backend: "coreML-runner")) }
    }
}

/// Chat-template renderer using the ChatML format (`<|im_start|>role\n...<|im_end|>`)
/// that SmolLM2/Qwen-family instruct models are trained on. Centralized so
/// backends share one path. The trailing open `<|im_start|>assistant` primes the
/// model to generate the reply; `<|im_end|>` is its end-of-turn token, which
/// llama.cpp treats as end-of-generation.
public enum ChatTemplate {
    public static func render(_ messages: [ChatMessage]) -> String {
        messages
            .map { "<|im_start|>\($0.role.rawValue)\n\($0.text)<|im_end|>\n" }
            .joined()
        + "<|im_start|>assistant\n"
    }
}
