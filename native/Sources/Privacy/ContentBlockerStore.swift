import CryptoKit
import Foundation
import Observation
import WebKit

/// Verified manifest describing Sequoia Browser's offline bundled WebKit content blocker rulesets.
public struct ContentBlockerManifest: Sendable, Equatable, Codable {
    public let identifier: String
    public let version: String
    public let license: String
    public let primaryResource: String
    public let primaryRuleCount: Int
    public let primarySha256: String
    public let fallbackIdentifier: String
    public let fallbackResource: String
    public let fallbackRuleCount: Int
    public let fallbackSha256: String

    public init(
        identifier: String,
        version: String,
        license: String,
        primaryResource: String,
        primaryRuleCount: Int,
        primarySha256: String,
        fallbackIdentifier: String,
        fallbackResource: String,
        fallbackRuleCount: Int,
        fallbackSha256: String
    ) {
        self.identifier = identifier
        self.version = version
        self.license = license
        self.primaryResource = primaryResource
        self.primaryRuleCount = primaryRuleCount
        self.primarySha256 = primarySha256
        self.fallbackIdentifier = fallbackIdentifier
        self.fallbackResource = fallbackResource
        self.fallbackRuleCount = fallbackRuleCount
        self.fallbackSha256 = fallbackSha256
    }
}

/// Manages Sequoia Browser's offline `WKContentRuleListStore` lifecycle, SHA-256 verification,
/// versioned compilation caching, stale rule invalidation, and last-known-good / fallback recovery.
///
/// Guarantees:
/// - Zero runtime network downloads: compiles strictly from verified local bundle resources.
/// - Isolated store directory derived from `RuntimeEnvironment` (sandbox Application Support in
///   `.standard`, temporary directory in `.hostedTest` / `.isolatedProfile` — never touching
///   `WKContentRuleListStore.default()`).
/// - Verifies SHA-256 digests and JSON rule structure against `sequoia-rules-manifest.json`
///   BEFORE invoking WebKit compilation.
/// - Uses SHA-256-suffixed identifiers (`<baseIdentifier>.<sha8>`) so rule updates invalidate and
///   prune obsolete compiled lists automatically.
/// - Coalesces concurrent `prepareIfNeeded()` calls into a single in-flight compilation task.
/// - Recovers from malformed or tampered primary lists by preserving any cached last-known-good
///   compiled list, otherwise falling back to the verified fallback ruleset, and honestly reporting
///   `.unavailable(reason:)` if both primary and fallback fail.
@MainActor
@Observable
public final class ContentBlockerStore: ContentBlockingManaging {
    nonisolated public static let manifestFilename = "sequoia-rules-manifest.json"
    nonisolated public static let identifierPrefix = "local.sequoia.browser.content-blocker."
    nonisolated public static let maxWebKitRuleCount = 150_000

    public let storeDirectoryURL: URL
    public private(set) var status: ContentBlockerStatus = .compiling
    public private(set) var compiledRuleList: WKContentRuleList?
    public private(set) var activeRuleSummary: ContentBlockerRuleSummary?

    @ObservationIgnored private let bundle: Bundle
    @ObservationIgnored private let manifestURLOverride: URL?
    @ObservationIgnored private let primaryRulesURLOverride: URL?
    @ObservationIgnored private let fallbackRulesURLOverride: URL?
    @ObservationIgnored private var inFlightTask: Task<ContentBlockerStatus, Never>?
    @ObservationIgnored private var operationGeneration: UInt64 = 0
    @ObservationIgnored private var lastKnownGoodRuleList: WKContentRuleList?
    @ObservationIgnored private var lastKnownGoodSummary: ContentBlockerRuleSummary?

    private var webkitStoreDirectoryURL: URL {
        storeDirectoryURL.appendingPathComponent("WebKitStore", isDirectory: true)
    }

    private var lastKnownGoodMetadataURL: URL {
        storeDirectoryURL.appendingPathComponent("last-known-good.json", isDirectory: false)
    }

    /// Resolves the isolated content rule list store directory for `runtime` without mutating disk.
    public static func defaultStoreDirectoryURL(for runtime: RuntimeEnvironment) -> URL {
        runtime.storageDirectoryURL().appendingPathComponent("ContentRuleLists", isDirectory: true)
    }

    public convenience init(
        runtime: RuntimeEnvironment,
        bundle: Bundle = .main
    ) {
        self.init(
            storeDirectoryURL: Self.defaultStoreDirectoryURL(for: runtime),
            bundle: bundle
        )
    }

    public init(
        storeDirectoryURL: URL,
        bundle: Bundle = .main,
        manifestURL: URL? = nil,
        primaryRulesURL: URL? = nil,
        fallbackRulesURL: URL? = nil
    ) {
        self.storeDirectoryURL = storeDirectoryURL
        self.bundle = bundle
        self.manifestURLOverride = manifestURL
        self.primaryRulesURLOverride = primaryRulesURL
        self.fallbackRulesURLOverride = fallbackRulesURL
    }

    // MARK: - ContentBlockingManaging

    public func prepareIfNeeded() async -> ContentBlockerStatus {
        if compiledRuleList != nil, status.isActive {
            return status
        }
        if let existingTask = inFlightTask {
            return await existingTask.value
        }
        return await startPreparationTask()
    }

    public func retryCompilation() async -> ContentBlockerStatus {
        if let existingTask = inFlightTask {
            _ = await existingTask.value
        }
        return await startPreparationTask()
    }

    public func invalidateAndRemoveCompiledLists() async {
        operationGeneration &+= 1
        if let existingTask = inFlightTask {
            _ = await existingTask.value
            inFlightTask = nil
        }

        compiledRuleList = nil
        activeRuleSummary = nil
        lastKnownGoodRuleList = nil
        lastKnownGoodSummary = nil
        status = .disabled

        let metadataURL = lastKnownGoodMetadataURL
        let webkitDir = webkitStoreDirectoryURL
        if FileManager.default.fileExists(atPath: metadataURL.path) {
            try? FileManager.default.removeItem(at: metadataURL)
        }

        guard FileManager.default.fileExists(atPath: webkitDir.path),
              let store = WKContentRuleListStore(url: webkitDir)
        else {
            return
        }

        let identifiers = await store.availableIdentifiers() ?? []
        for identifier in identifiers where identifier.hasPrefix(Self.identifierPrefix) {
            try? await store.removeContentRuleList(forIdentifier: identifier)
        }
    }

    /// Returns all currently compiled Sequoia rule list identifiers stored in the isolated WebKit store.
    internal func availableCompiledIdentifiers() async -> [String] {
        guard FileManager.default.fileExists(atPath: webkitStoreDirectoryURL.path),
              let store = WKContentRuleListStore(url: webkitStoreDirectoryURL)
        else {
            return []
        }
        let identifiers = await store.availableIdentifiers() ?? []
        return identifiers.filter { $0.hasPrefix(Self.identifierPrefix) }.sorted()
    }

    // MARK: - Internal Compilation & Recovery Pipeline

    private func startPreparationTask() async -> ContentBlockerStatus {
        operationGeneration &+= 1
        let generation = operationGeneration
        status = .compiling

        let task = Task<ContentBlockerStatus, Never> { @MainActor [weak self] in
            guard let self else {
                return .unavailable(reason: "Content blocker store was released.")
            }
            let result = await self.performPreparation(generation: generation)
            if self.operationGeneration == generation {
                self.inFlightTask = nil
            }
            return result
        }
        inFlightTask = task
        return await task.value
    }

    private func performPreparation(generation: UInt64) async -> ContentBlockerStatus {
        let webkitDir = webkitStoreDirectoryURL
        do {
            try FileManager.default.createDirectory(at: webkitDir, withIntermediateDirectories: true)
        } catch {
            return applyUnavailable(
                reason: "Could not initialize content blocker store directory.",
                generation: generation
            )
        }

        guard let store = WKContentRuleListStore(url: webkitDir) else {
            return applyUnavailable(
                reason: "WebKit content rule list store could not be opened.",
                generation: generation
            )
        }

        // Step 1: Load manifest off MainActor.
        let resolvedManifestURL = Self.resolveResourceURL(
            override: manifestURLOverride,
            resourceName: Self.manifestFilename,
            bundle: bundle
        )
        let manifestResult = await Task.detached(priority: .utility) {
            Self.loadManifest(from: resolvedManifestURL)
        }.value

        guard operationGeneration == generation else { return status }

        switch manifestResult {
        case .failure(let manifestError):
            if let recovered = await recoverLastKnownGood(from: store, generation: generation) {
                return recovered
            }
            return applyUnavailable(reason: manifestError.message, generation: generation)

        case .success(let manifest):
            // Step 2: Verify and load/compile primary ruleset.
            let primaryURL = Self.resolveResourceURL(
                override: primaryRulesURLOverride,
                resourceName: manifest.primaryResource,
                bundle: bundle
            )
            let primaryFailureReason: String
            let primaryLoadResult = await Task.detached(priority: .utility) {
                Self.loadAndVerifyRuleset(
                    from: primaryURL,
                    expectedSHA256: manifest.primarySha256,
                    expectedRuleCount: manifest.primaryRuleCount,
                    baseIdentifier: manifest.identifier,
                    version: manifest.version,
                    usingFallback: false
                )
            }.value

            guard operationGeneration == generation else { return status }

            switch primaryLoadResult {
            case .success(let payload):
                do {
                    let (ruleList, fromCache) = try await loadOrCompile(
                        payload: payload,
                        in: store
                    )
                    guard operationGeneration == generation else { return status }

                    let summary = ContentBlockerRuleSummary(
                        identifier: payload.versionedIdentifier,
                        version: payload.version,
                        ruleCount: payload.ruleCount,
                        sha256: payload.sha256,
                        usingFallback: false,
                        compiledFromCache: fromCache
                    )
                    compiledRuleList = ruleList
                    activeRuleSummary = summary
                    lastKnownGoodRuleList = ruleList
                    lastKnownGoodSummary = summary
                    status = .active(
                        ruleCount: payload.ruleCount,
                        version: payload.version,
                        usingFallback: false
                    )
                    persistLastKnownGoodMetadata(summary)
                    await pruneObsoleteIdentifiers(
                        in: store,
                        keeping: payload.versionedIdentifier,
                        prefixes: [
                            "\(manifest.identifier).",
                            "\(manifest.fallbackIdentifier).",
                            Self.identifierPrefix,
                        ]
                    )
                    return status
                } catch {
                    primaryFailureReason = "Primary rule compilation failed: \(error.localizedDescription)"
                }

            case .failure(let error):
                primaryFailureReason = error.message
            }

            // Step 3 (Recovery 1): Preserve and reuse cached last-known-good compiled primary list.
            if let recovered = await recoverLastKnownGood(from: store, generation: generation) {
                return recovered
            }

            // Step 4 (Recovery 2): Verify and load/compile offline fallback ruleset.
            let fallbackURL = Self.resolveResourceURL(
                override: fallbackRulesURLOverride,
                resourceName: manifest.fallbackResource,
                bundle: bundle
            )
            let fallbackLoadResult = await Task.detached(priority: .utility) {
                Self.loadAndVerifyRuleset(
                    from: fallbackURL,
                    expectedSHA256: manifest.fallbackSha256,
                    expectedRuleCount: manifest.fallbackRuleCount,
                    baseIdentifier: manifest.fallbackIdentifier,
                    version: manifest.version,
                    usingFallback: true
                )
            }.value

            guard operationGeneration == generation else { return status }

            let fallbackFailureReason: String
            switch fallbackLoadResult {
            case .success(let fallbackPayload):
                do {
                    let (fallbackList, fromCache) = try await loadOrCompile(
                        payload: fallbackPayload,
                        in: store
                    )
                    guard operationGeneration == generation else { return status }

                    let summary = ContentBlockerRuleSummary(
                        identifier: fallbackPayload.versionedIdentifier,
                        version: fallbackPayload.version,
                        ruleCount: fallbackPayload.ruleCount,
                        sha256: fallbackPayload.sha256,
                        usingFallback: true,
                        compiledFromCache: fromCache
                    )
                    compiledRuleList = fallbackList
                    activeRuleSummary = summary
                    status = .active(
                        ruleCount: fallbackPayload.ruleCount,
                        version: fallbackPayload.version,
                        usingFallback: true
                    )
                    await pruneObsoleteIdentifiers(
                        in: store,
                        keeping: fallbackPayload.versionedIdentifier,
                        prefixes: ["\(manifest.fallbackIdentifier)."]
                    )
                    return status
                } catch {
                    fallbackFailureReason = "Fallback rule compilation failed: \(error.localizedDescription)"
                }

            case .failure(let error):
                fallbackFailureReason = error.message
            }

            // Step 5 (Recovery 3): Both primary and fallback failed — report .unavailable honestly.
            return applyUnavailable(
                reason: "\(primaryFailureReason); \(fallbackFailureReason)",
                generation: generation
            )
        }
    }

    private func loadOrCompile(
        payload: VerifiedRulesetPayload,
        in store: WKContentRuleListStore
    ) async throws -> (WKContentRuleList, Bool) {
        if let cached = try? await store.contentRuleList(forIdentifier: payload.versionedIdentifier) {
            return (cached, true)
        }

        guard let compiled = try await store.compileContentRuleList(
            forIdentifier: payload.versionedIdentifier,
            encodedContentRuleList: payload.encodedJSON
        ) else {
            throw ValidationFailure(message: "WebKit returned no compiled content rule list.")
        }
        return (compiled, false)
    }

    private func recoverLastKnownGood(
        from store: WKContentRuleListStore,
        generation: UInt64
    ) async -> ContentBlockerStatus? {
        if let inMemoryList = lastKnownGoodRuleList,
           let inMemorySummary = lastKnownGoodSummary,
           !inMemorySummary.usingFallback
        {
            if let verifiedCached = try? await store.contentRuleList(forIdentifier: inMemorySummary.identifier) {
                guard operationGeneration == generation else { return status }
                let cachedSummary = ContentBlockerRuleSummary(
                    identifier: inMemorySummary.identifier,
                    version: inMemorySummary.version,
                    ruleCount: inMemorySummary.ruleCount,
                    sha256: inMemorySummary.sha256,
                    usingFallback: false,
                    compiledFromCache: true
                )
                compiledRuleList = verifiedCached
                activeRuleSummary = cachedSummary
                lastKnownGoodRuleList = verifiedCached
                lastKnownGoodSummary = cachedSummary
                status = .active(
                    ruleCount: cachedSummary.ruleCount,
                    version: cachedSummary.version,
                    usingFallback: false
                )
                return status
            }
            // Fallback to already-verified in-memory reference if store lookup failed transiently.
            guard operationGeneration == generation else { return status }
            compiledRuleList = inMemoryList
            activeRuleSummary = ContentBlockerRuleSummary(
                identifier: inMemorySummary.identifier,
                version: inMemorySummary.version,
                ruleCount: inMemorySummary.ruleCount,
                sha256: inMemorySummary.sha256,
                usingFallback: false,
                compiledFromCache: true
            )
            status = .active(
                ruleCount: inMemorySummary.ruleCount,
                version: inMemorySummary.version,
                usingFallback: false
            )
            return status
        }

        let metadataURL = lastKnownGoodMetadataURL
        let persisted = await Task.detached(priority: .utility) { () -> PersistedLastKnownGood? in
            guard let data = try? Data(contentsOf: metadataURL) else { return nil }
            return try? JSONDecoder().decode(PersistedLastKnownGood.self, from: data)
        }.value

        guard operationGeneration == generation,
              let persisted,
              persisted.ruleCount > 0,
              persisted.identifier.hasPrefix(Self.identifierPrefix)
        else {
            return nil
        }

        guard let cachedList = try? await store.contentRuleList(forIdentifier: persisted.identifier) else {
            return nil
        }

        guard operationGeneration == generation else { return status }
        let summary = ContentBlockerRuleSummary(
            identifier: persisted.identifier,
            version: persisted.version,
            ruleCount: persisted.ruleCount,
            sha256: persisted.sha256,
            usingFallback: false,
            compiledFromCache: true
        )
        compiledRuleList = cachedList
        activeRuleSummary = summary
        lastKnownGoodRuleList = cachedList
        lastKnownGoodSummary = summary
        status = .active(
            ruleCount: summary.ruleCount,
            version: summary.version,
            usingFallback: false
        )
        return status
    }

    private func persistLastKnownGoodMetadata(_ summary: ContentBlockerRuleSummary) {
        let record = PersistedLastKnownGood(
            identifier: summary.identifier,
            version: summary.version,
            ruleCount: summary.ruleCount,
            sha256: summary.sha256
        )
        let metadataURL = lastKnownGoodMetadataURL
        if let encoded = try? JSONEncoder().encode(record) {
            try? encoded.write(to: metadataURL, options: [.atomic])
        }
    }

    private func pruneObsoleteIdentifiers(
        in store: WKContentRuleListStore,
        keeping activeIdentifier: String,
        prefixes: [String]
    ) async {
        let identifiers = await store.availableIdentifiers() ?? []
        for identifier in identifiers where identifier != activeIdentifier {
            if prefixes.contains(where: { identifier.hasPrefix($0) }) {
                try? await store.removeContentRuleList(forIdentifier: identifier)
            }
        }
    }

    private func applyUnavailable(
        reason: String,
        generation: UInt64
    ) -> ContentBlockerStatus {
        guard operationGeneration == generation else { return status }
        compiledRuleList = nil
        activeRuleSummary = nil
        status = .unavailable(reason: reason)
        return status
    }

    // MARK: - Pure Verification & Resource Resolution Helpers

    private struct ValidationFailure: Error, Sendable {
        let message: String
    }

    private struct PersistedLastKnownGood: Sendable, Codable {
        let identifier: String
        let version: String
        let ruleCount: Int
        let sha256: String
    }

    private struct VerifiedRulesetPayload: Sendable {
        let baseIdentifier: String
        let versionedIdentifier: String
        let version: String
        let ruleCount: Int
        let sha256: String
        let encodedJSON: String
        let usingFallback: Bool
    }

    nonisolated internal static func sha256Hex(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated internal static func versionedIdentifier(
        baseIdentifier: String,
        sha256: String
    ) -> String {
        let shortDigest = String(sha256.lowercased().prefix(8))
        return "\(baseIdentifier).\(shortDigest)"
    }

    nonisolated private static func resolveResourceURL(
        override: URL?,
        resourceName: String,
        bundle: Bundle
    ) -> URL? {
        if let override {
            return override
        }
        let nsName = resourceName as NSString
        let ext = nsName.pathExtension
        let stem = nsName.deletingPathExtension
        let resourceExtension: String? = ext.isEmpty ? nil : ext

        if let subURL = bundle.url(
            forResource: stem,
            withExtension: resourceExtension,
            subdirectory: "ContentBlockers"
        ) {
            return subURL
        }
        return bundle.url(forResource: stem, withExtension: resourceExtension)
    }

    nonisolated private static func loadManifest(
        from url: URL?
    ) -> Result<ContentBlockerManifest, ValidationFailure> {
        guard let url else {
            return .failure(ValidationFailure(message: "Content blocker manifest resource is missing."))
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return .failure(ValidationFailure(message: "Could not read content blocker manifest."))
        }
        do {
            let manifest = try JSONDecoder().decode(ContentBlockerManifest.self, from: data)
            guard !manifest.identifier.isEmpty,
                  !manifest.fallbackIdentifier.isEmpty,
                  !manifest.version.isEmpty,
                  manifest.primaryRuleCount > 0,
                  manifest.fallbackRuleCount > 0
            else {
                return .failure(ValidationFailure(message: "Content blocker manifest fields are invalid."))
            }
            return .success(manifest)
        } catch {
            return .failure(ValidationFailure(message: "Content blocker manifest JSON is malformed."))
        }
    }

    nonisolated private static func loadAndVerifyRuleset(
        from url: URL?,
        expectedSHA256: String,
        expectedRuleCount: Int,
        baseIdentifier: String,
        version: String,
        usingFallback: Bool
    ) -> Result<VerifiedRulesetPayload, ValidationFailure> {
        let label = usingFallback ? "Fallback" : "Primary"
        guard let url else {
            return .failure(ValidationFailure(message: "\(label) content blocker ruleset is missing."))
        }

        let rawData: Data
        do {
            rawData = try Data(contentsOf: url)
        } catch {
            return .failure(ValidationFailure(message: "Could not read \(label.lowercased()) ruleset."))
        }

        let actualSHA256 = sha256Hex(for: rawData)
        let normalizedExpected = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard actualSHA256 == normalizedExpected else {
            return .failure(
                ValidationFailure(
                    message: "\(label) ruleset SHA-256 verification failed."
                )
            )
        }

        guard let encodedJSON = String(data: rawData, encoding: .utf8) else {
            return .failure(ValidationFailure(message: "\(label) ruleset is not valid UTF-8."))
        }

        guard let parsed = try? JSONSerialization.jsonObject(with: rawData),
              let rulesArray = parsed as? [[String: Any]],
              !rulesArray.isEmpty,
              rulesArray.count <= maxWebKitRuleCount
        else {
            return .failure(ValidationFailure(message: "\(label) ruleset JSON structure is malformed."))
        }

        guard rulesArray.count == expectedRuleCount else {
            return .failure(
                ValidationFailure(
                    message: "\(label) ruleset count mismatch (expected \(expectedRuleCount), found \(rulesArray.count))."
                )
            )
        }

        for rule in rulesArray {
            guard rule["trigger"] is [String: Any], rule["action"] is [String: Any] else {
                return .failure(
                    ValidationFailure(message: "\(label) ruleset contains an invalid rule entry.")
                )
            }
        }

        let identifier = versionedIdentifier(baseIdentifier: baseIdentifier, sha256: actualSHA256)
        return .success(
            VerifiedRulesetPayload(
                baseIdentifier: baseIdentifier,
                versionedIdentifier: identifier,
                version: version,
                ruleCount: rulesArray.count,
                sha256: actualSHA256,
                encodedJSON: encodedJSON,
                usingFallback: usingFallback
            )
        )
    }
}
