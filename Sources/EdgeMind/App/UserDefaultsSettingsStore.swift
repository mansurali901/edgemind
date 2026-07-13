import Foundation

/// `UserDefaults`-backed settings persistence. Small, non-secret preferences.
public struct UserDefaultsSettingsStore: SettingsStore {
    private let key = "com.edgemind.settings"
    // UserDefaults is thread-safe but not `Sendable`-annotated by Foundation.
    nonisolated(unsafe) private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() async -> AppSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return .default }
        return settings
    }

    public func save(_ settings: AppSettings) async {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}
