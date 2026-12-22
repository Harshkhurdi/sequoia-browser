import Foundation

/// Persists non-sensitive user interface and search preferences (`BrowserSettings`)
/// in `UserDefaults`, automatically isolating hosted test runs into a dedicated suite.
///
/// Privacy guarantee: Only `BrowserSettings` is ever persisted here—never private tabs,
/// history, bookmarks, URLs, download records, or credentials.
public final class PreferencesStore: Sendable {
    public static let settingsKey = "sequoia.browser.settings.v1"

    /// Suite name used for isolated test runs (`nil` maps to `UserDefaults.standard` in standard mode).
    public let suiteName: String?

    public init(runtime: RuntimeEnvironment) {
        self.suiteName = runtime.userDefaultsSuiteName
    }

    public init(suiteName: String?) {
        self.suiteName = suiteName
    }

    /// Loads persisted `BrowserSettings`, returning `.default` when absent or unreadable.
    public func loadSettings() -> BrowserSettings {
        guard let data = resolvedDefaults().data(forKey: Self.settingsKey) else {
            return .default
        }
        let decoder = JSONDecoder()
        return (try? decoder.decode(BrowserSettings.self, from: data)) ?? .default
    }

    /// Encodes and persists `BrowserSettings` as JSON under `settingsKey`.
    public func saveSettings(_ settings: BrowserSettings) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(settings) else {
            return
        }
        resolvedDefaults().set(data, forKey: Self.settingsKey)
    }

    /// Removes the stored settings key from the active `UserDefaults` domain.
    public func reset() {
        resolvedDefaults().removeObject(forKey: Self.settingsKey)
    }

    /// Removes the entire isolated test suite domain when `suiteName` is non-nil.
    /// No-op in `.standard` runtime mode to prevent ever wiping standard user preferences.
    public func removeIsolatedSuite() {
        guard let suiteName else { return }
        resolvedDefaults().removePersistentDomain(forName: suiteName)
    }

    private func resolvedDefaults() -> UserDefaults {
        if let suiteName, let suiteDefaults = UserDefaults(suiteName: suiteName) {
            return suiteDefaults
        }
        return .standard
    }
}
