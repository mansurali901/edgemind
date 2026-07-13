import Foundation
#if canImport(Metal)
import Metal
#endif

/// Shared adapter for Metal-GPU backends — **MLX Swift** and **llama.cpp**.
/// Both are GPU/Metal-accelerated LLM runtimes with the same integration shape
/// (load a GGUF/MLX weights file, run a streaming decode loop), so they share
/// one adapter parameterized by `backend` and a `TokenStreamer`.
///
/// Wiring for production:
///   - llama.cpp: add the `llama` XCFramework, implement `LlamaTokenStreamer`
///     calling `llama_decode` + `llama_sampler_sample` in the `stream` body.
///   - MLX: depend on `mlx-swift`, implement `MLXTokenStreamer` using
///     `MLXLLM`'s generate loop.
public actor GPUBackedInferenceEngine: InferenceEngine {

    public nonisolated let backend: InferenceBackend
    private var streamer: TokenStreaming?
    private let makeStreamer: @Sendable (URL, InferenceProfile) throws -> TokenStreaming
    public private(set) var isLoaded: Bool = false

    /// - Parameter streamerFactory: builds the concrete GGUF/MLX streamer. The
    ///   default throws so an unconfigured build fails loudly.
    public init(
        backend: InferenceBackend,
        streamerFactory: @escaping @Sendable (URL, InferenceProfile) throws -> TokenStreaming = { _, _ in
            throw EdgeMindError.engineUnavailable(backend: "gpu-streamer-not-configured")
        }
    ) {
        self.backend = backend
        self.makeStreamer = streamerFactory
    }

    public nonisolated static func isSupported(on snapshot: DeviceSnapshot) -> Bool {
        #if canImport(Metal)
        // Requires a Metal device. All iOS 16 targets have one; guard anyway.
        return MTLCreateSystemDefaultDevice() != nil
        #else
        return false
        #endif
    }

    public func load(model: InstalledModel, profile: InferenceProfile) async throws {
        do {
            streamer = try makeStreamer(model.fileURL, profile)
            isLoaded = true
        } catch let e as EdgeMindError {
            throw e
        } catch {
            throw EdgeMindError.modelIncompatible(reason: "\(backend.rawValue)-load-failed")
        }
    }

    public func unload() async {
        await streamer?.release()
        streamer = nil
        isLoaded = false
    }

    public func generate(_ request: InferenceRequest) -> AsyncThrowingStream<InferenceToken, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                guard let streamer = self.streamer else {
                    continuation.finish(throwing: EdgeMindError.engineUnavailable(backend: self.backend.rawValue))
                    return
                }
                let prompt = ChatTemplate.render(request.messages)
                var index = 0
                do {
                    for try await piece in streamer.stream(prompt: prompt, sampling: request.sampling) {
                        if Task.isCancelled {
                            continuation.finish(throwing: EdgeMindError.inferenceCancelled); return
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
            let req = InferenceRequest(messages: [ChatMessage(role: .user, text: "ping")],
                                       sampling: SamplingParameters(maxOutputTokens: 4), profile: profile)
            for try await token in generate(req) where !token.text.isEmpty { return true }
            return false
        } catch { return false }
    }
}

/// Concrete GGUF/MLX runtimes conform to this. Kept tiny & `Sendable`-friendly.
public protocol TokenStreaming: Sendable {
    func stream(prompt: String, sampling: SamplingParameters) -> AsyncThrowingStream<String, Error>
    func release() async
}
