import Foundation
import CryptoKit
import os

/// Composition root / dependency-injection container. Builds every service once
/// with correct wiring and exposes the handful the UI needs. Nothing above the
/// UI layer references concrete infrastructure except here.
///
/// `AppShell` is a `@MainActor` observable so SwiftUI can hold it in `@State`
/// and observe async-loaded values (capability, active model, settings).
@MainActor
public final class AppShell: ObservableObject {

    // Exposed to UI
    @Published public private(set) var capability: DeviceCapability?
    @Published public private(set) var activeModel: InstalledModel?
    @Published public private(set) var settings: AppSettings = .default
    @Published public private(set) var updatePhase: ModelUpdateCoordinator.Phase = .idle
    /// Non-error, informational outcome of the last update check (e.g. "up to
    /// date" / "no compatible model"). Errors surface through `updatePhase`.
    @Published public private(set) var updateNotice: String?
    @Published public private(set) var startupError: String?
    /// Catalog models this device can run, for the manual selection screen.
    /// Populated by `loadAvailableModels()`; empty until then.
    @Published public private(set) var availableModels: [ModelManifest] = []

    // Services
    public let scheduler: InferenceScheduler
    public let updateCoordinator: ModelUpdateCoordinator
    public let registry: ModelRegistry
    public let telemetry: TelemetryManager
    private let detector: DeviceCapabilityDetector
    private let store: ModelStore
    private let settingsStore: SettingsStore
    private let memoryMonitor: SystemMemoryMonitor
    private let logger = Logger(subsystem: "com.edgemind", category: "shell")

    public init(configuration: Configuration = .default) {
        let fm = FileManager.default
        let support = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                   appropriateFor: nil, create: true))
            ?? fm.temporaryDirectory
        let root = support.appendingPathComponent("EdgeMind", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)

        let telemetryDir = root.appendingPathComponent("telemetry", isDirectory: true)
        try? fm.createDirectory(at: telemetryDir, withIntermediateDirectories: true)

        // Security: pinned key + per-install metadata key from Keychain.
        let secretStore = KeychainSecretStore()
        let metadataKey = (try? SecurityManager.provisionMetadataKey(in: secretStore))
            ?? SymmetricKey(size: .bits256)
        let security = (try? SecurityManager(
            trustedPublicKeyRaw: configuration.trustedPublicKey,
            metadataKeyProvider: { metadataKey })) ?? SecurityManager.disabled(metadataKey: metadataKey)

        // Monitors.
        let power = SystemPowerModeProvider()
        let thermal = SystemThermalMonitor()
        let battery = SystemBatteryMonitor()
        let memory = SystemMemoryMonitor()
        self.memoryMonitor = memory

        self.detector = DeviceCapabilityDetector(powerMode: power)
        self.telemetry = TelemetryManager(directory: telemetryDir)
        self.settingsStore = UserDefaultsSettingsStore()

        let governor = PerformanceGovernor(thermal: thermal, battery: battery, memory: memory, power: power)
        let engineFactory = InferenceEngineFactory.production()
        self.scheduler = InferenceScheduler(governor: governor, engineFactory: engineFactory,
                                            telemetry: telemetry, memory: memory)

        self.store = ModelStore(root: root.appendingPathComponent("models"), security: security)
        self.registry = ModelRegistry(catalogURL: configuration.catalogURL,
                                      cacheDirectory: root, security: security)
        let downloader = ModelDownloader(stagingDirectory: root.appendingPathComponent("staging"))
        let verifier = ModelVerifier(security: security)
        self.updateCoordinator = ModelUpdateCoordinator(
            registry: registry, downloader: downloader, verifier: verifier, store: store,
            engineFactory: engineFactory, telemetry: telemetry)
    }

    /// Bootstrap: load settings, detect the device, load the active model.
    public func start() async {
        settings = await settingsStore.load()
        let cap = detector.detect()
        capability = cap
        do {
            try await store.prepare()
            activeModel = try await store.activeModel()
        } catch {
            startupError = (error as? EdgeMindError)?.userMessage ?? "Storage unavailable."
        }
        logger.log("started tier=\(cap.tier.displayName, privacy: .public) score=\(cap.score)")
    }

    public func updateSettings(_ new: AppSettings) async {
        settings = new
        await settingsStore.save(new)
    }

    /// Refresh capability (dynamic signals like thermal/battery change often).
    public func refreshCapability() {
        capability = detector.detect()
    }

    /// Check catalog and, if a newer eligible model exists, update to it.
    public func checkForUpdates(auto: Bool) async {
        guard let cap = capability else { return }
        updateNotice = nil
        do {
            _ = try await registry.refresh()
            let candidate: ModelManifest?
            if let installed = activeModel {
                candidate = await registry.updateCandidate(for: installed, capability: cap)
            } else {
                candidate = await registry.recommendedModel(for: cap)
            }
            guard let manifest = candidate else {
                // Reached the catalog fine — there just isn't a newer/eligible model.
                updateNotice = activeModel == nil
                    ? "No compatible model for this device is listed in the catalog."
                    : "You're on the latest compatible model."
                updatePhase = .idle
                return
            }
            if auto && !settings.autoUpdateModels { return }
            try await performUpdate(to: manifest, capability: cap)
        } catch let error as EdgeMindError {
            // Surface the real reason. Registry failures throw before the
            // coordinator runs, so its phase is still `.idle`; use the error.
            updatePhase = .failed(error)
            logger.error("update check failed: \(String(describing: error), privacy: .public)")
        } catch {
            updatePhase = .failed(.manifestUnavailable(reason: error.localizedDescription))
            logger.error("update check failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Refresh the catalog and publish the models this device can run, for the
    /// manual selection screen. Sits alongside auto-recommend — it never
    /// installs anything by itself. Errors surface through `updatePhase`.
    public func loadAvailableModels() async {
        guard let cap = capability else { return }
        do {
            let catalog = try await registry.refresh()
            availableModels = await registry.eligibleModels(for: cap, in: catalog)
        } catch let error as EdgeMindError {
            updatePhase = .failed(error)
            logger.error("load models failed: \(String(describing: error), privacy: .public)")
        } catch {
            updatePhase = .failed(.manifestUnavailable(reason: error.localizedDescription))
        }
    }

    /// User-driven install of a specific catalog model (manual override). Runs
    /// the same verified download→verify→smoke-test→promote pipeline as
    /// auto-update. Errors surface through `updatePhase`.
    public func installModel(_ manifest: ModelManifest) async {
        guard let cap = capability else { return }
        updateNotice = nil
        do {
            try await performUpdate(to: manifest, capability: cap)
        } catch let error as EdgeMindError {
            updatePhase = .failed(error)
            logger.error("install failed: \(String(describing: error), privacy: .public)")
        } catch {
            updatePhase = .failed(.manifestUnavailable(reason: error.localizedDescription))
        }
    }

    /// Shared install step used by both auto-update and manual selection.
    private func performUpdate(to manifest: ModelManifest, capability cap: DeviceCapability) async throws {
        let profile = ProfileSelector.profile(for: cap, settings: settings)
        try await updateCoordinator.update(to: manifest, profile: profile, snapshot: cap.snapshot)
        activeModel = try await store.activeModel()
        updatePhase = await updateCoordinator.phase
    }

    /// Called on backgrounding / memory warnings to free the loaded model.
    public func releaseResources() async {
        await scheduler.unloadEngine()
    }

    public struct Configuration: Sendable {
        public let catalogURL: URL
        public let trustedPublicKey: Data   // 32-byte Ed25519 public key, pinned
        public init(catalogURL: URL, trustedPublicKey: Data) {
            self.catalogURL = catalogURL
            self.trustedPublicKey = trustedPublicKey
        }
        /// Default config: reads the signed catalog bundled with the app (a
        /// `file://` URL — no catalog server needed) and pins the key that
        /// signed it. Regenerate both with `Scripts/make-bundled-catalog.swift`.
        public static let `default` = Configuration(
            catalogURL: Bundle.module.url(forResource: "catalog", withExtension: "json")
                ?? URL(string: "https://models.edgemind.example/catalog.json")!,
            trustedPublicKey: Data(base64Encoded: "L1e+shDH1HjFJEsYu3QQObxLxTQgYfOo/XLPGhGEeFs=")!)

        #if DEBUG
        /// Local integration config: points at a `python3 -m http.server 8080`
        /// serving `/tmp/serve/{catalog.json,*.gguf}`. The pinned key is the
        /// public half of the ephemeral key produced by
        /// `Scripts/make-test-catalog.swift` when it signed that catalog.
        public static let localTest = Configuration(
            catalogURL: URL(string: "http://127.0.0.1:8080/catalog.json")!,
            trustedPublicKey: Data(base64Encoded: "xzX45zL/nHHh23ZmMrMfBII0nApI2DsHRot0ngJZWWw=")!)
        #endif
    }
}

extension SecurityManager {
    /// A no-verify fallback used only if key provisioning fails at launch, so
    /// the app still runs offline with the existing installed model. It cannot
    /// promote unsigned updates because signature checks will fail closed.
    static func disabled(metadataKey: SymmetricKey) -> SecurityManager {
        // Use a random key: signature checks will simply never pass, which is
        // the safe failure mode (no unverified model can be promoted).
        let raw = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        return (try? SecurityManager(trustedPublicKeyRaw: raw, metadataKeyProvider: { metadataKey }))!
    }
}
