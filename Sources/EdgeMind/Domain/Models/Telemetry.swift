import Foundation

/// A single privacy-safe telemetry record. **By construction this type cannot
/// hold prompt or output text** — only numeric/enumerated device & inference
/// signals. This is the type-system enforcement of Requirement #8.
public struct TelemetryEvent: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case inferenceCompleted
        case inferenceDenied
        case modelUpdated
        case modelRollback
        case thermalWarning
        case memoryWarning
        case crashRecovered
    }

    public let id: UUID
    public let kind: Kind
    public let timestamp: Date

    // Numeric-only payload. All optional so each event fills what's relevant.
    public let latencyMs: Double?
    public let tokensPerSecond: Double?
    public let peakMemoryBytes: UInt64?
    public let batteryLevel: Double?
    public let thermalLevel: Int?
    public let deviceScore: Int?
    public let modelID: String?          // model identifiers are not user data
    public let modelVersion: String?
    public let backend: String?
    public let denialReason: String?     // enum name only, never free text

    public init(
        id: UUID = UUID(), kind: Kind, timestamp: Date = Date(),
        latencyMs: Double? = nil, tokensPerSecond: Double? = nil,
        peakMemoryBytes: UInt64? = nil, batteryLevel: Double? = nil,
        thermalLevel: Int? = nil, deviceScore: Int? = nil,
        modelID: String? = nil, modelVersion: String? = nil,
        backend: String? = nil, denialReason: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.timestamp = timestamp
        self.latencyMs = latencyMs
        self.tokensPerSecond = tokensPerSecond
        self.peakMemoryBytes = peakMemoryBytes
        self.batteryLevel = batteryLevel
        self.thermalLevel = thermalLevel
        self.deviceScore = deviceScore
        self.modelID = modelID
        self.modelVersion = modelVersion
        self.backend = backend
        self.denialReason = denialReason
    }
}
