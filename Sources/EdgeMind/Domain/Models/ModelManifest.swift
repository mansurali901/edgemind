import Foundation

/// Server-published catalog of downloadable models. Fetched over HTTPS, then
/// its signature is verified before any entry is trusted.
public struct ModelCatalog: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let generatedAt: Date
    public let models: [ModelManifest]

    public init(schemaVersion: Int, generatedAt: Date, models: [ModelManifest]) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.models = models
    }
}

/// Describes a single downloadable model version. This is the security- and
/// update-critical record: `checksum` + `signature` make it tamper-evident,
/// `rollbackVersion` enables self-healing, `minDeviceScore` gates eligibility.
public struct ModelManifest: Codable, Sendable, Equatable, Identifiable {
    public let modelID: String            // stable family id, e.g. "phi-3-mini"
    public let version: String            // semver, e.g. "1.4.2"
    public let displayName: String
    public let sizeBytes: UInt64
    public let backend: InferenceBackend
    public let quantization: Quantization
    public let parameterCount: UInt64     // for memory estimation
    public let minDeviceScore: Int        // eligibility gate (0–100)
    public let checksumSHA256: String     // lowercase hex of the model file
    public let signatureBase64: String    // Ed25519 signature over checksum bytes
    public let downloadURL: URL
    public let rollbackVersion: String?   // previous known-good version, if any

    public var id: String { "\(modelID)@\(version)" }

    public init(
        modelID: String, version: String, displayName: String, sizeBytes: UInt64,
        backend: InferenceBackend, quantization: Quantization, parameterCount: UInt64,
        minDeviceScore: Int, checksumSHA256: String, signatureBase64: String,
        downloadURL: URL, rollbackVersion: String?
    ) {
        self.modelID = modelID
        self.version = version
        self.displayName = displayName
        self.sizeBytes = sizeBytes
        self.backend = backend
        self.quantization = quantization
        self.parameterCount = parameterCount
        self.minDeviceScore = minDeviceScore
        self.checksumSHA256 = checksumSHA256
        self.signatureBase64 = signatureBase64
        self.downloadURL = downloadURL
        self.rollbackVersion = rollbackVersion
    }

    /// Estimated peak resident memory (weights + a working-set headroom factor).
    public var estimatedMemoryBytes: UInt64 {
        let weights = Double(parameterCount) * quantization.bytesPerParam
        return UInt64(weights * 1.30) // ~30% headroom for KV cache & activations
    }
}

/// An installed model on disk together with its verified provenance.
public struct InstalledModel: Codable, Sendable, Equatable, Identifiable {
    public let manifest: ModelManifest
    public let fileURL: URL
    public let installedAt: Date
    public let verifiedChecksum: String

    public var id: String { manifest.id }

    public init(manifest: ModelManifest, fileURL: URL, installedAt: Date, verifiedChecksum: String) {
        self.manifest = manifest
        self.fileURL = fileURL
        self.installedAt = installedAt
        self.verifiedChecksum = verifiedChecksum
    }
}
