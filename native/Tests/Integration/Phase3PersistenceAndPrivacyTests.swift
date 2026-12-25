import AppKit
import Foundation
import os
import QuartzCore
import WebKit
import XCTest
@testable import SequoiaBrowser

private final class Phase3WeakRef<Object: AnyObject> {
    weak var value: Object?
    init(_ value: Object?) {
        self.value = value
    }
}

private struct RecordedDownloadChoice: Sendable, Equatable {
    let suggestedFilename: String
    let isPrivate: Bool
    let returnedURL: URL?
}

private actor FailingClearStorage: BrowserStorageManaging {
    var recoveryNotice: DatabaseRecoveryNotice? { nil }
    var availabilityState: StorageAvailabilityState { .ready }

    func loadSessionSnapshot() async throws -> SessionSnapshot? { nil }
    func saveSessionSnapshot(_ snapshot: SessionSnapshot) async throws {}
    func recordHistoryVisit(spaceID: UUID, url: String, title: String, visitedAt: Date) async throws {}
    func updateHistoryTitle(spaceID: UUID, url: String, title: String) async throws {}
    func listRecentHistory(spaceID: UUID, limit: Int) async throws -> [HistoryRecord] { [] }
    func searchHistory(spaceID: UUID, query: String, limit: Int) async throws -> [HistoryRecord] { [] }
    func upsertBookmark(_ bookmark: BookmarkRecord) async throws -> BookmarkRecord { bookmark }
    func deleteBookmark(id: Int64, spaceID: UUID) async throws {}
    func deleteBookmarkByURL(spaceID: UUID, url: String) async throws {}
    func listBookmarks(spaceID: UUID) async throws -> [BookmarkRecord] { [] }
    func listStartFavorites(spaceID: UUID) async throws -> [BookmarkRecord] { [] }
    func saveStartFavorites(spaceID: UUID, slots: [FavoriteSlot]) async throws {}
    func searchBookmarks(spaceID: UUID, query: String, limit: Int) async throws -> [BookmarkRecord] { [] }
    func upsertDownload(_ download: DownloadRecord) async throws {}
    func listDownloads(spaceID: UUID) async throws -> [DownloadRecord] { [] }
    func deleteDownload(id: UUID) async throws {}

    func clearSpaceData(spaceID: UUID, scope: DataClearingScope) async throws {
        throw StorageRuntimeError.unavailable("Simulated SQLite clearSpaceData failure")
    }

    func clearAllNormalData(scope: DataClearingScope) async throws {
        throw StorageRuntimeError.unavailable("Simulated SQLite clearAllNormalData failure")
    }
}

private actor ProxyStorageDouble: BrowserStorageManaging {
    private let underlying: BrowserStorageManaging
    private var initializeDelayMs: UInt64 = 0
    private var writeDelayMs: UInt64 = 0
    private var failLoadSessionSnapshot: Bool = false
    private var failSaveSessionSnapshot: Bool = false
    private var failListBookmarks: Bool = false
    private var failUpsertBookmark: Bool = false
    private var failSaveStartFavorites: Bool = false
    private var failCloseStorage: Bool = false
    private var closeStorageDelayMs: UInt64 = 0
    private var closeStorageCallCountValue: Int = 0
    private var inFlightCloseCount: Int = 0
    private var activeCloseSleepTasks: [UUID: Task<Void, Never>] = [:]
    private var closeDrainWaiters: [CheckedContinuation<Void, Never>] = []

    init(underlying: BrowserStorageManaging) {
        self.underlying = underlying
    }

    func setInitializeDelay(milliseconds: UInt64) {
        initializeDelayMs = milliseconds
    }

    func setWriteDelay(milliseconds: UInt64) {
        writeDelayMs = milliseconds
    }

    func setFailLoadSessionSnapshot(_ shouldFail: Bool) {
        failLoadSessionSnapshot = shouldFail
    }

    func setFailSaveSessionSnapshot(_ shouldFail: Bool) {
        failSaveSessionSnapshot = shouldFail
    }

    func setFailListBookmarks(_ shouldFail: Bool) {
        failListBookmarks = shouldFail
    }

    func setFailUpsertBookmark(_ shouldFail: Bool) {
        failUpsertBookmark = shouldFail
    }

    func setFailSaveStartFavorites(_ shouldFail: Bool) {
        failSaveStartFavorites = shouldFail
    }

    func setFailCloseStorage(_ shouldFail: Bool) {
        failCloseStorage = shouldFail
    }

    func setCloseStorageDelay(milliseconds: UInt64) {
        closeStorageDelayMs = milliseconds
    }

    var closeStorageCallCount: Int {
        closeStorageCallCountValue
    }

    func releaseAndDrainInFlightCloseStorage() async {
        closeStorageDelayMs = 0
        failCloseStorage = false
        let tasks = Array(activeCloseSleepTasks.values)
        activeCloseSleepTasks.removeAll()
        for task in tasks {
            task.cancel()
        }
        if inFlightCloseCount > 0 {
            await withCheckedContinuation { continuation in
                closeDrainWaiters.append(continuation)
            }
        }
    }

    func resetAllFaultsForTeardown() async {
        initializeDelayMs = 0
        writeDelayMs = 0
        failLoadSessionSnapshot = false
        failSaveSessionSnapshot = false
        failListBookmarks = false
        failUpsertBookmark = false
        failSaveStartFavorites = false
        await releaseAndDrainInFlightCloseStorage()
    }

    var recoveryNotice: DatabaseRecoveryNotice? {
        get async { await underlying.recoveryNotice }
    }

    var availabilityState: StorageAvailabilityState {
        get async { await underlying.availabilityState }
    }

    func initializeStorageIfNeeded() async -> StorageAvailabilityState {
        if initializeDelayMs > 0 {
            try? await Task.sleep(for: .milliseconds(initializeDelayMs))
        }
        return await underlying.initializeStorageIfNeeded()
    }

    func retryStorageInitialization() async -> StorageAvailabilityState {
        if initializeDelayMs > 0 {
            try? await Task.sleep(for: .milliseconds(initializeDelayMs))
        }
        return await underlying.retryStorageInitialization()
    }

    func closeStorage() async throws {
        closeStorageCallCountValue += 1
        inFlightCloseCount += 1
        defer {
            inFlightCloseCount -= 1
            if inFlightCloseCount == 0 {
                let waiters = closeDrainWaiters
                closeDrainWaiters.removeAll()
                for waiter in waiters {
                    waiter.resume()
                }
            }
        }
        let delayMs = closeStorageDelayMs
        if delayMs > 0 {
            let sleepID = UUID()
            let sleepTask = Task.detached {
                _ = try? await Task.sleep(for: .milliseconds(delayMs))
            }
            activeCloseSleepTasks[sleepID] = sleepTask
            await sleepTask.value
            activeCloseSleepTasks.removeValue(forKey: sleepID)
        }
        if failCloseStorage {
            throw StorageRuntimeError.unavailable("Simulated closeStorage failure")
        }
        try await underlying.closeStorage()
    }

    func loadSessionSnapshot() async throws -> SessionSnapshot? {
        if failLoadSessionSnapshot {
            throw StorageRuntimeError.unavailable("Simulated loadSessionSnapshot failure")
        }
        return try await underlying.loadSessionSnapshot()
    }

    func saveSessionSnapshot(_ snapshot: SessionSnapshot) async throws {
        if writeDelayMs > 0 {
            try? await Task.sleep(for: .milliseconds(writeDelayMs))
        }
        if failSaveSessionSnapshot {
            throw StorageRuntimeError.unavailable("Simulated saveSessionSnapshot failure")
        }
        try await underlying.saveSessionSnapshot(snapshot)
    }

    func recordHistoryVisit(spaceID: UUID, url: String, title: String, visitedAt: Date) async throws {
        if writeDelayMs > 0 {
            try? await Task.sleep(for: .milliseconds(writeDelayMs))
        }
        try await underlying.recordHistoryVisit(spaceID: spaceID, url: url, title: title, visitedAt: visitedAt)
    }

    func updateHistoryTitle(spaceID: UUID, url: String, title: String) async throws {
        try await underlying.updateHistoryTitle(spaceID: spaceID, url: url, title: title)
    }

    func listRecentHistory(spaceID: UUID, limit: Int) async throws -> [HistoryRecord] {
        try await underlying.listRecentHistory(spaceID: spaceID, limit: limit)
    }

    func searchHistory(spaceID: UUID, query: String, limit: Int) async throws -> [HistoryRecord] {
        try await underlying.searchHistory(spaceID: spaceID, query: query, limit: limit)
    }

    func upsertBookmark(_ bookmark: BookmarkRecord) async throws -> BookmarkRecord {
        if failUpsertBookmark {
            throw StorageRuntimeError.unavailable("Simulated upsertBookmark failure")
        }
        return try await underlying.upsertBookmark(bookmark)
    }

    func deleteBookmark(id: Int64, spaceID: UUID) async throws {
        try await underlying.deleteBookmark(id: id, spaceID: spaceID)
    }

    func deleteBookmarkByURL(spaceID: UUID, url: String) async throws {
        try await underlying.deleteBookmarkByURL(spaceID: spaceID, url: url)
    }

    func listBookmarks(spaceID: UUID) async throws -> [BookmarkRecord] {
        if failListBookmarks {
            throw StorageRuntimeError.unavailable("Simulated listBookmarks refresh failure")
        }
        return try await underlying.listBookmarks(spaceID: spaceID)
    }

    func listStartFavorites(spaceID: UUID) async throws -> [BookmarkRecord] {
        try await underlying.listStartFavorites(spaceID: spaceID)
    }

    func saveStartFavorites(spaceID: UUID, slots: [FavoriteSlot]) async throws {
        if failSaveStartFavorites {
            throw StorageRuntimeError.unavailable("Simulated saveStartFavorites failure")
        }
        try await underlying.saveStartFavorites(spaceID: spaceID, slots: slots)
    }

    func searchBookmarks(spaceID: UUID, query: String, limit: Int) async throws -> [BookmarkRecord] {
        try await underlying.searchBookmarks(spaceID: spaceID, query: query, limit: limit)
    }

    func upsertDownload(_ download: DownloadRecord) async throws {
        try await underlying.upsertDownload(download)
    }

    func listDownloads(spaceID: UUID) async throws -> [DownloadRecord] {
        try await underlying.listDownloads(spaceID: spaceID)
    }

    func deleteDownload(id: UUID) async throws {
        try await underlying.deleteDownload(id: id)
    }

    func clearSpaceData(spaceID: UUID, scope: DataClearingScope) async throws {
        try await underlying.clearSpaceData(spaceID: spaceID, scope: scope)
    }

    func clearAllNormalData(scope: DataClearingScope) async throws {
        try await underlying.clearAllNormalData(scope: scope)
    }
}

private final class TestDownloadDestinationChooser: DownloadDestinationChoosing, Sendable {
    private let directory: URL
    private let state: OSAllocatedUnfairLock<State>

    private struct State: Sendable {
        var choices: [RecordedDownloadChoice] = []
        var shouldCancelNext: Bool = false
    }

    init(directory: URL) {
        self.directory = directory
        self.state = OSAllocatedUnfairLock(initialState: State())
    }

    var recordedChoices: [RecordedDownloadChoice] {
        state.withLock { $0.choices }
    }

    @MainActor
    func chooseDestination(suggestedFilename: String, isPrivate: Bool) async -> URL? {
        let shouldCancel = state.withLock { s -> Bool in
            let flag = s.shouldCancelNext
            s.shouldCancelNext = false
            return flag
        }
        let target: URL? = shouldCancel ? nil : directory.appendingPathComponent(suggestedFilename)
        state.withLock { s in
            s.choices.append(
                RecordedDownloadChoice(
                    suggestedFilename: suggestedFilename,
                    isPrivate: isPrivate,
                    returnedURL: target
                )
            )
        }
        return target
    }
}

@MainActor
final class Phase3PersistenceAndPrivacyTests: XCTestCase {
    private var fixtures: FixtureEnvironment!
    private var testWindow: NSWindow?
    private var containerView: WebViewContainerView?
    private var activeEngines: [BrowserEngine] = []
    private var trackedDatabases: [BrowserDatabase] = []
    private var trackedManagedStorages: [ManagedBrowserStorage] = []
    private var trackedProxies: [ProxyStorageDouble] = []
    private var disposableSpaceIDs: [UUID] = []
    private var temporaryDirectories: [URL] = []
    private var isolatedPrefStores: [PreferencesStore] = []

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try await FixtureEnvironment.resolve()
        try await fixtures.resetAll()
        activeEngines = []
        trackedDatabases = []
        trackedManagedStorages = []
        trackedProxies = []
        disposableSpaceIDs = []
        temporaryDirectories = []
        isolatedPrefStores = []

        let container = WebViewContainerView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
        let window = NSWindow(
            contentRect: NSRect(x: -2400, y: -2400, width: 1024, height: 768),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = container
        window.orderBack(nil)

        self.containerView = container
        self.testWindow = window
    }

    override func tearDown() async throws {
        // Step 1: Detach hosted window views and close test window.
        containerView?.detachIfCurrentlyHosting()
        testWindow?.contentView = nil
        testWindow?.close()
        testWindow = nil
        containerView = nil

        // Step 1.5: Reset any injected proxy faults/delays and drain in-flight delayed close operations.
        var proxiesToDrain = trackedProxies
        trackedProxies.removeAll()
        for proxy in proxiesToDrain {
            await proxy.resetAllFaultsForTeardown()
        }

        // Step 2: Stop operations, drain persistence, tear down WebViews, close engine storage,
        // and remove tracked persistent stores.
        var enginesToTeardown = activeEngines
        activeEngines.removeAll()
        for engine in enginesToTeardown {
            for spaceID in disposableSpaceIDs {
                await engine.clearWebsiteData(for: .space(spaceID))
            }
            await engine.shutdownAndCloseStorage()
            await engine.registry.removeAllTrackedPersistentStores()
        }

        // Step 3: Remove any remaining disposable WKWebsiteDataStore identifiers.
        await drainMainRunLoop(milliseconds: 50)
        for spaceID in disposableSpaceIDs {
            try? await WKWebsiteDataStore.remove(forIdentifier: spaceID)
        }
        disposableSpaceIDs.removeAll()

        // Step 4: Explicitly close every tracked ManagedBrowserStorage and BrowserDatabase.
        var managedToClose = trackedManagedStorages
        trackedManagedStorages.removeAll()
        for managed in managedToClose {
            try? await managed.closeStorage()
        }

        var databasesToClose = trackedDatabases
        trackedDatabases.removeAll()
        for db in databasesToClose {
            try? await db.closeStorage()
        }

        // Step 5: Release all strong references and isolated preference files.
        enginesToTeardown.removeAll()
        proxiesToDrain.removeAll()
        managedToClose.removeAll()
        databasesToClose.removeAll()
        for prefs in isolatedPrefStores {
            prefs.removeIsolatedSuite()
        }
        isolatedPrefStores.removeAll()

        // Step 6: Drain RunLoop so ARC/SQLite vnodes release completely.
        await drainMainRunLoop(milliseconds: 50)

        // Step 7: Only after all SQLite pools are closed & released, remove temp directories.
        for dir in temporaryDirectories {
            try? FileManager.default.removeItem(at: dir)
        }
        temporaryDirectories.removeAll()

        fixtures?.tearDown()
        fixtures = nil
        try await super.tearDown()
    }

    // MARK: - Test 1: Private Browsing Canary Zero-Leak & Bidirectional Isolation

    func testPrivateBrowsingCanaryLeavesZeroPersistentTracesAndIsolatesBothDirections() async throws {
        let canaryToken = "CANARY-\(UUID().uuidString)"
        let privateStorageToken = "private-only-token-\(UUID().uuidString.prefix(8))"
        let normalStorageToken = "normal-token-\(UUID().uuidString.prefix(8))"

        let tempRoot = try makeTempDirectory(prefix: "p3-canary")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let downloadsDir = tempRoot.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        let db = try makeTrackedDatabase(at: dbURL)
        let testRuntime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let prefs = PreferencesStore(runtime: testRuntime)
        isolatedPrefStores.append(prefs)
        let prefsFileURL = try XCTUnwrap(
            prefs.fileURL,
            "Hosted test PreferencesStore must resolve an isolated JSON file URL inside temporaryDirectory"
        )
        XCTAssertTrue(
            prefsFileURL.standardizedFileURL.path.hasPrefix(
                FileManager.default.temporaryDirectory.standardizedFileURL.path
            ),
            "Isolated PreferencesStore file must reside strictly inside temporaryDirectory"
        )
        prefs.saveSettings(.default)

        let chooser = TestDownloadDestinationChooser(directory: downloadsDir)
        let normalSpaceID = UUID()
        let engine = makeDisposableEngine(
            spaceIDs: [normalSpaceID],
            storage: db,
            destinationChooser: chooser
        )
        engine.onSettingsChanged = { updated in
            prefs.saveSettings(updated)
        }
        await engine.persistSessionNow()

        // 1. Seed normal browsing state on /storage (cookies, localStorage, IndexedDB, history, bookmark).
        let storageURL = fixtures.originA.url(for: "/storage")
        let normalTabID = engine.activeTabID
        engine.navigate(input: storageURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let normalWebView = try XCTUnwrap(engine.activeWebView)

        let normalWrite = try await callStorageFunction("writeAll", argument: normalStorageToken, in: normalWebView)
        XCTAssertEqual(normalWrite["cookie"] as? String, normalStorageToken)
        XCTAssertEqual(normalWrite["localStorage"] as? String, normalStorageToken)
        XCTAssertEqual(normalWrite["indexedDB"] as? String, normalStorageToken)

        engine.toggleBookmarkForCurrentTab()
        try await waitUntilAsync(timeout: 5.0, description: "normal history & bookmark persisted") {
            let history = try await db.listRecentHistory(spaceID: normalSpaceID, limit: 20)
            let bookmarks = try await db.listBookmarks(spaceID: normalSpaceID)
            return !history.isEmpty && !bookmarks.isEmpty
        }

        // 2. Open a Private Tab and visit /private-canary/<token>.
        let privateTab = engine.openNewPrivateTab()
        let canaryURL = fixtures.originA.url(for: "/private-canary/\(canaryToken)")
        engine.navigate(input: canaryURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/private-canary/\(canaryToken)")
        let privateWebView = try XCTUnwrap(engine.activeWebView)

        let canaryTitle = engine.activeTab.title
        let canaryCookie = try await evaluateString("document.cookie", in: privateWebView)
        let canaryLS = try await evaluateString("window.localStorage.getItem('sequoia_canary') || ''", in: privateWebView)
        XCTAssertTrue(canaryTitle.contains(canaryToken), "Canary page title should contain token")
        XCTAssertTrue(canaryCookie.contains(canaryToken), "Canary cookie should be set inside private tab")
        XCTAssertEqual(canaryLS, canaryToken, "Canary localStorage should be set inside private tab")

        // 3. Command search inside private tab: sees active private tab, excludes normal persistent data.
        let privateCanarySearch = await engine.searchCommandsAsync(query: canaryToken, openInNewTab: false)
        XCTAssertTrue(
            privateCanarySearch.contains(where: { $0.kind == .openTab && $0.tabID == privateTab.id }),
            "Private search should still see the active private tab"
        )
        XCTAssertFalse(
            privateCanarySearch.contains(where: { $0.kind == .history || $0.kind == .bookmark || $0.kind == .favorite }),
            "Private search must never return persistent history, bookmarks, or favorites"
        )

        let normalLeakSearch = await engine.searchCommandsAsync(query: "Storage", openInNewTab: false)
        XCTAssertFalse(
            normalLeakSearch.contains(where: { $0.kind == .history || $0.kind == .bookmark || $0.kind == .favorite }),
            "Private search must not suggest normal Space history or bookmarks"
        )

        // 4. Bookmarking & pinning inside private tab must be strict no-ops.
        engine.toggleBookmarkForCurrentTab()
        engine.togglePin()
        XCTAssertFalse(engine.isCurrentTabBookmarked)
        XCTAssertFalse(engine.activeTab.isPinned)
        XCTAssertTrue(engine.globalPins.isEmpty)

        // 5. Visit /storage inside the same private tab -> normal -> private isolation & write private token.
        engine.navigate(input: storageURL.absoluteString)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let privateInitialRead = try await callStorageFunction("readAll", argument: nil, in: privateWebView)
        XCTAssertNil(privateInitialRead["cookie"] as? String, "Normal cookies must not leak into private session")
        XCTAssertNil(privateInitialRead["localStorage"] as? String, "Normal localStorage must not leak into private session")
        XCTAssertNil(privateInitialRead["indexedDB"] as? String, "Normal IndexedDB must not leak into private session")

        let privateWrite = try await callStorageFunction("writeAll", argument: privateStorageToken, in: privateWebView)
        XCTAssertEqual(privateWrite["cookie"] as? String, privateStorageToken)
        XCTAssertEqual(privateWrite["localStorage"] as? String, privateStorageToken)
        XCTAssertEqual(privateWrite["indexedDB"] as? String, privateStorageToken)

        // 6. Trigger a download in the private tab -> file saved to disk, ZERO SQLite rows.
        engine.navigate(input: fixtures.originA.url(for: "/download/sample.txt").absoluteString)
        try await waitUntil(timeout: 10.0, description: "private download completes") {
            engine.downloadManager.downloads.contains(where: { $0.isPrivate && $0.state == .completed })
        }
        let privateDownload = try XCTUnwrap(
            engine.downloadManager.downloads.first(where: { $0.isPrivate && $0.state == .completed })
        )
        let savedPrivateFileURL = try XCTUnwrap(privateDownload.destinationURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedPrivateFileURL.path))
        XCTAssertNil(privateDownload.destinationBookmark, "Private download must never persist a security-scoped bookmark")
        let dbDownloadsDuringPrivate = try await db.listDownloads(spaceID: normalSpaceID)
        XCTAssertTrue(dbDownloadsDuringPrivate.isEmpty, "Private download must never write to SQLite downloads table")

        // 7. Close the last private tab, allow async teardown, and persist session snapshot.
        engine.closeTab(id: privateTab.id)
        await drainMainRunLoop(milliseconds: 250)
        await engine.persistSessionNow()
        XCTAssertTrue(engine.downloadManager.downloads.filter(\.isPrivate).isEmpty)

        // 8. Inspect SQLite logical queries for any canary or private token leakage.
        let historyRows = try await db.listRecentHistory(spaceID: normalSpaceID, limit: 100)
        let ftsHistoryMatches = try await db.searchHistory(spaceID: normalSpaceID, query: canaryToken, limit: 20)
        let bookmarkRows = try await db.listBookmarks(spaceID: normalSpaceID)
        let ftsBookmarkMatches = try await db.searchBookmarks(spaceID: normalSpaceID, query: canaryToken, limit: 20)
        let downloadRows = try await db.listDownloads(spaceID: normalSpaceID)
        let snapshot = try await db.loadSessionSnapshot()

        XCTAssertFalse(historyRows.contains(where: { $0.url.contains(canaryToken) || $0.title.contains(canaryToken) }))
        XCTAssertTrue(ftsHistoryMatches.isEmpty)
        XCTAssertFalse(bookmarkRows.contains(where: { $0.url.contains(canaryToken) || $0.title.contains(canaryToken) }))
        XCTAssertTrue(ftsBookmarkMatches.isEmpty)
        XCTAssertTrue(downloadRows.isEmpty)
        XCTAssertFalse(
            (snapshot?.savedTabs ?? []).contains(where: {
                ($0.url ?? "").contains(canaryToken) || $0.title.contains(canaryToken)
            })
        )

        // 9. Scan raw bytes of sequoia.sqlite, sequoia.sqlite-wal, sequoia.sqlite-shm.
        let sqliteFiles = [
            dbURL,
            URL(fileURLWithPath: dbURL.path + "-wal"),
            URL(fileURLWithPath: dbURL.path + "-shm"),
        ]
        for fileURL in sqliteFiles where FileManager.default.fileExists(atPath: fileURL.path) {
            let rawData = try Data(contentsOf: fileURL)
            XCTAssertNil(
                rawData.range(of: Data(canaryToken.utf8)),
                "Canary token leaked into raw bytes of \(fileURL.lastPathComponent)"
            )
            XCTAssertNil(
                rawData.range(of: Data(privateStorageToken.utf8)),
                "Private storage token leaked into raw bytes of \(fileURL.lastPathComponent)"
            )
        }

        // 10. Scan PreferencesStore isolated JSON file raw bytes (zero UserDefaults(suiteName:) plist leakage).
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: prefsFileURL.path),
            "Expected isolated PreferencesStore JSON file inside temporaryDirectory"
        )
        let prefsRawData = try Data(contentsOf: prefsFileURL)
        XCTAssertNil(
            prefsRawData.range(of: Data(canaryToken.utf8)),
            "Canary token leaked into isolated preferences.json"
        )
        XCTAssertNil(
            prefsRawData.range(of: Data(privateStorageToken.utf8)),
            "Private storage token leaked into isolated preferences.json"
        )

        // 11. Private -> normal isolation: normal tab on /storage still has only normalStorageToken.
        engine.selectTab(id: normalTabID)
        attachActiveWebView(from: engine)
        engine.reload()
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let normalReloaded = try await callStorageFunction("readAll", argument: nil, in: normalWebView)
        XCTAssertEqual(normalReloaded["cookie"] as? String, normalStorageToken)
        XCTAssertEqual(normalReloaded["localStorage"] as? String, normalStorageToken)
        XCTAssertEqual(normalReloaded["indexedDB"] as? String, normalStorageToken)

        // 12. Fresh private session starts completely empty (zero carryover from closed private session).
        _ = engine.openNewPrivateTab()
        engine.navigate(input: storageURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let freshPrivateWebView = try XCTUnwrap(engine.activeWebView)
        let freshPrivateRead = try await callStorageFunction("readAll", argument: nil, in: freshPrivateWebView)
        XCTAssertNil(freshPrivateRead["cookie"] as? String, "Fresh private session must have no prior cookies")
        XCTAssertNil(freshPrivateRead["localStorage"] as? String, "Fresh private session must have no prior localStorage")
        XCTAssertNil(freshPrivateRead["indexedDB"] as? String, "Fresh private session must have no prior IndexedDB")
    }

    // MARK: - Test 2: Session Quit/Relaunch, Lazy Loading & No POST Replay

    func testSessionQuitRelaunchLazyLoadingAndNoPostReplay() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-session")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")

        let engID = UUID()
        let designID = UUID()
        let spaces = [
            BrowserSpace(id: engID, name: "Engineering", dotColorHexDark: "#60A5FA", dotColorHexLight: "#2563EB", sortOrder: 0),
            BrowserSpace(id: designID, name: "Design", dotColorHexDark: "#A78BFA", dotColorHexLight: "#7C3AED", sortOrder: 1),
        ]

        let pageAURL = fixtures.originA.url(for: "/page-a")
        let pageBURL = fixtures.originA.url(for: "/page-b")
        let favoriteURL = fixtures.originB.url(for: "/")

        var pinnedTabID: UUID!
        var selectedPageBTabID: UUID!
        var startPageTabID: UUID!
        var designFormTabID: UUID!

        // Scope 1: Populate normal + private state and persist session before simulated quit.
        do {
            let db = try makeTrackedDatabase(at: dbURL)
            let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: db)
            await engine.persistSessionNow()

            // Engineering Space: pin /page-a, select /page-b (bookmarked), set favorite slot 0, open Start Page tab.
            pinnedTabID = engine.activeTabID
            engine.navigate(input: pageAURL.absoluteString)
            attachActiveWebView(from: engine)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
            engine.togglePin(tabID: pinnedTabID)
            XCTAssertTrue(engine.tabStore.tab(withID: pinnedTabID)?.isPinned == true)

            let tabB = engine.openNewTab(in: .space(engID), url: pageBURL, activate: true)
            selectedPageBTabID = tabB.id
            attachActiveWebView(from: engine)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-b")
            engine.toggleBookmarkForCurrentTab()

            engine.updateFavoriteSlot(
                spaceID: engID,
                slotIndex: 0,
                title: "Origin B Home",
                url: favoriteURL.absoluteString
            )

            let startTab = engine.openNewTab(in: .space(engID), url: nil, activate: false)
            startPageTabID = startTab.id

            // Wait for async bookmark & start favorite writes to commit to SQLite.
            try await waitUntilAsync(timeout: 5.0, description: "bookmark and favorite persisted") {
                let bms = try await db.listBookmarks(spaceID: engID)
                let favs = try await db.listStartFavorites(spaceID: engID)
                return bms.contains(where: { $0.url == pageBURL.absoluteString })
                    && favs.contains(where: { $0.url == favoriteURL.absoluteString })
            }

            // Design Space: submit POST form so postSubmissions == 1.
            engine.selectSpace(id: designID)
            designFormTabID = engine.activeTabID
            engine.navigate(input: fixtures.originA.url(for: "/form-post").absoluteString)
            attachActiveWebView(from: engine)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/form-post")
            let formWebView = try XCTUnwrap(engine.activeWebView)
            _ = try await formWebView.evaluateJavaScript("document.getElementById('post-form').submit()")
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/form-submit")

            let statsAfterPost = try await fixtures.originA.fetchStats()
            XCTAssertEqual(statsAfterPost.postSubmissions, 1)

            // Switch back to Engineering (foreground tab /page-b), also open a Private tab.
            engine.selectSpace(id: engID)
            XCTAssertEqual(engine.activeTabID, selectedPageBTabID)
            let privateTab = engine.openNewPrivateTab(url: pageAURL)
            attachActiveWebView(from: engine)
            try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
            XCTAssertTrue(privateTab.isPrivate)

            await engine.persistSessionNow()

            // Simulate app quit by shutting down storage and tearing down all WebViews.
            containerView?.detachIfCurrentlyHosting()
            await engine.shutdownAndCloseStorage()
            try? await db.closeStorage()
        }

        await drainMainRunLoop(milliseconds: 50)

        // Scope 2: Relaunch with a fresh BrowserDatabase + BrowserEngine pointing to the same SQLite file.
        let relaunchedDB = try makeTrackedDatabase(at: dbURL)
        let relaunched = makeDisposableEngine(spaces: spaces, activeSpaceID: designID, storage: relaunchedDB)
        await relaunched.restoreSession()

        // Verify active Space, foreground selected tab, pinned order, Start Page, bookmarks, favorites, zero private tabs.
        XCTAssertEqual(relaunched.activeSpaceID, engID)
        XCTAssertEqual(relaunched.activeTabID, selectedPageBTabID)
        XCTAssertEqual(relaunched.activeTab.url?.path, "/page-b")
        XCTAssertTrue(relaunched.tabs.allSatisfy { !$0.isPrivate }, "Private tabs must NEVER be restored on relaunch")

        let restoredEngTabs = relaunched.tabStore.tabs(inSpace: engID)
        XCTAssertEqual(restoredEngTabs.count, 3)
        XCTAssertEqual(restoredEngTabs.first?.id, pinnedTabID)
        XCTAssertEqual(restoredEngTabs.first?.isPinned, true)
        XCTAssertEqual(restoredEngTabs.first?.url?.path, "/page-a")
        XCTAssertTrue(restoredEngTabs.contains(where: { $0.id == startPageTabID && $0.url == nil }))

        XCTAssertTrue(
            relaunched.bookmarksForActiveSpace.contains(where: { $0.url == pageBURL.absoluteString }),
            "Bookmarks must be restored on relaunch"
        )
        XCTAssertEqual(relaunched.activeSpaceFavorites.first?.title, "Origin B Home")
        XCTAssertEqual(relaunched.activeSpaceFavorites.first?.url, favoriteURL.absoluteString)

        // Verify lazy loading: ONLY foreground active tab (/page-b) has a live WKWebView.
        XCTAssertEqual(relaunched.registry.liveWebViewCount, 1)
        XCTAssertNotNil(relaunched.registry.existingWebView(for: selectedPageBTabID))

        let restoredPinnedTab = try XCTUnwrap(relaunched.tabStore.tab(withID: pinnedTabID))
        let restoredDesignTab = try XCTUnwrap(relaunched.tabStore.tab(withID: designFormTabID))
        XCTAssertTrue(restoredPinnedTab.isPendingLazyLoad)
        XCTAssertNil(relaunched.registry.existingWebView(for: pinnedTabID))
        XCTAssertTrue(restoredDesignTab.isPendingLazyLoad)
        XCTAssertNil(relaunched.registry.existingWebView(for: designFormTabID))

        // Wait for foreground /page-b tab to finish loading.
        attachActiveWebView(from: relaunched)
        try await waitForNavigation(on: relaunched, expectedPercentEncodedPath: "/page-b")

        // Verify activating a background lazy tab loads it on demand.
        relaunched.selectTab(id: pinnedTabID)
        attachActiveWebView(from: relaunched)
        try await waitForNavigation(on: relaunched, expectedPercentEncodedPath: "/page-a")
        XCTAssertFalse(relaunched.activeTab.isPendingLazyLoad)
        XCTAssertNotNil(relaunched.registry.existingWebView(for: pinnedTabID))

        // Verify ZERO silent POST replay happened during relaunch.
        let statsAfterRelaunch = try await fixtures.originA.fetchStats()
        XCTAssertEqual(
            statsAfterRelaunch.postSubmissions,
            1,
            "Session relaunch must never silently replay a previously submitted POST form"
        )
    }

    // MARK: - Test 3: Live Download Sanitization, Collision-Free Naming, Cancel & Persistence

    func testLiveDownloadSanitizationCollisionCancelAndPersistence() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-downloads")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let downloadsDir = tempRoot.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        let db = try makeTrackedDatabase(at: dbURL)
        let chooser = TestDownloadDestinationChooser(directory: downloadsDir)
        let spaceID = UUID()
        let engine = makeDisposableEngine(
            spaceIDs: [spaceID],
            storage: db,
            destinationChooser: chooser
        )
        await engine.persistSessionNow()

        // 1. First download: /download/unsafe-name (Content-Disposition: attachment; filename="../../evil.txt").
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize("../../evil.txt"), "evil.txt")

        let unsafeDownloadURL = fixtures.originA.url(for: "/download/unsafe-name")
        engine.navigate(input: unsafeDownloadURL.absoluteString)
        attachActiveWebView(from: engine)

        try await waitUntil(timeout: 10.0, description: "first unsafe-name download completes") {
            engine.downloadManager.downloads.filter({ $0.state == .completed }).count == 1
        }

        let firstChoice = try XCTUnwrap(chooser.recordedChoices.first)
        XCTAssertFalse(firstChoice.suggestedFilename.contains("/"), "Sanitized filename must never contain '/'")
        XCTAssertFalse(firstChoice.suggestedFilename.contains("\\"), "Sanitized filename must never contain '\\\\'")
        XCTAssertFalse(firstChoice.suggestedFilename.hasPrefix("."), "Sanitized filename must never be a dotfile")
        XCTAssertTrue(firstChoice.suggestedFilename.hasSuffix("evil.txt"), "Expected sanitized filename ending in evil.txt, got \(firstChoice.suggestedFilename)")
        XCTAssertFalse(firstChoice.isPrivate)

        let firstRecord = try XCTUnwrap(engine.downloadManager.downloads.first(where: { $0.state == .completed }))
        let firstFileURL = try XCTUnwrap(firstRecord.destinationURL)
        XCTAssertEqual(
            firstFileURL.deletingLastPathComponent().standardizedFileURL,
            downloadsDir.standardizedFileURL,
            "Downloaded file must remain strictly inside the chosen directory (zero path traversal)"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstFileURL.path))
        let firstContents = try String(contentsOf: firstFileURL, encoding: .utf8)
        XCTAssertTrue(firstContents.contains("unsafe-filename sanitization fixture"))

        try await waitUntilAsync(timeout: 5.0, description: "first download persisted in SQLite") {
            let persisted = try await db.listDownloads(spaceID: spaceID)
            return persisted.contains(where: { $0.id == firstRecord.id && $0.state == .completed })
        }

        // 2. Second download to same desired path -> collision-free ` (1).txt` without overwriting original.
        engine.navigate(input: unsafeDownloadURL.absoluteString)
        try await waitUntil(timeout: 10.0, description: "second unsafe-name download completes") {
            engine.downloadManager.downloads.filter({ $0.state == .completed }).count == 2
        }

        let completedDownloads = engine.downloadManager.downloads.filter { $0.state == .completed }
        let collisionRecord = try XCTUnwrap(completedDownloads.first(where: { $0.id != firstRecord.id }))
        let collisionFileURL = try XCTUnwrap(collisionRecord.destinationURL)
        let expectedCollisionName = "\(firstFileURL.deletingPathExtension().lastPathComponent) (1).txt"
        XCTAssertEqual(collisionFileURL.lastPathComponent, expectedCollisionName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstFileURL.path), "Original download file must not be overwritten")
        XCTAssertTrue(FileManager.default.fileExists(atPath: collisionFileURL.path), "Collision-free (1) download file must exist")

        // 3. Slow download (/download/slow.txt) cancelled mid-flight -> transitions cleanly to .cancelled.
        let previousDownloadIDs = Set(engine.downloadManager.downloads.map(\.id))
        engine.navigate(input: fixtures.originA.url(for: "/download/slow.txt").absoluteString)

        try await waitUntil(timeout: 10.0, description: "slow download starts inProgress") {
            engine.downloadManager.downloads.contains(where: {
                !previousDownloadIDs.contains($0.id) && $0.state == .inProgress
            })
        }

        let slowRecord = try XCTUnwrap(
            engine.downloadManager.downloads.first(where: { !previousDownloadIDs.contains($0.id) })
        )
        engine.cancelDownload(id: slowRecord.id)

        try await waitUntil(timeout: 5.0, description: "slow download reaches cancelled state") {
            engine.downloadManager.downloads.first(where: { $0.id == slowRecord.id })?.state == .cancelled
        }
        let cancelledRecord = try XCTUnwrap(engine.downloadManager.downloads.first(where: { $0.id == slowRecord.id }))
        XCTAssertEqual(cancelledRecord.state, .cancelled)
    }

    // MARK: - Test 4: Live Find in Page (Next, Previous, No Match) & Page Zoom

    func testLiveFindInPageNextPreviousNoMatchAndPageZoom() async throws {
        let engine = makeDisposableEngine()
        engine.navigate(input: fixtures.originA.url(for: "/find-page").absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/find-page")
        let webView = try XCTUnwrap(engine.activeWebView)

        // Present find bar & search for matching phrase.
        engine.presentFindBar()
        XCTAssertTrue(engine.findState.isPresented)

        engine.performFind(query: "Sequoia needle")
        try await waitUntil(timeout: 5.0, description: "find matches 'Sequoia needle'") {
            engine.findState.matchFound == true
        }
        XCTAssertEqual(engine.findState.matchFound, true)

        // Find next (clear matchFound first so we prove the live WebKit callback resolves again).
        engine.findState.matchFound = nil
        engine.findNext()
        try await waitUntil(timeout: 5.0, description: "findNext resolves matchFound == true") {
            engine.findState.matchFound == true
        }
        XCTAssertEqual(engine.findState.matchFound, true)

        // Find previous.
        engine.findState.matchFound = nil
        engine.findPrevious()
        try await waitUntil(timeout: 5.0, description: "findPrevious resolves matchFound == true") {
            engine.findState.matchFound == true
        }
        XCTAssertEqual(engine.findState.matchFound, true)

        // Non-matching phrase -> matchFound == false.
        engine.findState.matchFound = nil
        engine.performFind(query: "DEFINITELY_NOT_ON_THIS_PAGE_999")
        try await waitUntil(timeout: 5.0, description: "find reports no match") {
            engine.findState.matchFound == false
        }
        XCTAssertEqual(engine.findState.matchFound, false)

        // Dismiss find bar.
        engine.dismissFindBar()
        XCTAssertFalse(engine.findState.isPresented)
        XCTAssertEqual(engine.findState.query, "")
        XCTAssertNil(engine.findState.matchFound)

        // Page zoom controls sync cleanly with live WKWebView.pageZoom.
        XCTAssertEqual(webView.pageZoom, 1.0, accuracy: 0.001)
        engine.zoomIn()
        XCTAssertEqual(engine.activeTab.pageZoom, 1.1, accuracy: 0.001)
        XCTAssertEqual(webView.pageZoom, 1.1, accuracy: 0.001)

        engine.zoomIn()
        XCTAssertEqual(engine.activeTab.pageZoom, 1.2, accuracy: 0.001)
        XCTAssertEqual(webView.pageZoom, 1.2, accuracy: 0.001)

        engine.zoomOut()
        XCTAssertEqual(engine.activeTab.pageZoom, 1.1, accuracy: 0.001)
        XCTAssertEqual(webView.pageZoom, 1.1, accuracy: 0.001)

        engine.resetZoom()
        XCTAssertEqual(engine.activeTab.pageZoom, 1.0, accuracy: 0.001)
        XCTAssertEqual(webView.pageZoom, 1.0, accuracy: 0.001)
    }

    // MARK: - Test 5: Corrupt Database Preserved & Engine Recovers Gracefully

    func testCorruptDatabasePreservedAndEngineRecoversGracefully() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-corrupt")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let originalCorruptBytes = Data("SEQUOIA_CORRUPT_DATABASE_CANARY_BYTES_9876543210".utf8)
        try originalCorruptBytes.write(to: dbURL, options: .atomic)

        let recoveredDB = try openOrRecoverTrackedDatabase(at: dbURL)
        let spaceID = UUID()
        let engine = makeDisposableEngine(spaceIDs: [spaceID], storage: recoveredDB)
        await engine.restoreSession()

        let notice = try XCTUnwrap(
            engine.databaseRecoveryNotice,
            "Engine must surface DatabaseRecoveryNotice after corrupt DB recovery"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: notice.corruptBackupURL.path),
            "Corrupt database backup must exist on disk"
        )
        let preservedBytes = try Data(contentsOf: notice.corruptBackupURL)
        XCTAssertEqual(
            preservedBytes,
            originalCorruptBytes,
            "Corrupt database backup must preserve exact original bytes untouched"
        )

        // Register disposable Space and verify normal history, bookmarks, and FTS5 searches work on recovered DB.
        await engine.persistSessionNow()
        let pageURL = fixtures.originA.url(for: "/page-a").absoluteString
        try await recoveredDB.recordHistoryVisit(
            spaceID: spaceID,
            url: pageURL,
            title: "Recovered Sequoia History Entry",
            visitedAt: Date()
        )
        _ = try await recoveredDB.upsertBookmark(
            BookmarkRecord(
                spaceID: spaceID,
                title: "Recovered Sequoia Bookmark",
                url: pageURL
            )
        )

        let historyHits = try await recoveredDB.searchHistory(spaceID: spaceID, query: "Recovered", limit: 10)
        let bookmarkHits = try await recoveredDB.searchBookmarks(spaceID: spaceID, query: "Bookmark", limit: 10)
        XCTAssertEqual(historyHits.count, 1)
        XCTAssertEqual(historyHits.first?.url, pageURL)
        XCTAssertEqual(bookmarkHits.count, 1)
        XCTAssertEqual(bookmarkHits.first?.url, pageURL)
    }

    // MARK: - Test 6: 30-Tab Lifetime Cleanup — Zero Leaked WKWebViews

    func testThirtyTabLifetimeCleanupZeroLeakedWebViews() async throws {
        let engine = makeDisposableEngine()
        let pageAURL = fixtures.originA.url(for: "/page-a")

        var allWeakWebViews: [(batch: Int, slot: Int, ref: Phase3WeakRef<WKWebView>)] = []
        allWeakWebViews.reserveCapacity(30)

        // Open, load, capture weak refs, and close 30 tabs in 6 batches of 5 to keep memory/time bounded.
        for batchIndex in 0..<6 {
            let batchRefs = try await runFiveTabLoadAndCloseBatch(engine: engine, url: pageAURL)
            for (slotIndex, weakRef) in batchRefs.enumerated() {
                allWeakWebViews.append((batch: batchIndex, slot: slotIndex, ref: weakRef))
            }
        }

        XCTAssertEqual(allWeakWebViews.count, 30)
        XCTAssertEqual(engine.registry.liveWebViewCount, 0)

        // Drain MainActor, AppKit deferred window display/key-view cycle, CoreAnimation transactions,
        // and autorelease pools up to 10.0s under multi-suite WebContent process churn.
        let drainDeadline = Date().addingTimeInterval(10.0)
        while Date() < drainDeadline {
            let allReleased = autoreleasepool { () -> Bool in
                testWindow?.makeFirstResponder(nil)
                testWindow?.recalculateKeyViewLoop()
                testWindow?.layoutIfNeeded()
                testWindow?.displayIfNeeded()
                NSApp.updateWindows()
                CATransaction.flush()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                return allWeakWebViews.allSatisfy { $0.ref.value == nil }
            }
            if allReleased {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        let leakedEntries = allWeakWebViews.filter { $0.ref.value != nil }
        let leakedCount = leakedEntries.count
        if leakedCount > 0 {
            let leakedLocations = leakedEntries
                .map { "batch=\($0.batch):slot=\($0.slot)" }
                .joined(separator: ", ")
            print("[PERF] 30-tab lifetime cleanup: \(leakedCount)/30 leaked (\(leakedLocations))")
        } else {
            print("[PERF] 30-tab lifetime cleanup: 0/30 leaked")
        }
        XCTAssertEqual(leakedCount, 0, "Expected 0/30 leaked WKWebView instances after closing all tabs")
    }

    // MARK: - Test 7: Hosted Test Isolation Audit (A07 & A31)

    func testHostedTestExecutionLeavesProductionSpaceIdentifiersAndPreferencesUntouched() async throws {
        let detectedRuntime = RuntimeEnvironment.detect()
        XCTAssertTrue(detectedRuntime.isRunningTests, "XCTest host must be detected as hostedTest runtime")

        // 1. PreferencesStore(runtime: .detect()) must persist solely inside temporaryDirectory
        //    without ever mutating UserDefaults.standard.
        let standardBefore = UserDefaults.standard.data(forKey: PreferencesStore.settingsKey)
        let prefs = PreferencesStore(runtime: detectedRuntime)
        isolatedPrefStores.append(prefs)

        XCTAssertTrue(prefs.isIsolated, "Hosted test PreferencesStore must be file-isolated")
        let prefsFileURL = try XCTUnwrap(
            prefs.fileURL,
            "Hosted test PreferencesStore must resolve an isolated fileURL"
        )
        let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path
        XCTAssertTrue(
            prefsFileURL.standardizedFileURL.path.hasPrefix(tempRoot),
            "Hosted test preferences file must reside strictly inside temporaryDirectory"
        )

        let customSettings = BrowserSettings(
            theme: .light,
            tabArchitecture: .classicTop,
            paletteID: .emerald
        )
        prefs.saveSettings(customSettings)
        XCTAssertTrue(FileManager.default.fileExists(atPath: prefsFileURL.path))
        XCTAssertEqual(prefs.loadSettings(), customSettings)

        let standardAfter = UserDefaults.standard.data(forKey: PreferencesStore.settingsKey)
        XCTAssertEqual(
            standardAfter,
            standardBefore,
            "Hosted test PreferencesStore writes must never mutate UserDefaults.standard"
        )

        prefs.removeIsolatedSuite()
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: prefsFileURL.path),
            "removeIsolatedSuite() must delete the temporary JSON preferences file"
        )

        // 2. BrowserEngine(runtime: .detect()) must use only non-production disposable Space UUIDs,
        //    track persistent WKWebsiteDataStore identifiers accurately, and clean them up cleanly.
        let engine = BrowserEngine(runtime: detectedRuntime)
        activeEngines.append(engine)

        let engineSpaceIDs = Set(engine.spaces.map(\.id))
        XCTAssertFalse(engineSpaceIDs.isEmpty)
        XCTAssertTrue(
            BrowserSpace.productionSeedIDs.isDisjoint(with: engineSpaceIDs),
            "Hosted test BrowserEngine must never use production Space seed UUIDs"
        )

        let activeSpaceID = engine.activeSpaceID
        disposableSpaceIDs.append(activeSpaceID)
        XCTAssertFalse(BrowserSpace.productionSeedIDs.contains(activeSpaceID))

        engine.navigate(input: fixtures.originA.url(for: "/page-a").absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")

        let trackedBeforeCleanup = engine.registry.trackedPersistentStoreIdentifiers
        XCTAssertTrue(
            trackedBeforeCleanup.contains(activeSpaceID),
            "Registry must track disposable persistent store identifier created during navigation"
        )
        XCTAssertTrue(
            BrowserSpace.productionSeedIDs.isDisjoint(with: trackedBeforeCleanup),
            "Tracked persistent store identifiers must never include production Space UUIDs"
        )

        // Detach WebViews, drain run loop, and verify centralized tracked store cleanup.
        containerView?.detachIfCurrentlyHosting()
        for tab in engine.tabs {
            engine.registry.removeWebView(for: tab.id)
        }
        await drainMainRunLoop(milliseconds: 50)
        await engine.registry.removeAllTrackedPersistentStores()

        let trackedAfterCleanup = engine.registry.trackedPersistentStoreIdentifiers
        XCTAssertTrue(
            trackedAfterCleanup.isEmpty,
            "removeAllTrackedPersistentStores() must clear all tracked persistent store identifiers"
        )
    }

    // MARK: - Test 8: Safe Default vs Full-Scope Data Clearing With Exact Saved-Tab Preservation (A05/A65)

    func testDataClearingSafeDefaultPreservesBookmarksFavoritesTabsAndExplicitFullScopeClearsAll() async throws {
        struct TabFingerprint: Equatable {
            let id: UUID
            let url: URL?
            let pinID: UUID?
            let isPinned: Bool
        }

        func captureFingerprints(for engine: BrowserEngine, spaceIDs: [UUID]) -> [UUID: [TabFingerprint]] {
            var map: [UUID: [TabFingerprint]] = [:]
            for sid in spaceIDs {
                map[sid] = engine.tabStore.tabs(inSpace: sid).map {
                    TabFingerprint(id: $0.id, url: $0.url, pinID: $0.pinID, isPinned: $0.isPinned)
                }
            }
            return map
        }

        let tempRoot = try makeTempDirectory(prefix: "p3-clear-scope-a65")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let downloadsDir = tempRoot.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        let db = try makeTrackedDatabase(at: dbURL)
        let chooser = TestDownloadDestinationChooser(directory: downloadsDir)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let designID = spaces[1].id
        let readingID = spaces[2].id
        let allSpaceIDs = [engID, designID, readingID]

        let engine = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: engID,
            storage: db,
            destinationChooser: chooser
        )
        await engine.persistSessionNow()

        let storageURL = fixtures.originA.url(for: "/storage")
        let pageAURL = fixtures.originA.url(for: "/page-a")
        let pageBURL = fixtures.originA.url(for: "/page-b")
        let findURL = fixtures.originA.url(for: "/find-page")
        let favURL = fixtures.originB.url(for: "/page-b")
        let unsafeAuthURL = fixtures.originA.url(
            for: "/oauth/callback?code=CANARY_OAUTH_CODE_991&state=CANARY_STATE#access_token=CANARY_JWT_882"
        )

        // Engineering: local pin (/page-a), confirmed shared pin (/storage across all 3 Spaces),
        // selected unpinned tab (/page-b, bookmarked), Start Page favorite slot 0, and completed download.
        let localPinTabID = engine.activeTabID
        engine.navigate(input: pageAURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
        engine.togglePin(tabID: localPinTabID)

        let sharedPinSourceTab = engine.openNewTab(in: .space(engID), url: storageURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let storageWebView = try XCTUnwrap(engine.activeWebView)
        _ = try await callStorageFunction("writeAll", argument: "clear-scope-token", in: storageWebView)
        engine.requestSharePinAcrossSpaces(tabID: sharedPinSourceTab.id)
        engine.confirmPendingSharePinAcrossSpaces()

        let engSelectedTab = engine.openNewTab(in: .space(engID), url: pageBURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-b")
        engine.toggleBookmarkForCurrentTab()
        engine.updateFavoriteSlot(spaceID: engID, slotIndex: 0, title: "Preserved Favorite", url: favURL.absoluteString)

        // Design: distinct selected tab (/find-page) + bookmark.
        engine.selectSpace(id: designID)
        let designSelectedTab = engine.openNewTab(in: .space(designID), url: findURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/find-page")
        engine.toggleBookmarkForCurrentTab()

        // Reading: distinct selected Start Page tab (`url == nil`).
        engine.selectSpace(id: readingID)
        let readingStartTab = engine.openNewTab(in: .space(readingID), url: nil, activate: true)
        XCTAssertTrue(readingStartTab.isStartPage)

        // Return active Space to Engineering (/page-b selected) + complete a normal download.
        engine.selectSpace(id: engID)
        engine.selectTab(id: engSelectedTab.id)
        let dlTab = engine.openNewTab(in: .space(engID), url: nil, activate: true)
        engine.navigate(input: fixtures.originA.url(for: "/download/sample.txt").absoluteString)
        attachActiveWebView(from: engine)
        try await waitUntil(timeout: 10.0, description: "normal download completes") {
            engine.downloadManager.downloads.contains(where: { !$0.isPrivate && $0.state == .completed })
        }
        engine.closeTab(id: dlTab.id)
        engine.selectTab(id: engSelectedTab.id)

        // Also open an unsafe auth-secret URL tab in Engineering to verify it is NEVER preserved after clearing.
        let unsafeTab = engine.openNewTab(in: .space(engID), url: unsafeAuthURL, activate: false)
        await engine.flushPendingPersistenceWrites()
        await engine.persistSessionNow()

        // Capture exact BEFORE snapshot of all eligible retained tabs (excluding unsafe auth-secret tab).
        var expectedBeforeBySpace = captureFingerprints(for: engine, spaceIDs: allSpaceIDs)
        expectedBeforeBySpace[engID]?.removeAll(where: { $0.id == unsafeTab.id })
        let expectedSelectedBySpace: [UUID: UUID] = [
            engID: engSelectedTab.id,
            designID: designSelectedTab.id,
            readingID: readingStartTab.id,
        ]
        let expectedGlobalPins = engine.globalPins
        XCTAssertEqual(expectedGlobalPins.count, 1)

        // Step A: Single-Space default clearing on Engineering (clearHistory, clearSiteData, clearDownloads only).
        let singleSpaceScope = DataClearingScope(
            clearHistory: true,
            clearSiteData: true,
            clearDownloads: true,
            clearBookmarksAndFavorites: false,
            clearSavedTabsAndPins: false
        )
        let singleResult = await engine.clearCurrentSpaceData(spaceID: engID, scope: singleSpaceScope)
        XCTAssertEqual(singleResult.outcome, .completeSuccess)

        let engHistoryAfterSingle = try await db.listRecentHistory(spaceID: engID, limit: 20)
        let engDownloadsAfterSingle = try await db.listDownloads(spaceID: engID)
        let engBookmarksAfterSingle = try await db.listBookmarks(spaceID: engID)
        let engFavoritesAfterSingle = try await db.listStartFavorites(spaceID: engID)
        XCTAssertTrue(engHistoryAfterSingle.isEmpty, "Default single-Space clear must clear history")
        XCTAssertTrue(engDownloadsAfterSingle.isEmpty, "Default single-Space clear must clear download records")
        XCTAssertTrue(engBookmarksAfterSingle.contains(where: { $0.url == pageBURL.absoluteString }))
        XCTAssertTrue(engFavoritesAfterSingle.contains(where: { $0.url == favURL.absoluteString }))

        // Retained Engineering tabs must keep exact UUIDs, URLs, pinIDs, isPinned, order, and lazy unload without auto-reload.
        let engTabsAfterSingle = engine.tabStore.tabs(inSpace: engID)
        XCTAssertFalse(engTabsAfterSingle.contains(where: { $0.id == unsafeTab.id }), "Unsafe auth-secret tab must not be retained")
        let actualAfterSingle = captureFingerprints(for: engine, spaceIDs: allSpaceIDs)
        XCTAssertEqual(actualAfterSingle, expectedBeforeBySpace)
        XCTAssertEqual(engine.activeSpaceID, engID)
        XCTAssertEqual(engine.tabStore.selectedTabBySpace[engID], expectedSelectedBySpace[engID])
        XCTAssertEqual(engine.tabStore.selectedTabBySpace[designID], expectedSelectedBySpace[designID])
        XCTAssertEqual(engine.tabStore.selectedTabBySpace[readingID], expectedSelectedBySpace[readingID])
        XCTAssertEqual(engine.globalPins, expectedGlobalPins)
        for tab in engTabsAfterSingle where !tab.isStartPage {
            XCTAssertTrue(tab.isPendingLazyLoad, "Cleared-Space non-StartPage tab must remain lazy (no auto-reload)")
            XCTAssertNil(engine.registry.existingWebView(for: tab.id), "Live WebView must be torn down on site-data clear")
        }

        // Verify site data was genuinely cleared on /storage by activating Engineering's shared pin tab.
        let engSharedPinTab = try XCTUnwrap(engTabsAfterSingle.first(where: { $0.url == storageURL }))
        engine.selectTab(id: engSharedPinTab.id)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let clearedStorageView = try XCTUnwrap(engine.activeWebView)
        let storageAfterSingle = try await callStorageFunction("readAll", argument: nil, in: clearedStorageView)
        XCTAssertNil(storageAfterSingle["cookie"] as? String)
        XCTAssertNil(storageAfterSingle["localStorage"] as? String)
        XCTAssertNil(storageAfterSingle["indexedDB"] as? String)
        engine.selectTab(id: engSelectedTab.id)

        // Step B: All-Space safe default clearAllBrowsingData().
        let allSafeResult = await engine.clearAllBrowsingData()
        XCTAssertEqual(allSafeResult.outcome, .completeSuccess)
        let actualAfterAllSafe = captureFingerprints(for: engine, spaceIDs: allSpaceIDs)
        XCTAssertEqual(actualAfterAllSafe, expectedBeforeBySpace)
        XCTAssertEqual(engine.activeSpaceID, engID)
        XCTAssertEqual(engine.globalPins, expectedGlobalPins)
        for tab in engine.tabs where !tab.isStartPage && !tab.isPrivate {
            XCTAssertTrue(tab.isPendingLazyLoad)
            XCTAssertNil(engine.registry.existingWebView(for: tab.id))
        }

        // Step C: Simulated relaunch against the same SQLite DB — verify exact preservation across quit/relaunch.
        containerView?.detachIfCurrentlyHosting()
        await engine.shutdownAndCloseStorage()
        try? await db.closeStorage()

        let relaunchedDB = try makeTrackedDatabase(at: dbURL)
        let relaunched = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: designID,
            storage: relaunchedDB,
            destinationChooser: chooser
        )
        await relaunched.restoreSession()

        let actualAfterRelaunch = captureFingerprints(for: relaunched, spaceIDs: allSpaceIDs)
        XCTAssertEqual(actualAfterRelaunch, expectedBeforeBySpace)
        XCTAssertEqual(relaunched.activeSpaceID, engID)
        XCTAssertEqual(relaunched.tabStore.selectedTabBySpace[engID], expectedSelectedBySpace[engID])
        XCTAssertEqual(relaunched.tabStore.selectedTabBySpace[designID], expectedSelectedBySpace[designID])
        XCTAssertEqual(relaunched.tabStore.selectedTabBySpace[readingID], expectedSelectedBySpace[readingID])
        XCTAssertEqual(relaunched.globalPins, expectedGlobalPins)
        XCTAssertTrue(relaunched.bookmarksForActiveSpace.contains(where: { $0.url == pageBURL.absoluteString }))
        XCTAssertEqual(relaunched.activeSpaceFavorites.first?.url, favURL.absoluteString)
        XCTAssertFalse(relaunched.tabs.contains(where: { $0.url?.absoluteString.contains("CANARY_OAUTH_CODE_991") == true }))

        // Step D: Explicit full 5-category scope clears bookmarks, favorites, saved tabs & global pins as well.
        let fullScope = DataClearingScope(
            clearHistory: true,
            clearSiteData: true,
            clearDownloads: true,
            clearBookmarksAndFavorites: true,
            clearSavedTabsAndPins: true
        )
        let fullResult = await relaunched.clearAllBrowsingData(scope: fullScope)
        XCTAssertEqual(fullResult.outcome, .completeSuccess)

        let bookmarksAfterFull = try await relaunchedDB.listBookmarks(spaceID: engID)
        let favoritesAfterFull = try await relaunchedDB.listStartFavorites(spaceID: engID)
        let historyAfterFull = try await relaunchedDB.listRecentHistory(spaceID: engID, limit: 20)
        let downloadsAfterFull = try await relaunchedDB.listDownloads(spaceID: engID)
        XCTAssertTrue(bookmarksAfterFull.isEmpty)
        XCTAssertTrue(favoritesAfterFull.isEmpty)
        XCTAssertTrue(historyAfterFull.isEmpty)
        XCTAssertTrue(downloadsAfterFull.isEmpty)
        XCTAssertTrue(relaunched.globalPins.isEmpty)
    }

    // MARK: - Test 9: Data Clearing Failure Surfaces Partial / Failed Outcome (A04)

    func testDataClearingStorageFailureSurfacesPartialOrFailedOutcome() async throws {
        let failingStorage = FailingClearStorage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engine = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: spaces[0].id,
            storage: failingStorage
        )

        // Partial failure: DB clearing fails while WebKit site data clearing succeeds -> .partialSuccess.
        let mixedResult = await engine.clearCurrentSpaceData(
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: true,
                clearDownloads: true,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(mixedResult.outcome, .partialSuccess)
        XCTAssertNotEqual(mixedResult.outcome, .completeSuccess)
        XCTAssertFalse(mixedResult.failedCategories.isEmpty)
        XCTAssertFalse(mixedResult.errorMessages.isEmpty)

        // Total failure: only DB categories selected and DB throws -> .failed.
        let dbOnlyResult = await engine.clearCurrentSpaceData(
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: false,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(dbOnlyResult.outcome, .failed)
        XCTAssertNotEqual(dbOnlyResult.outcome, .completeSuccess)
        XCTAssertFalse(dbOnlyResult.failedCategories.isEmpty)
    }

    // MARK: - Test 10: Single Logical Visit Count & Title Settlement (A11)

    func testSingleNavigationVisitCountAndTitleUpdateWithoutDoubleIncrement() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-a11-visit")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: spaceID, storage: db)
        await engine.persistSessionNow()

        let pageAURL = fixtures.originA.url(for: "/page-a")
        engine.navigate(input: pageAURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
        await engine.flushPendingPersistenceWrites()

        let entries = try await db.listRecentHistory(spaceID: spaceID, limit: 10)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.url, pageAURL.absoluteString)
        XCTAssertEqual(entries.first?.title, "Fixture Page A")
        XCTAssertEqual(
            entries.first?.visitCount,
            1,
            "Single logical navigation with title update must record visitCount == 1 (no double increment)"
        )
    }

    // MARK: - Test 11: Local Pin vs Confirmed Shared Pin Across Spaces With Isolated Stores (A12/A13/A14)

    func testLocalPinVsConfirmedSharedPinAcrossSpacesWithIsolatedStores() async throws {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let designID = spaces[1].id
        let readingID = spaces[2].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID)

        let storageURL = fixtures.originA.url(for: "/storage")
        engine.navigate(input: storageURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")

        // 1. Local pin only affects Engineering (A12).
        let localTabID = engine.activeTabID
        engine.togglePin(tabID: localTabID)
        let pinnedTab = try XCTUnwrap(engine.tabStore.tab(withID: localTabID))
        XCTAssertTrue(pinnedTab.isPinned)
        XCTAssertFalse(pinnedTab.isSharedPin)
        XCTAssertNil(pinnedTab.pinID)
        XCTAssertTrue(engine.globalPins.isEmpty)
        XCTAssertTrue(engine.tabStore.tabs(inSpace: designID).allSatisfy { $0.url != storageURL })

        // 2. Closing & reopening a local pin preserves pinned status (A14).
        engine.closeTab(id: localTabID)
        let reopened = try XCTUnwrap(engine.reopenClosedTab())
        XCTAssertTrue(reopened.isPinned, "Reopened local pin must remain pinned")
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")

        // 3. Shared pin requires explicit confirmation and materializes across all 3 Spaces with isolated stores (A13).
        engine.requestSharePinAcrossSpaces(tabID: reopened.id)
        XCTAssertEqual(engine.pendingSharePinConfirmationTabID, reopened.id)
        XCTAssertTrue(engine.globalPins.isEmpty, "Pin must not become shared prior to confirmation")

        engine.confirmPendingSharePinAcrossSpaces()
        XCTAssertNil(engine.pendingSharePinConfirmationTabID)
        XCTAssertEqual(engine.globalPins.count, 1)

        let sharedPinID = try XCTUnwrap(engine.globalPins.first?.id)
        let engPinTab = try XCTUnwrap(engine.tabStore.tabs(inSpace: engID).first(where: { $0.pinID == sharedPinID }))
        let designPinTab = try XCTUnwrap(engine.tabStore.tabs(inSpace: designID).first(where: { $0.pinID == sharedPinID }))
        let readingPinTab = try XCTUnwrap(engine.tabStore.tabs(inSpace: readingID).first(where: { $0.pinID == sharedPinID }))
        XCTAssertTrue(engPinTab.isPinned && designPinTab.isPinned && readingPinTab.isPinned)

        // Write secret in Engineering shared pin and verify Design shared pin has zero leakage.
        engine.selectTab(id: engPinTab.id)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let engWebView = try XCTUnwrap(engine.activeWebView)
        _ = try await callStorageFunction("writeAll", argument: "eng-shared-pin-secret", in: engWebView)

        engine.selectSpace(id: designID)
        engine.selectTab(id: designPinTab.id)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let designWebView = try XCTUnwrap(engine.activeWebView)
        XCTAssertTrue(engWebView.configuration.websiteDataStore !== designWebView.configuration.websiteDataStore)

        let designRead = try await callStorageFunction("readAll", argument: nil, in: designWebView)
        XCTAssertNil(designRead["cookie"] as? String)
        XCTAssertNil(designRead["localStorage"] as? String)
        XCTAssertNil(designRead["indexedDB"] as? String)
    }

    // MARK: - Test 12: Keyboard Tab Switching, Start Page Back/Forward & Idempotent Bootstrap (A15/A21)

    func testKeyboardTabSwitchingStartPageHistoryPersistenceAndIdempotentBootstrap() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-a15-a21")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: spaceID, storage: db)

        await engine.bootstrapStorageAndRestoreSession()
        await engine.persistSessionNow()

        let tab1ID = engine.activeTabID
        engine.navigate(input: fixtures.originA.url(for: "/page-a").absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")

        let tab2 = engine.openNewTab(in: .space(spaceID), url: fixtures.originA.url(for: "/page-b"), activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-b")

        // Keyboard tab switching (Cmd+1, Cmd+9, next, previous).
        engine.selectTabAtNumberKey(1)
        XCTAssertEqual(engine.activeTabID, tab1ID)
        engine.selectTabAtNumberKey(9)
        XCTAssertEqual(engine.activeTabID, tab2.id)
        engine.selectNextTab()
        XCTAssertEqual(engine.activeTabID, tab1ID)
        engine.selectPreviousTab()
        XCTAssertEqual(engine.activeTabID, tab2.id)
        engine.selectTab(id: tab1ID)

        // Start Page back/forward boundary round-trip.
        engine.goBack()
        XCTAssertTrue(engine.activeTab.isStartPage)
        XCTAssertNil(engine.activeTab.url)
        engine.goForward()
        XCTAssertFalse(engine.activeTab.isStartPage)
        XCTAssertEqual(engine.activeTab.url?.path, "/page-a")

        // Calling bootstrapStorageAndRestoreSession() a second time MUST NOT wipe active live tabs (A21).
        let liveWebViewBefore = try XCTUnwrap(engine.activeWebView)
        let liveCountBefore = engine.registry.liveWebViewCount
        await engine.bootstrapStorageAndRestoreSession()
        XCTAssertEqual(engine.tabStore.tabs(inSpace: spaceID).count, 2)
        XCTAssertEqual(engine.activeTabID, tab1ID)
        XCTAssertTrue(engine.activeWebView === liveWebViewBefore)
        XCTAssertEqual(engine.registry.liveWebViewCount, liveCountBefore)
    }

    // MARK: - Test 13: Private Session Reachability After Space Switch & Explicit Close Teardown (A09)

    func testPrivateSessionReachabilityAfterSpaceSwitchAndExplicitCloseDestroysStore() async throws {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let normalSpaceID = spaces[0].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: normalSpaceID)
        let storageURL = fixtures.originA.url(for: "/storage")

        let privTab = engine.openNewPrivateTab(url: storageURL)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let privWebView = try XCTUnwrap(engine.activeWebView)
        _ = try await callStorageFunction("writeAll", argument: "a09-private-secret", in: privWebView)

        // Switch away to normal Space; private session remains reachable.
        engine.selectSpace(id: normalSpaceID)
        XCTAssertFalse(engine.activeTab.isPrivate)
        XCTAssertTrue(engine.tabStore.hasActivePrivateSession)

        // Switch back into active private session and verify live state survived.
        let returnedPriv = engine.switchToActivePrivateSession()
        XCTAssertEqual(returnedPriv?.id, privTab.id)
        XCTAssertTrue(engine.activeTab.isPrivate)
        let readWhileAlive = try await callStorageFunction("readAll", argument: nil, in: privWebView)
        XCTAssertEqual(readWhileAlive["cookie"] as? String, "a09-private-secret")

        // Explicitly close active private session -> destroys non-persistent store.
        engine.closeActivePrivateSession()
        await drainMainRunLoop(milliseconds: 200)
        XCTAssertFalse(engine.tabStore.hasActivePrivateSession)
        XCTAssertFalse(engine.activeTab.isPrivate)

        // Brand-new private session must start completely empty.
        _ = engine.openNewPrivateTab(url: storageURL)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let freshPrivWebView = try XCTUnwrap(engine.activeWebView)
        let freshRead = try await callStorageFunction("readAll", argument: nil, in: freshPrivWebView)
        XCTAssertNil(freshRead["cookie"] as? String)
        XCTAssertNil(freshRead["localStorage"] as? String)
        XCTAssertNil(freshRead["indexedDB"] as? String)
    }

    // MARK: - Test 14: Interrupted Download Reconciliation, Missing File Error & Security-Scoped Bookmark (A25/A27)

    func testInterruptedDownloadReconciledMissingFileErrorAndSecurityScopedBookmarkRoundTrip() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-a25-a27")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let downloadsDir = tempRoot.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        let db = try makeTrackedDatabase(at: dbURL)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let chooser = TestDownloadDestinationChooser(directory: downloadsDir)
        let seedEngine = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: spaceID,
            storage: db,
            destinationChooser: chooser
        )
        await seedEngine.persistSessionNow()

        // 1. Insert a stale `.inProgress` download row simulating a previous browser quit mid-download (A25).
        let interruptedID = UUID()
        let interruptedRecord = DownloadRecord(
            id: interruptedID,
            spaceID: spaceID,
            isPrivate: false,
            filename: "interrupted-archive.zip",
            sourceOrigin: "127.0.0.1",
            totalBytes: 1024,
            receivedBytes: 256,
            state: .inProgress
        )
        try await db.upsertDownload(interruptedRecord)

        // Fresh engine simulating relaunch reconciles stale `.inProgress` -> `.failed`.
        let relaunched = makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: spaceID,
            storage: db,
            destinationChooser: chooser
        )
        await relaunched.refreshSpaceMetadata()
        await relaunched.downloadManager.flushPendingPersistenceWrites()

        let reconciled = try XCTUnwrap(relaunched.downloads.first(where: { $0.id == interruptedID }))
        XCTAssertEqual(reconciled.state, .failed)
        XCTAssertEqual(reconciled.errorMessage, "Interrupted when browser closed")

        let persistedAfterReconcile = try await db.listDownloads(spaceID: spaceID)
        let persistedInterrupted = try XCTUnwrap(persistedAfterReconcile.first(where: { $0.id == interruptedID }))
        XCTAssertEqual(persistedInterrupted.state, .failed)

        // 2. Real security-scoped bookmark creation & resolution round-trip on a temp file inside sandbox (A27).
        let sampleFile = downloadsDir.appendingPathComponent("bookmark-roundtrip.txt")
        try Data("Sequoia bookmark roundtrip payload".utf8).write(to: sampleFile, options: .atomic)
        let bookmarkData = try sampleFile.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        var isStale = false
        let resolvedURL = try URL(
            resolvingBookmarkData: bookmarkData,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        XCTAssertEqual(resolvedURL.standardizedFileURL, sampleFile.standardizedFileURL)
        let didAccess = resolvedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { resolvedURL.stopAccessingSecurityScopedResource() }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: resolvedURL.path))

        // 3. Complete a live download, delete the file on disk, and verify open returns DownloadActionError (A27).
        relaunched.navigate(input: fixtures.originA.url(for: "/download/sample.txt").absoluteString)
        attachActiveWebView(from: relaunched)
        try await waitUntil(timeout: 10.0, description: "sample download completes") {
            relaunched.downloads.contains(where: { $0.state == .completed })
        }
        let completed = try XCTUnwrap(relaunched.downloads.first(where: { $0.state == .completed }))
        let savedPath = try XCTUnwrap(completed.destinationURL)
        try FileManager.default.removeItem(at: savedPath)

        let openResult = relaunched.openDownloadedFileExplicitly(id: completed.id)
        switch openResult {
        case .success:
            XCTFail("Expected DownloadActionError when downloaded file was deleted from disk")
        case .failure(let actionError):
            XCTAssertEqual(actionError.downloadID, completed.id)
            XCTAssertFalse(actionError.message.isEmpty)
            XCTAssertEqual(relaunched.downloadManager.lastActionError, actionError)
        }
    }

    // MARK: - Test 15: Multi-Space Isolation During Current-Space Tab Clearing (A66)

    func testCurrentSpaceTabClearingPreservesOtherSpacesAndGlobalPinsAcrossRelaunch() async throws {
        struct TabSignature: Equatable {
            let id: UUID
            let url: URL?
            let pinID: UUID?
            let isPinned: Bool
        }

        let tempRoot = try makeTempDirectory(prefix: "p3-a66-multispace")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let designID = spaces[1].id
        let readingID = spaces[2].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: db)
        await engine.persistSessionNow()

        let pageAURL = fixtures.originA.url(for: "/page-a")
        let pageBURL = fixtures.originA.url(for: "/page-b")
        let findURL = fixtures.originA.url(for: "/find-page")
        let storageURL = fixtures.originA.url(for: "/storage")

        // Engineering: local pin (/page-a), confirmed shared pin (/storage), bookmarked unpinned tab (/page-b).
        let engLocalPinID = engine.activeTabID
        engine.navigate(input: pageAURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
        engine.togglePin(tabID: engLocalPinID)

        let sharedTab = engine.openNewTab(in: .space(engID), url: storageURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        engine.requestSharePinAcrossSpaces(tabID: sharedTab.id)
        engine.confirmPendingSharePinAcrossSpaces()

        let engUnpinned = engine.openNewTab(in: .space(engID), url: pageBURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-b")
        engine.toggleBookmarkForCurrentTab()

        // Design: local pin + unpinned tab + bookmark (will be cleared).
        engine.selectSpace(id: designID)
        let designTab = engine.openNewTab(in: .space(designID), url: findURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/find-page")
        engine.togglePin(tabID: designTab.id)
        engine.toggleBookmarkForCurrentTab()

        // Reading: unpinned tab + bookmark (must remain 100% intact).
        engine.selectSpace(id: readingID)
        let readingTab = engine.openNewTab(in: .space(readingID), url: pageAURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
        engine.toggleBookmarkForCurrentTab()

        await engine.flushPendingPersistenceWrites()
        await engine.persistSessionNow()

        let engBefore = engine.tabStore.tabs(inSpace: engID).map {
            TabSignature(id: $0.id, url: $0.url, pinID: $0.pinID, isPinned: $0.isPinned)
        }
        let readingBefore = engine.tabStore.tabs(inSpace: readingID).map {
            TabSignature(id: $0.id, url: $0.url, pinID: $0.pinID, isPinned: $0.isPinned)
        }
        let globalPinsBefore = engine.globalPins
        let engSelectedBefore = engine.tabStore.selectedTabBySpace[engID]
        let readingSelectedBefore = engine.tabStore.selectedTabBySpace[readingID]
        XCTAssertEqual(engSelectedBefore, engUnpinned.id)
        XCTAssertEqual(readingSelectedBefore, readingTab.id)
        XCTAssertEqual(globalPinsBefore.count, 1)

        // Clear ALL 5 categories ONLY for Design Space.
        let clearDesignScope = DataClearingScope(
            clearHistory: true,
            clearSiteData: true,
            clearDownloads: true,
            clearBookmarksAndFavorites: true,
            clearSavedTabsAndPins: true
        )
        let result = await engine.clearCurrentSpaceData(spaceID: designID, scope: clearDesignScope)
        XCTAssertEqual(result.outcome, .completeSuccess)

        // Verify Design was cleared while Engineering, Reading, and globalPins remain 100% identical.
        let designTabsAfter = engine.tabStore.tabs(inSpace: designID)
        XCTAssertEqual(designTabsAfter.count, 1)
        XCTAssertTrue(designTabsAfter[0].isStartPage)
        let designHistoryAfter = try await db.listRecentHistory(spaceID: designID, limit: 20)
        let designBookmarksAfter = try await db.listBookmarks(spaceID: designID)
        XCTAssertTrue(designHistoryAfter.isEmpty)
        XCTAssertTrue(designBookmarksAfter.isEmpty)

        let engAfter = engine.tabStore.tabs(inSpace: engID).map {
            TabSignature(id: $0.id, url: $0.url, pinID: $0.pinID, isPinned: $0.isPinned)
        }
        let readingAfter = engine.tabStore.tabs(inSpace: readingID).map {
            TabSignature(id: $0.id, url: $0.url, pinID: $0.pinID, isPinned: $0.isPinned)
        }
        XCTAssertEqual(engAfter, engBefore)
        XCTAssertEqual(readingAfter, readingBefore)
        XCTAssertEqual(engine.globalPins, globalPinsBefore)
        XCTAssertEqual(engine.tabStore.selectedTabBySpace[engID], engSelectedBefore)
        XCTAssertEqual(engine.tabStore.selectedTabBySpace[readingID], readingSelectedBefore)

        let engBookmarksAfter = try await db.listBookmarks(spaceID: engID)
        let readingBookmarksAfter = try await db.listBookmarks(spaceID: readingID)
        XCTAssertTrue(engBookmarksAfter.contains(where: { $0.url == pageBURL.absoluteString }))
        XCTAssertTrue(readingBookmarksAfter.contains(where: { $0.url == pageAURL.absoluteString }))

        // Simulated relaunch: verify Engineering, Reading, and globalPins survive intact in SQLite.
        containerView?.detachIfCurrentlyHosting()
        await engine.shutdownAndCloseStorage()
        try? await db.closeStorage()

        let relaunchedDB = try makeTrackedDatabase(at: dbURL)
        let relaunched = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: relaunchedDB)
        await relaunched.restoreSession()

        let engRelaunched = relaunched.tabStore.tabs(inSpace: engID).map {
            TabSignature(id: $0.id, url: $0.url, pinID: $0.pinID, isPinned: $0.isPinned)
        }
        let readingRelaunched = relaunched.tabStore.tabs(inSpace: readingID).map {
            TabSignature(id: $0.id, url: $0.url, pinID: $0.pinID, isPinned: $0.isPinned)
        }
        XCTAssertEqual(engRelaunched, engBefore)
        XCTAssertEqual(readingRelaunched, readingBefore)
        XCTAssertEqual(relaunched.globalPins, globalPinsBefore)
        XCTAssertEqual(relaunched.tabStore.selectedTabBySpace[engID], engSelectedBefore)
        XCTAssertEqual(relaunched.tabStore.selectedTabBySpace[readingID], readingSelectedBefore)
    }

    // MARK: - Test 16: Scoped Clearing Does Not Drop Unaffected Space/Category Writes (A68)

    func testScopedClearingDoesNotDropUnaffectedSpaceOrCategoryWrites() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-a68-scoped-writes")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let designID = spaces[1].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: db)
        await engine.persistSessionNow()

        let pageAURL = fixtures.originA.url(for: "/page-a")
        let pageBURL = fixtures.originA.url(for: "/page-b")
        let favURL = fixtures.originB.url(for: "/")

        let tab1ID = engine.activeTabID
        engine.navigate(input: pageAURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")

        let tab2 = engine.openNewTab(in: .space(engID), url: pageBURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-b")

        // Seed Design history & download to clear.
        try await db.recordHistoryVisit(
            spaceID: designID,
            url: pageAURL.absoluteString,
            title: "Design History To Clear",
            visitedAt: Date()
        )
        try await db.upsertDownload(
            DownloadRecord(
                id: UUID(),
                spaceID: designID,
                isPrivate: false,
                filename: "design-dl.txt",
                state: .completed
            )
        )

        // Concurrently enqueue Engineering bookmark + favorite + tab reorder while clearing Design history & downloads.
        engine.toggleBookmarkForCurrentTab()
        engine.updateFavoriteSlot(spaceID: engID, slotIndex: 0, title: "Eng Concurrent Fav", url: favURL.absoluteString)
        engine.reorderTabs(sourceID: tab2.id, targetID: tab1ID)

        let clearResult = await engine.clearCurrentSpaceData(
            spaceID: designID,
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: false,
                clearDownloads: true,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(clearResult.outcome, .completeSuccess)
        await engine.flushPendingPersistenceWrites()
        await engine.persistSessionNow()

        // Relaunch and confirm ALL unaffected Engineering writes persisted while Design history & downloads are empty.
        containerView?.detachIfCurrentlyHosting()
        await engine.shutdownAndCloseStorage()
        try? await db.closeStorage()

        let relaunchedDB = try makeTrackedDatabase(at: dbURL)
        let relaunched = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: relaunchedDB)
        await relaunched.restoreSession()

        let engBookmarks = try await relaunchedDB.listBookmarks(spaceID: engID)
        let engFavorites = try await relaunchedDB.listStartFavorites(spaceID: engID)
        let designHistory = try await relaunchedDB.listRecentHistory(spaceID: designID, limit: 20)
        let designDownloads = try await relaunchedDB.listDownloads(spaceID: designID)

        XCTAssertTrue(engBookmarks.contains(where: { $0.url == pageBURL.absoluteString }))
        XCTAssertTrue(engFavorites.contains(where: { $0.url == favURL.absoluteString }))
        XCTAssertEqual(relaunched.tabStore.tabs(inSpace: engID).map(\.id), [tab2.id, tab1ID])
        XCTAssertTrue(designHistory.isEmpty)
        XCTAssertTrue(designDownloads.isEmpty)
    }

    // MARK: - Test 17: Failed Session Restore Protects Existing DB Session & Recovers on Retry (A69)

    func testFailedSessionRestoreDoesNotOverwriteExistingSessionAndAllowsRetry() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-a69-restore-fail")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let designID = spaces[1].id

        let pageAURL = fixtures.originA.url(for: "/page-a")
        let pageBURL = fixtures.originA.url(for: "/page-b")
        let findURL = fixtures.originA.url(for: "/find-page")

        // Seed valid session in real SQLite DB.
        do {
            let seedDB = try makeTrackedDatabase(at: dbURL)
            let seedEngine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: seedDB)
            seedEngine.navigate(input: pageAURL.absoluteString)
            attachActiveWebView(from: seedEngine)
            try await waitForNavigation(on: seedEngine, expectedPercentEncodedPath: "/page-a")
            _ = seedEngine.openNewTab(in: .space(engID), url: pageBURL, activate: true)
            seedEngine.selectSpace(id: designID)
            seedEngine.navigate(input: findURL.absoluteString)
            seedEngine.selectSpace(id: engID)
            await seedEngine.persistSessionNow()
            containerView?.detachIfCurrentlyHosting()
            await seedEngine.shutdownAndCloseStorage()
            try? await seedDB.closeStorage()
        }

        // Open real DB behind proxy failing loadSessionSnapshot() on first attempt.
        let realDB = try makeTrackedDatabase(at: dbURL)
        let proxy = makeTrackedProxy(underlying: realDB)
        await proxy.setFailLoadSessionSnapshot(true)

        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: proxy)
        await engine.bootstrapStorageAndRestoreSession()

        if case .failed = engine.sessionRestoreStatus {
            // Expected failed restore status.
        } else {
            XCTFail("Expected .failed sessionRestoreStatus, got \(engine.sessionRestoreStatus)")
        }
        if case .degradedTemporary = engine.storageAvailabilityState {
            // Expected degraded temporary storage state.
        } else {
            XCTFail("Expected .degradedTemporary storageAvailabilityState, got \(engine.storageAvailabilityState)")
        }

        // Opening/navigating tabs while restore failed MUST NOT overwrite the existing valid session on disk.
        engine.navigate(input: fixtures.originB.url(for: "/").absoluteString)
        await engine.persistSessionNow()
        await engine.flushPendingPersistenceWrites()

        let untouchedSnapshot = try await realDB.loadSessionSnapshot()
        let savedURLs = Set((untouchedSnapshot?.savedTabs ?? []).compactMap(\.url))
        XCTAssertTrue(savedURLs.contains(pageAURL.absoluteString))
        XCTAssertTrue(savedURLs.contains(pageBURL.absoluteString))
        XCTAssertTrue(savedURLs.contains(findURL.absoluteString))

        // Flip proxy healthy and retry initialization -> recovers saved session cleanly.
        await proxy.setFailLoadSessionSnapshot(false)
        await engine.retryStorageInitialization()

        XCTAssertEqual(engine.sessionRestoreStatus, .restored)
        XCTAssertEqual(engine.storageAvailabilityState, .ready)
        let restoredURLs = Set(engine.tabs.compactMap { $0.url?.absoluteString })
        XCTAssertTrue(restoredURLs.contains(pageAURL.absoluteString))
        XCTAssertTrue(restoredURLs.contains(pageBURL.absoluteString))
        XCTAssertTrue(restoredURLs.contains(findURL.absoluteString))
    }

    // MARK: - Test 18: Startup Restoration Preserves Pre-Restore User Tabs & Private Session (A70)

    func testStartupRestorationPreservesPreRestoreUserTabsNavigationAndPrivateSession() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-a70-prerestore")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let designID = spaces[1].id

        let pageAURL = fixtures.originA.url(for: "/page-a")
        let pageBURL = fixtures.originA.url(for: "/page-b")
        let storageURL = fixtures.originA.url(for: "/storage")

        // Seed saved session with /page-a in Engineering.
        do {
            let seedDB = try makeTrackedDatabase(at: dbURL)
            let seedEngine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: seedDB)
            seedEngine.navigate(input: pageAURL.absoluteString)
            attachActiveWebView(from: seedEngine)
            try await waitForNavigation(on: seedEngine, expectedPercentEncodedPath: "/page-a")
            await seedEngine.persistSessionNow()
            containerView?.detachIfCurrentlyHosting()
            await seedEngine.shutdownAndCloseStorage()
            try? await seedDB.closeStorage()
        }

        // Wrap DB with a 150ms startup initialization delay.
        let realDB = try makeTrackedDatabase(at: dbURL)
        let delayedProxy = makeTrackedProxy(underlying: realDB)
        await delayedProxy.setInitializeDelay(milliseconds: 150)

        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: delayedProxy)
        let bootstrapTask = Task { @MainActor in
            await engine.bootstrapStorageAndRestoreSession()
        }

        // Immediately perform user actions while bootstrap is in progress.
        try await Task.sleep(for: .milliseconds(25))
        let userNormalTab = engine.openNewTab(in: .space(designID), url: pageBURL, activate: true)
        attachActiveWebView(from: engine)
        let userPrivateTab = engine.openNewPrivateTab(url: storageURL)

        await bootstrapTask.value

        XCTAssertEqual(engine.sessionRestoreStatus, .restored)
        let normalURLs = Set(engine.tabs.filter { !$0.isPrivate }.compactMap { $0.url?.absoluteString })
        XCTAssertTrue(normalURLs.contains(pageAURL.absoluteString), "Saved /page-a tab must be restored")
        XCTAssertTrue(normalURLs.contains(pageBURL.absoluteString), "User's pre-restore navigated /page-b tab must survive")
        XCTAssertTrue(engine.tabs.contains(where: { $0.id == userNormalTab.id }))
        XCTAssertTrue(
            engine.tabs.contains(where: { $0.id == userPrivateTab.id && $0.isPrivate }),
            "User's pre-restore Private tab must survive bootstrap restoration"
        )
    }

    // MARK: - Test 19: Data Clearing Target Locked Before Async Delay Even If User Switches Space (A71)

    func testDataClearingTargetLockedBeforeAsyncDelayEvenIfUserSwitchesSpace() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-a71-target-lock")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let realDB = try makeTrackedDatabase(at: dbURL)
        let proxy = makeTrackedProxy(underlying: realDB)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let designID = spaces[1].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: designID, storage: proxy)
        await engine.persistSessionNow()

        let pageAURL = fixtures.originA.url(for: "/page-a").absoluteString
        let pageBURL = fixtures.originA.url(for: "/page-b").absoluteString

        // Seed both Engineering and Design history & bookmarks.
        try await realDB.recordHistoryVisit(spaceID: engID, url: pageAURL, title: "Eng History", visitedAt: Date())
        _ = try await realDB.upsertBookmark(BookmarkRecord(spaceID: engID, title: "Eng Bookmark", url: pageAURL))
        try await realDB.recordHistoryVisit(spaceID: designID, url: pageBURL, title: "Design History", visitedAt: Date())
        _ = try await realDB.upsertBookmark(BookmarkRecord(spaceID: designID, title: "Design Bookmark", url: pageBURL))

        // Add write delay so an in-flight write keeps clearing suspended briefly before clearSpaceData runs.
        await proxy.setWriteDelay(milliseconds: 120)
        engine.navigate(input: pageBURL)

        let clearTask = Task { @MainActor in
            await engine.clearCurrentSpaceData(
                spaceID: designID,
                scope: DataClearingScope(
                    clearHistory: true,
                    clearSiteData: false,
                    clearDownloads: true,
                    clearBookmarksAndFavorites: true,
                    clearSavedTabsAndPins: false
                )
            )
        }

        // Immediately switch active Space to Engineering while clearing is suspended!
        engine.selectSpace(id: engID)
        XCTAssertEqual(engine.activeSpaceID, engID)

        let clearResult = await clearTask.value
        XCTAssertEqual(clearResult.outcome, .completeSuccess)

        let designHistory = try await realDB.listRecentHistory(spaceID: designID, limit: 20)
        let designBookmarks = try await realDB.listBookmarks(spaceID: designID)
        let engHistory = try await realDB.listRecentHistory(spaceID: engID, limit: 20)
        let engBookmarks = try await realDB.listBookmarks(spaceID: engID)

        XCTAssertTrue(designHistory.isEmpty, "Locked target Space (Design) history must be cleared")
        XCTAssertTrue(designBookmarks.isEmpty, "Locked target Space (Design) bookmarks must be cleared")
        XCTAssertEqual(engHistory.count, 1, "Engineering history must remain 100% untouched")
        XCTAssertEqual(engBookmarks.count, 1, "Engineering bookmarks must remain 100% untouched")
    }

    // MARK: - Test 20: Post-Clear Snapshot or Refresh Failure Surfaces Partial Success (A72)

    func testDataClearingReportsPartialSuccessWhenPostClearSnapshotOrRefreshFails() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-a72-partial")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let realDB = try makeTrackedDatabase(at: dbURL)
        let proxy = makeTrackedProxy(underlying: realDB)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: proxy)
        await engine.persistSessionNow()

        // Subcase A: clearSpaceData succeeds, but post-clear saveSessionSnapshot throws -> .partialSuccess.
        await proxy.setFailSaveSessionSnapshot(true)
        let snapshotFailResult = await engine.clearCurrentSpaceData(
            spaceID: engID,
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: true,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(snapshotFailResult.outcome, .partialSuccess)
        XCTAssertNotEqual(snapshotFailResult.outcome, .completeSuccess)
        XCTAssertFalse(snapshotFailResult.failedCategories.isEmpty)
        XCTAssertFalse(snapshotFailResult.errorMessages.isEmpty)

        // Subcase B: saveSessionSnapshot succeeds, but post-clear metadata refresh (listBookmarks) throws -> .partialSuccess.
        await proxy.setFailSaveSessionSnapshot(false)
        await proxy.setFailListBookmarks(true)
        let refreshFailResult = await engine.clearCurrentSpaceData(
            spaceID: engID,
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: false,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(refreshFailResult.outcome, .partialSuccess)
        XCTAssertNotEqual(refreshFailResult.outcome, .completeSuccess)
        XCTAssertFalse(refreshFailResult.failedCategories.isEmpty)
        XCTAssertFalse(refreshFailResult.errorMessages.isEmpty)
    }

    // MARK: - Test 21: History Clearing Removes Matching Closed Tabs While Preserving Other Spaces (A78/A82)

    func testA78A82HistoryClearingRemovesMatchingClosedTabsWhilePreservingOtherSpacesUndoHistory() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-a78-a82-closed-tabs")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let designID = spaces[1].id
        let readingID = spaces[2].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: db)
        await engine.persistSessionNow()

        let pageAURL = fixtures.originA.url(for: "/page-a")
        let pageBURL = fixtures.originA.url(for: "/page-b")

        // Open 2 tabs in each Space and close the second tab so every Space has a closed-tab undo entry.
        for sid in [engID, designID, readingID] {
            engine.selectSpace(id: sid)
            engine.navigate(input: pageAURL.absoluteString)
            let closable = engine.openNewTab(in: .space(sid), url: pageBURL, activate: true)
            engine.closeTab(id: closable.id)
            XCTAssertTrue(engine.tabStore.canReopenClosedTab(inSpace: sid))
        }

        // Clear ONLY Design's history (leaving open tabs & other Spaces' undo history untouched).
        let historyOnlyScope = DataClearingScope(
            clearHistory: true,
            clearSiteData: false,
            clearDownloads: false,
            clearBookmarksAndFavorites: false,
            clearSavedTabsAndPins: false
        )
        let designClearResult = await engine.clearCurrentSpaceData(spaceID: designID, scope: historyOnlyScope)
        XCTAssertEqual(designClearResult.outcome, .completeSuccess)

        // Design closed-tab undo stack must be cleared; Design open tab remains intact.
        engine.selectSpace(id: designID)
        XCTAssertFalse(engine.tabStore.canReopenClosedTab(inSpace: designID))
        XCTAssertNil(engine.reopenClosedTab(), "Design closed-tab stack must be empty after history clear")
        XCTAssertEqual(engine.tabStore.tabs(inSpace: designID).first?.url, pageAURL)

        // Engineering & Reading closed-tab stacks remain intact and reopen cleanly.
        engine.selectSpace(id: engID)
        XCTAssertTrue(engine.tabStore.canReopenClosedTab(inSpace: engID))
        let reopenedEng = engine.reopenClosedTab()
        XCTAssertEqual(reopenedEng?.url, pageBURL)

        engine.selectSpace(id: readingID)
        XCTAssertTrue(engine.tabStore.canReopenClosedTab(inSpace: readingID))
        let reopenedReading = engine.reopenClosedTab()
        XCTAssertEqual(reopenedReading?.url, pageBURL)

        // Re-seed closed tabs in all 3 Spaces, verify single-Space saved-tabs clear preserves
        // other Spaces' undo stacks (A82), then verify all-Space history clear clears every Space (A78).
        for sid in [engID, designID, readingID] {
            let extra = engine.openNewTab(in: .space(sid), url: pageBURL, activate: false)
            engine.closeTab(id: extra.id)
            XCTAssertTrue(engine.tabStore.canReopenClosedTab(inSpace: sid))
        }

        let designSavedTabsScope = DataClearingScope(
            clearHistory: false,
            clearSiteData: false,
            clearDownloads: false,
            clearBookmarksAndFavorites: false,
            clearSavedTabsAndPins: true
        )
        let designSavedTabsClear = await engine.clearCurrentSpaceData(spaceID: designID, scope: designSavedTabsScope)
        XCTAssertEqual(designSavedTabsClear.outcome, .completeSuccess)
        XCTAssertFalse(
            engine.tabStore.canReopenClosedTab(inSpace: designID),
            "Single-Space saved-tabs clear must drop target Space closed tabs"
        )
        XCTAssertTrue(
            engine.tabStore.canReopenClosedTab(inSpace: engID),
            "Single-Space saved-tabs clear must preserve Engineering undo history (A82)"
        )
        XCTAssertTrue(
            engine.tabStore.canReopenClosedTab(inSpace: readingID),
            "Single-Space saved-tabs clear must preserve Reading undo history (A82)"
        )

        let extraDesign = engine.openNewTab(in: .space(designID), url: pageBURL, activate: false)
        engine.closeTab(id: extraDesign.id)
        XCTAssertTrue(engine.tabStore.canReopenClosedTab(inSpace: designID))

        let allHistoryResult = await engine.clearAllBrowsingData(scope: historyOnlyScope)
        XCTAssertEqual(allHistoryResult.outcome, .completeSuccess)
        for sid in [engID, designID, readingID] {
            XCTAssertFalse(
                engine.tabStore.canReopenClosedTab(inSpace: sid),
                "All-Space history clear must clear closedTabsBySpace for every Space"
            )
        }
    }

    // MARK: - Test 22: Auth-Secret URLs & Blank Popups Never Enter Closed-Tab Reopen Stack (A79)

    func testA79AuthSecretURLsAndBlankPopupsNeverEnterClosedTabReopenStack() async throws {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: spaceID)

        // 1. Navigate a tab to an OAuth callback with secret query/fragment & sensitive JWT title, then close it.
        let secretURL = fixtures.originA.url(
            for: "/oauth/callback?code=CANARY_OAUTH_CODE_991&state=CANARY_STATE&sensitiveTitle=1#access_token=CANARY_JWT_882"
        )
        let secretTab = engine.openNewTab(in: .space(spaceID), url: secretURL, activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/oauth/callback")
        engine.closeTab(id: secretTab.id)

        XCTAssertFalse(engine.canReopenClosedTab, "OAuth secret callback URL must never enter closedTabsBySpace")
        let closedAfterSecret = engine.tabStore.closedTabs(inSpace: spaceID)
        XCTAssertTrue(closedAfterSecret.isEmpty)
        XCTAssertFalse(closedAfterSecret.contains(where: { ($0.url?.absoluteString ?? "").contains("CANARY_OAUTH_CODE_991") }))
        XCTAssertFalse(closedAfterSecret.contains(where: { $0.title.contains("eyJhbGciOiJIUzI1NiJ9") }))

        // 2. Open a blank non-StartPage popup via window.open("") and close it -> must never enter closedTabsBySpace.
        let openerTab = engine.openNewTab(in: .space(spaceID), url: fixtures.originA.url(for: "/auth/opener"), activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/auth/opener")
        let openerView = try XCTUnwrap(engine.activeWebView)
        openerView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        let beforePopupIDs = Set(engine.tabs.map(\.id))
        _ = try await openerView.evaluateJavaScript("void window.open('', 'a79_blank', 'width=400,height=400'); true")
        try await waitUntil(timeout: 5.0, description: "blank popup created") {
            engine.tabs.contains(where: { !beforePopupIDs.contains($0.id) })
        }
        let blankPopup = try XCTUnwrap(engine.tabs.first(where: { !beforePopupIDs.contains($0.id) }))
        XCTAssertFalse(blankPopup.isStartPage)
        XCTAssertNil(blankPopup.url)
        engine.closeTab(id: blankPopup.id)
        XCTAssertFalse(engine.canReopenClosedTab, "Blank non-StartPage popup must never enter closedTabsBySpace")

        // 3. Closing a normal non-sensitive page (/page-a) DOES record and reopen cleanly.
        let normalTab = engine.openNewTab(in: .space(spaceID), url: fixtures.originA.url(for: "/page-a"), activate: true)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")
        engine.closeTab(id: normalTab.id)

        XCTAssertTrue(engine.canReopenClosedTab)
        let reopened = engine.reopenClosedTab()
        XCTAssertEqual(reopened?.url?.path, "/page-a")
        _ = openerTab
    }

    // MARK: - Test 23: Pre-Termination Failed Bookmark & Favorite Writes Report Failure & Retry Cleanly (A80)

    func testA80PreTerminationFailedBookmarkAndFavoriteWritesReportFailureAndRetryCleanly() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-a80-term-retry")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let realDB = try makeTrackedDatabase(at: dbURL)
        let proxy = makeTrackedProxy(underlying: realDB)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: proxy)
        await engine.persistSessionNow()

        let pageAURL = fixtures.originA.url(for: "/page-a")
        let favURL = fixtures.originB.url(for: "/")

        engine.navigate(input: pageAURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-a")

        // Fail both upsertBookmark and saveStartFavorites BEFORE prepareForTermination() is called.
        await proxy.setFailUpsertBookmark(true)
        await proxy.setFailSaveStartFavorites(true)

        engine.toggleBookmarkForCurrentTab()
        engine.updateFavoriteSlot(spaceID: engID, slotIndex: 0, title: "A80 Retry Favorite", url: favURL.absoluteString)
        await engine.flushPendingPersistenceWrites()

        // While storage is still failing, prepareForTermination() must report `.failed` (never silent success).
        let failingReport = await engine.prepareForTermination(timeoutSeconds: 2.0)
        if case .failed = failingReport.outcome {
            // Expected failure surfaced to user.
        } else {
            XCTFail("Expected .failed termination flush while bookmark/favorite storage fails, got \(failingReport.outcome)")
        }

        // Heal storage and retry prepareForTermination() -> succeeds and saves cleanly with zero duplicates.
        await proxy.setFailUpsertBookmark(false)
        await proxy.setFailSaveStartFavorites(false)

        let recoveredReport = await engine.prepareForTermination(timeoutSeconds: 2.0)
        XCTAssertEqual(recoveredReport.outcome, .succeeded)

        let savedBookmarks = try await realDB.listBookmarks(spaceID: engID)
        let matchingBookmarks = savedBookmarks.filter { $0.url == pageAURL.absoluteString }
        XCTAssertEqual(matchingBookmarks.count, 1, "Retried bookmark write must persist exactly once (zero duplicates)")
        let savedFavorites = try await realDB.listStartFavorites(spaceID: engID)
        XCTAssertTrue(savedFavorites.contains(where: { $0.url == favURL.absoluteString }))

        // Verify explicitly clearing bookmarks prevents resurrection of a previously failed bookmark write.
        let pageBURL = fixtures.originA.url(for: "/page-b")
        engine.navigate(input: pageBURL.absoluteString)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/page-b")

        await proxy.setFailUpsertBookmark(true)
        engine.toggleBookmarkForCurrentTab()
        await engine.flushPendingPersistenceWrites()

        let clearBookmarksResult = await engine.clearCurrentSpaceData(
            spaceID: engID,
            scope: DataClearingScope(
                clearHistory: false,
                clearSiteData: false,
                clearDownloads: false,
                clearBookmarksAndFavorites: true,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(clearBookmarksResult.outcome, .completeSuccess)

        await proxy.setFailUpsertBookmark(false)
        let postClearTermReport = await engine.prepareForTermination(timeoutSeconds: 2.0)
        XCTAssertEqual(postClearTermReport.outcome, .succeeded)
        let bookmarksAfterClear = try await realDB.listBookmarks(spaceID: engID)
        XCTAssertTrue(bookmarksAfterClear.isEmpty, "Cleared bookmark write must never be resurrected on termination retry")
    }

    // MARK: - Test 24: Site-Data Clear Leaves Unloaded Lazy Tab Without Auto-Reload & Reloads Explicitly (A81)

    func testA81SiteDataClearShowsUnloadedLazyTabWithoutAutoReloadAndReloadsExplicitly() async throws {
        let tempRoot = try makeTempDirectory(prefix: "p3-a81-lazy-reload")
        let dbURL = tempRoot.appendingPathComponent("sequoia.sqlite")
        let db = try makeTrackedDatabase(at: dbURL)

        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engID = spaces[0].id
        let engine = makeDisposableEngine(spaces: spaces, activeSpaceID: engID, storage: db)
        await engine.persistSessionNow()

        try await fixtures.originA.resetStats()
        let storageURL = fixtures.originA.url(for: "/storage")
        engine.navigate(input: storageURL.absoluteString)
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        let initialWebView = try XCTUnwrap(engine.activeWebView)
        _ = try await callStorageFunction("writeAll", argument: "a81-cookie-val", in: initialWebView)

        let statsBeforeClear = try await fixtures.originA.fetchStats()
        XCTAssertEqual(statsBeforeClear.requestCount(forPath: "/storage"), 1)

        // Default site-data clear unloads live WebView while preserving active tab as lazy destination.
        let clearResult = await engine.clearCurrentSpaceData(
            spaceID: engID,
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: true,
                clearDownloads: true,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(clearResult.outcome, .completeSuccess)
        XCTAssertTrue(engine.activeTab.isPendingLazyLoad)
        XCTAssertNil(engine.activeWebView)
        XCTAssertEqual(engine.activeTab.url, storageURL)

        // Drain briefly and verify ZERO automatic reload hit the server.
        await drainMainRunLoop(milliseconds: 150)
        let statsWhileUnloaded = try await fixtures.originA.fetchStats()
        XCTAssertEqual(
            statsWhileUnloaded.requestCount(forPath: "/storage"),
            1,
            "Unloaded tab after site-data clear must not auto-reload"
        )

        // Explicit reload restores live WebView cleanly with cleared site storage.
        engine.reload()
        attachActiveWebView(from: engine)
        try await waitForNavigation(on: engine, expectedPercentEncodedPath: "/storage")
        XCTAssertFalse(engine.activeTab.isPendingLazyLoad)

        let statsAfterReload = try await fixtures.originA.fetchStats()
        XCTAssertEqual(statsAfterReload.requestCount(forPath: "/storage"), 2)

        let reloadedWebView = try XCTUnwrap(engine.activeWebView)
        let storageAfterReload = try await callStorageFunction("readAll", argument: nil, in: reloadedWebView)
        XCTAssertNil(storageAfterReload["cookie"] as? String)
        XCTAssertNil(storageAfterReload["localStorage"] as? String)
        XCTAssertNil(storageAfterReload["indexedDB"] as? String)
    }

    // MARK: - Test 25: Bounded Close Storage Reports Failure & Timeout Without Hanging (A84)

    func testA84BoundedCloseStorageReportsFailureAndTimeoutWithoutHanging() async throws {
        // Subcase A: closeStorage() throws -> closeStorageForTermination reports `.failed`.
        let tempRootA = try makeTempDirectory(prefix: "p3-a84-close-fail")
        let dbA = try makeTrackedDatabase(at: tempRootA.appendingPathComponent("sequoia.sqlite"))
        let failProxy = makeTrackedProxy(underlying: dbA)
        await failProxy.setFailCloseStorage(true)

        let seedsA = BrowserSpace.makeDisposableTestSeeds()
        let engineA = makeDisposableEngine(spaces: seedsA, activeSpaceID: seedsA[0].id, storage: failProxy)
        let failReport = await engineA.closeStorageForTermination(timeoutSeconds: 0.5)
        if case .failed = failReport.outcome {
            // Expected explicit close error.
        } else {
            XCTFail("Expected .failed closeStorageForTermination outcome, got \(failReport.outcome)")
        }
        // Reset proxy failure and explicitly close dbA before tearDown removes tempRootA.
        await failProxy.setFailCloseStorage(false)
        try await failProxy.closeStorage()

        // Subcase B: closeStorage() sleeps longer than timeout -> reports `.timedOut` promptly without hanging.
        let tempRootB = try makeTempDirectory(prefix: "p3-a84-close-timeout")
        let dbB = try makeTrackedDatabase(at: tempRootB.appendingPathComponent("sequoia.sqlite"))
        let slowProxy = makeTrackedProxy(underlying: dbB)
        await slowProxy.setCloseStorageDelay(milliseconds: 2_000)

        let seedsB = BrowserSpace.makeDisposableTestSeeds()
        let engineB = makeDisposableEngine(spaces: seedsB, activeSpaceID: seedsB[0].id, storage: slowProxy)
        let start = ContinuousClock.now
        let timeoutReport = await engineB.closeStorageForTermination(timeoutSeconds: 0.25)
        let elapsed = start.duration(to: .now)
        let elapsedSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18

        if case .timedOut = timeoutReport.outcome {
            // Expected bounded timeout outcome.
        } else {
            XCTFail("Expected .timedOut closeStorageForTermination outcome, got \(timeoutReport.outcome)")
        }
        XCTAssertLessThan(elapsedSeconds, 1.5, "closeStorageForTermination must stay bounded and never hang")

        // Ensure the in-flight delayed closeStorage() task has entered, been released, and finished
        // closing dbB completely before tearDown removes tempRootB (zero SQLite vnode warnings).
        try await waitUntilAsync(timeout: 1.0, description: "in-flight delayed closeStorage entered proxy") {
            await slowProxy.closeStorageCallCount >= 1
        }
        await slowProxy.releaseAndDrainInFlightCloseStorage()
        try await dbB.closeStorage()
    }

    // MARK: - Helpers

    private func makeTrackedProxy(underlying: BrowserStorageManaging) -> ProxyStorageDouble {
        let proxy = ProxyStorageDouble(underlying: underlying)
        trackedProxies.append(proxy)
        return proxy
    }

    private func makeTrackedDatabase(at url: URL) throws -> BrowserDatabase {
        let db = try BrowserDatabase(databaseURL: url)
        trackedDatabases.append(db)
        return db
    }

    private func openOrRecoverTrackedDatabase(at url: URL) throws -> BrowserDatabase {
        let db = try BrowserDatabase.openOrRecover(at: url)
        trackedDatabases.append(db)
        return db
    }

    private func runFiveTabLoadAndCloseBatch(
        engine: BrowserEngine,
        url: URL
    ) async throws -> [Phase3WeakRef<WKWebView>] {
        var openedIDs: [UUID] = []
        var weakRefs: [Phase3WeakRef<WKWebView>] = []
        openedIDs.reserveCapacity(5)
        weakRefs.reserveCapacity(5)

        for _ in 0..<5 {
            let (tabID, weakRef) = autoreleasepool { () -> (UUID, Phase3WeakRef<WKWebView>) in
                let tab = engine.openNewTab(url: url, activate: true)
                let ref = attachAndCaptureWeakWebView(from: engine)
                return (tab.id, ref)
            }
            openedIDs.append(tabID)
            weakRefs.append(weakRef)
        }

        // Wait for all 5 tabs in the batch to finish loading, popping ObjC autoreleases each poll.
        try await waitUntilAsync(timeout: 15.0, description: "batch of 5 tabs finishes loading") {
            autoreleasepool {
                for tabID in openedIDs {
                    guard let tab = engine.tabStore.tab(withID: tabID),
                          !tab.isLoading,
                          let view = engine.registry.existingWebView(for: tabID),
                          !view.isLoading,
                          view.url != nil
                    else {
                        return false
                    }
                }
                return true
            }
        }

        autoreleasepool {
            for tabID in openedIDs {
                engine.closeTab(id: tabID)
            }
            containerView?.attach(engine.activeWebView)
            testWindow?.makeFirstResponder(nil)
            testWindow?.recalculateKeyViewLoop()
            testWindow?.layoutIfNeeded()
            testWindow?.displayIfNeeded()
            NSApp.updateWindows()
            CATransaction.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return weakRefs
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaPhase3Tests", isDirectory: true)
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        temporaryDirectories.append(dir)
        return dir
    }

    private func makeDisposableEngine(
        spaceIDs: [UUID] = [UUID()],
        storage: BrowserStorageManaging = NoOpBrowserStorage(),
        destinationChooser: DownloadDestinationChoosing? = nil
    ) -> BrowserEngine {
        let spaces = spaceIDs.enumerated().map { index, id in
            BrowserSpace(
                id: id,
                name: "Phase3 Space \(index + 1)",
                dotColorHexDark: "#60A5FA",
                dotColorHexLight: "#2563EB",
                sortOrder: index
            )
        }
        return makeDisposableEngine(
            spaces: spaces,
            activeSpaceID: spaces[0].id,
            storage: storage,
            destinationChooser: destinationChooser
        )
    }

    private func makeDisposableEngine(
        spaces: [BrowserSpace],
        activeSpaceID: UUID,
        storage: BrowserStorageManaging = NoOpBrowserStorage(),
        destinationChooser: DownloadDestinationChoosing? = nil
    ) -> BrowserEngine {
        for space in spaces where !disposableSpaceIDs.contains(space.id) {
            disposableSpaceIDs.append(space.id)
        }
        let tabStore = TabStore(spaces: spaces, activeSpaceID: activeSpaceID)
        let engine = BrowserEngine(
            runtime: RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected),
            tabStore: tabStore,
            registry: WebViewRegistry(),
            urlResolver: URLResolver(),
            commandSearch: CommandSearchEngine(),
            storage: storage,
            destinationChooser: destinationChooser,
            settings: .default
        )
        activeEngines.append(engine)
        return engine
    }

    private func attachActiveWebView(from engine: BrowserEngine) {
        containerView?.attach(engine.activeWebView)
        containerView?.layoutSubtreeIfNeeded()
    }

    private func attachAndCaptureWeakWebView(from engine: BrowserEngine) -> Phase3WeakRef<WKWebView> {
        autoreleasepool {
            let live = engine.activeWebView
            containerView?.attach(live)
            containerView?.layoutSubtreeIfNeeded()
            return Phase3WeakRef(live)
        }
    }

    private func waitForNavigation(
        on engine: BrowserEngine,
        expectedPercentEncodedPath: String,
        timeout: TimeInterval = 15.0
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let error = engine.activeTab.lastError {
                XCTFail("Navigation failed unexpectedly: \(error.message) (code \(error.errorCode))")
                return
            }

            if !engine.activeTab.isStartPage,
               !engine.activeTab.isLoading,
               let webView = engine.activeWebView,
               !webView.isLoading,
               let liveURL = webView.url,
               let components = URLComponents(url: liveURL, resolvingAgainstBaseURL: false),
               components.percentEncodedPath == expectedPercentEncodedPath
            {
                let readyState = (try? await webView.evaluateJavaScript("document.readyState") as? String) ?? ""
                if readyState == "complete" {
                    return
                }
            }

            try await Task.sleep(for: .milliseconds(25))
        }

        XCTFail(
            "Timed out waiting for navigation to \(expectedPercentEncodedPath) "
                + "(tabURL=\(engine.activeTab.url?.absoluteString ?? "nil"), isLoading=\(engine.activeTab.isLoading))"
        )
    }

    private func waitUntil(
        timeout: TimeInterval,
        description: String,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for condition: \(description)")
    }

    private func waitUntilAsync(
        timeout: TimeInterval,
        description: String,
        condition: @MainActor () async throws -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for condition: \(description)")
    }

    private func drainMainRunLoop(milliseconds: Int) async {
        let end = Date().addingTimeInterval(Double(milliseconds) / 1000.0)
        while Date() < end {
            autoreleasepool {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func evaluateString(_ expression: String, in webView: WKWebView) async throws -> String {
        let result = try await webView.evaluateJavaScript(expression)
        return try XCTUnwrap(result as? String, "Expected String from JS '\(expression)', got \(String(describing: result))")
    }

    private func callStorageFunction(
        _ name: String,
        argument: String?,
        in webView: WKWebView
    ) async throws -> [String: Any] {
        let body: String
        let args: [String: Any]
        if let argument {
            body = "return await window.sequoiaStorage.\(name)(token);"
            args = ["token": argument]
        } else {
            body = "return await window.sequoiaStorage.\(name)();"
            args = [:]
        }

        let raw = try await webView.callAsyncJavaScript(
            body,
            arguments: args,
            in: nil,
            contentWorld: .page
        )
        return try XCTUnwrap(raw as? [String: Any], "Expected dictionary from sequoiaStorage.\(name)")
    }
}
