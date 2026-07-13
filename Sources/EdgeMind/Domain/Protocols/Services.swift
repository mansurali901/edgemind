import Foundation

/// User-controlled runtime preferences. Persisted; read by the governor.
public struct AppSettings: Codable, Sendable, Equatable {
    /// Manual override for the auto-selected performance profile.
    public enum ProfileOverride: String, Codable, Sendable, CaseIterable {
        case automatic, lowSpec, balanced, highPerformance
    }
    public var profileOverride: ProfileOverride
    /// When true, the governor will run even in Low Power Mode (user opt-in).
    public var allowInferenceInLowPowerMode: Bool
    /// Master switch for uploading (never sends prompts/outputs regardless).
    public var telemetryUploadEnabled: Bool
    /// Opt-in for automatic model updates over Wi-Fi while charging.
    public var autoUpdateModels: Bool
    public var samplingTemperature: Double

    public static let `default` = AppSettings(
        profileOverride: .automatic,
        allowInferenceInLowPowerMode: false,
        telemetryUploadEnabled: false,
        autoUpdateModels: true,
        samplingTemperature: 0.7
    )
}

public protocol SettingsStore: Sendable {
    func load() async -> AppSettings
    func save(_ settings: AppSettings) async
}

/// Persists and reads privacy-safe telemetry. Local-first; upload is optional.
public protocol TelemetrySink: Sendable {
    func record(_ event: TelemetryEvent) async
    func recentEvents(limit: Int) async -> [TelemetryEvent]
}

/// Secure secret storage backed by the Keychain.
public protocol SecretStore: Sendable {
    func setSecret(_ data: Data, for key: String) throws
    func secret(for key: String) throws -> Data?
    func deleteSecret(for key: String) throws
}
