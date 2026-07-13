import Foundation
import os

/// Fetches the signed model catalog and decides which manifest a given device
/// should run/update to. Network is the *only* thing this touches; all catalog
/// consumers work offline against the last cached copy.
public actor ModelRegistry {

    private let catalogURL: URL
    private let session: URLSession
    private let security: SecurityManager
    private let cacheURL: URL
    private let logger = Logger(subsystem: "com.edgemind", category: "registry")

    private var cachedCatalog: ModelCatalog?

    public init(catalogURL: URL, cacheDirectory: URL,
                security: SecurityManager, session: URLSession = .shared) {
        self.catalogURL = catalogURL
        self.cacheURL = cacheDirectory.appendingPathComponent("catalog.json")
        self.security = security
        self.session = session
        self.cachedCatalog = Self.loadCache(from: cacheURL)
    }

    /// Return the cached catalog immediately (offline-first). Never throws.
    public func cached() -> ModelCatalog? { cachedCatalog }

    /// Fetch a fresh catalog over HTTPS. Each manifest's signature is verified
    /// individually before it is trusted; unsigned/forged entries are dropped.
    @discardableResult
    public func refresh() async throws -> ModelCatalog {
        let data: Data
        if catalogURL.isFileURL {
            // Bundled/static catalog: URLSession data tasks reject file:// URLs,
            // so read it directly. Still fully signature-verified below.
            do {
                data = try Data(contentsOf: catalogURL)
            } catch {
                throw EdgeMindError.manifestUnavailable(reason: error.localizedDescription)
            }
        } else {
            var request = URLRequest(url: catalogURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 20

            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                throw EdgeMindError.manifestUnavailable(reason: error.localizedDescription)
            }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw EdgeMindError.manifestUnavailable(reason: "bad-status")
            }
        }

        let decoded: ModelCatalog
        do {
            decoded = try JSONDecoder.edgeMind.decode(ModelCatalog.self, from: data)
        } catch {
            throw EdgeMindError.manifestUnavailable(reason: "decode-failed")
        }

        // Drop any manifest whose signature doesn't verify against the pinned key.
        let trusted = decoded.models.filter { manifest in
            let ok = security.verifyManifestSignature(manifest)
            if !ok { logger.error("rejecting unsigned/forged manifest \(manifest.id, privacy: .public)") }
            return ok
        }
        let verifiedCatalog = ModelCatalog(schemaVersion: decoded.schemaVersion,
                                           generatedAt: decoded.generatedAt, models: trusted)
        cachedCatalog = verifiedCatalog
        persist(verifiedCatalog)
        return verifiedCatalog
    }

    /// Best eligible manifest for a device: highest-tier model whose
    /// `minDeviceScore` fits, that also fits in estimated memory & free disk.
    public func recommendedModel(for capability: DeviceCapability,
                                 in catalog: ModelCatalog? = nil) -> ModelManifest? {
        let source = (catalog ?? cachedCatalog)?.models ?? []
        return source
            .filter { $0.minDeviceScore <= capability.score }
            .filter { $0.estimatedMemoryBytes < capability.snapshot.totalRAMBytes }
            .filter { $0.sizeBytes < capability.snapshot.freeDiskBytes }
            .max { lhs, rhs in lhs.minDeviceScore < rhs.minDeviceScore }
    }

    /// Every model this device can run (fits score, memory, and free disk),
    /// reduced to the newest version per `modelID` and sorted by tier
    /// descending. Powers the manual model-selection screen.
    public func eligibleModels(for capability: DeviceCapability,
                               in catalog: ModelCatalog? = nil) -> [ModelManifest] {
        let source = (catalog ?? cachedCatalog)?.models ?? []
        var newest: [String: ModelManifest] = [:]
        for manifest in source
        where manifest.minDeviceScore <= capability.score
            && manifest.estimatedMemoryBytes < capability.snapshot.totalRAMBytes
            && manifest.sizeBytes < capability.snapshot.freeDiskBytes {
            if let existing = newest[manifest.modelID],
               SemanticVersion(existing.version) >= SemanticVersion(manifest.version) { continue }
            newest[manifest.modelID] = manifest
        }
        return newest.values.sorted { $0.minDeviceScore > $1.minDeviceScore }
    }

    /// The manifest that a currently-installed model should update to, if a
    /// newer version of the same `modelID` exists and remains eligible.
    public func updateCandidate(for installed: InstalledModel,
                                capability: DeviceCapability) -> ModelManifest? {
        guard let candidate = cachedCatalog?.models
            .filter({ $0.modelID == installed.manifest.modelID })
            .filter({ $0.minDeviceScore <= capability.score })
            .filter({ SemanticVersion($0.version) > SemanticVersion(installed.manifest.version) })
            .max(by: { SemanticVersion($0.version) < SemanticVersion($1.version) })
        else { return nil }
        return candidate
    }

    // MARK: - Cache

    private func persist(_ catalog: ModelCatalog) {
        guard let data = try? JSONEncoder.edgeMind.encode(catalog) else { return }
        try? data.write(to: cacheURL, options: [.atomic, .completeFileProtection])
    }

    private static func loadCache(from url: URL) -> ModelCatalog? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder.edgeMind.decode(ModelCatalog.self, from: data)
    }
}

/// Minimal semantic-version comparison for update decisions.
public struct SemanticVersion: Comparable, Sendable {
    let parts: [Int]
    public init(_ string: String) {
        parts = string.split(separator: ".").map { Int($0) ?? 0 }
    }
    public static func < (l: SemanticVersion, r: SemanticVersion) -> Bool {
        for i in 0..<max(l.parts.count, r.parts.count) {
            let a = i < l.parts.count ? l.parts[i] : 0
            let b = i < r.parts.count ? r.parts[i] : 0
            if a != b { return a < b }
        }
        return false
    }
}

extension JSONDecoder {
    static var edgeMind: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
extension JSONEncoder {
    static var edgeMind: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}
