import XCTest
import CryptoKit
@testable import EdgeMind

final class SecurityTests: XCTestCase {

    private func tempFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        return url
    }

    func testStreamingSHA256MatchesCryptoKit() throws {
        let key = Curve25519.Signing.PrivateKey()
        let security = try SecurityManager(trustedPublicKeyRaw: key.publicKey.rawRepresentation,
                                           metadataKeyProvider: { SymmetricKey(size: .bits256) })
        let payload = Data((0..<5_000_000).map { UInt8($0 & 0xff) }) // ~5MB, forces chunking
        let url = try tempFile(payload)
        defer { try? FileManager.default.removeItem(at: url) }

        let expected = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let actual = try security.sha256Hex(ofFileAt: url)
        XCTAssertEqual(actual, expected)
        XCTAssertNoThrow(try security.verifyChecksum(fileAt: url, expectedHex: expected))
    }

    func testChecksumMismatchThrows() throws {
        let key = Curve25519.Signing.PrivateKey()
        let security = try SecurityManager(trustedPublicKeyRaw: key.publicKey.rawRepresentation,
                                           metadataKeyProvider: { SymmetricKey(size: .bits256) })
        let url = try tempFile(Data("hello".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try security.verifyChecksum(fileAt: url, expectedHex: String(repeating: "0", count: 64)))
    }

    func testValidManifestSignatureAccepted() throws {
        let (manifest, security, _) = try Fixture.signedManifest()
        XCTAssertTrue(security.verifyManifestSignature(manifest))
    }

    func testForgedManifestSignatureRejected() throws {
        let (manifest, _, _) = try Fixture.signedManifest()
        // Verify with a DIFFERENT trusted key → must fail.
        let attacker = Curve25519.Signing.PrivateKey()
        let security = try SecurityManager(trustedPublicKeyRaw: attacker.publicKey.rawRepresentation,
                                           metadataKeyProvider: { SymmetricKey(size: .bits256) })
        XCTAssertFalse(security.verifyManifestSignature(manifest))
    }

    func testMetadataRoundTripEncryption() throws {
        let key = SymmetricKey(size: .bits256)
        let signKey = Curve25519.Signing.PrivateKey()
        let security = try SecurityManager(trustedPublicKeyRaw: signKey.publicKey.rawRepresentation,
                                           metadataKeyProvider: { key })
        struct Payload: Codable, Equatable { let a: Int; let b: String }
        let original = Payload(a: 42, b: "secret")
        let sealed = try security.encryptMetadata(original)
        XCTAssertNotEqual(sealed, try JSONEncoder().encode(original)) // actually encrypted
        let restored = try security.decryptMetadata(sealed, as: Payload.self)
        XCTAssertEqual(restored, original)
    }
}
