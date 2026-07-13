import Foundation
import os

/// Local-first, crash-safe telemetry. Events are numeric-only (`TelemetryEvent`
/// cannot carry prompt/output text), appended to a rolling on-disk buffer via
/// atomic writes, and mirrored to `os.Logger` for Instruments/Console.
///
/// Upload is *not* implemented here on purpose: enabling it is a deliberate,
/// separate integration. Even if added, it can only ever send `TelemetryEvent`s.
public actor TelemetryManager: TelemetrySink {

    private let fileURL: URL
    private let maxEvents: Int
    private var buffer: [TelemetryEvent]
    private let logger = Logger(subsystem: "com.edgemind", category: "telemetry")

    public init(directory: URL, maxEvents: Int = 500) {
        self.fileURL = directory.appendingPathComponent("telemetry.json")
        self.maxEvents = maxEvents
        self.buffer = Self.loadInitial(from: fileURL)
    }

    public func record(_ event: TelemetryEvent) async {
        buffer.append(event)
        if buffer.count > maxEvents {
            buffer.removeFirst(buffer.count - maxEvents)
        }
        logMirror(event)
        persist()
    }

    public func recentEvents(limit: Int) async -> [TelemetryEvent] {
        Array(buffer.suffix(limit).reversed())
    }

    // MARK: - Persistence (atomic, crash-safe)

    private func persist() {
        do {
            let data = try JSONEncoder().encode(buffer)
            // Atomic write: never leaves a half-written file after a crash.
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        } catch {
            logger.error("telemetry persist failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func loadInitial(from url: URL) -> [TelemetryEvent] {
        guard let data = try? Data(contentsOf: url),
              let events = try? JSONDecoder().decode([TelemetryEvent].self, from: data)
        else { return [] }
        return events
    }

    private func logMirror(_ e: TelemetryEvent) {
        // `.public` is safe: none of these fields can contain user content.
        logger.log("""
        event=\(e.kind.rawValue, privacy: .public) \
        latencyMs=\(e.latencyMs ?? -1, privacy: .public) \
        tps=\(e.tokensPerSecond ?? -1, privacy: .public) \
        thermal=\(e.thermalLevel ?? -1, privacy: .public) \
        battery=\(e.batteryLevel ?? -1, privacy: .public) \
        model=\(e.modelID ?? "-", privacy: .public)@\(e.modelVersion ?? "-", privacy: .public) \
        denial=\(e.denialReason ?? "-", privacy: .public)
        """)
    }
}
