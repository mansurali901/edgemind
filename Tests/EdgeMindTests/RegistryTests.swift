import XCTest
import CryptoKit
@testable import EdgeMind

final class RegistryTests: XCTestCase {

    func testSemanticVersionOrdering() {
        XCTAssertTrue(SemanticVersion("1.2.0") < SemanticVersion("1.10.0"))
        XCTAssertTrue(SemanticVersion("2.0.0") > SemanticVersion("1.9.9"))
        XCTAssertFalse(SemanticVersion("1.0.0") < SemanticVersion("1.0.0"))
    }

    func testRecommendedModelPicksHighestEligible() async throws {
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let signKey = Curve25519.Signing.PrivateKey()
        let security = try SecurityManager(trustedPublicKeyRaw: signKey.publicKey.rawRepresentation,
                                           metadataKeyProvider: { SymmetricKey(size: .bits256) })
        let registry = ModelRegistry(catalogURL: URL(string: "https://e.com/c.json")!,
                                     cacheDirectory: cacheDir, security: security)

        func mk(_ id: String, minScore: Int, params: UInt64) -> ModelManifest {
            ModelManifest(modelID: id, version: "1.0.0", displayName: id, sizeBytes: 1024,
                          backend: .coreML, quantization: .q4_k_m, parameterCount: params,
                          minDeviceScore: minScore, checksumSHA256: "x", signatureBase64: "y",
                          downloadURL: URL(string: "https://e.com/\(id)")!, rollbackVersion: nil)
        }
        let catalog = ModelCatalog(schemaVersion: 1, generatedAt: Date(), models: [
            mk("tiny", minScore: 10, params: 500_000_000),
            mk("mid", minScore: 50, params: 1_000_000_000),
            mk("big", minScore: 90, params: 3_000_000_000)
        ])

        // Device score 60 → "mid" is best eligible (big requires 90).
        let cap = Fixture.capability(score: 60, snapshot: Fixture.snapshot(ram: 8 * 1_073_741_824))
        let pick = await registry.recommendedModel(for: cap, in: catalog)
        XCTAssertEqual(pick?.modelID, "mid")
    }

    func testUpdateCandidateRequiresNewerVersion() async throws {
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let (m10, security, _) = try Fixture.signedManifest(version: "1.0.0", modelID: "phi")
        let registry = ModelRegistry(catalogURL: URL(string: "https://e.com/c.json")!,
                                     cacheDirectory: cacheDir, security: security)
        // No cached catalog with a newer version → no candidate.
        let installed = Fixture.installed(m10)
        let cap = Fixture.capability(score: 80, snapshot: Fixture.snapshot())
        let candidate = await registry.updateCandidate(for: installed, capability: cap)
        XCTAssertNil(candidate)
    }
}
