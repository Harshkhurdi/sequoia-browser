import Foundation
import WebKit
import XCTest
@testable import SequoiaBrowser

@MainActor
final class ContentBlockerStoreTests: XCTestCase {
    private var tempRootURL: URL!
    private var trackedStores: [ContentBlockerStore] = []

    override func setUp() async throws {
        try await super.setUp()
        let uniqueDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaContentBlockerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: uniqueDir, withIntermediateDirectories: true)
        tempRootURL = uniqueDir
        trackedStores = []
    }

    override func tearDown() async throws {
        for store in trackedStores {
            await store.invalidateAndRemoveCompiledLists()
        }
        trackedStores = []

        if let tempRootURL, FileManager.default.fileExists(atPath: tempRootURL.path) {
            try? FileManager.default.removeItem(at: tempRootURL)
        }
        tempRootURL = nil
        try await super.tearDown()
    }

    @discardableResult
    private func track(_ store: ContentBlockerStore) -> ContentBlockerStore {
        trackedStores.append(store)
        return store
    }

    private func makeStoreDirectory(name: String) -> URL {
        tempRootURL.appendingPathComponent(name, isDirectory: true)
    }

    private func resolveBundledResource(named resourceName: String) throws -> URL {
        let nsName = resourceName as NSString
        let stem = nsName.deletingPathExtension
        let ext = nsName.pathExtension
        if let url = Bundle.main.url(
            forResource: stem,
            withExtension: ext,
            subdirectory: "ContentBlockers"
        ) {
            return url
        }
        return try XCTUnwrap(
            Bundle.main.url(forResource: stem, withExtension: ext),
            "Expected bundled content blocker resource '\(resourceName)' in app bundle"
        )
    }

    private func writeFixtureFile(named filename: String, data: Data) throws -> URL {
        let dir = tempRootURL.appendingPathComponent("Fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(filename, isDirectory: false)
        try data.write(to: url, options: [.atomic])
        return url
    }

    // MARK: - 1. Cold Compile, Cached Lookup, SHA-256 Verification & Google Auth Protection

    func testBundledDefaultRulesCompileColdThenLoadFromCacheAndPreserveGoogleAuth() async throws {
        let manifestURL = try resolveBundledResource(named: ContentBlockerStore.manifestFilename)
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(ContentBlockerManifest.self, from: manifestData)

        let primaryURL = try resolveBundledResource(named: manifest.primaryResource)
        let primaryData = try Data(contentsOf: primaryURL)
        let primarySHA = ContentBlockerStore.sha256Hex(for: primaryData)
        XCTAssertEqual(primarySHA, manifest.primarySha256, "Bundled primary ruleset SHA-256 must match manifest")
        XCTAssertGreaterThanOrEqual(manifest.primaryRuleCount, 100)

        // Verify Google Account / OAuth / Workspace protection is present as trailing ignore-previous-rules.
        let parsedRules = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: primaryData) as? [[String: Any]]
        )
        XCTAssertEqual(parsedRules.count, manifest.primaryRuleCount)

        let ignoreRules = parsedRules.filter { rule in
            (rule["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules"
        }
        XCTAssertFalse(ignoreRules.isEmpty, "Default ruleset must include ignore-previous-rules protections")

        let protectedIfDomains = ignoreRules.flatMap { rule -> [String] in
            ((rule["trigger"] as? [String: Any])?["if-domain"] as? [String]) ?? []
        }
        XCTAssertTrue(protectedIfDomains.contains("*accounts.google.com"))
        XCTAssertTrue(protectedIfDomains.contains("*mail.google.com"))
        XCTAssertTrue(protectedIfDomains.contains("*gemini.google.com"))
        XCTAssertTrue(protectedIfDomains.contains("*oauth2.googleapis.com"))
        XCTAssertTrue(protectedIfDomains.contains("*youtube.com"))

        // Verify the final rule is an ignore-previous-rules safeguard and loopback synthetic trackers exist.
        let lastActionType = (parsedRules.last?["action"] as? [String: Any])?["type"] as? String
        XCTAssertEqual(lastActionType, "ignore-previous-rules")

        let urlFilters = parsedRules.compactMap { ($0["trigger"] as? [String: Any])?["url-filter"] as? String }
        XCTAssertTrue(urlFilters.contains(where: { $0.contains("/blocked-tracker/") }))
        XCTAssertTrue(urlFilters.contains(where: { $0.contains("/ads/blocked-banner") }))
        XCTAssertTrue(urlFilters.contains(where: { $0.contains("/tracker/unsolicited-auth-prompt") }))
        XCTAssertFalse(urlFilters.contains(where: { $0.contains("/allowed") }))
        XCTAssertFalse(urlFilters.contains(where: { $0.contains("/oauth/") }))

        // Cold compilation against a fresh isolated WebKit content rule list store.
        let storeDir = makeStoreDirectory(name: "cold-then-cached")
        let coldStore = track(ContentBlockerStore(storeDirectoryURL: storeDir, bundle: .main))
        let coldStatus = await coldStore.prepareIfNeeded()

        XCTAssertEqual(
            coldStatus,
            .active(ruleCount: manifest.primaryRuleCount, version: manifest.version, usingFallback: false)
        )
        let coldRuleList = try XCTUnwrap(coldStore.compiledRuleList)
        let coldSummary = try XCTUnwrap(coldStore.activeRuleSummary)
        let expectedIdentifier = ContentBlockerStore.versionedIdentifier(
            baseIdentifier: manifest.identifier,
            sha256: manifest.primarySha256
        )
        XCTAssertEqual(coldRuleList.identifier, expectedIdentifier)
        XCTAssertEqual(coldSummary.identifier, expectedIdentifier)
        XCTAssertEqual(coldSummary.sha256, manifest.primarySha256)
        XCTAssertEqual(coldSummary.ruleCount, manifest.primaryRuleCount)
        XCTAssertFalse(coldSummary.usingFallback)
        XCTAssertFalse(coldSummary.compiledFromCache, "First compilation into empty store must be cold")

        // Second store instance pointing at the same store directory must hit cached lookup fast path.
        let warmStore = track(ContentBlockerStore(storeDirectoryURL: storeDir, bundle: .main))
        let warmStatus = await warmStore.prepareIfNeeded()

        XCTAssertEqual(
            warmStatus,
            .active(ruleCount: manifest.primaryRuleCount, version: manifest.version, usingFallback: false)
        )
        let warmRuleList = try XCTUnwrap(warmStore.compiledRuleList)
        let warmSummary = try XCTUnwrap(warmStore.activeRuleSummary)
        XCTAssertEqual(warmRuleList.identifier, expectedIdentifier)
        XCTAssertTrue(warmSummary.compiledFromCache, "Second instance against same store must load from cache")
        XCTAssertFalse(warmSummary.usingFallback)

        // Coalesced concurrent prepareIfNeeded() calls share one compilation task cleanly.
        let concurrentDir = makeStoreDirectory(name: "coalesced-concurrent")
        let concurrentStore = track(ContentBlockerStore(storeDirectoryURL: concurrentDir, bundle: .main))
        async let firstCall = concurrentStore.prepareIfNeeded()
        async let secondCall = concurrentStore.prepareIfNeeded()
        let (statusA, statusB) = await (firstCall, secondCall)
        XCTAssertEqual(statusA, statusB)
        XCTAssertEqual(
            statusA,
            .active(ruleCount: manifest.primaryRuleCount, version: manifest.version, usingFallback: false)
        )

        // Invalidation removes compiled lists cleanly.
        await warmStore.invalidateAndRemoveCompiledLists()
        let remaining = await warmStore.availableCompiledIdentifiers()
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertNil(warmStore.compiledRuleList)
        XCTAssertNil(warmStore.activeRuleSummary)
    }

    // MARK: - 2. Malformed Primary JSON or Hash Mismatch -> Safe Fallback

    func testMalformedPrimaryJSONAndHashMismatchFallBackToVerifiedFallbackRuleset() async throws {
        let manifestURL = try resolveBundledResource(named: ContentBlockerStore.manifestFilename)
        let manifest = try JSONDecoder().decode(ContentBlockerManifest.self, from: try Data(contentsOf: manifestURL))
        let primaryURL = try resolveBundledResource(named: manifest.primaryResource)
        let fallbackURL = try resolveBundledResource(named: manifest.fallbackResource)

        // Case A: Malformed primary JSON -> falls back to verified fallback ruleset.
        let malformedPrimaryURL = try writeFixtureFile(
            named: "malformed-primary.json",
            data: Data("{ broken-json [ not valid".utf8)
        )
        let malformedStore = track(
            ContentBlockerStore(
                storeDirectoryURL: makeStoreDirectory(name: "malformed-primary"),
                bundle: .main,
                manifestURL: manifestURL,
                primaryRulesURL: malformedPrimaryURL,
                fallbackRulesURL: fallbackURL
            )
        )
        let malformedStatus = await malformedStore.prepareIfNeeded()
        XCTAssertEqual(
            malformedStatus,
            .active(ruleCount: manifest.fallbackRuleCount, version: manifest.version, usingFallback: true)
        )
        XCTAssertNotNil(malformedStore.compiledRuleList)
        let malformedSummary = try XCTUnwrap(malformedStore.activeRuleSummary)
        XCTAssertTrue(malformedSummary.usingFallback)
        XCTAssertEqual(malformedSummary.sha256, manifest.fallbackSha256)
        XCTAssertEqual(malformedSummary.ruleCount, manifest.fallbackRuleCount)

        // Case B: Valid JSON whose bytes were tampered (SHA-256 mismatch) -> rejected before compile, falls back.
        var tamperedBytes = try Data(contentsOf: primaryURL)
        tamperedBytes.append(Data(" ".utf8))
        let tamperedPrimaryURL = try writeFixtureFile(
            named: "tampered-primary.json",
            data: tamperedBytes
        )
        let tamperedStore = track(
            ContentBlockerStore(
                storeDirectoryURL: makeStoreDirectory(name: "tampered-primary"),
                bundle: .main,
                manifestURL: manifestURL,
                primaryRulesURL: tamperedPrimaryURL,
                fallbackRulesURL: fallbackURL
            )
        )
        let tamperedStatus = await tamperedStore.prepareIfNeeded()
        XCTAssertEqual(
            tamperedStatus,
            .active(ruleCount: manifest.fallbackRuleCount, version: manifest.version, usingFallback: true)
        )
        XCTAssertNotNil(tamperedStore.compiledRuleList)
        XCTAssertEqual(tamperedStore.activeRuleSummary?.usingFallback, true)
    }

    // MARK: - 3. Last-Known-Good Primary Preserved When Updated Primary Fails Verification

    func testLastKnownGoodCompiledPrimaryIsPreservedOnSubsequentPrimaryTampering() async throws {
        let manifestURL = try resolveBundledResource(named: ContentBlockerStore.manifestFilename)
        let manifest = try JSONDecoder().decode(ContentBlockerManifest.self, from: try Data(contentsOf: manifestURL))
        let fallbackURL = try resolveBundledResource(named: manifest.fallbackResource)
        let sharedStoreDir = makeStoreDirectory(name: "lkg-preservation")

        // Step 1: Compile valid bundled primary list into sharedStoreDir.
        let initialStore = track(ContentBlockerStore(storeDirectoryURL: sharedStoreDir, bundle: .main))
        let initialStatus = await initialStore.prepareIfNeeded()
        XCTAssertEqual(
            initialStatus,
            .active(ruleCount: manifest.primaryRuleCount, version: manifest.version, usingFallback: false)
        )
        let expectedLKGIdentifier = try XCTUnwrap(initialStore.activeRuleSummary?.identifier)

        // Step 2: New store instance sees tampered primary JSON against same storeDir -> reuses cached LKG primary.
        let tamperedPrimaryURL = try writeFixtureFile(
            named: "tampered-after-lkg.json",
            data: Data("[]".utf8)
        )
        let recoveryStore = track(
            ContentBlockerStore(
                storeDirectoryURL: sharedStoreDir,
                bundle: .main,
                manifestURL: manifestURL,
                primaryRulesURL: tamperedPrimaryURL,
                fallbackRulesURL: fallbackURL
            )
        )
        let recoveryStatus = await recoveryStore.prepareIfNeeded()
        XCTAssertEqual(
            recoveryStatus,
            .active(ruleCount: manifest.primaryRuleCount, version: manifest.version, usingFallback: false)
        )
        let recoveredSummary = try XCTUnwrap(recoveryStore.activeRuleSummary)
        XCTAssertEqual(recoveredSummary.identifier, expectedLKGIdentifier)
        XCTAssertTrue(recoveredSummary.compiledFromCache)
        XCTAssertFalse(recoveredSummary.usingFallback)
    }

    // MARK: - 4. Both Primary and Fallback Malformed -> Honest .unavailable

    func testBothPrimaryAndFallbackMalformedReportsUnavailableHonestly() async throws {
        let manifestURL = try resolveBundledResource(named: ContentBlockerStore.manifestFilename)
        let badPrimaryURL = try writeFixtureFile(
            named: "both-bad-primary.json",
            data: Data("{ invalid primary".utf8)
        )
        let badFallbackURL = try writeFixtureFile(
            named: "both-bad-fallback.json",
            data: Data("{ invalid fallback".utf8)
        )

        let store = track(
            ContentBlockerStore(
                storeDirectoryURL: makeStoreDirectory(name: "both-malformed"),
                bundle: .main,
                manifestURL: manifestURL,
                primaryRulesURL: badPrimaryURL,
                fallbackRulesURL: badFallbackURL
            )
        )

        let status = await store.prepareIfNeeded()
        switch status {
        case .unavailable(let reason):
            XCTAssertFalse(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        default:
            XCTFail("Expected .unavailable when both primary and fallback fail, got \(status)")
        }
        XCTAssertFalse(status.isActive)
        XCTAssertTrue(status.isUnavailable)
        XCTAssertNil(store.compiledRuleList)
        XCTAssertNil(store.activeRuleSummary)
    }

    // MARK: - 5. Version Bump Invalidates & Removes Stale Compiled Rule List

    func testVersionBumpInvalidatesAndRemovesStaleCompiledRuleList() async throws {
        let fallbackURL = try resolveBundledResource(named: "sequoia-fallback-rules.json")
        let fallbackData = try Data(contentsOf: fallbackURL)
        let fallbackSHA = ContentBlockerStore.sha256Hex(for: fallbackData)
        let fallbackRules = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: fallbackData) as? [[String: Any]]
        )

        let v1JSON = Data("""
        [
          {
            "trigger": {
              "url-filter": "^https?://127\\\\.0\\\\.0\\\\.1(:[0-9]+)?/blocked-tracker/v1"
            },
            "action": { "type": "block" }
          }
        ]
        """.utf8)
        let v1SHA = ContentBlockerStore.sha256Hex(for: v1JSON)
        let v1RulesURL = try writeFixtureFile(named: "rules-v1.json", data: v1JSON)
        let v1Manifest = ContentBlockerManifest(
            identifier: "local.sequoia.browser.content-blocker.default",
            version: "1.0.0",
            license: "MIT",
            primaryResource: "rules-v1.json",
            primaryRuleCount: 1,
            primarySha256: v1SHA,
            fallbackIdentifier: "local.sequoia.browser.content-blocker.fallback",
            fallbackResource: "sequoia-fallback-rules.json",
            fallbackRuleCount: fallbackRules.count,
            fallbackSha256: fallbackSHA
        )
        let v1ManifestURL = try writeFixtureFile(
            named: "manifest-v1.json",
            data: try JSONEncoder().encode(v1Manifest)
        )

        let sharedDir = makeStoreDirectory(name: "version-bump")
        let storeV1 = track(
            ContentBlockerStore(
                storeDirectoryURL: sharedDir,
                bundle: .main,
                manifestURL: v1ManifestURL,
                primaryRulesURL: v1RulesURL,
                fallbackRulesURL: fallbackURL
            )
        )
        let statusV1 = await storeV1.prepareIfNeeded()
        XCTAssertEqual(statusV1, .active(ruleCount: 1, version: "1.0.0", usingFallback: false))

        let v1Identifier = ContentBlockerStore.versionedIdentifier(
            baseIdentifier: v1Manifest.identifier,
            sha256: v1SHA
        )
        let idsAfterV1 = await storeV1.availableCompiledIdentifiers()
        XCTAssertEqual(idsAfterV1, [v1Identifier])

        // Bump ruleset to v2 with a different digest.
        let v2JSON = Data("""
        [
          {
            "trigger": {
              "url-filter": "^https?://127\\\\.0\\\\.0\\\\.1(:[0-9]+)?/blocked-tracker/v2"
            },
            "action": { "type": "block" }
          },
          {
            "trigger": {
              "url-filter": "^https?://([^/]+\\\\.)?accounts\\\\.google\\\\.com[:/]"
            },
            "action": { "type": "ignore-previous-rules" }
          }
        ]
        """.utf8)
        let v2SHA = ContentBlockerStore.sha256Hex(for: v2JSON)
        XCTAssertNotEqual(v1SHA, v2SHA)
        let v2RulesURL = try writeFixtureFile(named: "rules-v2.json", data: v2JSON)
        let v2Manifest = ContentBlockerManifest(
            identifier: "local.sequoia.browser.content-blocker.default",
            version: "2.0.0",
            license: "MIT",
            primaryResource: "rules-v2.json",
            primaryRuleCount: 2,
            primarySha256: v2SHA,
            fallbackIdentifier: "local.sequoia.browser.content-blocker.fallback",
            fallbackResource: "sequoia-fallback-rules.json",
            fallbackRuleCount: fallbackRules.count,
            fallbackSha256: fallbackSHA
        )
        let v2ManifestURL = try writeFixtureFile(
            named: "manifest-v2.json",
            data: try JSONEncoder().encode(v2Manifest)
        )

        let storeV2 = track(
            ContentBlockerStore(
                storeDirectoryURL: sharedDir,
                bundle: .main,
                manifestURL: v2ManifestURL,
                primaryRulesURL: v2RulesURL,
                fallbackRulesURL: fallbackURL
            )
        )
        let statusV2 = await storeV2.prepareIfNeeded()
        XCTAssertEqual(statusV2, .active(ruleCount: 2, version: "2.0.0", usingFallback: false))

        let v2Identifier = ContentBlockerStore.versionedIdentifier(
            baseIdentifier: v2Manifest.identifier,
            sha256: v2SHA
        )
        XCTAssertEqual(storeV2.activeRuleSummary?.identifier, v2Identifier)
        XCTAssertEqual(storeV2.activeRuleSummary?.compiledFromCache, false)

        let idsAfterV2 = await storeV2.availableCompiledIdentifiers()
        XCTAssertEqual(idsAfterV2, [v2Identifier], "Stale v1 compiled rule list must be removed on version bump")
        XCTAssertFalse(idsAfterV2.contains(v1Identifier))
    }

    // MARK: - 6. Isolated Store Directory Resolution

    func testDefaultStoreDirectoryURLStaysIsolatedForTestsAndDisposableProfiles() {
        let tempPath = FileManager.default.temporaryDirectory.standardizedFileURL.path

        let hostedRuntime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let hostedDir = ContentBlockerStore.defaultStoreDirectoryURL(for: hostedRuntime)
        XCTAssertTrue(hostedDir.standardizedFileURL.path.hasPrefix(tempPath))
        XCTAssertEqual(hostedDir.lastPathComponent, "ContentRuleLists")

        let disposableRuntime = RuntimeEnvironment(mode: .isolatedProfile(sessionID: UUID()), identity: .expected)
        let disposableDir = ContentBlockerStore.defaultStoreDirectoryURL(for: disposableRuntime)
        XCTAssertTrue(disposableDir.standardizedFileURL.path.hasPrefix(tempPath))
        XCTAssertEqual(disposableDir.lastPathComponent, "ContentRuleLists")
    }
}
