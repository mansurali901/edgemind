import Foundation
import os

// A real llama.cpp backend for the `TokenStreaming` seam consumed by
// `GPUBackedInferenceEngine`.
//
// It is compiled only when the `llama` module is linkable (i.e. you have added
// the prebuilt `llama.xcframework` and enabled the binary target — see
// Package.swift and the README). Until then, `LlamaCppRuntime.isAvailable` is
// `false` and `makeLlamaCppEngine()` returns an engine whose streamer factory
// throws, so an unconfigured build stays green and never fakes output.
//
// API target: the unified llama.cpp C API introduced around build b4000+
// (separate `llama_vocab` handle, `llama_sampler` chain, GGUF weights, Metal
// backend). If you pin an older/newer tag, a few symbol names may differ:
//   * `llama_kv_cache_clear`  → newer builds: `llama_kv_self_clear`
//   * `llama_batch_get_one(tokens, n)` (2-arg) is assumed.
// Both are called out inline where they matter.

#if canImport(llama)
import llama

/// Marker used by `InferenceEngineFactory` to decide whether the llama.cpp
/// backend can be offered on this build.
public enum LlamaCppRuntime {
    public static let isAvailable = true
}

/// One-time process-wide llama.cpp backend init/teardown. `llama_backend_init`
/// must be called exactly once before any model is loaded.
private final class LlamaBackend {
    static let shared = LlamaBackend()
    private init() {
        llama_backend_init()
        // Keep NUMA default; iOS is a single memory domain.
    }
    // Never freed: the backend lives for the whole app lifetime, matching how
    // llama.cpp expects to be used. (Freeing then re-initing per model is
    // wasteful and error-prone.)
}

/// Owns the loaded model + a reusable context + vocab. Not `Sendable` on its
/// own — the streamer serializes every access through a single serial queue,
/// so we vend it as `@unchecked Sendable`.
final class LlamaModelHandle: @unchecked Sendable {

    private let model: OpaquePointer   // llama_model*
    private let ctx: OpaquePointer     // llama_context*
    private let vocab: OpaquePointer   // const llama_vocab*
    private let contextTokens: Int
    private let logger = Logger(subsystem: "com.edgemind", category: "llama")
    private var freed = false

    /// Loads the GGUF at `url` and creates a context sized to the profile.
    /// Throws `EdgeMindError.modelIncompatible` on any failure so the engine
    /// maps it uniformly.
    init(url: URL, profile: InferenceProfile) throws {
        _ = LlamaBackend.shared // ensure backend is initialized

        // --- Model ---
        var mparams = llama_model_default_params()
        // Offload as many layers to the Metal GPU as the governor allows.
        // 0 = CPU only (used when the governor sheds the GPU under heat/battery).
        #if targetEnvironment(simulator)
        // The iOS Simulator cannot run llama.cpp's Metal compute shaders, so any
        // GPU offload makes decode fail. Force CPU-only there.
        mparams.n_gpu_layers = 0
        #else
        mparams.n_gpu_layers = profile.allowGPU ? 999 : 0
        #endif
        mparams.use_mmap = true   // lazy, memory-mapped weights (low RSS)

        guard let loadedModel = url.path.withCString({ cpath in
            llama_model_load_from_file(cpath, mparams)
        }) else {
            throw EdgeMindError.modelIncompatible(reason: "llama-model-load-failed")
        }
        self.model = loadedModel

        guard let v = llama_model_get_vocab(loadedModel) else {
            llama_model_free(loadedModel)
            throw EdgeMindError.modelIncompatible(reason: "llama-vocab-missing")
        }
        self.vocab = v

        // --- Context ---
        let threads = Self.recommendedThreadCount()
        var cparams = llama_context_default_params()
        cparams.n_ctx = UInt32(max(256, profile.maxContextTokens))
        cparams.n_batch = UInt32(min(512, max(64, profile.maxContextTokens)))
        cparams.n_threads = Int32(threads)
        cparams.n_threads_batch = Int32(threads)
        self.contextTokens = Int(cparams.n_ctx)

        guard let c = llama_init_from_model(loadedModel, cparams) else {
            llama_model_free(loadedModel)
            throw EdgeMindError.modelIncompatible(reason: "llama-context-init-failed")
        }
        self.ctx = c
        logger.log("llama model loaded n_ctx=\(self.contextTokens) gpu=\(profile.allowGPU)")
    }

    /// Run a full generation for `prompt`. Chat history is re-rendered each call
    /// (stateless), so we clear the KV cache first and feed the whole prompt.
    /// `emit` is called on each decoded, valid-UTF-8 fragment; `isCancelled`
    /// is polled between tokens for cooperative cancellation.
    func generate(
        prompt: String,
        sampling: SamplingParameters,
        isCancelled: () -> Bool,
        emit: (String) -> Void
    ) throws {
        guard !freed else { throw EdgeMindError.engineUnavailable(backend: "llamaCpp") }

        // Reset conversation state (llama.cpp b4999 API).
        llama_kv_self_clear(ctx)

        // --- Tokenize the prompt (with BOS/special tokens). ---
        var tokens = try tokenize(prompt, addSpecial: true)
        // Leave room for the response inside the context window.
        let maxNew = max(1, min(sampling.maxOutputTokens, contextTokens - 8))
        if tokens.count > contextTokens - maxNew {
            tokens.removeFirst(tokens.count - (contextTokens - maxNew))
        }
        guard !tokens.isEmpty else { throw EdgeMindError.modelIncompatible(reason: "empty-prompt") }

        // --- Decode the prompt in one batch. ---
        let promptOK = tokens.withUnsafeMutableBufferPointer { buf -> Bool in
            let batch = llama_batch_get_one(buf.baseAddress, Int32(buf.count))
            return llama_decode(ctx, batch) == 0
        }
        guard promptOK else { throw EdgeMindError.modelIncompatible(reason: "llama-prompt-decode-failed") }

        // --- Build a sampler chain for this request. ---
        let sampler = makeSampler(sampling)
        defer { llama_sampler_free(sampler) }

        // --- Token-by-token decode loop. ---
        var pendingBytes: [UInt8] = []
        var produced = 0
        var nPast = tokens.count

        while produced < maxNew && nPast < contextTokens {
            if isCancelled() { break }

            let next = llama_sampler_sample(sampler, ctx, -1)
            if llama_vocab_is_eog(vocab, next) { break }

            // Accumulate raw bytes and emit only complete UTF-8 sequences so we
            // never surface a broken multi-byte character mid-stream.
            pendingBytes.append(contentsOf: pieceBytes(for: next))
            let fragment = drainValidUTF8(&pendingBytes)
            if !fragment.isEmpty { emit(fragment) }

            // Feed the sampled token back to advance the KV cache.
            var one = next
            let stepOK = withUnsafeMutablePointer(to: &one) { ptr -> Bool in
                let batch = llama_batch_get_one(ptr, 1)
                return llama_decode(ctx, batch) == 0
            }
            if !stepOK { break }

            produced += 1
            nPast += 1
        }

        // Flush any residual bytes (best-effort; replaces invalid with U+FFFD).
        if !pendingBytes.isEmpty {
            emit(String(decoding: pendingBytes, as: UTF8.self))
        }
    }

    func free() {
        guard !freed else { return }
        freed = true
        llama_free(ctx)
        llama_model_free(model)
    }

    // MARK: - Helpers

    private func makeSampler(_ s: SamplingParameters) -> UnsafeMutablePointer<llama_sampler> {
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())
        if s.temperature <= 0 {
            // Deterministic greedy decoding.
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_top_k(40))
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(Float(s.topP), 1))
            llama_sampler_chain_add(chain, llama_sampler_init_temp(Float(s.temperature)))
            let seed = s.seed.map { UInt32(truncatingIfNeeded: $0) } ?? 0xFFFF_FFFF // LLAMA_DEFAULT_SEED
            llama_sampler_chain_add(chain, llama_sampler_init_dist(seed))
        }
        return chain!
    }

    private func tokenize(_ text: String, addSpecial: Bool) throws -> [llama_token] {
        let bytes = Array(text.utf8)
        var capacity = Int32(bytes.count + 8)
        var tokens = [llama_token](repeating: 0, count: Int(capacity))
        var count = text.withCString { cstr in
            llama_tokenize(vocab, cstr, Int32(bytes.count), &tokens, capacity, addSpecial, true)
        }
        if count < 0 {
            // Buffer too small: llama returns the negative required size.
            capacity = -count
            tokens = [llama_token](repeating: 0, count: Int(capacity))
            count = text.withCString { cstr in
                llama_tokenize(vocab, cstr, Int32(bytes.count), &tokens, capacity, addSpecial, true)
            }
        }
        guard count >= 0 else { throw EdgeMindError.modelIncompatible(reason: "llama-tokenize-failed") }
        return Array(tokens.prefix(Int(count)))
    }

    private func pieceBytes(for token: llama_token) -> [UInt8] {
        var buf = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        if n < 0 {
            buf = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        }
        guard n > 0 else { return [] }
        return buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }
    }

    /// Consume and return the longest valid-UTF-8 prefix of `pending`, leaving
    /// any trailing incomplete multi-byte sequence for the next token.
    private func drainValidUTF8(_ pending: inout [UInt8]) -> String {
        var consumed = 0
        var out: [UInt8] = []
        while consumed < pending.count {
            let lead = pending[consumed]
            let width: Int
            if lead < 0x80 { width = 1 }
            else if lead & 0xE0 == 0xC0 { width = 2 }
            else if lead & 0xF0 == 0xE0 { width = 3 }
            else if lead & 0xF8 == 0xF0 { width = 4 }
            else { width = 1 } // invalid lead byte: pass through, don't stall
            if consumed + width > pending.count { break } // incomplete: wait
            out.append(contentsOf: pending[consumed..<consumed + width])
            consumed += width
        }
        if consumed > 0 { pending.removeFirst(consumed) }
        return String(decoding: out, as: UTF8.self)
    }

    private static func recommendedThreadCount() -> Int {
        // Use the performance cores, leaving headroom for the OS/UI.
        max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 2))
    }
}

/// `TokenStreaming` adapter over `LlamaModelHandle`. All model access runs on a
/// dedicated serial queue; `release()` frees the handle on that same queue so a
/// mid-flight decode can never use freed pointers (guards use-after-free when
/// the scheduler unloads on memory pressure).
public final class LlamaCppTokenStreamer: TokenStreaming, @unchecked Sendable {

    private let handle: LlamaModelHandle
    private let queue = DispatchQueue(label: "com.edgemind.llama.stream")
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    public init(url: URL, profile: InferenceProfile) throws {
        self.handle = try LlamaModelHandle(url: url, profile: profile)
    }

    public func stream(prompt: String, sampling: SamplingParameters) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            cancelled.withLock { $0 = false }
            queue.async { [handle, cancelled] in
                do {
                    try handle.generate(
                        prompt: prompt,
                        sampling: sampling,
                        isCancelled: { cancelled.withLock { $0 } },
                        emit: { continuation.yield($0) })
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { [cancelled] _ in
                cancelled.withLock { $0 = true }
            }
        }
    }

    public func release() async {
        cancelled.withLock { $0 = true }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            // Serialized after any in-flight generate on the same queue.
            queue.async { [handle] in
                handle.free()
                cont.resume()
            }
        }
    }
}

/// Build a llama.cpp-backed engine wired to the real streamer.
public func makeLlamaCppEngine() -> GPUBackedInferenceEngine {
    GPUBackedInferenceEngine(backend: .llamaCpp) { url, profile in
        try LlamaCppTokenStreamer(url: url, profile: profile)
    }
}

#else

/// Fallback when the `llama` module isn't linked into this build.
public enum LlamaCppRuntime {
    public static let isAvailable = false
}

/// Returns an engine whose streamer factory throws, so selecting llama.cpp on a
/// build without the framework fails loudly instead of pretending to work.
public func makeLlamaCppEngine() -> GPUBackedInferenceEngine {
    GPUBackedInferenceEngine(backend: .llamaCpp)
}

#endif
