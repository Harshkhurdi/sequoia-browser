import Foundation
import WebKit
import XCTest
@testable import SequoiaBrowser

private actor RecordingPhase3Storage: BrowserStorageManaging {
    var storedRecoveryNotice: DatabaseRecoveryNotice?
    var savedSnapshot: SessionSnapshot?
    var historyVisits: [(spaceID: UUID, url: String, title: String)] = []
    var bookmarks: [BookmarkRecord] = []
    var startFavoritesBySpace: [UUID: [FavoriteSlot]] = [:]
    var downloads: [DownloadRecord] = []
    var deletedDownloadIDs: [UUID] = []
    var searchHistoryCallCount = 0
    var searchBookmarksCallCount = 0
    var clearSpaceCalls: [(spaceID: UUID, clearHistory: Bool, clearDownloads: Bool)] = []

    var recoveryNotice: DatabaseRecoveryNotice? { storedRecoveryNotice }

    func setRecoveryNotice(_ notice: DatabaseRecoveryNotice?) {
        storedRecoveryNotice = notice
    }

    func setInitialBookmarks(_ items: [BookmarkRecord]) {
        bookmarks = items
    }

    func loadSessionSnapshot() async throws -> SessionSnapshot? {
        savedSnapshot
    }

    func saveSessionSnapshot(_ snapshot: SessionSnapshot) async throws {
        savedSnapshot = snapshot
    }

    func recordHistoryVisit(spaceID: UUID, url: String, title: String, visitedAt: Date) async throws {
        historyVisits.append((spaceID, url, title))
    }

    func listRecentHistory(spaceID: UUID, limit: Int) async throws -> [HistoryRecord] {
        historyVisits
            .filter { $0.spaceID == spaceID }
            .enumerated()
            .map { idx, item in
                HistoryRecord(id: Int64(idx + 1), spaceID: item.spaceID, url: item.url, title: item.title)
            }
    }

    func searchHistory(spaceID: UUID, query: String, limit: Int) async throws -> [HistoryRecord] {
        searchHistoryCallCount += 1
        return try await listRecentHistory(spaceID: spaceID, limit: limit).filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.url.localizedCaseInsensitiveContains(query)
        }
    }

    func upsertBookmark(_ bookmark: BookmarkRecord) async throws -> BookmarkRecord {
        var copy = bookmark
        if copy.id == nil {
            copy.id = Int64(bookmarks.count + 1)
        }
        bookmarks.removeAll(where: { $0.spaceID == copy.spaceID && $0.url == copy.url })
        bookmarks.append(copy)
        return copy
    }

    func deleteBookmark(id: Int64) async throws {
        bookmarks.removeAll(where: { $0.id == id })
    }

    func deleteBookmarkByURL(spaceID: UUID, url: String) async throws {
        bookmarks.removeAll(where: { $0.spaceID == spaceID && $0.url == url })
    }

    func listBookmarks(spaceID: UUID) async throws -> [BookmarkRecord] {
        bookmarks.filter { $0.spaceID == spaceID }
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

    func clearSpaceData(spaceID: UUID, clearHistory: Bool, clearDownloads: Bool) async throws {
        clearSpaceCalls.append((spaceID, clearHistory, clearDownloads))
        if clearHistory {
            historyVisits.removeAll(where: { $0.spaceID == spaceID })
        }
        if clearDownloads {
            downloads.removeAll(where: { $0.spaceID == spaceID })
        }
    }

    func clearAllNormalData() async throws {
        historyVisits.removeAll()
        bookmarks.removeAll()
        startFavoritesBySpace.removeAll()
        downloads.removeAll()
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
    func testDownloadFilenameSanitizerStripsUnsafeComponentsAndResolvesCollisions() throws {
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize("../../evil.txt"), "evil.txt")
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize("..\\..\\secret\\payload.zip"), "payload.zip")
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize("hello\0world\n.txt"), "helloworld.txt")
        XCTAssertEqual(DownloadFilenameSanitizer.sanitize("bad:name*?.pdf"), "badname.pdf")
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
        let spaceID = BrowserSpace.engineeringID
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
        let sourceRegistry = WebViewRegistry()
        let sourceEngine = BrowserEngine(
            runtime: runtime,
            tabStore: TabStore(),
            registry: sourceRegistry,
            storage: storage
        )

        // Engineering: pinned URL, Start Page, and another URL.
        let engPinned = sourceEngine.openNewTab(
            in: .space(BrowserSpace.engineeringID),
            url: URL(string: "https://docs.swift.org")!,
            title: "Swift Docs",
            activate: true
        )
        sourceEngine.togglePin(tabID: engPinned.id)

        let engSelected = sourceEngine.openNewTab(
            in: .space(BrowserSpace.engineeringID),
            url: URL(string: "https://example.org/eng-selected")!,
            title: "Eng Selected",
            activate: true
        )

        // Design: active Space with two tabs (selected = designActive).
        sourceEngine.selectSpace(id: BrowserSpace.designID)
        let designBackground = sourceEngine.openNewTab(
            in: .space(BrowserSpace.designID),
            url: URL(string: "https://example.org/design-bg")!,
            title: "Design BG",
            activate: true
        )
        let designForeground = sourceEngine.openNewTab(
            in: .space(BrowserSpace.designID),
            url: URL(string: "https://example.org/design-fg")!,
            title: "Design FG",
            activate: true
        )

        // Open a private tab with a unique marker — must NEVER enter the snapshot!
        let privateTab = sourceEngine.openNewPrivateTab(url: URL(string: "https://example.org/PRIVATE-SECRET-MARKER")!)

        let snapshot = sourceEngine.makeSessionSnapshot()
        XCTAssertFalse(
            snapshot.savedTabs.contains(where: { $0.id == privateTab.id || ($0.url?.contains("PRIVATE-SECRET-MARKER") == true) }),
            "Private tabs must never be serialized into SessionSnapshot"
        )
        XCTAssertFalse(snapshot.selectedTabBySpace.values.contains(privateTab.id))
        XCTAssertEqual(snapshot.activeSpaceID, BrowserSpace.designID)

        await sourceEngine.persistSessionNow()

        // Restore into a brand-new engine & registry.
        let restoredRegistry = WebViewRegistry()
        let restoredEngine = BrowserEngine(
            runtime: runtime,
            tabStore: TabStore(),
            registry: restoredRegistry,
            storage: storage
        )
        await restoredEngine.restoreSession()

        XCTAssertEqual(restoredEngine.databaseRecoveryNotice, recoveryNotice)
        XCTAssertEqual(restoredEngine.activeSpaceID, BrowserSpace.designID)
        XCTAssertEqual(restoredEngine.activeTabID, designForeground.id)
        XCTAssertFalse(restoredEngine.activeTab.isPendingLazyLoad)
        XCTAssertEqual(restoredEngine.tabStore.selectedTabBySpace[BrowserSpace.engineeringID], engSelected.id)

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
        await storage.setInitialBookmarks([
            BookmarkRecord(
                id: 1,
                spaceID: BrowserSpace.engineeringID,
                title: "Normal Secret Guide",
                url: "https://example.org/normal-secret"
            ),
        ])

        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let engine = BrowserEngine(
            runtime: runtime,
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
            url: URL(string: "https://example.org/private-session")!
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
            sourceOrigin: "example.org",
            initialFilename: "private-doc.pdf"
        )
        XCTAssertEqual(engine.downloads.count, 1)

        engine.closeTab(id: privateTab.id)
        XCTAssertTrue(engine.downloadManager.downloads(for: .privateSession(sessionID)).isEmpty)
    }
}
