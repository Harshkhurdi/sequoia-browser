import Foundation
import os

/// Persists non-sensitive user interface and search preferences (`BrowserSettings`).
///
/// Storage isolation (A07, A31, A85):
/// - In `.standard` runtime mode, persists to `UserDefaults.standard` inside the app's sandbox container.
/// - In `.hostedTest` and `.isolatedProfile` (`--disposable-profile`) runtime modes (or when initialized
///   with an explicit `fileURL` / legacy `suiteName`), persists strictly to an isolated JSON file inside
///   `temporaryDirectory` using atomic file writes.
/// - Isolated instances NEVER call `UserDefaults(suiteName:)` (preventing `.plist` leakage into
///   `Library/Preferences/`) and NEVER fall back to `UserDefaults.standard`.
///
/// Privacy guarantee: Only `BrowserSettings` is ever persisted here—never private tabs,
/// history, bookmarks, URLs, download records, or credentials.
public final class PreferencesStore: Sendable {
    public static let settingsKey = "sequoia.browser.settings.v1"

    private enum Backing: Sendable {
        case standardUserDefaults
        case isolatedFile(URL, ownsParentDirectory: Bool)
    }

    private let backing: Backing
    private let lock = OSAllocatedUnfairLock()

    /// Diagnostic suite identifier for hosted tests (`nil` in `.standard` mode or explicit `init(fileURL:)`).
    public let suiteName: String?

    /// Isolated JSON file path when running in isolated mode (`nil` in `.standard` mode).
    public let fileURL: URL?

    /// `true` when backed by an isolated file rather than `UserDefaults.standard`.
    public var isIsolated: Bool {
        fileURL != nil
    }

    public init(runtime: RuntimeEnvironment) {
        if let isolatedURL = runtime.preferencesFileURL() {
            self.backing = .isolatedFile(isolatedURL, ownsParentDirectory: true)
            self.fileURL = isolatedURL
            self.suiteName = runtime.userDefaultsSuiteName
        } else {
            precondition(
                !runtime.isDisposableProfile,
                "Disposable profile runtime modes (.hostedTest / .isolatedProfile) must resolve an isolated preferencesFileURL() and never fall back to UserDefaults.standard"
            )
            self.backing = .standardUserDefaults
            self.fileURL = nil
            self.suiteName = nil
        }
    }

    /// Creates a strictly isolated file-backed preferences store that never touches `UserDefaults.standard`.
    /// Caller retains ownership of the parent directory (`removeIsolatedSuite()` removes only the file).
    public init(fileURL: URL) {
        self.backing = .isolatedFile(fileURL, ownsParentDirectory: false)
        self.fileURL = fileURL
        self.suiteName = nil
    }

    /// Legacy compatibility initializer. Any non-nil `suiteName` maps to an isolated JSON file
    /// under `temporaryDirectory/SequoiaBrowserTests/Preferences/<suiteName>.json` rather than
    /// calling `UserDefaults(suiteName:)` or falling back to `UserDefaults.standard`.
    public init(suiteName: String?) {
        if let suiteName {
            let safeName = Self.sanitizedSuiteFilename(suiteName)
            let mappedURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("SequoiaBrowserTests", isDirectory: true)
                .appendingPathComponent("Preferences", isDirectory: true)
                .appendingPathComponent("\(safeName).json", isDirectory: false)
            self.backing = .isolatedFile(mappedURL, ownsParentDirectory: false)
            self.fileURL = mappedURL
            self.suiteName = suiteName
        } else {
            self.backing = .standardUserDefaults
            self.fileURL = nil
            self.suiteName = nil
        }
    }

    /// Loads persisted `BrowserSettings`, returning `.default` when absent or unreadable.
    public func loadSettings() -> BrowserSettings {
        let data: Data?
        switch backing {
        case .standardUserDefaults:
            data = UserDefaults.standard.data(forKey: Self.settingsKey)
        case .isolatedFile(let url, _):
            data = lock.withLock {
                try? Data(contentsOf: url)
            }
        }

        guard let data else {
            return .default
        }
        let decoder = JSONDecoder()
        guard let decoded = try? decoder.decode(BrowserSettings.self, from: data) else {
            return .default
        }
        return Self.sanitizedSettings(decoded)
    }

    /// Encodes and persists `BrowserSettings` as JSON (validating custom search templates first).
    public func saveSettings(_ settings: BrowserSettings) {
        let sanitized = Self.sanitizedSettings(settings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(sanitized) else {
            return
        }

        switch backing {
        case .standardUserDefaults:
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        case .isolatedFile(let url, _):
            lock.withLock {
                let fileManager = FileManager.default
                let parentDirectory = url.deletingLastPathComponent()
                do {
                    try fileManager.createDirectory(
                        at: parentDirectory,
                        withIntermediateDirectories: true
                    )
                    try data.write(to: url, options: [.atomic])
                } catch {
                    // Isolated test store must never fall back to UserDefaults.standard on I/O failure.
                }
            }
        }
    }

    /// Removes the stored settings from the active backing store.
    public func reset() {
        switch backing {
        case .standardUserDefaults:
            UserDefaults.standard.removeObject(forKey: Self.settingsKey)
        case .isolatedFile(let url, _):
            lock.withLock {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Removes the isolated JSON preferences file, and prunes the session parent directory only
    /// when owned by this store (i.e. created by `init(runtime:)` and empty).
    /// Strictly a no-op in `.standard` runtime mode so production preferences are never wiped.
    public func removeIsolatedSuite() {
        switch backing {
        case .standardUserDefaults:
            return
        case .isolatedFile(let url, let ownsParentDirectory):
            lock.withLock {
                let fileManager = FileManager.default
                if fileManager.fileExists(atPath: url.path) {
                    try? fileManager.removeItem(at: url)
                }
                if ownsParentDirectory {
                    let parentDirectory = url.deletingLastPathComponent()
                    if let entries = try? fileManager.contentsOfDirectory(atPath: parentDirectory.path),
                       entries.isEmpty {
                        try? fileManager.removeItem(at: parentDirectory)
                    }
                }
            }
        }
    }

    private static func sanitizedSettings(_ settings: BrowserSettings) -> BrowserSettings {
        var copy = settings
        if copy.searchProvider.engine == .custom {
            guard isValidCustomSearchTemplate(copy.searchProvider.customTemplate) else {
                copy.searchProvider = SearchProviderConfig(engine: .duckDuckGo, customTemplate: nil)
                return copy
            }
        }
        return copy
    }

    /// Validates a custom search template per A58 / Contract A: must be HTTPS only, contain `{query}`,
    /// have a valid non-empty host, and carry no embedded credentials or disallowed schemes.
    public static func isValidCustomSearchTemplate(_ rawTemplate: String?) -> Bool {
        guard let rawTemplate else { return false }
        let trimmed = rawTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.contains("{query}"),
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline })
        else {
            return false
        }

        let probe = trimmed.replacingOccurrences(of: "{query}", with: "sequoia")
        guard let components = URLComponents(string: probe),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.percentEncodedUser == nil,
              components.percentEncodedPassword == nil
        else {
            return false
        }

        if let port = components.port, !(1...65535).contains(port) {
            return false
        }

        return components.url != nil
    }

    private static func sanitizedSuiteFilename(_ suiteName: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = suiteName.unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "_"
        }
        var name = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if name.isEmpty || name == "." || name == ".." {
            name = "isolated-preferences"
        }
        return name
    }
}
