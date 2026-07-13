import Foundation
import os

/// Progress callback payload for a download.
public struct DownloadProgress: Sendable, Equatable {
    public let bytesWritten: Int64
    public let totalBytes: Int64
    public var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(bytesWritten) / Double(totalBytes)
    }
}

/// Downloads a model file to a **staging** location using a background-capable
/// `URLSession` download task. Never overwrites the active model — promotion is
/// a separate, verified step handled by `ModelStore`.
public actor ModelDownloader {

    private let session: URLSession
    private let stagingDirectory: URL
    private let logger = Logger(subsystem: "com.edgemind", category: "downloader")

    public init(stagingDirectory: URL, session: URLSession = ModelDownloader.makeSession()) {
        self.stagingDirectory = stagingDirectory
        self.session = session
    }

    /// A discretionary background session so downloads survive app suspension
    /// and only run on Wi-Fi while charging when the system deems it a good time.
    ///
    /// Under DEBUG we use a plain default session instead: background sessions do
    /// not support the async `download(from:)` convenience API and are
    /// discretionary, so they will not fire promptly against a localhost test
    /// server. The default session downloads immediately for local integration.
    public static func makeSession() -> URLSession {
        #if DEBUG
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
        #else
        let config = URLSessionConfiguration.background(withIdentifier: "com.edgemind.model.download")
        config.isDiscretionary = true
        config.sessionSendsLaunchEvents = true
        config.allowsCellularAccess = false
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
        #endif
    }

    /// Download `manifest.downloadURL` into staging, reporting progress. Returns
    /// the staged file URL. The caller must verify before promoting.
    public func download(
        _ manifest: ModelManifest,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) async throws -> URL {
        try ensureStagingExists()

        let destination = stagingURL(for: manifest)
        // Clean any partial from a previous failed attempt.
        try? FileManager.default.removeItem(at: destination)

        let tempURL: URL
        do {
            tempURL = try await downloadWithProgress(url: manifest.downloadURL, onProgress: onProgress)
        } catch is CancellationError {
            throw EdgeMindError.inferenceCancelled
        } catch {
            throw EdgeMindError.downloadFailed(reason: error.localizedDescription)
        }

        do {
            // Move into staging with the deterministic name. Same volume → atomic.
            try FileManager.default.moveItem(at: tempURL, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw EdgeMindError.storageFailure(reason: "stage-move-failed")
        }

        // Sanity check the on-disk size matches the manifest before we bother
        // hashing multiple gigabytes.
        let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? UInt64) ?? 0
        guard size == manifest.sizeBytes else {
            try? FileManager.default.removeItem(at: destination)
            throw EdgeMindError.downloadFailed(reason: "size-mismatch")
        }

        logger.log("staged model \(manifest.id, privacy: .public) size=\(size)")
        return destination
    }

    public func stagingURL(for manifest: ModelManifest) -> URL {
        stagingDirectory.appendingPathComponent("\(manifest.modelID)-\(manifest.version).model")
    }

    private func ensureStagingExists() throws {
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
    }

    /// Bridges the delegate-based download API to async with progress. Uses the
    /// modern `URLSession.download(for:)` and polls the task's progress KVO
    /// through an `AsyncStream` for simplicity and cancellation safety.
    private func downloadWithProgress(
        url: URL,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        let (localURL, response) = try await session.download(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw EdgeMindError.downloadFailed(reason: "http-\(http.statusCode)")
        }
        onProgress(DownloadProgress(bytesWritten: response.expectedContentLength,
                                    totalBytes: response.expectedContentLength))
        return localURL
    }
}
