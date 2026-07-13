import XCTest
import CryptoKit
@testable import EdgeMind

final class ModelStoreTests: XCTestCase {

    private var root: URL!
    private var security: SecurityManager!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("store-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let signKey = Curve25519.Signing.PrivateKey()
        // Stable per-test metadata key (production reads a fixed key from the
        // Keychain); a fresh key per call would fail AES-GCM authentication.
        let metaKey = SymmetricKey(size: .bits256)
        security = try SecurityManager(trustedPublicKeyRaw: signKey.publicKey.rawRepresentation,
                                       metadataKeyProvider: { metaKey })
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Create a staged file with fixed contents so install can move it.
    private func stage(_ name: String) throws -> URL {
        let dir = root.appendingPathComponent("staging")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data("weights-\(name)".utf8).write(to: url)
        return url
    }

    private func manifest(_ version: String) -> ModelManifest {
        ModelManifest(modelID: "m", version: version, displayName: "M", sizeBytes: 12,
                      backend: .coreML, quantization: .q4_k_m, parameterCount: 1_000_000,
                      minDeviceScore: 0, checksumSHA256: String(repeating: "a", count: 64),
                      signatureBase64: "", downloadURL: URL(string: "https://e.com/m")!,
                      rollbackVersion: nil)
    }

    func testInstallDoesNotActivate() async throws {
        let store = ModelStore(root: root, security: security)
        try await store.prepare()
        let staged = try stage("v1")
        let m = manifest("1.0.0")
        _ = try await store.install(stagedFile: staged, manifest: m, verifiedChecksum: m.checksumSHA256)
        let active = try await store.activeModel()
        XCTAssertNil(active, "install must not flip active")
    }

    func testPromoteMakesModelActive() async throws {
        let store = ModelStore(root: root, security: security)
        try await store.prepare()
        let installed = try await store.install(stagedFile: stage("v1"),
                                                manifest: manifest("1.0.0"),
                                                verifiedChecksum: manifest("1.0.0").checksumSHA256)
        try await store.promote(installed)
        let active = try await store.activeModel()
        XCTAssertEqual(active?.manifest.version, "1.0.0")
    }

    func testRollbackRestoresPreviousVersion() async throws {
        let store = ModelStore(root: root, security: security)
        try await store.prepare()

        let v1 = try await store.install(stagedFile: stage("v1"), manifest: manifest("1.0.0"),
                                         verifiedChecksum: manifest("1.0.0").checksumSHA256)
        try await store.promote(v1)

        let v2 = try await store.install(stagedFile: stage("v2"), manifest: manifest("2.0.0"),
                                         verifiedChecksum: manifest("2.0.0").checksumSHA256)
        let previous = try await store.promote(v2)
        XCTAssertEqual(previous?.version, "1.0.0")
        let afterV2 = try await store.activeModel()?.manifest.version
        XCTAssertEqual(afterV2, "2.0.0")

        // Roll back to v1.
        try await store.rollback(to: manifest("1.0.0"))
        let afterRollback = try await store.activeModel()?.manifest.version
        XCTAssertEqual(afterRollback, "1.0.0")
    }

    func testPruneKeepsActiveAndKeepList() async throws {
        let store = ModelStore(root: root, security: security)
        try await store.prepare()
        let v1 = try await store.install(stagedFile: stage("v1"), manifest: manifest("1.0.0"),
                                         verifiedChecksum: "x")
        try await store.promote(v1)
        _ = try await store.install(stagedFile: stage("v2"), manifest: manifest("2.0.0"),
                                    verifiedChecksum: "x")
        _ = try await store.install(stagedFile: stage("v3"), manifest: manifest("3.0.0"),
                                    verifiedChecksum: "x")
        // Keep only v2 explicitly; active (v1) is always kept; v3 should be pruned.
        try await store.pruneVersions(keeping: ["m@2.0.0"])

        let versionsDir = root.appendingPathComponent("versions")
        let remaining = try FileManager.default.contentsOfDirectory(atPath: versionsDir.path).sorted()
        XCTAssertEqual(remaining, ["m-1.0.0", "m-2.0.0"])
    }

    func testActiveModelMetadataIsEncryptedOnDisk() async throws {
        let store = ModelStore(root: root, security: security)
        try await store.prepare()
        let installed = try await store.install(stagedFile: stage("v1"), manifest: manifest("1.0.0"),
                                                verifiedChecksum: "x")
        try await store.promote(installed)
        let metaURL = root.appendingPathComponent("versions/m-1.0.0/metadata.enc")
        let raw = try Data(contentsOf: metaURL)
        // Plaintext version string must not appear in the encrypted blob.
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("1.0.0"))
    }
}
