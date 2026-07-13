import Foundation

/// One turn in a conversation. Roles mirror the common chat-template scheme.
public enum ChatRole: String, Codable, Sendable {
    case system, user, assistant
}

public struct ChatMessage: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let role: ChatRole
    public var text: String
    public let createdAt: Date

    public init(id: UUID = UUID(), role: ChatRole, text: String, createdAt: Date = Date()) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
    }
}

/// Sampling parameters. Kept minimal and backend-agnostic.
public struct SamplingParameters: Codable, Sendable, Equatable {
    public var temperature: Double
    public var topP: Double
    public var maxOutputTokens: Int
    public var seed: UInt64?

    public init(temperature: Double = 0.7, topP: Double = 0.95,
                maxOutputTokens: Int = 512, seed: UInt64? = nil) {
        self.temperature = temperature
        self.topP = topP
        self.maxOutputTokens = maxOutputTokens
        self.seed = seed
    }
}

/// An immutable inference request. Carries the conversation plus the profile
/// the governor approved for it. `Sendable` so it can be handed to the engine
/// actor without copies of mutable state.
public struct InferenceRequest: Sendable, Identifiable {
    public let id: UUID
    public let messages: [ChatMessage]
    public let sampling: SamplingParameters
    public let profile: InferenceProfile

    public init(id: UUID = UUID(), messages: [ChatMessage],
                sampling: SamplingParameters, profile: InferenceProfile) {
        self.id = id
        self.messages = messages
        self.sampling = sampling
        self.profile = profile
    }
}

/// A streamed token plus lightweight running stats. Emitted by the engine's
/// `AsyncThrowingStream`. `isFinal` marks the terminating element.
public struct InferenceToken: Sendable, Equatable {
    public let text: String
    public let index: Int
    public let isFinal: Bool

    public init(text: String, index: Int, isFinal: Bool) {
        self.text = text
        self.index = index
        self.isFinal = isFinal
    }
}

/// Terminal metrics for a completed (or cancelled) inference. Fed to telemetry.
public struct InferenceMetrics: Sendable, Equatable {
    public let requestID: UUID
    public let modelID: String
    public let modelVersion: String
    public let backend: InferenceBackend
    public let promptTokens: Int
    public let generatedTokens: Int
    public let timeToFirstTokenMs: Double
    public let totalDurationMs: Double
    public let peakMemoryBytes: UInt64
    public let finishReason: FinishReason

    public var tokensPerSecond: Double {
        guard totalDurationMs > 0 else { return 0 }
        return Double(generatedTokens) / (totalDurationMs / 1000.0)
    }

    public init(requestID: UUID, modelID: String, modelVersion: String, backend: InferenceBackend,
                promptTokens: Int, generatedTokens: Int, timeToFirstTokenMs: Double,
                totalDurationMs: Double, peakMemoryBytes: UInt64, finishReason: FinishReason) {
        self.requestID = requestID
        self.modelID = modelID
        self.modelVersion = modelVersion
        self.backend = backend
        self.promptTokens = promptTokens
        self.generatedTokens = generatedTokens
        self.timeToFirstTokenMs = timeToFirstTokenMs
        self.totalDurationMs = totalDurationMs
        self.peakMemoryBytes = peakMemoryBytes
        self.finishReason = finishReason
    }
}

public enum FinishReason: String, Sendable, Equatable {
    case completed          // hit natural stop / EOS
    case maxTokens          // hit output cap
    case cancelled          // user or governor cancelled
    case timeout
    case error
}
