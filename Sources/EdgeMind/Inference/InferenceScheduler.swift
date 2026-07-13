import Foundation
import os

/// Serializes and supervises inference. It is the only object the UI talks to
/// for generation. Responsibilities:
///   - run every request through the `PerformanceGovernor` first,
///   - enforce concurrency, timeout, and cooperative cancellation,
///   - stream tokens back untouched,
///   - watch memory pressure mid-flight and abort safely,
///   - emit privacy-safe telemetry on completion/denial.
public actor InferenceScheduler {

    private let governor: PerformanceGovernor
    private let engineFactory: InferenceEngineFactory
    private let telemetry: TelemetrySink
    private let memory: MemoryMonitoring
    private let logger = Logger(subsystem: "com.edgemind", category: "scheduler")

    private var activeCount = 0
    private var loadedEngine: (any InferenceEngine)?
    private var loadedModelID: String?

    public init(governor: PerformanceGovernor, engineFactory: InferenceEngineFactory,
                telemetry: TelemetrySink, memory: MemoryMonitoring) {
        self.governor = governor
        self.engineFactory = engineFactory
        self.telemetry = telemetry
        self.memory = memory
    }

    /// Run an inference. Returns a token stream. Safety gating happens *before*
    /// the first token; if denied, the stream finishes by throwing the mapped
    /// `EdgeMindError` (whose `userMessage` the UI shows).
    public func run(
        messages: [ChatMessage],
        model: InstalledModel,
        capability: DeviceCapability,
        settings: AppSettings
    ) -> AsyncThrowingStream<InferenceToken, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.execute(messages: messages, model: model, capability: capability,
                                   settings: settings, continuation: continuation)
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason { task.cancel() }
            }
        }
    }

    private func execute(
        messages: [ChatMessage],
        model: InstalledModel,
        capability: DeviceCapability,
        settings: AppSettings,
        continuation: AsyncThrowingStream<InferenceToken, Error>.Continuation
    ) async {
        let baseProfile = ProfileSelector.profile(for: capability, settings: settings)

        // 1. Safety gate.
        let decision = await governor.evaluate(
            requested: baseProfile, for: model, capability: capability,
            settings: settings, activeInferences: activeCount)

        guard case .approved = decision.verdict else {
            if case let .denied(error) = decision.verdict {
                await telemetry.record(TelemetryEvent(
                    kind: .inferenceDenied, thermalLevel: decision.thermal.rawValue,
                    deviceScore: capability.score, modelID: model.manifest.modelID,
                    denialReason: String(describing: error)))
                continuation.finish(throwing: error)
            }
            return
        }
        let profile = decision.effectiveProfile

        activeCount += 1
        defer { activeCount -= 1 }

        // 2. Acquire / reuse a loaded engine for this model.
        let engine: any InferenceEngine
        do {
            engine = try await acquireEngine(for: model, profile: profile,
                                             snapshot: capability.snapshot)
        } catch let e as EdgeMindError {
            continuation.finish(throwing: e); return
        } catch {
            continuation.finish(throwing: EdgeMindError.engineUnavailable(backend: model.manifest.backend.rawValue))
            return
        }

        // 3. Build request with the governed profile.
        let sampling = SamplingParameters(temperature: settings.samplingTemperature,
                                          maxOutputTokens: profile.maxOutputTokens)
        let request = InferenceRequest(messages: messages, sampling: sampling, profile: profile)

        let start = DispatchTime.now()
        var firstTokenAt: DispatchTime?
        var generated = 0

        // 4. Race the token stream against a timeout + memory-pressure watchdog.
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in

                // Producer: the engine stream.
                group.addTask {
                    for try await token in await engine.generate(request) {
                        if Task.isCancelled { throw EdgeMindError.inferenceCancelled }
                        if firstTokenAt == nil { firstTokenAt = DispatchTime.now() }
                        if !token.text.isEmpty { generated += 1 }
                        continuation.yield(token)
                        if token.isFinal { return }
                    }
                }

                // Watchdog: timeout.
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(profile.timeoutSeconds) * 1_000_000_000)
                    throw EdgeMindError.inferenceTimedOut(seconds: profile.timeoutSeconds)
                }

                // Watchdog: memory pressure mid-flight → abort safely.
                group.addTask {
                    for await _ in await self.memory.pressureStream {
                        throw EdgeMindError.deniedMemoryPressure
                    }
                }

                // First task to finish/throw wins; cancel the rest.
                try await group.next()
                group.cancelAll()
            }
            continuation.finish()
            await recordCompletion(model: model, profile: profile, start: start,
                                   firstTokenAt: firstTokenAt, generated: generated,
                                   prompt: messages, reason: .completed, capability: capability)
        } catch let error as EdgeMindError {
            // On memory pressure, proactively free the model.
            if case .deniedMemoryPressure = error { await unloadEngine() }
            continuation.finish(throwing: error)
            await recordCompletion(model: model, profile: profile, start: start,
                                   firstTokenAt: firstTokenAt, generated: generated,
                                   prompt: messages, reason: finish(for: error), capability: capability)
        } catch {
            continuation.finish(throwing: EdgeMindError.inferenceCancelled)
        }
    }

    /// Load-or-reuse. If a different model is loaded, unload it first to bound
    /// memory. Engines are lazy: weights only map here.
    private func acquireEngine(for model: InstalledModel, profile: InferenceProfile,
                               snapshot: DeviceSnapshot) async throws -> any InferenceEngine {
        if let engine = loadedEngine, loadedModelID == model.manifest.id, await engine.isLoaded {
            return engine
        }
        await unloadEngine()
        guard let engine = try engineFactory.make(for: model.manifest.backend, snapshot: snapshot) else {
            throw EdgeMindError.engineUnavailable(backend: model.manifest.backend.rawValue)
        }
        try await engine.load(model: model, profile: profile)
        loadedEngine = engine
        loadedModelID = model.manifest.id
        return engine
    }

    /// Free the currently loaded model. Called on memory pressure & backgrounding.
    public func unloadEngine() async {
        if let engine = loadedEngine { await engine.unload() }
        loadedEngine = nil
        loadedModelID = nil
    }

    private func finish(for error: EdgeMindError) -> FinishReason {
        switch error {
        case .inferenceCancelled:   return .cancelled
        case .inferenceTimedOut:    return .timeout
        default:                    return .error
        }
    }

    private func recordCompletion(model: InstalledModel, profile: InferenceProfile,
                                  start: DispatchTime, firstTokenAt: DispatchTime?,
                                  generated: Int, prompt: [ChatMessage],
                                  reason: FinishReason, capability: DeviceCapability) async {
        let now = DispatchTime.now()
        let totalMs = Double(now.uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
        let ttftMs = firstTokenAt.map { Double($0.uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000 } ?? -1
        let promptTokens = prompt.reduce(0) { $0 + max(1, $1.text.count / 4) } // rough estimate
        let peakMem = capability.snapshot.totalRAMBytes - (await memory.availableBytes)
        let metrics = InferenceMetrics(
            requestID: UUID(), modelID: model.manifest.modelID, modelVersion: model.manifest.version,
            backend: model.manifest.backend, promptTokens: promptTokens, generatedTokens: generated,
            timeToFirstTokenMs: ttftMs, totalDurationMs: totalMs, peakMemoryBytes: peakMem,
            finishReason: reason)
        await telemetry.record(TelemetryEvent(
            kind: .inferenceCompleted, latencyMs: totalMs, tokensPerSecond: metrics.tokensPerSecond,
            peakMemoryBytes: peakMem, thermalLevel: capability.snapshot.thermal.rawValue,
            deviceScore: capability.score, modelID: model.manifest.modelID,
            modelVersion: model.manifest.version, backend: model.manifest.backend.rawValue))
    }
}

/// Picks a base profile from capability + user override.
public enum ProfileSelector {
    public static func profile(for capability: DeviceCapability, settings: AppSettings) -> InferenceProfile {
        switch settings.profileOverride {
        case .automatic:       return .baseline(for: capability.tier)
        case .lowSpec:         return .baseline(for: .tiny)
        case .balanced:        return .baseline(for: .medium)
        case .highPerformance: return .baseline(for: min(capability.tier, .highEnd))
        }
    }
}
