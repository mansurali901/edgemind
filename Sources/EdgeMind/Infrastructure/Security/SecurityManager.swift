import Foundation
import CryptoKit

/// Central cryptography service: streaming SHA-256 of large model files,
/// Ed25519 signature verification of manifests/checksums, and symmetric
/// encryption of on-disk model metadata.
///
/// The trusted public key is pinned in the app (or provisioned via Keychain on
/// first launch) so a compromised catalog server cannot forge model updates.
public struct SecurityManager: Sendable {

    private let trustedPublicKey: Curve25519.Signing.PublicKey
    private let metadataKeyProvider: @Sendable () throws -> SymmetricKey

    /// - Parameters:
    ///   - trustedPublicKeyRaw: 32-byte Ed25519 public key used to verify
    ///     manifest signatures. Ship this pinned in the binary.
    ///   - metadataKeyProvider: supplies the symmetric key for metadata
    ///     encryption. Typically reads a per-install key from the Keychain.
    public init(
        trustedPublicKeyRaw: Data,
        metadataKeyProvider: @escaping @Sendable () throws -> SymmetricKey
    ) throws {
        self.trustedPublicKey = try Curve25519.Signing.PublicKey(rawRepresentation: trustedPublicKeyRaw)
        self.metadataKeyProvider = metadataKeyProvider
    }

    // MARK: - Hashing

    /// Streaming SHA-256 so we never load a multi-GB model into memory to hash
    /// it. Reads in 1 MiB chunks. Returns lowercase hex.
    public func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1_048_576)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Constant-time comparison of the computed vs expected checksum.
    public func verifyChecksum(fileAt url: URL, expectedHex: String) throws {
        let actual = try sha256Hex(ofFileAt: url)
        // Case-insensitive, length-checked, constant-time-ish comparison.
        let a = Array(actual.lowercased().utf8)
        let b = Array(expectedHex.lowercased().utf8)
        guard a.count == b.count else {
            throw EdgeMindError.checksumMismatch(expected: expectedHex, actual: actual)
        }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        guard diff == 0 else {
            throw EdgeMindError.checksumMismatch(expected: expectedHex, actual: actual)
        }
    }

    // MARK: - Signature verification

    /// Verify an Ed25519 signature over arbitrary bytes with the pinned key.
    public func verifySignature(_ signatureBase64: String, over message: Data) -> Bool {
        guard let signature = Data(base64Encoded: signatureBase64) else { return false }
        return trustedPublicKey.isValidSignature(signature, for: message)
    }

    /// Verify that a manifest's signature covers its checksum. The server signs
    /// the UTF-8 bytes of the lowercase hex checksum, binding manifest→file.
    public func verifyManifestSignature(_ manifest: ModelManifest) -> Bool {
        let message = Data(manifest.checksumSHA256.lowercased().utf8)
        return verifySignature(manifest.signatureBase64, over: message)
    }

    // MARK: - Metadata encryption (AES-GCM)

    public func encryptMetadata<T: Encodable>(_ value: T) throws -> Data {
        let key = try metadataKeyProvider()
        let plaintext = try JSONEncoder().encode(value)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw EdgeMindError.integrityViolation(reason: "seal-produced-no-combined")
        }
        return combined
    }

    public func decryptMetadata<T: Decodable>(_ data: Data, as type: T.Type) throws -> T {
        let key = try metadataKeyProvider()
        let box = try AES.GCM.SealedBox(combined: data)
        let plaintext = try AES.GCM.open(box, using: key)
        return try JSONDecoder().decode(T.self, from: plaintext)
    }

    /// Fetch-or-create a per-install AES key stored in the Keychain.
    public static func provisionMetadataKey(in store: SecretStore,
                                            keyName: String = "metadata.aes.key") throws -> SymmetricKey {
        if let existing = try store.secret(for: keyName) {
            return SymmetricKey(data: existing)
        }
        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        try store.setSecret(raw, for: keyName)
        return key
    }
}
