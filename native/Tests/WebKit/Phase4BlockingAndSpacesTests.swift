import Foundation
import WebKit
import XCTest
@testable import SequoiaBrowser

private actor RecordingPhase4Storage: BrowserStorageManaging {
    var savedSnapshot: SessionSnapshot?
    var upsertedSpaces: [BrowserSpace] = []
    var deletedSpaceIDs: [UUID] = []
    var siteExceptionsBySpace: [UUID: [SiteProtectionException]] = [:]
    var upsertedSiteExceptions: [SiteProtectionException] = []
    var deletedSiteExceptions: [(spaceID: UUID, host: String)] = []
    var bookmarks: [BookmarkRecord] = []
    var historyCountBySpace: [UUID: Int] = [:]
    var downloadCountBySpace: [UUID: Int] = [:]
    var bookmarkWriteDelayNs: UInt64 = 0
    var lateWritesForDeletedSpaces: [UUID] = []

    var recoveryNotice: DatabaseRecoveryNotice? { nil }
    var availabilityState: StorageAvailabilityState { .ready }

    func setBookmarkWriteDelay(nanoseconds: UInt64) {
        bookmarkWriteDelayNs = nanoseconds
    }

    func loadSessionSnapshot() async throws -> SessionSnapshot? { savedSnapshot }
    func saveSessionSnapshot(_ snapshot: SessionSnapshot) async throws { savedSnapshot = snapshot }

    func recordHistoryVisit(spaceID: UUID, url: String, title: String, visitedAt: Date) async throws {
        if deletedSpaceIDs.contains(spaceID) {
            lateWritesForDeletedSpaces.append(spaceID)
        }
        historyCountBySpace[spaceID, default: 0] += 1
    }

    func updateHistoryTitle(spaceID: UUID, url: String, title: String) async throws {}
    func listRecentHistory(spaceID: UUID, limit: Int) async throws -> [HistoryRecord] { [] }
    func searchHistory(spaceID: UUID, query: String, limit: Int) async throws -> [HistoryRecord] { [] }

    func upsertBookmark(_ bookmark: BookmarkRecord) async throws -> BookmarkRecord {
        if bookmarkWriteDelayNs > 0 {
            try await Task.sleep(nanoseconds: bookmarkWriteDelayNs)
        }
        if deletedSpaceIDs.contains(bookmark.spaceID) {
            lateWritesForDeletedSpaces.append(bookmark.spaceID)
        }
        var copy = bookmark
        if copy.id == nil {
            copy.id = Int64(bookmarks.count + 1)
        }
        bookmarks.removeAll { $0.spaceID == copy.spaceID && $0.url == copy.url }
        bookmarks.append(copy)
        return copy
    }

    func deleteBookmark(id: Int64, spaceID: UUID) async throws {
        bookmarks.removeAll { $0.id == id && $0.spaceID == spaceID }
    }

    func deleteBookmarkByURL(spaceID: UUID, url: String) async throws {
        bookmarks.removeAll { $0.spaceID == spaceID && $0.url == url }
    }

    func listBookmarks(spaceID: UUID) async throws -> [BookmarkRecord] {
        bookmarks.filter { $0.spaceID == spaceID }
    }

    func listStartFavorites(spaceID: UUID) async throws -> [BookmarkRecord] { [] }
    func saveStartFavorites(spaceID: UUID, slots: [FavoriteSlot]) async throws {}
    func searchBookmarks(spaceID: UUID, query: String, limit: Int) async throws -> [BookmarkRecord] { [] }

    func upsertDownload(_ download: DownloadRecord) async throws {}
    func listDownloads(spaceID: UUID) async throws -> [DownloadRecord] { [] }
    func deleteDownload(id: UUID) async throws {}

    func clearSpaceData(spaceID: UUID, scope: DataClearingScope) async throws {
        if scope.clearSiteExceptions {
            siteExceptionsBySpace[spaceID] = []
        }
        if scope.clearBookmarksAndFavorites {
            bookmarks.removeAll { $0.spaceID == spaceID }
        }
    }

    func clearAllNormalData(scope: DataClearingScope) async throws {
        if scope.clearSiteExceptions {
            siteExceptionsBySpace.removeAll()
        }
    }

    func upsertSiteException(_ exception: SiteProtectionException) async throws {
        if deletedSpaceIDs.contains(exception.spaceID) {
            lateWritesForDeletedSpaces.append(exception.spaceID)
        }
        upsertedSiteExceptions.append(exception)
        var list = siteExceptionsBySpace[exception.spaceID] ?? []
        list.removeAll { $0.host == exception.host }
        list.append(exception)
        siteExceptionsBySpace[exception.spaceID] = list
    }

    func deleteSiteException(spaceID: UUID, host: String) async throws {
        deletedSiteExceptions.append((spaceID, host))
        siteExceptionsBySpace[spaceID]?.removeAll { $0.host == host }
    }

    func listSiteExceptions(spaceID: UUID) async throws -> [SiteProtectionException] {
        siteExceptionsBySpace[spaceID] ?? []
    }

    func upsertSpace(_ space: BrowserSpace) async throws {
        if deletedSpaceIDs.contains(space.id) {
            lateWritesForDeletedSpaces.append(space.id)
        }
        upsertedSpaces.removeAll { $0.id == space.id }
        upsertedSpaces.append(space)
    }

    func deleteSpace(spaceID: UUID, fallbackActiveSpaceID: UUID) async throws {
        deletedSpaceIDs.append(spaceID)
        upsertedSpaces.removeAll { $0.id == spaceID }
        siteExceptionsBySpace.removeValue(forKey: spaceID)
        bookmarks.removeAll { $0.spaceID == spaceID }
    }

    func spaceDataCounts(spaceID: UUID) async throws -> (bookmarkCount: Int, historyCount: Int, downloadCount: Int, exceptionCount: Int) {
        (
            bookmarkCount: bookmarks.filter { $0.spaceID == spaceID }.count,
            historyCount: historyCountBySpace[spaceID] ?? 0,
            downloadCount: downloadCountBySpace[spaceID] ?? 0,
            exceptionCount: siteExceptionsBySpace[spaceID]?.count ?? 0
        )
    }
}

@MainActor
private final class StubContentBlocker: ContentBlockingManaging {
    var status: ContentBlockerStatus
    var compiledRuleList: WKContentRuleList?
    var activeRuleSummary: ContentBlockerRuleSummary?
    var prepareResult: ContentBlockerStatus
    var retryResult: ContentBlockerStatus
    var ruleListOnRetry: WKContentRuleList?
    var prepareDelayNs: UInt64 = 0
    var prepareCallCount = 0
    var retryCallCount = 0

    init(
        status: ContentBlockerStatus,
        compiledRuleList: WKContentRuleList? = nil,
        activeRuleSummary: ContentBlockerRuleSummary? = nil,
        prepareResult: ContentBlockerStatus? = nil,
        retryResult: ContentBlockerStatus? = nil,
        ruleListOnRetry: WKContentRuleList? = nil
    ) {
        self.status = status
        self.compiledRuleList = compiledRuleList
        self.activeRuleSummary = activeRuleSummary
        self.prepareResult = prepareResult ?? status
        self.retryResult = retryResult ?? status
        self.ruleListOnRetry = ruleListOnRetry ?? compiledRuleList
    }

    func prepareIfNeeded() async -> ContentBlockerStatus {
        prepareCallCount += 1
        if prepareDelayNs > 0 {
            try? await Task.sleep(nanoseconds: prepareDelayNs)
        }
        status = prepareResult
        return status
    }

    func retryCompilation() async -> ContentBlockerStatus {
        retryCallCount += 1
        if prepareDelayNs > 0 {
            try? await Task.sleep(nanoseconds: prepareDelayNs)
        }
        if retryResult.isActive {
            compiledRuleList = ruleListOnRetry
        }
        status = retryResult
        return status
    }

    func invalidateAndRemoveCompiledLists() async {
        compiledRuleList = nil
    }
}

@MainActor
private final class SpyWebViewRegistry: WebViewRegistryManaging {
    let base: WebViewRegistry
    var lastAppliedRuleListByTab: [UUID: WKContentRuleList?] = [:]
    var applyCallCountByTab: [UUID: Int] = [:]
    var removedPersistentSpaceIDs: [UUID] = []
    var liveWebViewCountAtStoreRemovalBySpace: [UUID: Int] = [:]

    init(base: WebViewRegistry) {
        self.base = base
    }

    var liveWebViewCount: Int { base.liveWebViewCount }
    var trackedPersistentStoreIdentifiers: Set<UUID> { base.trackedPersistentStoreIdentifiers }

    func dataStore(for identity: BrowsingIdentity) -> WKWebsiteDataStore {
        base.dataStore(for: identity)
    }

    func existingWebView(for tabID: UUID) -> WKWebView? {
        base.existingWebView(for: tabID)
    }

    func webView(for tab: BrowserTab, inheritedConfiguration: WKWebViewConfiguration?) -> WKWebView {
        base.webView(for: tab, inheritedConfiguration: inheritedConfiguration)
    }

    func removeWebView(for tabID: UUID) {
        base.removeWebView(for: tabID)
    }

    func destroyPrivateSession(_ sessionID: UUID) async {
        await base.destroyPrivateSession(sessionID)
    }

    func clearWebsiteData(for identity: BrowsingIdentity) async {
        await base.clearWebsiteData(for: identity)
    }

    func removePersistentStore(forSpace spaceID: UUID) async {
        // Record how many live WebViews remained for `spaceID` BEFORE base removes the store.
        liveWebViewCountAtStoreRemovalBySpace[spaceID] = base.liveWebViewCount
        removedPersistentSpaceIDs.append(spaceID)
        await base.removePersistentStore(forSpace: spaceID)
    }

    func removeAllTrackedPersistentStores() async {
        await base.removeAllTrackedPersistentStores()
    }

    func applyContentRuleList(_ ruleList: WKContentRuleList?, to tabID: UUID) {
        lastAppliedRuleListByTab[tabID] = ruleList
        applyCallCountByTab[tabID, default: 0] += 1
        base.applyContentRuleList(ruleList, to: tabID)
    }

    func appliedRuleList(for tabID: UUID) -> WKContentRuleList? {
        lastAppliedRuleListByTab[tabID] ?? nil
    }

    func loadCount(for tabID: UUID) -> Int {
        base.loadCount(for: tabID)
    }

    func recordCommittedLoad(for tabID: UUID) {
        base.recordCommittedLoad(for: tabID)
    }
}

@MainActor
final class Phase4BlockingAndSpacesTests: XCTestCase {
    private var registriesToCleanup: [WebViewRegistry] = []
    private var enginesToShutdown: [BrowserEngine] = []
    private var tempDirectoriesToCleanup: [URL] = []

    override func tearDown() async throws {
        let engines = enginesToShutdown
        enginesToShutdown.removeAll()
        for engine in engines {
            await engine.shutdownAndCloseStorage()
        }
        let registries = registriesToCleanup
        registriesToCleanup.removeAll()
        for registry in registries {
            await registry.removeAllTrackedPersistentStores()
        }
        let dirs = tempDirectoriesToCleanup
        tempDirectoriesToCleanup.removeAll()
        for dir in dirs {
            try? FileManager.default.removeItem(at: dir)
        }
        try await super.tearDown()
    }

    private func makeTrackedRegistry(
        runtime: RuntimeEnvironment = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
    ) -> WebViewRegistry {
        let registry = WebViewRegistry(runtime: runtime)
        registriesToCleanup.append(registry)
        return registry
    }

    @discardableResult
    private func track(_ engine: BrowserEngine) -> BrowserEngine {
        enginesToShutdown.append(engine)
        return engine
    }

    private func makeCompiledTestRuleList() async throws -> WKContentRuleList {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaPhase4RuleStore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        tempDirectoriesToCleanup.append(tempDir)

        guard let store = WKContentRuleListStore(url: tempDir) else {
            XCTFail("Expected WKContentRuleListStore(url:) to initialize in temp directory")
            throw NSError(domain: "Phase4Tests", code: 1)
        }
        let json = """
        [
          {
            "trigger": { "url-filter": "tracker\\\\.invalid" },
            "action": { "type": "block" }
          }
        ]
        """
        let compiled = try await store.compileContentRuleList(
            forIdentifier: "sequoia-phase4-test-\(UUID().uuidString)",
            encodedContentRuleList: json
        )
        return try XCTUnwrap(compiled)
    }

    func testGlobalToggleOnAndOffAttachesAndDetachesRulesAcrossLiveWebViews() async throws {
        let ruleList = try await makeCompiledTestRuleList()
        let summary = ContentBlockerRuleSummary(
            identifier: "sequoia-phase4-test",
            version: "1.0.0",
            ruleCount: 1,
            sha256: "abc123",
            usingFallback: false,
            compiledFromCache: false
        )
        let blocker = StubContentBlocker(
            status: .active(ruleCount: 1, version: "1.0.0", usingFallback: false),
            compiledRuleList: ruleList,
            activeRuleSummary: summary
        )
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let spyRegistry = SpyWebViewRegistry(base: makeTrackedRegistry(runtime: runtime))
        let storage = RecordingPhase4Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: spyRegistry,
                storage: storage,
                contentBlocker: blocker
            )
        )

        var settingsChangedCount = 0
        engine.onSettingsChanged = { _ in settingsChangedCount += 1 }

        let tab = engine.openNewTab(
            in: .space(spaces[0].id),
            url: URL(string: "http://127.0.0.1:1/article")!,
            title: "Article"
        )
        XCTAssertTrue(engine.isContentBlockerEnabled)
        XCTAssertEqual(engine.activeRuleSummary, summary)
        XCTAssertTrue(engine.activeTabShieldState().isApplyingToCurrentTab)
        XCTAssertEqual(engine.activeTabShieldState().statusHeadline, "Shields Up")
        XCTAssertTrue(spyRegistry.appliedRuleList(for: tab.id) === ruleList)

        // Toggle global protection OFF -> detaches rule list from live WebViews and persists setting hook.
        engine.setContentBlockerEnabled(false)
        XCTAssertEqual(settingsChangedCount, 1)
        XCTAssertFalse(engine.isContentBlockerEnabled)
        XCTAssertEqual(engine.contentBlockerStatus, .disabled)
        XCTAssertFalse(engine.activeTabShieldState().globalEnabled)
        XCTAssertFalse(engine.activeTabShieldState().isApplyingToCurrentTab)
        XCTAssertEqual(engine.activeTabShieldState().statusHeadline, "Shields Off Globally")
        XCTAssertNil(spyRegistry.appliedRuleList(for: tab.id))

        // Toggle global protection back ON -> immediately reattaches compiled rule list.
        engine.setContentBlockerEnabled(true)
        XCTAssertEqual(settingsChangedCount, 2)
        XCTAssertTrue(engine.isContentBlockerEnabled)
        XCTAssertTrue(engine.contentBlockerStatus.isActive)
        XCTAssertTrue(engine.activeTabShieldState().isApplyingToCurrentTab)
        XCTAssertTrue(spyRegistry.appliedRuleList(for: tab.id) === ruleList)
    }

    func testPerSpaceSiteExceptionIsolationAndClearingScope() async throws {
        let ruleList = try await makeCompiledTestRuleList()
        let blocker = StubContentBlocker(
            status: .active(ruleCount: 1, version: "1.0.0", usingFallback: false),
            compiledRuleList: ruleList
        )
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let spyRegistry = SpyWebViewRegistry(base: makeTrackedRegistry(runtime: runtime))
        let storage = RecordingPhase4Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let designSpace = spaces[1].id

        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: spyRegistry,
                storage: storage,
                contentBlocker: blocker
            )
        )

        let engTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://example.test/page")!,
            title: "Example Eng"
        )
        let designTab = engine.openNewTab(
            in: .space(designSpace),
            url: URL(string: "http://example.test/page")!,
            title: "Example Design"
        )

        XCTAssertTrue(spyRegistry.appliedRuleList(for: engTab.id) === ruleList)
        XCTAssertTrue(spyRegistry.appliedRuleList(for: designTab.id) === ruleList)

        // Pause `example.test` in Engineering ONLY.
        engine.selectTab(id: engTab.id)
        engine.toggleSiteProtectionForActiveTab()
        await engine.flushPendingPersistenceWrites()

        XCTAssertTrue(engine.isProtectionPaused(for: "example.test", in: .space(engSpace)))
        XCTAssertFalse(engine.isProtectionPaused(for: "example.test", in: .space(designSpace)))
        XCTAssertEqual(engine.siteExceptions(inSpace: engSpace), ["example.test"])
        XCTAssertTrue(engine.siteExceptions(inSpace: designSpace).isEmpty)

        let engShield = engine.activeTabShieldState()
        XCTAssertTrue(engShield.isSitePaused)
        XCTAssertFalse(engShield.isApplyingToCurrentTab)
        XCTAssertEqual(engShield.statusHeadline, "Paused on example.test")
        XCTAssertNil(spyRegistry.appliedRuleList(for: engTab.id))
        XCTAssertTrue(spyRegistry.appliedRuleList(for: designTab.id) === ruleList)

        let storedEngExceptions = try await storage.listSiteExceptions(spaceID: engSpace)
        let storedDesignExceptions = try await storage.listSiteExceptions(spaceID: designSpace)
        XCTAssertEqual(storedEngExceptions.map(\.host), ["example.test"])
        XCTAssertTrue(storedDesignExceptions.isEmpty)

        // Switching to Design confirms protection remains active on `example.test` there.
        engine.selectTab(id: designTab.id)
        let designShield = engine.activeTabShieldState()
        XCTAssertFalse(designShield.isSitePaused)
        XCTAssertTrue(designShield.isApplyingToCurrentTab)
        XCTAssertEqual(designShield.statusHeadline, "Shields Up")

        // Clearing site exceptions for Engineering re-enables protection on Engineering's live tab.
        let clearResult = await engine.clearCurrentSpaceData(
            spaceID: engSpace,
            scope: DataClearingScope(
                clearHistory: false,
                clearSiteData: false,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false,
                clearSiteExceptions: true
            )
        )
        XCTAssertEqual(clearResult.outcome, .completeSuccess)
        XCTAssertTrue(clearResult.clearedCategories.contains("site protection exceptions"))
        XCTAssertFalse(engine.isProtectionPaused(for: "example.test", in: .space(engSpace)))
        XCTAssertTrue(engine.siteExceptions(inSpace: engSpace).isEmpty)
        XCTAssertTrue(spyRegistry.appliedRuleList(for: engTab.id) === ruleList)
    }

    func testPrivateSessionSiteExceptionsNeverInheritNormalExceptionsNeverPersistAndPurgeOnClose() async throws {
        let ruleList = try await makeCompiledTestRuleList()
        let blocker = StubContentBlocker(
            status: .active(ruleCount: 1, version: "1.0.0", usingFallback: false),
            compiledRuleList: ruleList
        )
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let spyRegistry = SpyWebViewRegistry(base: makeTrackedRegistry(runtime: runtime))
        let storage = RecordingPhase4Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id

        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: spyRegistry,
                storage: storage,
                contentBlocker: blocker
            )
        )

        // Pause `example.test` in Engineering normal Space first.
        engine.setSiteProtectionPaused(true, for: "example.test", in: .space(engSpace))
        await engine.flushPendingPersistenceWrites()
        let normalUpsertCount = await storage.upsertedSiteExceptions.count
        XCTAssertEqual(normalUpsertCount, 1)

        // Open a Private tab to the same host -> must NOT inherit Engineering's site exception!
        let privateSessionID = UUID()
        let privateTab = engine.openNewPrivateTab(
            sessionID: privateSessionID,
            url: URL(string: "http://example.test/private-check")!
        )
        XCTAssertFalse(engine.isProtectionPaused(for: "example.test", in: .privateSession(privateSessionID)))
        XCTAssertTrue(engine.activeTabShieldState().isPrivate)
        XCTAssertFalse(engine.activeTabShieldState().isSitePaused)
        XCTAssertTrue(engine.activeTabShieldState().isApplyingToCurrentTab)
        XCTAssertTrue(spyRegistry.appliedRuleList(for: privateTab.id) === ruleList)

        // Pause inside the Private tab -> takes effect in memory ONLY, never writes to SQLite!
        engine.toggleSiteProtectionForActiveTab()
        await engine.flushPendingPersistenceWrites()

        XCTAssertTrue(engine.isProtectionPaused(for: "example.test", in: .privateSession(privateSessionID)))
        XCTAssertTrue(engine.activeTabShieldState().isSitePaused)
        XCTAssertNil(spyRegistry.appliedRuleList(for: privateTab.id))
        let upsertCountAfterPrivateToggle = await storage.upsertedSiteExceptions.count
        XCTAssertEqual(
            upsertCountAfterPrivateToggle,
            normalUpsertCount,
            "Private site protection exceptions must NEVER be persisted to storage"
        )

        // Closing the private session destroys all private site exceptions immediately.
        engine.closeActivePrivateSession()
        XCTAssertFalse(engine.isProtectionPaused(for: "example.test", in: .privateSession(privateSessionID)))

        // A new Private session starts with fresh protection active (zero inherited exceptions).
        let freshPrivateSessionID = UUID()
        let freshPrivateTab = engine.openNewPrivateTab(
            sessionID: freshPrivateSessionID,
            url: URL(string: "http://example.test/private-fresh")!
        )
        XCTAssertFalse(engine.isProtectionPaused(for: "example.test", in: .privateSession(freshPrivateSessionID)))
        XCTAssertTrue(engine.activeTabShieldState().isApplyingToCurrentTab)
        XCTAssertTrue(spyRegistry.appliedRuleList(for: freshPrivateTab.id) === ruleList)
    }

    func testUnavailableBlockerHoldsFirstNavigationUntilExplicitRetryOrProceedUnprotected() async throws {
        let ruleList = try await makeCompiledTestRuleList()
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let spaces = BrowserSpace.makeDisposableTestSeeds()

        // Part A: Initial compilation fails -> holds navigation without creating/loading WebView -> retry recovers!
        let recoveringBlocker = StubContentBlocker(
            status: .compiling,
            compiledRuleList: nil,
            prepareResult: .unavailable(reason: "Compiled store unavailable"),
            retryResult: .active(ruleCount: 1, version: "fallback-1", usingFallback: true),
            ruleListOnRetry: ruleList
        )
        let retryRegistry = SpyWebViewRegistry(base: makeTrackedRegistry(runtime: runtime))
        let retryEngine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: retryRegistry,
                storage: RecordingPhase4Storage(),
                contentBlocker: recoveringBlocker
            )
        )

        _ = retryEngine.navigate(input: "http://127.0.0.1:1/protected-first")
        try? await Task.sleep(nanoseconds: 60_000_000)

        XCTAssertEqual(retryEngine.contentBlockerStatus, .unavailable(reason: "Compiled store unavailable"))
        XCTAssertNil(
            retryRegistry.existingWebView(for: retryEngine.activeTabID),
            "Unavailable content blocker must hold navigation instead of silently browsing unprotected"
        )
        XCTAssertTrue(retryEngine.activeTabShieldState().isAwaitingInitialProtectionDecision)
        XCTAssertNotNil(retryEngine.activeTab.lastError)

        // Explicit retry compiles rules and navigates WITH the rule list attached.
        retryEngine.retryPendingProtectedNavigation()
        try? await Task.sleep(nanoseconds: 60_000_000)

        XCTAssertTrue(retryEngine.contentBlockerStatus.isActive)
        XCTAssertFalse(retryEngine.activeTabShieldState().isAwaitingInitialProtectionDecision)
        XCTAssertNotNil(retryRegistry.existingWebView(for: retryEngine.activeTabID))
        XCTAssertTrue(retryRegistry.appliedRuleList(for: retryEngine.activeTabID) === ruleList)

        // Part B: Explicit "Continue Without Protection" releases the held navigation unprotected.
        let failingBlocker = StubContentBlocker(
            status: .unavailable(reason: "Rule JSON rejected"),
            compiledRuleList: nil,
            prepareResult: .unavailable(reason: "Rule JSON rejected"),
            retryResult: .unavailable(reason: "Rule JSON rejected")
        )
        let proceedRegistry = SpyWebViewRegistry(base: makeTrackedRegistry(runtime: runtime))
        let proceedEngine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: BrowserSpace.makeDisposableTestSeeds()),
                registry: proceedRegistry,
                storage: RecordingPhase4Storage(),
                contentBlocker: failingBlocker
            )
        )

        _ = proceedEngine.navigate(input: "http://127.0.0.1:1/unprotected-choice")
        XCTAssertNil(proceedRegistry.existingWebView(for: proceedEngine.activeTabID))
        XCTAssertTrue(proceedEngine.activeTabShieldState().isAwaitingInitialProtectionDecision)

        proceedEngine.proceedUnprotectedForPendingBlockedNavigation()
        XCTAssertFalse(proceedEngine.activeTabShieldState().isAwaitingInitialProtectionDecision)
        XCTAssertNil(proceedEngine.activeTab.lastError)
        XCTAssertNotNil(proceedRegistry.existingWebView(for: proceedEngine.activeTabID))
        XCTAssertNil(proceedRegistry.appliedRuleList(for: proceedEngine.activeTabID))
    }

    func testSpacesLifecycleCreateRenameDeleteSummaryAndDeletedSpaceBlocksLateWrites() async throws {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let spyRegistry = SpyWebViewRegistry(base: makeTrackedRegistry(runtime: runtime))
        let storage = RecordingPhase4Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let designSpace = spaces[1].id
        let readingSpace = spaces[2].id

        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: spyRegistry,
                storage: storage
            )
        )

        XCTAssertTrue(engine.canDeleteSpace)

        // Create and rename a custom Space.
        let presetRose = SpaceColorPreset.allPresets[3]
        let presetAmber = SpaceColorPreset.allPresets[4]
        let created = try XCTUnwrap(engine.createSpace(name: "Research", colorPreset: presetRose, activate: true))
        XCTAssertEqual(engine.activeSpaceID, created.id)
        XCTAssertEqual(engine.favoritesBySpace[created.id]?.count, 6)

        XCTAssertTrue(engine.renameSpace(id: created.id, newName: "Labs", colorPreset: presetAmber))
        XCTAssertEqual(engine.spaces.first(where: { $0.id == created.id })?.name, "Labs")

        // Populate Labs with a live tab, bookmark, and site exception.
        let labsTab = engine.openNewTab(
            in: .space(created.id),
            url: URL(string: "http://127.0.0.1:1/labs-doc")!,
            title: "Labs Doc"
        )
        engine.setSiteProtectionPaused(true, for: "example.test", in: .space(created.id))
        engine.toggleBookmarkForCurrentTab()
        await engine.flushPendingPersistenceWrites()

        let fetchedSummary = await engine.deletionSummary(forSpace: created.id)
        let summary = try XCTUnwrap(fetchedSummary)
        XCTAssertEqual(summary.spaceName, "Labs")
        XCTAssertGreaterThanOrEqual(summary.openTabCount, 2)
        XCTAssertEqual(summary.bookmarkCount, 1)
        XCTAssertEqual(summary.exceptionCount, 1)
        XCTAssertTrue(summary.confirmationMessage.contains("Labs"))

        // Queue a delayed write for Labs right before deleting Labs -> invalidation & deletedSpaceIDs must block it.
        await storage.setBookmarkWriteDelay(nanoseconds: 40_000_000)
        _ = engine.openNewTab(
            in: .space(created.id),
            url: URL(string: "http://127.0.0.1:1/labs-late")!,
            title: "Labs Late"
        )
        engine.toggleBookmarkForCurrentTab()

        let deletionResult = await engine.deleteSpaceConfirmed(id: created.id)
        XCTAssertTrue(deletionResult.succeeded)
        XCTAssertNil(deletionResult.warningMessage)
        XCTAssertFalse(engine.spaces.contains(where: { $0.id == created.id }))
        XCTAssertNil(spyRegistry.existingWebView(for: labsTab.id))
        XCTAssertTrue(spyRegistry.removedPersistentSpaceIDs.contains(created.id))
        XCTAssertEqual(
            spyRegistry.liveWebViewCountAtStoreRemovalBySpace[created.id],
            0,
            "All live WebViews in a deleted Space must be closed BEFORE removing its persistent WKWebsiteDataStore"
        )

        // Late writes targeting the deleted Space must be ignored and never recreate it.
        XCTAssertFalse(engine.renameSpace(id: created.id, newName: "Zombie Space"))
        engine.setSiteProtectionPaused(true, for: "late.test", in: .space(created.id))
        await engine.flushPendingPersistenceWrites()

        XCTAssertTrue(engine.siteExceptions(inSpace: created.id).isEmpty)
        let deletedIDs = await storage.deletedSpaceIDs
        let lateWrites = await storage.lateWritesForDeletedSpaces
        XCTAssertTrue(deletedIDs.contains(created.id))
        XCTAssertTrue(lateWrites.isEmpty, "Deleted Space must never receive late persistence writes")

        // Delete down to a single Space and confirm last-Space deletion is refused.
        let delDesign = await engine.deleteSpaceConfirmed(id: designSpace)
        XCTAssertTrue(delDesign.succeeded)
        let delReading = await engine.deleteSpaceConfirmed(id: readingSpace)
        XCTAssertTrue(delReading.succeeded)

        XCTAssertEqual(engine.spaces.map(\.id), [engSpace])
        XCTAssertFalse(engine.canDeleteSpace)
        let lastSummary = await engine.deletionSummary(forSpace: engSpace)
        XCTAssertNil(lastSummary)

        let lastDeleteResult = await engine.deleteSpaceConfirmed(id: engSpace)
        XCTAssertFalse(lastDeleteResult.succeeded)
        XCTAssertEqual(engine.spaces.map(\.id), [engSpace])
    }

    func testWebViewRegistryApplyContentRuleListPreservesUserScripts() async throws {
        let ruleList = try await makeCompiledTestRuleList()
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let tab = BrowserTab(identity: .space(UUID()))
        let webView = registry.webView(for: tab)

        let userScript = WKUserScript(
            source: "window.__sequoiaTestMarker = true;",
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        webView.configuration.userContentController.addUserScript(userScript)
        XCTAssertEqual(webView.configuration.userContentController.userScripts.count, 1)

        registry.applyContentRuleList(ruleList, to: tab.id)
        XCTAssertEqual(
            webView.configuration.userContentController.userScripts.count,
            1,
            "Applying a WKContentRuleList must never remove registered WKUserScripts"
        )

        registry.applyContentRuleList(nil, to: tab.id)
        XCTAssertEqual(
            webView.configuration.userContentController.userScripts.count,
            1,
            "Clearing WKContentRuleLists must never remove registered WKUserScripts"
        )

        registry.removeWebView(for: tab.id)
    }
}
