import Foundation
import os

/// Orchestrates the end-to-end, self-healing model update pipeline:
///
///   download(staging) → integrity verify → install(version dir) →
///   smoke inference test → atomic promote → retain previous for rollback →
///   prune old versions
///
/// Every failure mode leaves the previously-active model untouched and live.
/// If a promotion later proves bad, `rollbackActive` restores the prior model.
public actor ModelUpdateCoordinator {

    public enum Phase: Sendable, Equatable {
        case idle
        case downloading(fraction: Double)
        case verifying
        case smokeTesting
        case promoting
        case completed(modelID: String, version: String)
        case failed(EdgeMindError)
    }

    private let registry: ModelRegistry
    private let downloader: ModelDownloader
    private let verifier: ModelVerifier
    private let store: ModelStore
    private let engineFactory: InferenceEngineFactory
    private let telemetry: TelemetrySink
    private let logger = Logger(subsystem: "com.edgemind", category: "update")

    /// The last successfully-active model prior to the current one, retained so
    /// we can roll back. Persisted implicitly by keeping its version dir.
    private var rollbackTarget: ModelManifest?

    public private(set) var phase: Phase = .idle

    public init(registry: ModelRegistry, downloader: ModelDownloader, verifier: ModelVerifier,
                store: ModelStore, engineFactory: InferenceEngineFactory, telemetry: TelemetrySink) {
        self.registry = registry
        self.downloader = downloader
        self.verifier = verifier
        self.store = store
        self.engineFactory = engineFactory
        self.telemetry = telemetry
    }

    /// Install & promote a specific manifest, keeping the current model live
    /// until the new one is fully validated.
    public func update(to manifest: ModelManifest,
                       profile: InferenceProfile,
                       snapshot: DeviceSnapshot) async throws {
        do {
            // Remember what we're replacing, for rollback.
            let current = try await store.activeModel()?.manifest

            // 1. Download to staging.
            phase = .downloading(fraction: 0)
            let staged = try await downloader.download(manifest) { [weak self] progress in
                Task { await self?.setPhase(.downloading(fraction: progress.fraction)) }
            }

            // 2. Verify signature + checksum.
            phase = .verifying
            try verifier.verifyIntegrity(of: staged, against: manifest)

            // 3. Install into a version dir (still not active).
            let installed = try await store.install(stagedFile: staged, manifest: manifest,
                                                    verifiedChecksum: manifest.checksumSHA256)

            // 4. Smoke test with a real engine before promoting.
            phase = .smokeTesting
            guard let engine = try engineFactory.make(for: manifest.backend, snapshot: snapshot) else {
                throw EdgeMindError.engineUnavailable(backend: manifest.backend.rawValue)
            }
            let passed = await engine.smokeTest(model: installed, profile: profile)
            await engine.unload()
            guard passed else {
                // Discard the bad version; active model untouched.
                try? await store.pruneVersions(keeping: current.map { [$0.id] }.map(Set.init) ?? [])
                throw EdgeMindError.smokeTestFailed(reason: "no-token")
            }

            // 5. Atomic promote. Previous manifest becomes rollback target.
            phase = .promoting
            let previous = try await store.promote(installed)
            rollbackTarget = previous ?? current

            // 6. Prune everything except active + rollback target.
            var keep: Set<String> = [manifest.id]
            if let rb = rollbackTarget?.id { keep.insert(rb) }
            try? await store.pruneVersions(keeping: keep)

            phase = .completed(modelID: manifest.modelID, version: manifest.version)
            await telemetry.record(TelemetryEvent(
                kind: .modelUpdated, modelID: manifest.modelID,
                modelVersion: manifest.version, backend: manifest.backend.rawValue))
            logger.log("update complete \(manifest.id, privacy: .public)")

        } catch let error as EdgeMindError {
            phase = .failed(error)
            logger.error("update failed: \(String(describing: error), privacy: .public)")
            throw error
        } catch {
            let mapped = EdgeMindError.downloadFailed(reason: error.localizedDescription)
            phase = .failed(mapped)
            throw mapped
        }
    }

    /// Restore the previously-active model. Used when a promoted model later
    /// misbehaves (e.g. repeated inference crashes detected on next launch).
    public func rollbackActive() async throws {
        guard let target = rollbackTarget else {
            throw EdgeMindError.rollbackFailed(reason: "no-target")
        }
        try await store.rollback(to: target)
        await telemetry.record(TelemetryEvent(
            kind: .modelRollback, modelID: target.modelID, modelVersion: target.version))
        rollbackTarget = nil
    }

    private func setPhase(_ p: Phase) { phase = p }
}
