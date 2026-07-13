import Foundation
import CryptoKit
@testable import EdgeMind

// MARK: - Deterministic monitor fakes

struct FakeThermal: ThermalMonitoring {
    let level: ThermalLevel
    var current: ThermalLevel { get async { level } }
    var stream: AsyncStream<ThermalLevel> { AsyncStream { $0.finish() } }
}

struct FakeBattery: BatteryMonitoring {
    let level: Double
    let charging: Bool
    var current: (level: Double, isCharging: Bool) { get async { (level, charging) } }
    var stream: AsyncStream<(level: Double, isCharging: Bool)> { AsyncStream { $0.finish() } }
}

struct FakeMemory: MemoryMonitoring {
    let available: UInt64
    let pressure: Bool
    var availableBytes: UInt64 { get async { available } }
    var isUnderPressure: Bool { get async { pressure } }
    var pressureStream: AsyncStream<Void> { AsyncStream { $0.finish() } }
}

struct FakePower: PowerModeProviding {
    let low: Bool
    var isLowPowerModeEnabled: Bool { low }
}

// MARK: - Builders

enum Fixture {

    static func snapshot(
        ram: UInt64 = 6 * 1_073_741_824,
        available: UInt64 = 3 * 1_073_741_824,
        disk: UInt64 = 20 * 1_073_741_824,
        thermal: ThermalLevel = .nominal,
        battery: Double = 0.8,
        charging: Bool = false,
        lowPower: Bool = false,
        cores: Int = 6,
        ne: Bool = true,
        os: Int = 17
    ) -> DeviceSnapshot {
        DeviceSnapshot(modelIdentifier: "iPhoneTest", totalRAMBytes: ram, availableMemoryBytes: available,
                       freeDiskBytes: disk, osMajorVersion: os, hasNeuralEngine: ne,
                       processorCoreCount: cores, thermal: thermal, batteryLevel: battery,
                       isCharging: charging, isLowPowerMode: lowPower)
    }

    static func capability(score: Int, snapshot: DeviceSnapshot) -> DeviceCapability {
        DeviceCapability(score: score, tier: CapabilityScorer.tier(forScore: score), snapshot: snapshot)
    }

    /// Build a signed manifest with a real Ed25519 key pair. Returns the manifest
    /// and the matching `SecurityManager` that will verify it.
    static func signedManifest(
        checksum: String = String(repeating: "a", count: 64),
        minScore: Int = 0,
        params: UInt64 = 1_000_000_000,
        quant: Quantization = .q4_k_m,
        version: String = "1.0.0",
        modelID: String = "test-model"
    ) throws -> (ModelManifest, SecurityManager, Curve25519.Signing.PrivateKey) {
        let key = Curve25519.Signing.PrivateKey()
        let signature = try key.signature(for: Data(checksum.lowercased().utf8))
        let manifest = ModelManifest(
            modelID: modelID, version: version, displayName: "Test",
            sizeBytes: 1024, backend: .coreML, quantization: quant, parameterCount: params,
            minDeviceScore: minScore, checksumSHA256: checksum,
            signatureBase64: signature.base64EncodedString(),
            downloadURL: URL(string: "https://example.com/m.bin")!, rollbackVersion: nil)
        let security = try SecurityManager(
            trustedPublicKeyRaw: key.publicKey.rawRepresentation,
            metadataKeyProvider: { SymmetricKey(size: .bits256) })
        return (manifest, security, key)
    }

    static func installed(_ manifest: ModelManifest) -> InstalledModel {
        InstalledModel(manifest: manifest, fileURL: URL(fileURLWithPath: "/tmp/m.bin"),
                       installedAt: Date(), verifiedChecksum: manifest.checksumSHA256)
    }
}

// MARK: - Telemetry spy

actor TelemetrySpy: TelemetrySink {
    private(set) var events: [TelemetryEvent] = []
    func record(_ event: TelemetryEvent) async { events.append(event) }
    func recentEvents(limit: Int) async -> [TelemetryEvent] { Array(events.suffix(limit)) }
}
