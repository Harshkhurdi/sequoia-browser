import Foundation
import WebKit
import XCTest
@testable import SequoiaBrowser

private actor RecordingPhase3Storage: BrowserStorageManaging {
    var storedRecoveryNotice: DatabaseRecoveryNotice?
    var storedAvailabilityState: StorageAvailabilityState = .ready
    var savedSnapshot: SessionSnapshot?
    var historyVisits: [(spaceID: UUID, url: String, title: String, visitCount: Int)] = []
    var titleUpdateCallCount = 0
    var bookmarks: [BookmarkRecord] = []
    var startFavoritesBySpace: [UUID: [FavoriteSlot]] = [:]
    var downloads: [DownloadRecord] = []
    var deletedDownloadIDs: [UUID] = []
    var searchHistoryCallCount = 0
    var searchBookmarksCallCount = 0
    var clearSpaceCalls: [(spaceID: UUID, scope: DataClearingScope)] = []
    var clearAllCalls: [DataClearingScope] = []
    var failNextClearError: Error?
    var failLoadSessionError: Error?
    var failSaveSessionError: Error?
    var failListBookmarksError: Error?
    var failBookmarkWriteError: Error?
    var failFavoritesWriteError: Error?
    var failDownloadWriteError: Error?
    var delayLoadSessionNanoseconds: UInt64 = 0
    var delaySaveSessionNanoseconds: UInt64 = 0
    var delayClearSpaceNanoseconds: UInt64 = 0
    var delayBookmarkWriteNanoseconds: UInt64 = 0
    var closeStorageCallCount = 0
    var saveSessionCallCount = 0

    var recoveryNotice: DatabaseRecoveryNotice? { storedRecoveryNotice }
    var availabilityState: StorageAvailabilityState { storedAvailabilityState }

    func setRecoveryNotice(_ notice: DatabaseRecoveryNotice?) {
        storedRecoveryNotice = notice
        if let notice {
            storedAvailabilityState = .recovered(notice)
        }
    }

    func setAvailabilityState(_ state: StorageAvailabilityState) {
        storedAvailabilityState = state
    }

    func setFailNextClearError(_ error: Error?) {
        failNextClearError = error
    }

    func setFailLoadSessionError(_ error: Error?) {
        failLoadSessionError = error
    }

    func setFailSaveSessionError(_ error: Error?) {
        failSaveSessionError = error
    }

    func setFailListBookmarksError(_ error: Error?) {
        failListBookmarksError = error
    }

    func setFailBookmarkWriteError(_ error: Error?) {
        failBookmarkWriteError = error
    }

    func setFailFavoritesWriteError(_ error: Error?) {
        failFavoritesWriteError = error
    }

    func setFailDownloadWriteError(_ error: Error?) {
        failDownloadWriteError = error
    }

    func setDelays(
        loadSessionNs: UInt64 = 0,
        saveSessionNs: UInt64 = 0,
        clearSpaceNs: UInt64 = 0,
        bookmarkWriteNs: UInt64 = 0
    ) {
        delayLoadSessionNanoseconds = loadSessionNs
        delaySaveSessionNanoseconds = saveSessionNs
        delayClearSpaceNanoseconds = clearSpaceNs
        delayBookmarkWriteNanoseconds = bookmarkWriteNs
    }

    func setInitialBookmarks(_ items: [BookmarkRecord]) {
        bookmarks = items
    }

    func setInitialDownloads(_ items: [DownloadRecord]) {
        downloads = items
    }

    func setInitialSnapshot(_ snapshot: SessionSnapshot?) {
        savedSnapshot = snapshot
    }

    func initializeStorageIfNeeded() async -> StorageAvailabilityState {
        storedAvailabilityState
    }

    func retryStorageInitialization() async -> StorageAvailabilityState {
        storedAvailabilityState
    }

    func closeStorage() async throws {
        closeStorageCallCount += 1
    }

    func loadSessionSnapshot() async throws -> SessionSnapshot? {
        if delayLoadSessionNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayLoadSessionNanoseconds)
        }
        if let err = failLoadSessionError {
            throw err
        }
        return savedSnapshot
    }

    func saveSessionSnapshot(_ snapshot: SessionSnapshot) async throws {
        if delaySaveSessionNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delaySaveSessionNanoseconds)
        }
        if let err = failSaveSessionError {
            throw err
        }
        saveSessionCallCount += 1
        savedSnapshot = snapshot
    }

    func recordHistoryVisit(spaceID: UUID, url: String, title: String, visitedAt: Date) async throws {
        if let idx = historyVisits.firstIndex(where: { $0.spaceID == spaceID && $0.url == url }) {
            historyVisits[idx].title = title
            historyVisits[idx].visitCount += 1
        } else {
            historyVisits.append((spaceID, url, title, 1))
        }
    }

    func updateHistoryTitle(spaceID: UUID, url: String, title: String) async throws {
        titleUpdateCallCount += 1
        if let idx = historyVisits.firstIndex(where: { $0.spaceID == spaceID && $0.url == url }) {
            historyVisits[idx].title = title
        }
    }

    func listRecentHistory(spaceID: UUID, limit: Int) async throws -> [HistoryRecord] {
        historyVisits
            .filter { $0.spaceID == spaceID }
            .enumerated()
            .map { idx, item in
                HistoryRecord(
                    id: Int64(idx + 1),
                    spaceID: item.spaceID,
                    url: item.url,
                    title: item.title,
                    visitCount: item.visitCount
                )
            }
    }

    func searchHistory(spaceID: UUID, query: String, limit: Int) async throws -> [HistoryRecord] {
        searchHistoryCallCount += 1
        return try await listRecentHistory(spaceID: spaceID, limit: limit).filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.url.localizedCaseInsensitiveContains(query)
        }
    }

    func upsertBookmark(_ bookmark: BookmarkRecord) async throws -> BookmarkRecord {
        if delayBookmarkWriteNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayBookmarkWriteNanoseconds)
        }
        if let err = failBookmarkWriteError {
            throw err
        }
        var copy = bookmark
        if copy.id == nil {
            copy.id = Int64(bookmarks.count + 1)
        }
        bookmarks.removeAll(where: { $0.spaceID == copy.spaceID && $0.url == copy.url })
        bookmarks.append(copy)
        return copy
    }

    func deleteBookmark(id: Int64, spaceID: UUID) async throws {
        bookmarks.removeAll(where: { $0.id == id && $0.spaceID == spaceID })
    }

    func deleteBookmarkByURL(spaceID: UUID, url: String) async throws {
        bookmarks.removeAll(where: { $0.spaceID == spaceID && $0.url == url })
    }

    func listBookmarks(spaceID: UUID) async throws -> [BookmarkRecord] {
        if let err = failListBookmarksError {
            throw err
        }
        return bookmarks.filter { $0.spaceID == spaceID }
    }

    func listStartFavorites(spaceID: UUID) async throws -> [BookmarkRecord] {
        (startFavoritesBySpace[spaceID] ?? []).compactMap { slot in
            guard let url = slot.url, !url.isEmpty else { return nil }
            return BookmarkRecord(
                id: slot.bookmarkID,
                spaceID: spaceID,
                title: slot.title,
                url: url,
                isStartFavorite: true,
                sortOrder: slot.slotIndex
            )
        }
    }

    func saveStartFavorites(spaceID: UUID, slots: [FavoriteSlot]) async throws {
        if let err = failFavoritesWriteError {
            throw err
        }
        startFavoritesBySpace[spaceID] = slots
    }

    func searchBookmarks(spaceID: UUID, query: String, limit: Int) async throws -> [BookmarkRecord] {
        searchBookmarksCallCount += 1
        return bookmarks.filter {
            $0.spaceID == spaceID
                && ($0.title.localizedCaseInsensitiveContains(query) || $0.url.localizedCaseInsensitiveContains(query))
        }
    }

    func upsertDownload(_ download: DownloadRecord) async throws {
        if let err = failDownloadWriteError {
            throw err
        }
        downloads.removeAll(where: { $0.id == download.id })
        downloads.append(download)
    }

    func listDownloads(spaceID: UUID) async throws -> [DownloadRecord] {
        downloads.filter { $0.spaceID == spaceID }
    }

    func deleteDownload(id: UUID) async throws {
        deletedDownloadIDs.append(id)
        downloads.removeAll(where: { $0.id == id })
    }

    func clearSpaceData(spaceID: UUID, scope: DataClearingScope) async throws {
        if delayClearSpaceNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayClearSpaceNanoseconds)
        }
        clearSpaceCalls.append((spaceID, scope))
        if let err = failNextClearError {
            failNextClearError = nil
            throw err
        }
        if scope.clearHistory {
            historyVisits.removeAll(where: { $0.spaceID == spaceID })
        }
        if scope.clearDownloads {
            downloads.removeAll(where: { $0.spaceID == spaceID })
        }
        if scope.clearBookmarksAndFavorites {
            bookmarks.removeAll(where: { $0.spaceID == spaceID })
            startFavoritesBySpace[spaceID] = nil
        }
    }

    func clearAllNormalData(scope: DataClearingScope) async throws {
        clearAllCalls.append(scope)
        if let err = failNextClearError {
            failNextClearError = nil
            throw err
        }
        if scope.clearHistory {
            historyVisits.removeAll()
        }
        if scope.clearDownloads {
            downloads.removeAll()
        }
        if scope.clearBookmarksAndFavorites {
            bookmarks.removeAll()
            startFavoritesBySpace.removeAll()
        }
        if scope.clearSavedTabsAndPins {
            savedSnapshot = nil
        }
    }
}

private struct StubDestinationChooser: DownloadDestinationChoosing, Sendable {
    let destination: @Sendable (String, Bool) -> URL?

    @MainActor
    func chooseDestination(suggestedFilename: String, isPrivate: Bool) async -> URL? {
        destination(suggestedFilename, isPrivate)
    }
}

private struct StubFileUploadChooser: FileUploadChoosing, Sendable {
    let result: [URL]?
    let delayNanoseconds: UInt64

    init(result: [URL]?, delayNanoseconds: UInt64 = 0) {
        self.result = result
        self.delayNanoseconds = delayNanoseconds
    }

    @MainActor
    func chooseFiles(allowsMultipleSelection: Bool, allowsDirectories: Bool) async -> [URL]? {
        if delayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: delayNanoseconds)
        }
        return result
    }
}

@MainActor
final class Phase3WebKitFeaturesTests: XCTestCase {
    private var registriesToCleanup: [WebViewRegistry] = []
    private var enginesToShutdown: [BrowserEngine] = []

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

    func testDownloadFilenameSanitizerStripsUnsafeComponentsAndResolvesCollisions() throws {
        // A26: Unified sanitizer via PrivacyBoundary (strips traversal, NUL/control, bidi overrides, dots).
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize("../../evil.txt"), "evil.txt")
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize("..\\..\\secret\\payload.zip"), "payload.zip")
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize("hello\0world\n.txt"), "helloworld.txt")
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize("safe\u{202E}gpj.exe"), "safegpj.exe")
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize(".env"), "env")
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize("..hidden"), "hidden")
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize("..."), "download")
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize(""), "download")
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize(nil), "download")
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize("///"), "download")

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaDownloadSanitizer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let base = tempDir.appendingPathComponent("report.pdf")
        XCTAssertEqual(DownloadFilenameSanitizer.collisionFreeURL(for: base), base)

        try Data("v0".utf8).write(to: base)
        let firstCollision = DownloadFilenameSanitizer.collisionFreeURL(for: base)
        XCTAssertEqual(firstCollision.lastPathComponent, "report (1).pdf")

        try Data("v1".utf8).write(to: firstCollision)
        let secondCollision = DownloadFilenameSanitizer.collisionFreeURL(for: base)
        XCTAssertEqual(secondCollision.lastPathComponent, "report (2).pdf")
    }

    func testDownloadManagerCancelFailureNormalPersistenceAndPrivateIsolation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SequoiaDownloadManager-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storage = RecordingPhase3Storage()
        let spaceID = UUID()
        let privateSessionID = UUID()

        // 1. Normal download completes, persists metadata, and removing record keeps file on disk.
        let normalChooser = StubDestinationChooser { sanitized, isPrivate in
            XCTAssertFalse(isPrivate)
            XCTAssertEqual(sanitized, "notes.txt")
            return tempDir.appendingPathComponent(sanitized)
        }
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let manager = DownloadManager(storage: storage, destinationChooser: normalChooser, runtime: runtime)

        let normalID = manager.registerDownload(
            wkDownload: nil,
            identity: .space(spaceID),
            sourceOrigin: "example.org",
            initialFilename: "Downloading…"
        )
        let resolvedURL = await manager.resolveDestination(
            for: normalID,
            suggestedFilename: "../../notes.txt",
            expectedTotalBytes: 128
        )
        XCTAssertEqual(resolvedURL, tempDir.appendingPathComponent("notes.txt"))
        try Data("saved content".utf8).write(to: try XCTUnwrap(resolvedURL))

        manager.completeDownload(id: normalID)
        try? await Task.sleep(nanoseconds: 50_000_000)

        let persistedNormal = try await storage.listDownloads(spaceID: spaceID)
        XCTAssertEqual(persistedNormal.count, 1)
        XCTAssertEqual(persistedNormal.first?.state, .completed)
        XCTAssertEqual(persistedNormal.first?.filename, "notes.txt")

        // Removing the record deletes from storage ONLY and NEVER deletes the user's file on disk.
        manager.removeDownloadRecord(id: normalID)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(resolvedURL).path))
        let deletedIDs = await storage.deletedDownloadIDs
        XCTAssertEqual(deletedIDs, [normalID])

        // 2. Cancelled save panel marks `.cancelled` and returns `nil`.
        let cancelManager = DownloadManager(
            storage: storage,
            destinationChooser: StubDestinationChooser { _, _ in nil },
            runtime: runtime
        )
        let cancelledID = cancelManager.registerDownload(
            wkDownload: nil,
            identity: .space(spaceID),
            sourceOrigin: "example.org",
            initialFilename: "Downloading…"
        )
        let cancelledURL = await cancelManager.resolveDestination(
            for: cancelledID,
            suggestedFilename: "archive.zip",
            expectedTotalBytes: 2048
        )
        XCTAssertNil(cancelledURL)
        XCTAssertEqual(cancelManager.downloads.first(where: { $0.id == cancelledID })?.state, .cancelled)

        // 3. Permission / I/O error marks `.failed` with message.
        let failID = cancelManager.registerDownload(
            wkDownload: nil,
            identity: .space(spaceID),
            sourceOrigin: "example.org",
            initialFilename: "locked.bin"
        )
        let permissionError = NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(EACCES),
            userInfo: [NSLocalizedDescriptionKey: "Permission denied"]
        )
        cancelManager.failDownload(id: failID, error: permissionError)
        let failedRecord = cancelManager.downloads.first(where: { $0.id == failID })
        XCTAssertEqual(failedRecord?.state, .failed)
        XCTAssertEqual(failedRecord?.errorMessage, "Permission denied")

        // 4. Private download NEVER persists to storage and clears completely on private session teardown.
        let privateChooser = StubDestinationChooser { sanitized, isPrivate in
            XCTAssertTrue(isPrivate)
            return tempDir.appendingPathComponent("priv-\(sanitized)")
        }
        let privateManager = DownloadManager(storage: storage, destinationChooser: privateChooser, runtime: runtime)
        let privateID = privateManager.registerDownload(
            wkDownload: nil,
            identity: .privateSession(privateSessionID),
            sourceOrigin: "private.example",
            initialFilename: "Downloading…"
        )
        let privateURL = await privateManager.resolveDestination(
            for: privateID,
            suggestedFilename: "secret-marker.txt",
            expectedTotalBytes: 64
        )
        XCTAssertNotNil(privateURL)
        privateManager.completeDownload(id: privateID)
        try? await Task.sleep(nanoseconds: 50_000_000)

        let storedAfterPrivate = await storage.downloads
        XCTAssertFalse(storedAfterPrivate.contains(where: { $0.id == privateID }))
        XCTAssertEqual(privateManager.downloads(for: .privateSession(privateSessionID)).count, 1)
        XCTAssertNil(privateManager.downloads(for: .privateSession(privateSessionID)).first?.destinationBookmark)

        privateManager.clearPrivateDownloads(for: privateSessionID)
        XCTAssertTrue(privateManager.downloads(for: .privateSession(privateSessionID)).isEmpty)
    }

    func testFileUploadChooserCancellationAndSelectionCompleteStrictlyOnce() async {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)

        // Cancellation returns nil once
        let cancelEngine = BrowserEngine(
            runtime: runtime,
            fileUploadChooser: StubFileUploadChooser(result: nil)
        )
        var cancelCallCount = 0
        var cancelValue: [URL]? = [URL(fileURLWithPath: "/tmp/sentinel")]
        let cancelExp = expectation(description: "upload cancelled")
        cancelEngine.handleFileUploadRequest(
            for: cancelEngine.activeTabID,
            allowsMultipleSelection: false,
            allowsDirectories: false,
            completion: OnceCompletion<[URL]?>(fallback: nil) { urls in
                cancelCallCount += 1
                cancelValue = urls
                cancelExp.fulfill()
            }
        )
        await fulfillment(of: [cancelExp], timeout: 2.0)
        XCTAssertEqual(cancelCallCount, 1)
        XCTAssertNil(cancelValue)

        // Selection returns chosen URLs once
        let pickedURL = URL(fileURLWithPath: "/tmp/upload-fixture.txt")
        let selectEngine = BrowserEngine(
            runtime: runtime,
            fileUploadChooser: StubFileUploadChooser(result: [pickedURL])
        )
        var selectCallCount = 0
        var selectedURLs: [URL]?
        let selectExp = expectation(description: "upload selected")
        selectEngine.handleFileUploadRequest(
            for: selectEngine.activeTabID,
            allowsMultipleSelection: true,
            allowsDirectories: false,
            completion: OnceCompletion<[URL]?>(fallback: nil) { urls in
                selectCallCount += 1
                selectedURLs = urls
                selectExp.fulfill()
            }
        )
        await fulfillment(of: [selectExp], timeout: 2.0)
        XCTAssertEqual(selectCallCount, 1)
        XCTAssertEqual(selectedURLs, [pickedURL])

        // Closing the tab while upload panel is pending cancels cleanly and completes strictly once with nil.
        let closingEngine = BrowserEngine(
            runtime: runtime,
            fileUploadChooser: StubFileUploadChooser(result: [pickedURL], delayNanoseconds: 5_000_000_000)
        )
        let tabID = closingEngine.activeTabID
        var closeCallCount = 0
        var closeValue: [URL]? = [pickedURL]
        closingEngine.handleFileUploadRequest(
            for: tabID,
            allowsMultipleSelection: false,
            allowsDirectories: false,
            completion: OnceCompletion<[URL]?>(fallback: nil) { urls in
                closeCallCount += 1
                closeValue = urls
            }
        )
        closingEngine.closeTab(id: tabID)
        XCTAssertEqual(closeCallCount, 1)
        XCTAssertNil(closeValue)
    }

    func testFindInPageAndZoomControls() {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let engine = BrowserEngine(runtime: runtime)

        // Start Page: Find bar opens/updates safely without fabricating matches.
        XCTAssertFalse(engine.findState.isPresented)
        engine.presentFindBar()
        XCTAssertTrue(engine.findState.isPresented)

        engine.performFind(query: "Sequoia")
        XCTAssertEqual(engine.findState.query, "Sequoia")
        XCTAssertNil(engine.findState.matchFound, "Start Page has no WKWebView document; matchFound must stay nil")

        engine.findNext()
        engine.findPrevious()
        XCTAssertNil(engine.findState.matchFound)

        engine.dismissFindBar()
        XCTAssertFalse(engine.findState.isPresented)
        XCTAssertEqual(engine.findState.query, "")
        XCTAssertNil(engine.findState.matchFound)

        // Zoom clamping & reset
        engine.setZoom(delta: 10.0)
        XCTAssertEqual(engine.activeTab.pageZoom, BrowserEngine.maximumZoom, accuracy: 0.001)
        engine.setZoom(delta: -10.0)
        XCTAssertEqual(engine.activeTab.pageZoom, BrowserEngine.minimumZoom, accuracy: 0.001)
        engine.resetZoom()
        XCTAssertEqual(engine.activeTab.pageZoom, 1.0, accuracy: 0.001)
    }

    func testSessionSnapshotExcludesPrivateTabsAndRestoreLazilyLoadsBackgroundTabs() async {
        let storage = RecordingPhase3Storage()
        let recoveryNotice = DatabaseRecoveryNotice(
            corruptBackupURL: URL(fileURLWithPath: "/tmp/corrupt.sqlite"),
            reason: "Integrity check failed",
            usingTemporarySession: true
        )
        await storage.setRecoveryNotice(recoveryNotice)

        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let disposableSpaces = BrowserSpace.makeDisposableTestSeeds()
        let engineeringSpaceID = disposableSpaces[0].id
        let designSpaceID = disposableSpaces[1].id

        let sourceRegistry = makeTrackedRegistry(runtime: runtime)
        let sourceEngine = BrowserEngine(
            runtime: runtime,
            tabStore: TabStore(spaces: disposableSpaces),
            registry: sourceRegistry,
            storage: storage
        )

        // Engineering: pinned loopback URL, Start Page, and another loopback URL (zero public internet requests).
        let engPinned = sourceEngine.openNewTab(
            in: .space(engineeringSpaceID),
            url: URL(string: "http://127.0.0.1:1/swift-docs")!,
            title: "Swift Docs",
            activate: true
        )
        sourceEngine.togglePin(tabID: engPinned.id)

        let engSelected = sourceEngine.openNewTab(
            in: .space(engineeringSpaceID),
            url: URL(string: "http://127.0.0.1:1/eng-selected")!,
            title: "Eng Selected",
            activate: true
        )

        // Design: active Space with two tabs (selected = designForeground).
        sourceEngine.selectSpace(id: designSpaceID)
        let designBackground = sourceEngine.openNewTab(
            in: .space(designSpaceID),
            url: URL(string: "http://127.0.0.1:1/design-bg")!,
            title: "Design BG",
            activate: true
        )
        let designForeground = sourceEngine.openNewTab(
            in: .space(designSpaceID),
            url: URL(string: "http://127.0.0.1:1/design-fg")!,
            title: "Design FG",
            activate: true
        )

        // Open a private tab with a unique marker — must NEVER enter the snapshot!
        let privateTab = sourceEngine.openNewPrivateTab(url: URL(string: "http://127.0.0.1:1/PRIVATE-SECRET-MARKER")!)

        let snapshot = sourceEngine.makeSessionSnapshot()
        XCTAssertFalse(
            snapshot.savedTabs.contains(where: { $0.id == privateTab.id || ($0.url?.contains("PRIVATE-SECRET-MARKER") == true) }),
            "Private tabs must never be serialized into SessionSnapshot"
        )
        XCTAssertFalse(snapshot.selectedTabBySpace.values.contains(privateTab.id))
        XCTAssertEqual(snapshot.activeSpaceID, designSpaceID)

        await sourceEngine.persistSessionNow()

        // Restore into a brand-new engine & registry.
        let restoredRegistry = makeTrackedRegistry(runtime: runtime)
        let restoredEngine = BrowserEngine(
            runtime: runtime,
            tabStore: TabStore(spaces: disposableSpaces),
            registry: restoredRegistry,
            storage: storage
        )
        await restoredEngine.restoreSession()

        XCTAssertEqual(restoredEngine.databaseRecoveryNotice, recoveryNotice)
        XCTAssertEqual(restoredEngine.activeSpaceID, designSpaceID)
        XCTAssertEqual(restoredEngine.activeTabID, designForeground.id)
        XCTAssertFalse(restoredEngine.activeTab.isPendingLazyLoad)
        XCTAssertEqual(restoredEngine.tabStore.selectedTabBySpace[engineeringSpaceID], engSelected.id)

        // Only the foreground active tab should have a live WKWebView; background tabs stay lazy!
        XCTAssertEqual(restoredRegistry.liveWebViewCount, 1)
        XCTAssertNotNil(restoredRegistry.existingWebView(for: designForeground.id))
        XCTAssertNil(restoredRegistry.existingWebView(for: designBackground.id))
        XCTAssertNil(restoredRegistry.existingWebView(for: engPinned.id))
        XCTAssertNil(restoredRegistry.existingWebView(for: engSelected.id))
        XCTAssertTrue(restoredEngine.tabStore.tab(withID: designBackground.id)?.isPendingLazyLoad == true)
        XCTAssertTrue(restoredEngine.tabStore.tab(withID: engPinned.id)?.isPinned == true)
        XCTAssertTrue(restoredEngine.tabStore.tab(withID: engPinned.id)?.isPendingLazyLoad == true)

        // Activating a lazy background tab clears `isPendingLazyLoad` and creates its WKWebView on demand.
        restoredEngine.selectTab(id: designBackground.id)
        XCTAssertFalse(restoredEngine.activeTab.isPendingLazyLoad)
        XCTAssertNotNil(restoredRegistry.existingWebView(for: designBackground.id))
    }

    func testPrivateSearchBypassesStorageAndClosingLastPrivateTabPurgesPrivateDownloads() async {
        let storage = RecordingPhase3Storage()
        let disposableSpaces = BrowserSpace.makeDisposableTestSeeds()
        let engineeringSpaceID = disposableSpaces[0].id
        await storage.setInitialBookmarks([
            BookmarkRecord(
                id: 1,
                spaceID: engineeringSpaceID,
                title: "Normal Secret Guide",
                url: "http://127.0.0.1:1/normal-secret"
            ),
        ])

        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = BrowserEngine(
            runtime: runtime,
            tabStore: TabStore(spaces: disposableSpaces),
            registry: registry,
            storage: storage,
            destinationChooser: StubDestinationChooser { name, _ in
                FileManager.default.temporaryDirectory.appendingPathComponent("priv-test-\(UUID().uuidString)-\(name)")
            }
        )
        await engine.refreshSpaceMetadata()

        // Open private tab and search asynchronously -> must NOT touch persistent storage or return normal bookmarks.
        let sessionID = UUID()
        let privateTab = engine.openNewPrivateTab(
            sessionID: sessionID,
            url: URL(string: "http://127.0.0.1:1/private-session")!
        )

        let results = await engine.searchCommandsAsync(query: "Normal Secret", openInNewTab: false)
        let bookmarkQueries = await storage.searchBookmarksCallCount
        let historyQueries = await storage.searchHistoryCallCount
        XCTAssertEqual(bookmarkQueries, 0)
        XCTAssertEqual(historyQueries, 0)
        XCTAssertFalse(results.contains(where: { $0.kind == .bookmark || $0.kind == .history || $0.kind == .favorite }))

        // Register a private download, then close the last private tab -> private downloads must be purged.
        _ = engine.downloadManager.registerDownload(
            wkDownload: nil,
            identity: .privateSession(sessionID),
            sourceOrigin: "127.0.0.1",
            initialFilename: "private-doc.pdf"
        )
        XCTAssertEqual(engine.downloads.count, 1)

        engine.closeTab(id: privateTab.id)
        XCTAssertTrue(engine.downloadManager.downloads(for: .privateSession(sessionID)).isEmpty)
    }

    func testScopedDataClearingProtectsBookmarksByDefaultAndReportsPartialFailure() async {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceA = spaces[0].id
        await storage.setInitialBookmarks([
            BookmarkRecord(id: 1, spaceID: spaceA, title: "Saved Doc", url: "http://127.0.0.1:1/doc"),
        ])

        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = BrowserEngine(
            runtime: runtime,
            tabStore: TabStore(spaces: spaces),
            registry: registry,
            storage: storage
        )
        await engine.refreshSpaceMetadata()
        XCTAssertEqual(engine.bookmarksForActiveSpace.count, 1)

        // A04/A05: Default clearAllBrowsingData() protects bookmarks/favorites when not opted in.
        let result = await engine.clearAllBrowsingData()
        XCTAssertEqual(result.outcome, .completeSuccess)
        XCTAssertEqual(engine.bookmarksForActiveSpace.count, 1)

        // Simulated DB error while site data succeeds -> honest `.partialSuccess`!
        await storage.setFailNextClearError(StorageRuntimeError.unavailable("SQLite busy"))
        let partial = await engine.clearCurrentSpaceData(
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: true,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(partial.outcome, .partialSuccess)
        XCTAssertTrue(partial.failedCategories.contains("browsing history"))
        XCTAssertTrue(partial.clearedCategories.contains("cookies and cached site data"))
    }

    func testAuthSecretPersistenceBlocksExternalHandoffAndCustomSearchValidation() {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = BrowserEngine(runtime: runtime, registry: registry)

        // A06/A45/A63: Auth-callback URL cannot be bookmarked, favorited, shared as pin, persisted in snapshot, or handed off externally.
        let authURL = "https://example.org/oauth/callback?code=topsecret123"
        _ = engine.navigate(input: authURL)
        engine.toggleBookmarkForCurrentTab()
        XCTAssertEqual(engine.lastRejectionNotice, .authSecretNotPersistable)
        XCTAssertTrue(engine.bookmarksForActiveSpace.isEmpty)

        engine.updateFavoriteSlot(slotIndex: 0, title: "Auth", url: authURL)
        XCTAssertEqual(engine.lastRejectionNotice, .authSecretNotPersistable)
        XCTAssertTrue(engine.activeSpaceFavorites[0].isEmpty)

        XCTAssertFalse(engine.canSharePinAcrossSpaces())
        XCTAssertFalse(engine.canOpenActivePageExternally)
        XCTAssertFalse(engine.openActivePageInExternalBrowser(preferSafari: true))

        let snapshot = engine.makeSessionSnapshot()
        XCTAssertFalse(snapshot.savedTabs.contains(where: { $0.url?.contains("topsecret123") == true }))

        // A58: Invalid custom search template is rejected by `setSearchProvider` without overwriting valid setting.
        XCTAssertFalse(
            engine.setSearchProvider(
                SearchProviderConfig(engine: .custom, customTemplate: "http://insecure.example/?q={query}")
            )
        )
        XCTAssertEqual(engine.lastRejectionNotice, .invalidCustomSearchTemplate)
        XCTAssertEqual(engine.settings.searchProvider.engine, .duckDuckGo)

        // Valid clean URL allows external handoff (A48) and explicit shared pin confirmation (A12).
        _ = engine.navigate(input: "http://127.0.0.1:1/clean-page")
        XCTAssertTrue(engine.canOpenActivePageExternally)
        XCTAssertTrue(engine.openActivePageInExternalBrowser(preferSafari: true))
        XCTAssertTrue(engine.canSharePinAcrossSpaces())
        engine.requestSharePinAcrossSpaces(tabID: engine.activeTabID)
        XCTAssertEqual(engine.pendingSharePinConfirmationTabID, engine.activeTabID)
        engine.confirmPendingSharePinAcrossSpaces()
        XCTAssertNil(engine.pendingSharePinConfirmationTabID)
        XCTAssertEqual(engine.globalPins.count, 1)
    }

    func testTransientFindAndRejectionResetOnTabSwitchAndEmptyFavoriteRebuild() async {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = BrowserEngine(
            runtime: runtime,
            tabStore: TabStore(spaces: spaces),
            registry: registry,
            storage: storage
        )

        // A16: Switching tabs dismisses Find bar and clears transient rejection banner.
        engine.presentFindBar()
        engine.performFind(query: "token")
        _ = engine.navigate(input: "javascript:alert(1)")
        XCTAssertTrue(engine.findState.isPresented)
        XCTAssertNotNil(engine.lastRejectionNotice)

        let second = engine.openNewTab(url: URL(string: "http://127.0.0.1:1/two")!)
        XCTAssertFalse(engine.findState.isPresented)
        XCTAssertEqual(engine.findState.query, "")
        XCTAssertNil(engine.lastRejectionNotice)

        // A15/A54–A56: Number-key & cycling triggers `onSessionChanged`.
        var sessionChangeCount = 0
        engine.onSessionChanged = { sessionChangeCount += 1 }
        engine.selectTabAtNumberKey(1)
        engine.selectNextTab()
        engine.selectPreviousTab()
        XCTAssertEqual(sessionChangeCount, 3)

        // A19: Refreshing metadata rebuilds all 6 slots cleanly even when DB returns empty startFavorites.
        engine.favoritesBySpace[spaces[0].id]?[0] = FavoriteSlot(
            slotIndex: 0,
            spaceID: spaces[0].id,
            title: "Stale Local",
            url: "http://127.0.0.1:1/stale"
        )
        await engine.refreshSpaceMetadata()
        XCTAssertEqual(engine.activeSpaceFavorites.count, 6)
        XCTAssertTrue(engine.activeSpaceFavorites.allSatisfy(\.isEmpty))
        XCTAssertEqual(second.identity, .space(spaces[0].id))
    }

    func testDownloadScopedActivityInterruptedReconciliationCancelDuringSavePanelAndMissingFileError() async throws {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceA = spaces[0].id
        let spaceB = spaces[1].id
        let privateSessionID = UUID()
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)

        // A25: Persisted stale `.inProgress` download is reconciled to `.failed` on reload.
        let staleDownload = DownloadRecord(
            id: UUID(),
            spaceID: spaceA,
            isPrivate: false,
            filename: "halfway.dmg",
            state: .inProgress
        )
        await storage.setInitialDownloads([staleDownload])

        let delayedChooser = StubDestinationChooser { name, _ in
            FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)-\(name)")
        }
        let manager = DownloadManager(storage: storage, destinationChooser: delayedChooser, runtime: runtime)
        await manager.loadNormalDownloads(for: spaceA)
        await manager.flushPendingPersistenceWrites()

        let reconciled = manager.downloads(for: .space(spaceA)).first(where: { $0.id == staleDownload.id })
        XCTAssertEqual(reconciled?.state, .failed)
        XCTAssertEqual(reconciled?.errorMessage, "Interrupted when browser closed")

        // A23: `hasActiveDownloads(for:)` is strictly scoped per identity.
        let activeSpaceAID = manager.registerDownload(
            wkDownload: nil,
            identity: .space(spaceA),
            sourceOrigin: "127.0.0.1",
            initialFilename: "active-a.bin"
        )
        XCTAssertTrue(manager.hasActiveDownloads(for: .space(spaceA)))
        XCTAssertFalse(manager.hasActiveDownloads(for: .space(spaceB)))
        XCTAssertFalse(manager.hasActiveDownloads(for: .privateSession(privateSessionID)))

        // A24: Clearing normal download records cancels active downloads and prevents late destination resolution.
        manager.clearNormalDownloadRecords(for: spaceA)
        XCTAssertFalse(manager.hasActiveDownloads(for: .space(spaceA)))
        let lateURL = await manager.resolveDestination(
            for: activeSpaceAID,
            suggestedFilename: "active-a.bin",
            expectedTotalBytes: 100
        )
        XCTAssertNil(lateURL)

        // A27: Missing completed file surfaces explicit `DownloadActionError` instead of silent no-op.
        let missingID = manager.registerDownload(
            wkDownload: nil,
            identity: .space(spaceA),
            sourceOrigin: "127.0.0.1",
            initialFilename: "vanished.pdf"
        )
        let missingDest = FileManager.default.temporaryDirectory
            .appendingPathComponent("never-written-\(UUID().uuidString).pdf")
        let missingManager = DownloadManager(
            storage: storage,
            destinationChooser: StubDestinationChooser { _, _ in missingDest },
            runtime: runtime
        )
        let trackedMissingID = missingManager.registerDownload(
            wkDownload: nil,
            identity: .space(spaceA),
            sourceOrigin: "127.0.0.1",
            initialFilename: "vanished.pdf"
        )
        _ = await missingManager.resolveDestination(
            for: trackedMissingID,
            suggestedFilename: "vanished.pdf",
            expectedTotalBytes: 50
        )
        missingManager.completeDownload(id: trackedMissingID)

        let openResult = missingManager.openDownloadedFileExplicitly(id: trackedMissingID)
        if case .failure(let actionError) = openResult {
            XCTAssertEqual(actionError.downloadID, trackedMissingID)
            XCTAssertEqual(missingManager.lastActionError, actionError)
        } else {
            XCTFail("Expected explicit DownloadActionError for missing downloaded file")
        }
        missingManager.dismissActionError()
        XCTAssertNil(missingManager.lastActionError)
        XCTAssertNotEqual(missingID, trackedMissingID)
    }

    func testLocalOnlyPinSurvivesSessionRestoreAndBootstrapGatesEarlyWrites() async {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)

        let sourceRegistry = makeTrackedRegistry(runtime: runtime)
        let sourceEngine = BrowserEngine(
            runtime: runtime,
            tabStore: TabStore(spaces: spaces),
            registry: sourceRegistry,
            storage: storage
        )
        let localPinTab = sourceEngine.openNewTab(
            in: .space(spaces[0].id),
            url: URL(string: "http://127.0.0.1:1/local-pin")!,
            title: "Local Pin"
        )
        sourceEngine.togglePin(tabID: localPinTab.id)
        XCTAssertTrue(sourceEngine.globalPins.isEmpty, "Local pin must not create GlobalPin")
        await sourceEngine.persistSessionNow()

        // A03/A14: Starting with `.initializing` and calling `bootstrapStorageAndRestoreSession()` restores local pin cleanly!
        let restoredRegistry = makeTrackedRegistry(runtime: runtime)
        let restoredEngine = BrowserEngine(
            runtime: runtime,
            tabStore: TabStore(spaces: spaces),
            registry: restoredRegistry,
            storage: storage,
            initialStorageState: .initializing
        )
        XCTAssertEqual(restoredEngine.storageAvailabilityState, .initializing)
        await restoredEngine.bootstrapStorageAndRestoreSession()
        XCTAssertEqual(restoredEngine.storageAvailabilityState, .ready)

        let restoredPin = restoredEngine.tabStore.tab(withID: localPinTab.id)
        XCTAssertEqual(restoredPin?.isPinned, true, "Local-only pin must survive session restore (A14)")
        XCTAssertNil(restoredPin?.pinID)
    }

    func testBlankOAuthPopupsWithEmptyURLAndAboutBlankStayLiveOutsideStartPage() {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = BrowserEngine(runtime: runtime, registry: registry)

        let opener = engine.openNewTab(url: URL(string: "http://127.0.0.1:1/oauth-opener")!, title: "Opener")
        let openerConfig = registry.makeWebViewConfiguration(for: opener.identity)

        // Scenario A: WebKit emits a non-nil empty NSURL (`NSURL(string: "")`) for `window.open("", ...)`.
        let emptyNSURL = NSURL(string: "")! as URL
        XCTAssertEqual(engine.navigationPolicy(for: emptyNSURL, isMainFrame: true), .allow)
        let emptyPopupWebView = engine.createPopupWebView(
            openerTabID: opener.id,
            configuration: openerConfig,
            requestedURL: emptyNSURL
        )
        XCTAssertNotNil(emptyPopupWebView, "Empty-URL blank popup (`window.open(\"\", ...)`) must be allowed")
        XCTAssertNil(engine.lastRejectionNotice)
        XCTAssertFalse(engine.activeTab.isStartPage, "Blank popup must remain a live WebKit tab, not Start Page")
        XCTAssertNil(engine.activeTab.url)
        XCTAssertEqual(engine.activeTab.openerTabID, opener.id)
        XCTAssertTrue(engine.activeWebView === emptyPopupWebView)

        // Closing the blank popup returns selection to its opener tab.
        let emptyPopupTabID = engine.activeTabID
        engine.closeTab(id: emptyPopupTabID)
        XCTAssertEqual(engine.activeTabID, opener.id)

        // Scenario B: `about:blank` popup is also permitted as a live non-Start-Page tab.
        let aboutBlankPopup = engine.createPopupWebView(
            openerTabID: opener.id,
            configuration: openerConfig,
            requestedURL: URL(string: "about:blank")!
        )
        XCTAssertNotNil(aboutBlankPopup)
        XCTAssertFalse(engine.activeTab.isStartPage)
        XCTAssertTrue(engine.activeWebView === aboutBlankPopup)
        engine.closeTab(id: engine.activeTabID)

        // Scenario C: Disallowed schemes (`javascript:`) and embedded credentials are STILL strictly rejected.
        let freshOpener = engine.openNewTab(url: URL(string: "http://127.0.0.1:1/opener-2")!, title: "Opener 2")
        XCTAssertNil(
            engine.createPopupWebView(
                openerTabID: freshOpener.id,
                configuration: openerConfig,
                requestedURL: URL(string: "javascript:alert(1)")!
            )
        )
        XCTAssertEqual(engine.lastRejectionNotice, .disallowedScheme("javascript"))
        XCTAssertNil(
            engine.createPopupWebView(
                openerTabID: freshOpener.id,
                configuration: openerConfig,
                requestedURL: URL(string: "https://user:pass@example.org")!
            )
        )
        XCTAssertEqual(engine.lastRejectionNotice, .credentialsNotAllowed)
    }

    func testA65SiteDataClearPreservesSavedTabsPinsSelectionAsLazyAndStripsAuthSecrets() async {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry,
                storage: storage
            )
        )

        let pinnedTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/pinned")!,
            title: "Pinned App"
        )
        engine.togglePin(tabID: pinnedTab.id)

        let sharedTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/shared")!,
            title: "Shared Pin"
        )
        engine.sharePinAcrossSpaces(tabID: sharedTab.id)
        let expectedGlobalPinID = engine.globalPins.first?.id

        let normalTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/article")!,
            title: "Article"
        )
        let authSecretTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "https://example.org/oauth/callback?code=secret999")!,
            title: "OAuth Callback"
        )
        engine.selectTab(id: normalTab.id)

        let eligibleTabIDsBefore = engine.tabStore.tabs(inSpace: engSpace)
            .filter { $0.id != authSecretTab.id }
            .map(\.id)
        XCTAssertGreaterThan(registry.liveWebViewCount, 0)

        let result = await engine.clearCurrentSpaceData(
            scope: DataClearingScope(
                clearHistory: false,
                clearSiteData: true,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )

        XCTAssertEqual(result.outcome, .completeSuccess)
        XCTAssertEqual(registry.liveWebViewCount, 0, "Site-data clear must unload all live WebViews without immediate reload")
        XCTAssertEqual(
            engine.tabStore.tabs(inSpace: engSpace).map(\.id),
            eligibleTabIDsBefore,
            "Exact eligible tab UUIDs and order must be preserved while unsafe auth-secret tab is dropped"
        )
        XCTAssertEqual(engine.activeTabID, normalTab.id, "Selected tab must be preserved")
        XCTAssertEqual(engine.tabStore.tab(withID: pinnedTab.id)?.isPinned, true)
        XCTAssertEqual(engine.tabStore.tab(withID: sharedTab.id)?.pinID, expectedGlobalPinID)
        XCTAssertEqual(engine.tabStore.tab(withID: normalTab.id)?.isPendingLazyLoad, true)
        XCTAssertEqual(engine.tabStore.tab(withID: pinnedTab.id)?.isPendingLazyLoad, true)
        // Unsafe auth-secret tab is dropped cleanly without leaving an extra Start Page or leaking to closed tabs.
        XCTAssertNil(engine.tabStore.tab(withID: authSecretTab.id))
        XCTAssertTrue(engine.tabStore.closedTabs(inSpace: engSpace).isEmpty)
    }

    func testA66SingleSpaceClearWithSavedTabsNeverDeletesGlobalPinsOrOtherSpaces() async {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let designSpace = spaces[1].id
        let readingSpace = spaces[2].id
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry,
                storage: storage
            )
        )

        let shared = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/shared-docs")!,
            title: "Shared Docs"
        )
        engine.sharePinAcrossSpaces(tabID: shared.id)
        let globalPin = try! XCTUnwrap(engine.globalPins.first)

        let designTab = engine.openNewTab(
            in: .space(designSpace),
            url: URL(string: "http://127.0.0.1:1/design-board")!,
            title: "Design Board"
        )
        let readingTab = engine.openNewTab(
            in: .space(readingSpace),
            url: URL(string: "http://127.0.0.1:1/reading-essay")!,
            title: "Essay"
        )

        engine.selectSpace(id: engSpace)
        let result = await engine.clearCurrentSpaceData(
            spaceID: engSpace,
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: true,
                clearDownloads: true,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: true
            )
        )

        XCTAssertEqual(result.outcome, .completeSuccess)
        XCTAssertEqual(engine.globalPins, [globalPin], "Single-Space clear must NEVER delete globalPins")
        XCTAssertNotNil(engine.tabStore.tab(withID: designTab.id))
        XCTAssertNotNil(engine.tabStore.tab(withID: readingTab.id))
        XCTAssertTrue(engine.tabStore.tabs(inSpace: designSpace).contains(where: { $0.pinID == globalPin.id }))
        XCTAssertTrue(engine.tabStore.tabs(inSpace: readingSpace).contains(where: { $0.pinID == globalPin.id }))
        XCTAssertEqual(engine.tabStore.tabs(inSpace: engSpace).count, 1)
        XCTAssertTrue(engine.tabStore.tabs(inSpace: engSpace).first?.isStartPage == true)
    }

    func testA68ScopedWriteInvalidationPreservesUnrelatedSpaceAndCategoryWrites() async throws {
        let storage = RecordingPhase3Storage()
        await storage.setDelays(bookmarkWriteNs: 40_000_000)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let designSpace = spaces[1].id
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry,
                storage: storage
            )
        )

        // Queue a bookmark + favorite write in Engineering, then immediately clear Design (or Engineering history only).
        _ = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/eng-bookmark")!,
            title: "Eng Bookmark"
        )
        engine.toggleBookmarkForCurrentTab()
        engine.updateFavoriteSlot(spaceID: engSpace, slotIndex: 0, title: "Eng Fav", url: "http://127.0.0.1:1/eng-fav")

        // Clearing Engineering history ONLY + clearing Design everything must NOT invalidate Engineering bookmark/favorite writes!
        _ = await engine.clearCurrentSpaceData(
            spaceID: engSpace,
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: false,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        _ = await engine.clearCurrentSpaceData(
            spaceID: designSpace,
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: true,
                clearDownloads: true,
                clearBookmarksAndFavorites: true,
                clearSavedTabsAndPins: true
            )
        )

        let engBookmarks = try await storage.listBookmarks(spaceID: engSpace)
        let engFavorites = try await storage.listStartFavorites(spaceID: engSpace)
        XCTAssertEqual(engBookmarks.count, 1, "Engineering bookmark write must survive Design/history clearing")
        XCTAssertEqual(engFavorites.count, 1, "Engineering favorite write must survive Design/history clearing")
    }

    func testA69FailedSessionReadSetsFailedStatusAndBlocksSessionOverwrites() async {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let savedTab = SavedTabRecord(
            id: UUID(),
            spaceID: spaces[0].id,
            title: "Precious Saved Tab",
            url: "http://127.0.0.1:1/precious",
            sortOrder: 0
        )
        let existingSnapshot = SessionSnapshot(
            spaces: spaces,
            globalPins: [],
            savedTabs: [savedTab],
            selectedTabBySpace: [spaces[0].id: savedTab.id],
            activeSpaceID: spaces[0].id
        )
        await storage.setInitialSnapshot(existingSnapshot)
        await storage.setFailLoadSessionError(StorageRuntimeError.unavailable("database is locked"))

        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry,
                storage: storage,
                initialStorageState: .initializing
            )
        )

        await engine.bootstrapStorageAndRestoreSession()

        if case .failed = engine.sessionRestoreStatus {
            XCTAssertFalse(engine.sessionRestoreStatus.allowsSessionOverwrite)
        } else {
            XCTFail("Expected `.failed` sessionRestoreStatus, got \(engine.sessionRestoreStatus)")
        }
        if case .degradedTemporary = engine.storageAvailabilityState {
            XCTAssertFalse(engine.storageAvailabilityState.isPersistent)
        } else {
            XCTFail("Expected `.degradedTemporary` storageAvailabilityState")
        }

        // Attempting to persist now MUST NOT overwrite the unread saved snapshot on disk!
        _ = engine.openNewTab(url: URL(string: "http://127.0.0.1:1/temp-tab")!)
        await engine.persistSessionNow()
        let saveCount = await storage.saveSessionCallCount
        let storedSnapshot = await storage.savedSnapshot
        XCTAssertEqual(saveCount, 0, "Failed session restore must strictly block session overwrites")
        XCTAssertEqual(storedSnapshot, existingSnapshot)
    }

    func testA70PreRestoreActivityAndPrivateTabsSurviveDelayedBootstrapAndRetry() async {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let designSpace = spaces[1].id
        let restoredSavedTab = SavedTabRecord(
            id: UUID(),
            spaceID: engSpace,
            title: "Restored Tab",
            url: "http://127.0.0.1:1/restored",
            sortOrder: 0
        )
        await storage.setInitialSnapshot(
            SessionSnapshot(
                spaces: spaces,
                globalPins: [],
                savedTabs: [restoredSavedTab],
                selectedTabBySpace: [engSpace: restoredSavedTab.id],
                activeSpaceID: engSpace
            )
        )
        await storage.setDelays(loadSessionNs: 60_000_000)

        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry,
                storage: storage,
                initialStorageState: .initializing
            )
        )

        // Start delayed bootstrap and immediately perform user activity (Space switch, new normal tab, private tab).
        let bootstrapTask = Task { @MainActor in
            await engine.bootstrapStorageAndRestoreSession()
        }
        try? await Task.sleep(nanoseconds: 10_000_000)

        engine.selectSpace(id: designSpace)
        let preRestoreNormal = engine.openNewTab(
            in: .space(designSpace),
            url: URL(string: "http://127.0.0.1:1/pre-restore-normal")!,
            title: "Pre-Restore Normal"
        )
        let preRestorePrivate = engine.openNewPrivateTab(
            url: URL(string: "http://127.0.0.1:1/pre-restore-private")!
        )

        await bootstrapTask.value

        XCTAssertEqual(engine.sessionRestoreStatus, .restored)
        XCTAssertNotNil(engine.tabStore.tab(withID: restoredSavedTab.id), "Restored saved tab must be present")
        XCTAssertNotNil(engine.tabStore.tab(withID: preRestoreNormal.id), "Pre-restore user normal tab must survive restore")
        XCTAssertNotNil(engine.tabStore.tab(withID: preRestorePrivate.id), "Pre-restore live private tab must survive restore")
        XCTAssertEqual(engine.activeTabID, preRestorePrivate.id, "Active private tab must remain focused")
        XCTAssertNotNil(registry.existingWebView(for: preRestorePrivate.id), "Live private WebView must not be torn down")
    }

    func testA71SpaceSwitchDuringDelayedClearTargetsOriginallyConfirmedSpace() async {
        let storage = RecordingPhase3Storage()
        await storage.setDelays(clearSpaceNs: 60_000_000)
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let designSpace = spaces[1].id
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry,
                storage: storage
            )
        )

        engine.selectSpace(id: engSpace)
        let clearTask = Task { @MainActor in
            await engine.clearCurrentSpaceData(
                spaceID: engSpace,
                scope: DataClearingScope(
                    clearHistory: true,
                    clearSiteData: true,
                    clearDownloads: false,
                    clearBookmarksAndFavorites: false,
                    clearSavedTabsAndPins: false
                )
            )
        }

        // Switch Space while clearing is suspended in storage.
        try? await Task.sleep(nanoseconds: 10_000_000)
        engine.selectSpace(id: designSpace)

        let result = await clearTask.value
        XCTAssertEqual(result.outcome, .completeSuccess)
        let clearCalls = await storage.clearSpaceCalls
        XCTAssertEqual(clearCalls.count, 1)
        XCTAssertEqual(clearCalls.first?.spaceID, engSpace, "Clear must target originally confirmed Engineering Space, not Design")
        XCTAssertEqual(engine.activeSpaceID, designSpace)
    }

    func testA72PostClearSnapshotOrMetadataFailureReportsPartialSuccessNeverComplete() async {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry,
                storage: storage
            )
        )

        await storage.setFailSaveSessionError(StorageRuntimeError.unavailable("disk full during snapshot"))
        await storage.setFailListBookmarksError(StorageRuntimeError.unavailable("read failed"))

        let result = await engine.clearCurrentSpaceData(
            spaceID: engSpace,
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: true,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )

        XCTAssertEqual(result.outcome, .partialSuccess)
        XCTAssertTrue(result.failedCategories.contains("session snapshot update"))
        XCTAssertTrue(result.failedCategories.contains("metadata refresh"))
        XCTAssertFalse(result.errorMessages.isEmpty)
    }

    func testA73PrepareForTerminationReportsSucceededFailedTimedOutAndDegradedStorage() async {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)

        // 1. Succeeded
        let okStorage = RecordingPhase3Storage()
        let okEngine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: makeTrackedRegistry(runtime: runtime),
                storage: okStorage
            )
        )
        _ = okEngine.openNewTab(url: URL(string: "http://127.0.0.1:1/ok")!)
        let okReport = await okEngine.prepareForTermination(timeoutSeconds: 2.0)
        XCTAssertEqual(okReport.outcome, .succeeded)
        XCTAssertFalse(okEngine.hasUnsavedNormalSessionChanges)
        await okEngine.closeStorageForTermination()
        let closedCount = await okStorage.closeStorageCallCount
        XCTAssertEqual(closedCount, 1)

        // 2. Failed write
        let failStorage = RecordingPhase3Storage()
        await failStorage.setFailSaveSessionError(StorageRuntimeError.unavailable("read-only volume"))
        let failEngine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: makeTrackedRegistry(runtime: runtime),
                storage: failStorage
            )
        )
        let failReport = await failEngine.prepareForTermination(timeoutSeconds: 2.0)
        if case .failed(let reasons) = failReport.outcome {
            XCTAssertTrue(reasons.contains(where: { $0.contains("read-only volume") }))
        } else {
            XCTFail("Expected `.failed` termination report, got \(failReport.outcome)")
        }

        // 3. Timed out
        let slowStorage = RecordingPhase3Storage()
        await slowStorage.setDelays(saveSessionNs: 600_000_000)
        let slowEngine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: makeTrackedRegistry(runtime: runtime),
                storage: slowStorage
            )
        )
        let timeoutReport = await slowEngine.prepareForTermination(timeoutSeconds: 0.08)
        if case .timedOut(let count) = timeoutReport.outcome {
            XCTAssertGreaterThanOrEqual(count, 1)
        } else {
            XCTFail("Expected `.timedOut` termination report, got \(timeoutReport.outcome)")
        }

        // 4. Degraded storage with unsaved normal session changes
        let degradedStorage = RecordingPhase3Storage()
        await degradedStorage.setAvailabilityState(
            .degradedTemporary(kind: .permissionOrReadOnly, reason: "Read-only directory", canRetry: true)
        )
        let degradedEngine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: makeTrackedRegistry(runtime: runtime),
                storage: degradedStorage,
                initialStorageState: .degradedTemporary(kind: .permissionOrReadOnly, reason: "Read-only directory", canRetry: true)
            )
        )
        _ = degradedEngine.openNewTab(url: URL(string: "http://127.0.0.1:1/unsaved")!)
        let degradedReport = await degradedEngine.prepareForTermination(timeoutSeconds: 2.0)
        XCTAssertEqual(degradedReport.outcome, .degradedStorage(reason: "Read-only directory"))
    }

    func testA78HistoryClearingClearsTargetSpaceClosedTabsAndAllBrowsingDataClearsAllSpaces() async {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let designSpace = spaces[1].id
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry,
                storage: storage
            )
        )

        let engTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/eng-history-a78")!,
            title: "Eng Closed"
        )
        engine.closeTab(id: engTab.id)

        let designTab = engine.openNewTab(
            in: .space(designSpace),
            url: URL(string: "http://127.0.0.1:1/design-history-a78")!,
            title: "Design Closed"
        )
        engine.closeTab(id: designTab.id)

        XCTAssertEqual(engine.tabStore.closedTabs(inSpace: engSpace).count, 1)
        XCTAssertEqual(engine.tabStore.closedTabs(inSpace: designSpace).count, 1)

        // Clearing history only in Engineering clears ONLY Engineering's closed-tab stack.
        let singleSpaceResult = await engine.clearCurrentSpaceData(
            spaceID: engSpace,
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: false,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(singleSpaceResult.outcome, .completeSuccess)
        XCTAssertTrue(engine.tabStore.closedTabs(inSpace: engSpace).isEmpty)
        XCTAssertEqual(engine.tabStore.closedTabs(inSpace: designSpace).map(\.title), ["Design Closed"])

        // Clearing history across all Spaces clears every Space's closed-tab undo stack.
        let allResult = await engine.clearAllBrowsingData(
            scope: DataClearingScope(
                clearHistory: true,
                clearSiteData: false,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(allResult.outcome, .completeSuccess)
        XCTAssertTrue(engine.tabStore.closedTabs(inSpace: engSpace).isEmpty)
        XCTAssertTrue(engine.tabStore.closedTabs(inSpace: designSpace).isEmpty)
        XCTAssertTrue(engine.tabStore.closedTabsBySpace.isEmpty)
        XCTAssertFalse(engine.canReopenClosedTab)
    }

    func testA79ClosingAuthCallbackOrCredentialTabInEngineDoesNotLeakToReopenableClosedTabs() {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry,
                storage: storage
            )
        )

        // 1. Auth-callback URL with query secrets must never enter reopenable closed tabs.
        let authTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/oauth/callback?code=secret123&id_token=jwt456&state=xyz")!,
            title: "OAuth Callback"
        )
        engine.closeTab(id: authTab.id)
        XCTAssertTrue(engine.tabStore.closedTabs(inSpace: engSpace).isEmpty)
        XCTAssertFalse(engine.canReopenClosedTab)
        XCTAssertNil(engine.reopenClosedTab())

        // 2. Credential-bearing URL tab (even if somehow present in TabStore) must never enter closed tabs.
        let credentialTab = engine.tabStore.openNewTab(
            in: .space(engSpace),
            url: URL(string: "https://user:pass@example.org/secret")!,
            title: "Credential Page",
            activate: true
        )
        engine.closeTab(id: credentialTab.id)
        XCTAssertTrue(engine.tabStore.closedTabs(inSpace: engSpace).isEmpty)
        XCTAssertFalse(engine.canReopenClosedTab)
        XCTAssertNil(engine.reopenClosedTab())

        // 3. Clean URL with sensitive auth title sanitizes the title in closed-tab history and on reopen.
        let sensitiveTitleTab = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/account")!,
            title: "Bearer supersecrettoken999"
        )
        engine.closeTab(id: sensitiveTitleTab.id)

        let closed = engine.tabStore.closedTabs(inSpace: engSpace)
        XCTAssertEqual(closed.count, 1)
        XCTAssertEqual(closed.first?.title, "127.0.0.1")
        XCTAssertFalse(closed.first?.title.contains("supersecrettoken999") ?? true)

        let reopened = engine.reopenClosedTab()
        XCTAssertEqual(reopened?.url, URL(string: "http://127.0.0.1:1/account")!)
        XCTAssertEqual(reopened?.title, "127.0.0.1")
    }

    func testA80FailedBookmarkFavoriteAndDownloadPersistenceSupportsExplicitRetryAndDiscard() async throws {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry,
                storage: storage
            )
        )

        // 1. Failed bookmark write surfaces unresolved failure and retries cleanly when storage recovers.
        await storage.setFailBookmarkWriteError(StorageRuntimeError.unavailable("bookmark disk full"))
        _ = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/bm-a80")!,
            title: "Bookmark A80"
        )
        engine.toggleBookmarkForCurrentTab()
        await engine.flushPendingPersistenceWrites()

        XCTAssertTrue(engine.hasUnresolvedPersistenceFailures)
        XCTAssertEqual(engine.lastPersistenceError, "bookmark disk full")

        let failedBookmarkFlush = await engine.prepareForTermination(timeoutSeconds: 2.0)
        if case .failed(let reasons) = failedBookmarkFlush.outcome {
            XCTAssertTrue(reasons.contains(where: { $0.contains("bookmark disk full") }))
        } else {
            XCTFail("Expected `.failed` termination flush while bookmark write still fails, got \(failedBookmarkFlush.outcome)")
        }
        XCTAssertTrue(engine.hasUnresolvedPersistenceFailures, "Failure state must remain visible until retried or discarded")

        await storage.setFailBookmarkWriteError(nil)
        let retriedBookmarkFlush = await engine.prepareForTermination(timeoutSeconds: 2.0)
        XCTAssertEqual(retriedBookmarkFlush.outcome, .succeeded)
        XCTAssertFalse(engine.hasUnresolvedPersistenceFailures)
        XCTAssertNil(engine.lastPersistenceError)
        let persistedBookmarks = try await storage.listBookmarks(spaceID: engSpace)
        XCTAssertTrue(persistedBookmarks.contains(where: { $0.url == "http://127.0.0.1:1/bm-a80" }))

        // 2. Failed Start Page favorite write surfaces unresolved failure and retries cleanly.
        await storage.setFailFavoritesWriteError(StorageRuntimeError.unavailable("favorites readonly"))
        engine.updateFavoriteSlot(
            spaceID: engSpace,
            slotIndex: 0,
            title: "Fav A80",
            url: "http://127.0.0.1:1/fav-a80"
        )
        await engine.flushPendingPersistenceWrites()

        XCTAssertTrue(engine.hasUnresolvedPersistenceFailures)
        XCTAssertEqual(engine.lastPersistenceError, "favorites readonly")

        await storage.setFailFavoritesWriteError(nil)
        let retriedFavFlush = await engine.prepareForTermination(timeoutSeconds: 2.0)
        XCTAssertEqual(retriedFavFlush.outcome, .succeeded)
        XCTAssertFalse(engine.hasUnresolvedPersistenceFailures)
        let persistedFavorites = try await storage.listStartFavorites(spaceID: engSpace)
        XCTAssertTrue(persistedFavorites.contains(where: { $0.url == "http://127.0.0.1:1/fav-a80" }))

        // 3. Failed download persistence surfaces unresolved failure, retries on recovery, and supports explicit discard.
        await storage.setFailDownloadWriteError(StorageRuntimeError.unavailable("downloads io error"))
        let dlID = engine.downloadManager.registerDownload(
            wkDownload: nil,
            identity: .space(engSpace),
            sourceOrigin: "http://127.0.0.1:1",
            initialFilename: "report.pdf"
        )
        engine.downloadManager.completeDownload(id: dlID)
        await engine.flushPendingPersistenceWrites()

        XCTAssertTrue(engine.downloadManager.hasUnresolvedPersistenceFailures)
        XCTAssertTrue(engine.hasUnresolvedPersistenceFailures)
        XCTAssertEqual(engine.lastPersistenceError, "downloads io error")

        let failedDownloadFlush = await engine.prepareForTermination(timeoutSeconds: 2.0)
        if case .failed(let reasons) = failedDownloadFlush.outcome {
            XCTAssertTrue(reasons.contains(where: { $0.contains("downloads io error") }))
        } else {
            XCTFail("Expected `.failed` termination flush while download write still fails, got \(failedDownloadFlush.outcome)")
        }
        XCTAssertTrue(engine.hasUnresolvedPersistenceFailures)

        await storage.setFailDownloadWriteError(nil)
        let retriedDownloadFlush = await engine.prepareForTermination(timeoutSeconds: 2.0)
        XCTAssertEqual(retriedDownloadFlush.outcome, .succeeded)
        XCTAssertFalse(engine.downloadManager.hasUnresolvedPersistenceFailures)
        XCTAssertFalse(engine.hasUnresolvedPersistenceFailures)
        let persistedDownloads = try await storage.listDownloads(spaceID: engSpace)
        XCTAssertTrue(persistedDownloads.contains(where: { $0.id == dlID }))

        // 4. Explicit discard clears unresolved failures across both engine and DownloadManager.
        await storage.setFailFavoritesWriteError(StorageRuntimeError.unavailable("discardable fav error"))
        await storage.setFailDownloadWriteError(StorageRuntimeError.unavailable("discardable dl error"))
        engine.updateFavoriteSlot(
            spaceID: engSpace,
            slotIndex: 1,
            title: "Fav Discard",
            url: "http://127.0.0.1:1/fav-discard"
        )
        let dlDiscardID = engine.downloadManager.registerDownload(
            wkDownload: nil,
            identity: .space(engSpace),
            sourceOrigin: "http://127.0.0.1:1",
            initialFilename: "discard.bin"
        )
        engine.downloadManager.completeDownload(id: dlDiscardID)
        await engine.flushPendingPersistenceWrites()

        XCTAssertTrue(engine.hasUnresolvedPersistenceFailures)
        XCTAssertTrue(engine.downloadManager.hasUnresolvedPersistenceFailures)

        engine.discardUnresolvedPersistenceFailures()
        XCTAssertFalse(engine.hasUnresolvedPersistenceFailures)
        XCTAssertFalse(engine.downloadManager.hasUnresolvedPersistenceFailures)
        XCTAssertNil(engine.lastPersistenceError)
        XCTAssertFalse(engine.hasUnsavedNormalSessionChanges)
    }

    func testA81ReloadAndHardReloadOnUnloadedLazyTabCreatesFreshWebViewAndNavigates() async {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry,
                storage: storage
            )
        )

        let tabA = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/lazy-reload")!,
            title: "Lazy Reload"
        )
        let originalWebViewA = registry.existingWebView(for: tabA.id)
        XCTAssertNotNil(originalWebViewA)

        // Site-data clearing unloads the active WebView and marks the tab lazy without reloading.
        let clearResult = await engine.clearCurrentSpaceData(
            spaceID: engSpace,
            scope: DataClearingScope(
                clearHistory: false,
                clearSiteData: true,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(clearResult.outcome, .completeSuccess)
        XCTAssertEqual(engine.activeTabID, tabA.id)
        XCTAssertTrue(engine.activeTab.isPendingLazyLoad)
        XCTAssertNil(registry.existingWebView(for: tabA.id))

        // Calling `reload()` clears `isPendingLazyLoad`, creates a fresh WKWebView, and starts loading.
        engine.reload()
        XCTAssertFalse(engine.activeTab.isPendingLazyLoad)
        XCTAssertTrue(engine.activeTab.isLoading)
        let freshWebViewA = registry.existingWebView(for: tabA.id)
        XCTAssertNotNil(freshWebViewA)
        XCTAssertFalse(freshWebViewA === originalWebViewA)
        XCTAssertEqual(engine.activeTab.url, URL(string: "http://127.0.0.1:1/lazy-reload")!)

        // Verify `hardReload()` behaves identically on an unloaded lazy tab.
        let tabB = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/lazy-hard-reload")!,
            title: "Lazy Hard Reload"
        )
        let originalWebViewB = registry.existingWebView(for: tabB.id)
        XCTAssertNotNil(originalWebViewB)

        _ = await engine.clearCurrentSpaceData(
            spaceID: engSpace,
            scope: DataClearingScope(
                clearHistory: false,
                clearSiteData: true,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(engine.activeTabID, tabB.id)
        XCTAssertTrue(engine.activeTab.isPendingLazyLoad)
        XCTAssertNil(registry.existingWebView(for: tabB.id))

        engine.hardReload()
        XCTAssertFalse(engine.activeTab.isPendingLazyLoad)
        XCTAssertTrue(engine.activeTab.isLoading)
        let freshWebViewB = registry.existingWebView(for: tabB.id)
        XCTAssertNotNil(freshWebViewB)
        XCTAssertFalse(freshWebViewB === originalWebViewB)
        XCTAssertEqual(engine.activeTab.url, URL(string: "http://127.0.0.1:1/lazy-hard-reload")!)
    }

    func testA82SiteDataOnlyClearingPreservesClosedTabUndoStacksAcrossSpaces() async {
        let storage = RecordingPhase3Storage()
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let engSpace = spaces[0].id
        let designSpace = spaces[1].id
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let engine = track(
            BrowserEngine(
                runtime: runtime,
                tabStore: TabStore(spaces: spaces),
                registry: registry,
                storage: storage
            )
        )

        let engClosed = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/eng-undo-a82")!,
            title: "Eng Undo"
        )
        engine.closeTab(id: engClosed.id)

        let designClosed = engine.openNewTab(
            in: .space(designSpace),
            url: URL(string: "http://127.0.0.1:1/design-undo-a82")!,
            title: "Design Undo"
        )
        engine.closeTab(id: designClosed.id)

        // Include an auth-secret tab in Engineering so `unloadLiveWebViewsPreservingTabs` exercises TabStore rebuild.
        _ = engine.openNewTab(
            in: .space(engSpace),
            url: URL(string: "http://127.0.0.1:1/oauth/callback?code=transient123")!,
            title: "Transient OAuth"
        )

        let singleClear = await engine.clearCurrentSpaceData(
            spaceID: engSpace,
            scope: DataClearingScope(
                clearHistory: false,
                clearSiteData: true,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(singleClear.outcome, .completeSuccess)
        XCTAssertEqual(engine.tabStore.closedTabs(inSpace: engSpace).map(\.title), ["Eng Undo"])
        XCTAssertEqual(engine.tabStore.closedTabs(inSpace: designSpace).map(\.title), ["Design Undo"])

        let allSiteClear = await engine.clearAllBrowsingData(
            scope: DataClearingScope(
                clearHistory: false,
                clearSiteData: true,
                clearDownloads: false,
                clearBookmarksAndFavorites: false,
                clearSavedTabsAndPins: false
            )
        )
        XCTAssertEqual(allSiteClear.outcome, .completeSuccess)
        XCTAssertEqual(engine.tabStore.closedTabs(inSpace: engSpace).map(\.title), ["Eng Undo"])
        XCTAssertEqual(engine.tabStore.closedTabs(inSpace: designSpace).map(\.title), ["Design Undo"])
    }

    func testA85IsolatedProfileEnforcesDisposableIsolationAndRemovesOnlyDisposableStores() async {
        let isolatedRuntime = RuntimeEnvironment(
            mode: .isolatedProfile(sessionID: UUID()),
            identity: .expected
        )
        XCTAssertTrue(isolatedRuntime.isDisposableProfile)
        XCTAssertFalse(isolatedRuntime.isRunningTests)
        XCTAssertNotNil(isolatedRuntime.preferencesFileURL())
        XCTAssertTrue(isolatedRuntime.storageDirectoryURL().path.contains("SequoiaDisposableProfiles"))

        let registry = makeTrackedRegistry(runtime: isolatedRuntime)
        let storage = RecordingPhase3Storage()
        let engine = track(
            BrowserEngine(
                runtime: isolatedRuntime,
                registry: registry,
                storage: storage
            )
        )

        XCTAssertTrue(
            Set(engine.spaces.map(\.id)).isDisjoint(with: BrowserSpace.productionSeedIDs),
            "Isolated profile BrowserEngine must default to disposable Space UUIDs"
        )

        let disposableSpaceA = engine.spaces[0].id
        let disposableSpaceB = engine.spaces[1].id
        let tabA = engine.openNewTab(
            in: .space(disposableSpaceA),
            url: URL(string: "http://127.0.0.1:1/isolated-a")!,
            title: "Isolated A"
        )
        XCTAssertEqual(registry.trackedPersistentStoreIdentifiers, [disposableSpaceA])
        XCTAssertTrue(registry.trackedPersistentStoreIdentifiers.isDisjoint(with: BrowserSpace.productionSeedIDs))
        XCTAssertEqual(registry.liveWebViewCount, 1)
        XCTAssertNotNil(registry.existingWebView(for: tabA.id))

        await registry.removeAllTrackedPersistentStores()
        XCTAssertTrue(registry.trackedPersistentStoreIdentifiers.isEmpty)
        XCTAssertEqual(registry.liveWebViewCount, 0)
        XCTAssertNil(registry.existingWebView(for: tabA.id))

        // Verify `closeStorageForTermination()` in `.isolatedProfile` mode also cleans up disposable stores.
        let tabB = engine.openNewTab(
            in: .space(disposableSpaceB),
            url: URL(string: "http://127.0.0.1:1/isolated-b")!,
            title: "Isolated B"
        )
        XCTAssertEqual(registry.trackedPersistentStoreIdentifiers, [disposableSpaceB])
        XCTAssertNotNil(registry.existingWebView(for: tabB.id))

        let closeReport = await engine.closeStorageForTermination(timeoutSeconds: 2.0)
        XCTAssertEqual(closeReport.outcome, .succeeded)
        XCTAssertTrue(registry.trackedPersistentStoreIdentifiers.isEmpty)
        XCTAssertEqual(registry.liveWebViewCount, 0)
    }

    func testP6WebViewConfigurationEnablesSecurityHardeningDefaultsWithoutUASpoofing() async {
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let registry = makeTrackedRegistry(runtime: runtime)
        let disposableSpaceID = UUID()
        let privateSessionID = UUID()

        let spaceConfig = registry.makeWebViewConfiguration(for: .space(disposableSpaceID))
        let privateConfig = registry.makeWebViewConfiguration(for: .privateSession(privateSessionID))

        for config in [spaceConfig, privateConfig] {
            XCTAssertTrue(
                config.preferences.isFraudulentWebsiteWarningEnabled,
                "Fraudulent website warning must be enabled by default (P6)"
            )
            XCTAssertTrue(
                config.upgradeKnownHostsToHTTPS,
                "Known HTTPS host upgrade must be enabled by default (P6)"
            )
            XCTAssertFalse(config.preferences.javaScriptCanOpenWindowsAutomatically)
            XCTAssertTrue(config.preferences.isElementFullscreenEnabled)
            XCTAssertTrue(config.allowsAirPlayForMediaPlayback)
            XCTAssertTrue(config.defaultWebpagePreferences.allowsContentJavaScript)

            let appUA = config.applicationNameForUserAgent ?? ""
            XCTAssertEqual(appUA, "SequoiaBrowser/\(AppIdentity.expected.shortVersion)")
            XCTAssertFalse(appUA.localizedCaseInsensitiveContains("Safari"))
            XCTAssertFalse(appUA.localizedCaseInsensitiveContains("Chrome"))
            XCTAssertFalse(appUA.localizedCaseInsensitiveContains("Chromium"))
        }

        await registry.destroyPrivateSession(privateSessionID)
    }
}
