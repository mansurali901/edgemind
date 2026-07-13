import Foundation
import os

/// On-disk layout owned by the store:
///
///   <root>/
///     active/            -> symlink to a version dir (the live model)
///     versions/
///       <modelID>-<ver>/ model.bin + metadata.enc
///     staging/           (downloader writes here)
///
/// Promotion is atomic: we build a fully-verified version directory, then swap
/// the `active` symlink with `replaceItemAt`. A crash mid-update can never leave
/// a partially-installed active model — the old symlink stays valid until the
/// single atomic swap succeeds. Rollback re-points the symlink at the previous
/// version directory, which we retain until a new update supersedes it.
public actor ModelStore {

    private let root: URL
    private let security: SecurityManager
    private let fm = FileManager.default
    private let logger = Logger(subsystem: "com.edgemind", category: "store")

    private var activePointerURL: URL { root.appendingPathComponent("active") }
    private var versionsDir: URL { root.appendingPathComponent("versions") }

    public init(root: URL, security: SecurityManager) {
        self.root = root
        self.security = security
    }

    public func prepare() throws {
        try fm.createDirectory(at: versionsDir, withIntermediateDirectories: true)
    }

    // MARK: - Active model

    /// The currently active installed model, decrypted from its metadata, or nil.
    public func activeModel() throws -> InstalledModel? {
        guard let versionDir = try resolvedActiveVersionDir() else { return nil }
        let metaURL = versionDir.appendingPathComponent("metadata.enc")
        guard fm.fileExists(atPath: metaURL.path) else { return nil }
        let data = try Data(contentsOf: metaURL)
        let record = try security.decryptMetadata(data, as: StoredRecord.self)
        let modelFile = versionDir.appendingPathComponent("model.bin")
        return InstalledModel(manifest: record.manifest, fileURL: modelFile,
                              installedAt: record.installedAt, verifiedChecksum: record.checksum)
    }

    // MARK: - Install / promote (atomic)

    /// Move a *verified* staged file into a new version directory and write its
    /// encrypted metadata. Does NOT flip `active` — call `promote` after the
    /// smoke test passes. Returns the InstalledModel (not yet active).
    public func install(stagedFile: URL, manifest: ModelManifest,
                        verifiedChecksum: String) throws -> InstalledModel {
        try prepare()
        let versionDir = versionDirectory(for: manifest)
        // Fresh directory; remove any stale remnant of the same version.
        try? fm.removeItem(at: versionDir)
        try fm.createDirectory(at: versionDir, withIntermediateDirectories: true)

        let modelDest = versionDir.appendingPathComponent("model.bin")
        do {
            try fm.moveItem(at: stagedFile, to: modelDest)
        } catch {
            try? fm.removeItem(at: versionDir)
            throw EdgeMindError.storageFailure(reason: "install-move-failed")
        }

        // Apply strong data protection to the weights file.
        try? (modelDest as NSURL).setResourceValue(
            URLFileProtection.completeUntilFirstUserAuthentication,
            forKey: .fileProtectionKey
        )

        let record = StoredRecord(manifest: manifest, installedAt: Date(), checksum: verifiedChecksum)
        let encrypted = try security.encryptMetadata(record)
        let metaURL = versionDir.appendingPathComponent("metadata.enc")
        do {
            try encrypted.write(to: metaURL, options: [.atomic, .completeFileProtection])
        } catch {
            try? fm.removeItem(at: versionDir)
            throw EdgeMindError.storageFailure(reason: "metadata-write-failed")
        }

        return InstalledModel(manifest: manifest, fileURL: modelDest,
                              installedAt: record.installedAt, verifiedChecksum: verifiedChecksum)
    }

    /// Atomically flip `active` to point at this version. The previous active
    /// version is returned so the coordinator can retain it for rollback.
    @discardableResult
    public func promote(_ model: InstalledModel) throws -> ModelManifest? {
        let previous = try? activeModel()?.manifest
        let versionDir = versionDirectory(for: model.manifest)
        guard fm.fileExists(atPath: versionDir.path) else {
            throw EdgeMindError.promotionFailed(reason: "version-dir-missing")
        }

        // Create a fresh symlink at a temp path, then atomically swap it into
        // place with POSIX `rename(2)`. `rename` is atomic and replaces an
        // existing symlink in a single syscall, so a crash can never leave a
        // half-installed pointer: `active` is either the old or the new target.
        let tempPointer = root.appendingPathComponent("active.\(UUID().uuidString).tmp")
        let relativeTarget = "versions/\(versionDir.lastPathComponent)"
        do {
            try? fm.removeItem(at: tempPointer)
            try fm.createSymbolicLink(atPath: tempPointer.path, withDestinationPath: relativeTarget)
        } catch {
            throw EdgeMindError.promotionFailed(reason: "symlink-create-failed")
        }
        let rc = rename(tempPointer.path, activePointerURL.path)
        guard rc == 0 else {
            try? fm.removeItem(at: tempPointer)
            throw EdgeMindError.promotionFailed(reason: "rename-errno-\(errno)")
        }
        logger.log("promoted \(model.manifest.id, privacy: .public) active")
        return previous
    }

    /// Re-point `active` at a retained previous version. Used when a promoted
    /// model later fails validation, or on explicit user rollback.
    public func rollback(to manifest: ModelManifest) throws {
        let versionDir = versionDirectory(for: manifest)
        guard fm.fileExists(atPath: versionDir.path) else {
            throw EdgeMindError.rollbackFailed(reason: "no-retained-version")
        }
        let synthetic = InstalledModel(manifest: manifest,
                                       fileURL: versionDir.appendingPathComponent("model.bin"),
                                       installedAt: Date(), verifiedChecksum: "")
        do {
            try promote(synthetic)
        } catch {
            throw EdgeMindError.rollbackFailed(reason: error.localizedDescription)
        }
        logger.log("rolled back to \(manifest.id, privacy: .public)")
    }

    // MARK: - Cleanup

    /// Delete every installed version except the active one and an explicit
    /// keep-list (e.g. the rollback target). Safe: never touches `active`.
    public func pruneVersions(keeping keep: Set<String>) throws {
        let activeID = try? activeModel()?.manifest.id
        var protected = keep
        if let activeID { protected.insert(activeID) }

        guard let entries = try? fm.contentsOfDirectory(at: versionsDir,
                                                        includingPropertiesForKeys: nil) else { return }
        for dir in entries {
            let id = Self.idFromDirName(dir.lastPathComponent)
            if protected.contains(id) { continue }
            try? fm.removeItem(at: dir)
            logger.log("pruned version \(id, privacy: .public)")
        }
    }

    // MARK: - Helpers

    private func versionDirectory(for manifest: ModelManifest) -> URL {
        versionsDir.appendingPathComponent("\(manifest.modelID)-\(manifest.version)")
    }

    private func resolvedActiveVersionDir() throws -> URL? {
        guard fm.fileExists(atPath: activePointerURL.path) else { return nil }
        let target = try fm.destinationOfSymbolicLink(atPath: activePointerURL.path)
        let resolved = root.appendingPathComponent(target).standardizedFileURL
        return fm.fileExists(atPath: resolved.path) ? resolved : nil
    }

    static func idFromDirName(_ name: String) -> String {
        // "modelID-version" -> "modelID@version"
        guard let dash = name.lastIndex(of: "-") else { return name }
        let model = name[..<dash]
        let ver = name[name.index(after: dash)...]
        return "\(model)@\(ver)"
    }

    /// The encrypted-at-rest metadata record.
    private struct StoredRecord: Codable, Sendable {
        let manifest: ModelManifest
        let installedAt: Date
        let checksum: String
    }
}
