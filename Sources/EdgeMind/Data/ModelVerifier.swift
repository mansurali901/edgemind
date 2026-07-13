import Foundation
import os

/// Validates a staged model file before it is allowed anywhere near the active
/// slot. Three gates, in order of cheapness:
///   1. Ed25519 signature of the manifest (cheap, no file read).
///   2. Streaming SHA-256 of the file vs manifest checksum (one file pass).
///   3. Backend smoke inference (loads model, generates a token) — done by the
///      update coordinator since it needs an engine.
public struct ModelVerifier: Sendable {

    private let security: SecurityManager
    private let logger = Logger(subsystem: "com.edgemind", category: "verifier")

    public init(security: SecurityManager) {
        self.security = security
    }

    /// Gates 1 & 2. Throws the precise `EdgeMindError` on the first failure.
    public func verifyIntegrity(of stagedFile: URL, against manifest: ModelManifest) throws {
        // 1. Signature must cover the checksum (binds manifest to file identity).
        guard security.verifyManifestSignature(manifest) else {
            logger.error("signature invalid for \(manifest.id, privacy: .public)")
            throw EdgeMindError.signatureInvalid
        }
        // 2. File contents must hash to the signed checksum.
        try security.verifyChecksum(fileAt: stagedFile, expectedHex: manifest.checksumSHA256)
        logger.log("integrity verified for \(manifest.id, privacy: .public)")
    }
}
