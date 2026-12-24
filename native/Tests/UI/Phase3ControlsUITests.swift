import AppKit
import SwiftUI
import XCTest
@testable import SequoiaBrowser

@MainActor
final class Phase3ControlsUITests: XCTestCase {
    private var createdEngines: [BrowserEngine] = []

    override func tearDown() async throws {
        let engines = createdEngines
        createdEngines.removeAll()
        for engine in engines {
            await engine.registry.removeAllTrackedPersistentStores()
        }
        try await super.tearDown()
    }

    private func makeIsolatedTestEngine() -> BrowserEngine {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        XCTAssertFalse(BrowserSpace.productionSeedIDs.contains(spaceID))
        let tabStore = TabStore(spaces: spaces, activeSpaceID: spaceID)
        let engine = BrowserEngine(runtime: RuntimeEnvironment.detect(), tabStore: tabStore)
        createdEngines.append(engine)
        return engine
    }

    // MARK: - FindBarView Honest Match States (nil / Found / No match)

    func testFindBarViewRendersHonestMatchStatesInDarkAndLightModes() {
        let engine = makeIsolatedTestEngine()
        engine.presentFindBar()

        let hostSize = CGSize(width: 420, height: 120)
        for isDark in [true, false] {
            // 1. matchFound == nil (initial / empty)
            engine.findState = FindInPageState(isPresented: true, query: "", matchFound: nil)
            renderOffscreen(
                FindBarView(engine: engine, isDark: isDark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity),
                size: hostSize,
                isDark: isDark
            )
            XCTAssertNil(engine.findState.matchFound)

            // 2. matchFound == true ("Found")
            engine.findState = FindInPageState(isPresented: true, query: "Sequoia", matchFound: true)
            renderOffscreen(
                FindBarView(engine: engine, isDark: isDark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity),
                size: hostSize,
                isDark: isDark
            )
            XCTAssertEqual(engine.findState.matchFound, true)

            // 3. matchFound == false ("No match")
            engine.findState = FindInPageState(isPresented: true, query: "zzzz-nomatch", matchFound: false)
            renderOffscreen(
                FindBarView(engine: engine, isDark: isDark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity),
                size: hostSize,
                isDark: isDark
            )
            XCTAssertEqual(engine.findState.matchFound, false)
        }
    }

    // MARK: - DownloadsPopoverView All States & Private Warning

    func testDownloadsPopoverViewRendersAllStatesAndPrivateWarningInDarkAndLightModes() {
        let engine = makeIsolatedTestEngine()
        let spaceIdentity = BrowsingIdentity.space(engine.activeSpaceID)

        // Empty normal Space state
        for isDark in [true, false] {
            renderOffscreen(
                DownloadsPopoverView(engine: engine, isDark: isDark, onDismiss: {}),
                size: CGSize(width: 420, height: 480),
                isDark: isDark
            )
        }

        // Populate all 4 DownloadState variants: inProgress, completed, cancelled, failed
        _ = engine.downloadManager.registerDownload(
            wkDownload: nil,
            identity: spaceIdentity,
            sourceOrigin: "example.org",
            initialFilename: "archive-in-progress.zip"
        )

        let completedID = engine.downloadManager.registerDownload(
            wkDownload: nil,
            identity: spaceIdentity,
            sourceOrigin: "example.org",
            initialFilename: "release-notes.pdf"
        )
        engine.downloadManager.completeDownload(id: completedID)

        let cancelledID = engine.downloadManager.registerDownload(
            wkDownload: nil,
            identity: spaceIdentity,
            sourceOrigin: "example.org",
            initialFilename: "cancelled-file.dmg"
        )
        engine.cancelDownload(id: cancelledID)

        let failedID = engine.downloadManager.registerDownload(
            wkDownload: nil,
            identity: spaceIdentity,
            sourceOrigin: "example.org",
            initialFilename: "broken-download.tar.gz"
        )
        let networkError = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorNetworkConnectionLost,
            userInfo: [NSLocalizedDescriptionKey: "Network connection was lost."]
        )
        engine.downloadManager.failDownload(id: failedID, error: networkError)

        XCTAssertEqual(engine.downloads.count, 4)
        XCTAssertTrue(engine.hasActiveDownloads)

        for isDark in [true, false] {
            renderOffscreen(
                DownloadsPopoverView(engine: engine, isDark: isDark, onDismiss: {}),
                size: CGSize(width: 420, height: 540),
                isDark: isDark
            )
        }

        // Private Browsing download warning state
        let privateTab = engine.openNewPrivateTab()
        let privateDownloadID = engine.downloadManager.registerDownload(
            wkDownload: nil,
            identity: privateTab.identity,
            sourceOrigin: "private.example.org",
            initialFilename: "private-report.txt"
        )
        engine.downloadManager.completeDownload(id: privateDownloadID)
        XCTAssertEqual(engine.downloads.count, 1)
        XCTAssertTrue(engine.downloads[0].isPrivate)

        for isDark in [true, false] {
            renderOffscreen(
                DownloadsPopoverView(engine: engine, isDark: isDark, onDismiss: {}),
                size: CGSize(width: 420, height: 480),
                isDark: isDark
            )
        }
    }

    // MARK: - BookmarksPopoverView Empty, Populated & Private Disabled

    func testBookmarksPopoverViewRendersEmptyPopulatedAndPrivateDisabled() {
        let engine = makeIsolatedTestEngine()

        // Empty normal Space (Bookmarks + History tabs)
        for isDark in [true, false] {
            renderOffscreen(
                BookmarksPopoverView(engine: engine, isDark: isDark, initialTab: .bookmarks, onDismiss: {}),
                size: CGSize(width: 440, height: 480),
                isDark: isDark
            )
            renderOffscreen(
                BookmarksPopoverView(engine: engine, isDark: isDark, initialTab: .history, onDismiss: {}),
                size: CGSize(width: 440, height: 480),
                isDark: isDark
            )
        }

        // Populated normal Space
        engine.bookmarksForActiveSpace = [
            BookmarkRecord(
                id: 1,
                spaceID: engine.activeSpaceID,
                title: "Swift Documentation",
                url: "https://example.org/swift"
            ),
            BookmarkRecord(
                id: 2,
                spaceID: engine.activeSpaceID,
                title: "WebKit Guide",
                url: "https://example.org/webkit"
            ),
        ]
        engine.recentHistoryForActiveSpace = [
            HistoryRecord(
                id: 10,
                spaceID: engine.activeSpaceID,
                url: "https://example.org/notes",
                title: "Engineering Notes",
                visitCount: 3,
                lastVisitedAt: Date().addingTimeInterval(-120)
            ),
        ]

        for isDark in [true, false] {
            renderOffscreen(
                BookmarksPopoverView(engine: engine, isDark: isDark, initialTab: .bookmarks, onDismiss: {}),
                size: CGSize(width: 440, height: 480),
                isDark: isDark
            )
            renderOffscreen(
                BookmarksPopoverView(engine: engine, isDark: isDark, initialTab: .history, onDismiss: {}),
                size: CGSize(width: 440, height: 480),
                isDark: isDark
            )
        }

        // Private Browsing disabled notice
        _ = engine.openNewPrivateTab()
        XCTAssertTrue(engine.activeTab.isPrivate)

        for isDark in [true, false] {
            renderOffscreen(
                BookmarksPopoverView(engine: engine, isDark: isDark, onDismiss: {}),
                size: CGSize(width: 440, height: 480),
                isDark: isDark
            )
        }
    }

    // MARK: - BrowserShellView Full & Narrow Width with Phase 3 Overlays

    func testBrowserShellWithFindBarRecoveryBannerAndOverlaysAtStandardAndNarrowWidths() {
        let engine = makeIsolatedTestEngine()
        engine.findState = FindInPageState(isPresented: true, query: "Sequoia", matchFound: true)
        engine.databaseRecoveryNotice = DatabaseRecoveryNotice(
            corruptBackupURL: URL(fileURLWithPath: "/tmp/sequoia.corrupt-2026-12-22.sqlite"),
            reason: "Simulated corruption recovery test",
            usingTemporarySession: false
        )

        let sizes: [CGSize] = [
            CGSize(width: 1180, height: 760),
            CGSize(width: 680, height: 520),
        ]

        for size in sizes {
            for theme in [ThemePreference.dark, ThemePreference.light] {
                engine.updateSettings { $0.theme = theme }
                let harness = Phase3ShellHarness(
                    engine: engine,
                    downloadsOpen: true,
                    bookmarksOpen: false,
                    settingsOpen: false
                )
                let window = makeOffscreenWindow(
                    rootView: harness,
                    size: size,
                    isDark: theme == .dark
                )
                XCTAssertEqual(window.contentView?.bounds.width ?? 0, size.width, accuracy: 1.0)
                XCTAssertEqual(window.contentView?.bounds.height ?? 0, size.height, accuracy: 1.0)
                window.close()
            }
        }

        // Also render Settings sheet with Privacy & Storage section at narrow width
        let settingsWindow = makeOffscreenWindow(
            rootView: Phase3ShellHarness(
                engine: engine,
                downloadsOpen: false,
                bookmarksOpen: false,
                settingsOpen: true
            ),
            size: CGSize(width: 680, height: 520),
            isDark: true
        )
        XCTAssertEqual(settingsWindow.contentView?.bounds.width ?? 0, 680, accuracy: 1.0)
        XCTAssertEqual(settingsWindow.contentView?.bounds.height ?? 0, 520, accuracy: 1.0)
        settingsWindow.close()
    }

    // MARK: - Stage 3–6 Corrective Regression Tests (A22, A17, A05)

    func testAddressBarTrustStatusDecouplesPrivateModeAndNeverShowsVerifiedLockOnErrors() {
        let spaceIdentity = BrowsingIdentity.space(UUID())
        let privateIdentity = BrowsingIdentity.privateSession(UUID())

        // 1. Private HTTP MUST still display insecure HTTP warning alongside Private context (A22)
        let privateHTTP = BrowserTab(
            identity: privateIdentity,
            isStartPage: false,
            title: "Local HTTP",
            url: URL(string: "http://127.0.0.1:8080/page")
        )
        XCTAssertEqual(AddressBarTransportStatus.resolve(for: privateHTTP), .insecureHTTP)
        XCTAssertEqual(AddressBarTransportStatus.resolve(for: privateHTTP).systemImageName, "exclamationmark.triangle.fill")
        XCTAssertEqual(
            AddressBarTransportStatus.accessibilityDescription(for: privateHTTP),
            "Private session, insecure HTTP connection"
        )

        // 2. Failed HTTPS / TLS certificate error MUST display lock.slash.fill, NEVER verified lock.fill (A22)
        let failedHTTPS = BrowserTab(
            identity: spaceIdentity,
            isStartPage: false,
            title: "Bad Cert",
            url: URL(string: "https://expired.example.test"),
            lastError: TabErrorState(
                message: "The certificate for this server is invalid.",
                failingURL: URL(string: "https://expired.example.test"),
                isCertificateError: true,
                errorCode: NSURLErrorServerCertificateUntrusted
            )
        )
        XCTAssertFalse(failedHTTPS.isVerifiedHTTPS)
        XCTAssertTrue(failedHTTPS.hasFailedHTTPSOrCertificateError)
        XCTAssertEqual(AddressBarTransportStatus.resolve(for: failedHTTPS), .failedHTTPSOrCertificateError)
        XCTAssertEqual(AddressBarTransportStatus.resolve(for: failedHTTPS).systemImageName, "lock.slash.fill")

        let privateFailedHTTPS = BrowserTab(
            identity: privateIdentity,
            isStartPage: false,
            title: "Private Bad Cert",
            url: URL(string: "https://expired.example.test"),
            lastError: TabErrorState(
                message: "Untrusted certificate",
                failingURL: URL(string: "https://expired.example.test"),
                isCertificateError: true
            )
        )
        XCTAssertEqual(
            AddressBarTransportStatus.accessibilityDescription(for: privateFailedHTTPS),
            "Private session, HTTPS or certificate error"
        )

        // 3. Verified HTTPS (normal & private)
        let verifiedHTTPS = BrowserTab(
            identity: privateIdentity,
            isStartPage: false,
            title: "Secure",
            url: URL(string: "https://example.org")
        )
        XCTAssertEqual(AddressBarTransportStatus.resolve(for: verifiedHTTPS), .verifiedHTTPS)
        XCTAssertEqual(AddressBarTransportStatus.resolve(for: verifiedHTTPS).systemImageName, "lock.fill")
        XCTAssertEqual(
            AddressBarTransportStatus.accessibilityDescription(for: verifiedHTTPS),
            "Private session, secure HTTPS connection"
        )

        // 4. Start Page vs initially blank popup (isStartPage == false, url == nil)
        let startTab = BrowserTab(identity: spaceIdentity, isStartPage: true, title: "Start Page", url: nil)
        XCTAssertEqual(AddressBarTransportStatus.resolve(for: startTab), .startPage)

        let blankPopup = BrowserTab(identity: spaceIdentity, isStartPage: false, title: "New Window", url: nil)
        XCTAssertEqual(AddressBarTransportStatus.resolve(for: blankPopup), .neutral)
        XCTAssertEqual(AddressBarTransportStatus.resolve(for: blankPopup).systemImageName, "globe")
    }

    func testCommandPaletteIgnoresStaleAsyncResultsWhenTaskIDChanges() {
        let staleItem = CommandPaletteItem(
            id: "stale-history",
            kind: .history,
            title: "Stale Old Query Match",
            subtitle: "https://old.example.test",
            url: "https://old.example.test",
            score: 100
        )
        let freshSyncItem = CommandPaletteItem(
            id: "fresh-sync",
            kind: .navigate,
            title: "Search new query",
            subtitle: "DuckDuckGo",
            url: "new query",
            score: 50
        )

        // Mismatched taskID MUST discard stale async results and use synchronous fallback (A17)
        let mismatched = CommandPaletteView.resolveDisplayedResults(
            currentTaskID: "new|false|space1|tab1|false|2|0",
            asyncTaskID: "old|false|space1|tab1|false|2|0",
            asyncItems: [staleItem],
            syncFallback: { [freshSyncItem] }
        )
        XCTAssertEqual(mismatched.map(\.id), ["fresh-sync"])

        // Matching taskID returns the async FTS5 merged results cleanly
        let matched = CommandPaletteView.resolveDisplayedResults(
            currentTaskID: "new|false|space1|tab1|false|2|0",
            asyncTaskID: "new|false|space1|tab1|false|2|0",
            asyncItems: [staleItem],
            syncFallback: { [freshSyncItem] }
        )
        XCTAssertEqual(matched.map(\.id), ["stale-history"])
    }

    func testDataClearingScopeDefaultsProtectBookmarksFavoritesAndTabs() {
        // A65: Default scope clears site data WITHOUT closing open/saved tabs or pins.
        let defaultScope = DataClearingScope()
        XCTAssertTrue(defaultScope.clearHistory)
        XCTAssertTrue(defaultScope.clearSiteData)
        XCTAssertTrue(defaultScope.clearDownloads)
        XCTAssertFalse(defaultScope.clearBookmarksAndFavorites)
        XCTAssertFalse(defaultScope.clearSavedTabsAndPins)
        XCTAssertFalse(defaultScope.isEmpty)
        XCTAssertFalse(defaultScope.closesOpenTabs)
        XCTAssertTrue(defaultScope.unloadsLiveWebViewsWhilePreservingTabs)
        XCTAssertEqual(
            defaultScope.selectedCategoryNames(forAllSpaces: false),
            ["browsing history", "cookies and cached site data", "download records"]
        )

        // A65 & A66: Distinguish Space-local pins vs shared cross-Space pins accurately.
        let tabsAndPinsScope = DataClearingScope(
            clearHistory: false,
            clearSiteData: true,
            clearDownloads: false,
            clearBookmarksAndFavorites: false,
            clearSavedTabsAndPins: true
        )
        XCTAssertTrue(tabsAndPinsScope.closesOpenTabs)
        XCTAssertFalse(tabsAndPinsScope.unloadsLiveWebViewsWhilePreservingTabs)
        XCTAssertEqual(
            tabsAndPinsScope.selectedCategoryNames(forAllSpaces: false),
            ["cookies and cached site data", "open/saved tabs and local pins"]
        )
        XCTAssertEqual(
            tabsAndPinsScope.selectedCategoryNames(forAllSpaces: true),
            ["cookies and cached site data", "open/saved tabs, local pins, and shared cross-Space pins"]
        )

        // Confirmation copy accuracy (A65, A66, A71)
        let singleSpaceDefaultMsg = BrowserSettingsSheetView.buildClearConfirmationMessage(
            scope: defaultScope,
            forAllSpaces: false,
            targetSpaceName: "Engineering",
            allSpaceNames: ["Engineering", "Design", "Reading"]
        )
        XCTAssertTrue(singleSpaceDefaultMsg.contains("ONLY the \"Engineering\" Space"))
        XCTAssertTrue(singleSpaceDefaultMsg.contains("Other Spaces and shared cross-Space pins remain untouched"))
        XCTAssertTrue(singleSpaceDefaultMsg.contains("preserving your open/saved tabs and pins"))
        XCTAssertTrue(singleSpaceDefaultMsg.contains("downloaded files on disk will not be deleted"))

        let allSpacesTabsMsg = BrowserSettingsSheetView.buildClearConfirmationMessage(
            scope: tabsAndPinsScope,
            forAllSpaces: true,
            targetSpaceName: "Engineering",
            allSpaceNames: ["Engineering", "Design", "Reading"]
        )
        XCTAssertTrue(allSpacesTabsMsg.contains("ALL normal Spaces (Engineering, Design, Reading)"))
        XCTAssertTrue(allSpacesTabsMsg.contains("Shared cross-Space pins across all Spaces will also be deleted"))
        XCTAssertTrue(allSpacesTabsMsg.contains("closed and replaced with Start Page"))

        var historyOnlyScope = DataClearingScope(
            clearHistory: true,
            clearSiteData: false,
            clearDownloads: false,
            clearBookmarksAndFavorites: false,
            clearSavedTabsAndPins: false
        )
        XCTAssertFalse(historyOnlyScope.closesOpenTabs)
        XCTAssertFalse(historyOnlyScope.unloadsLiveWebViewsWhilePreservingTabs)
        historyOnlyScope.clearHistory = false
        XCTAssertTrue(historyOnlyScope.isEmpty)

        // Render BrowserSettingsSheetView in Dark & Light modes with updated scope toggles
        let engine = makeIsolatedTestEngine()
        for isDark in [true, false] {
            renderOffscreen(
                BrowserSettingsSheetView(engine: engine, isDark: isDark, onDismiss: {}),
                size: CGSize(width: 520, height: 640),
                isDark: isDark
            )
        }
    }

    // MARK: - Unloaded Tab Card After Site-Data Clear (A81)

    func testUnloadedTabCardRendersCleanlyAcrossThemesAndAllFivePalettes() {
        let engine = makeIsolatedTestEngine()
        let unloadedTab = engine.openNewTab(
            url: URL(string: "http://127.0.0.1:1/cleared-site")!,
            title: "Cleared Site Tab",
            activate: true,
            isPendingLazyLoad: true
        )

        XCTAssertFalse(unloadedTab.isStartPage)
        XCTAssertTrue(unloadedTab.isPendingLazyLoad)
        XCTAssertNil(engine.activeWebView)
        XCTAssertTrue(
            BrowserShellView<EmptyView>.shouldShowUnloadedTabCard(
                for: engine.activeTab,
                hasActiveWebView: engine.activeWebView != nil
            )
        )
        // Once a live WebView is active or Start Page is active, the unloaded card must hide
        XCTAssertFalse(
            BrowserShellView<EmptyView>.shouldShowUnloadedTabCard(
                for: engine.activeTab,
                hasActiveWebView: true
            )
        )
        let startTab = BrowserTab(identity: unloadedTab.identity, isStartPage: true, title: "Start Page", url: nil)
        XCTAssertFalse(
            BrowserShellView<EmptyView>.shouldShowUnloadedTabCard(
                for: startTab,
                hasActiveWebView: false
            )
        )

        for theme in [ThemePreference.dark, ThemePreference.light] {
            for palette in PaletteID.allCases {
                engine.updateSettings { settings in
                    settings.theme = theme
                    settings.paletteID = palette
                }
                let harness = Phase3ShellHarness(
                    engine: engine,
                    downloadsOpen: false,
                    bookmarksOpen: false,
                    settingsOpen: false
                )
                let window = makeOffscreenWindow(
                    rootView: harness,
                    size: CGSize(width: 960, height: 640),
                    isDark: theme == .dark
                )
                XCTAssertEqual(window.contentView?.bounds.width ?? 0, 960, accuracy: 1.0)
                XCTAssertEqual(window.contentView?.bounds.height ?? 0, 640, accuracy: 1.0)
                window.makeFirstResponder(nil)
                window.contentView = nil
                window.orderOut(nil)
                window.close()
            }
        }
    }

    // MARK: - Safe Offscreen NSWindow Rendering Helpers (`isReleasedWhenClosed = false`)

    private func renderOffscreen<V: View>(_ view: V, size: CGSize, isDark: Bool) {
        let window = makeOffscreenWindow(rootView: view, size: size, isDark: isDark)
        XCTAssertEqual(window.contentView?.bounds.width ?? 0, size.width, accuracy: 1.0)
        XCTAssertEqual(window.contentView?.bounds.height ?? 0, size.height, accuracy: 1.0)
        window.close()
    }

    private func makeOffscreenWindow<V: View>(rootView: V, size: CGSize, isDark: Bool) -> NSWindow {
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        window.backgroundColor = NSColor(hex: isDark ? "#141519" : "#F7F8FA")
        window.contentView = hostingView
        window.setFrame(NSRect(x: -4000, y: -4000, width: size.width, height: size.height), display: true)
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        return window
    }
}

@MainActor
private struct Phase3ShellHarness: View {
    let engine: BrowserEngine
    @State var commandOpen = false
    @State var commandInNewTab = false
    @State var settingsOpen: Bool
    @State var downloadsOpen: Bool
    @State var bookmarksOpen: Bool

    init(
        engine: BrowserEngine,
        downloadsOpen: Bool,
        bookmarksOpen: Bool,
        settingsOpen: Bool
    ) {
        self.engine = engine
        self._downloadsOpen = State(initialValue: downloadsOpen)
        self._bookmarksOpen = State(initialValue: bookmarksOpen)
        self._settingsOpen = State(initialValue: settingsOpen)
    }

    var body: some View {
        BrowserShellView(
            engine: engine,
            isCommandPalettePresented: $commandOpen,
            commandPaletteOpensInNewTab: $commandInNewTab,
            isSettingsPresented: $settingsOpen,
            isDownloadsPresented: $downloadsOpen,
            isBookmarksPresented: $bookmarksOpen,
            addressFocusRequestID: UUID()
        )
    }
}
